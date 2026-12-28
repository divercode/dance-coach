// v0.3.1：短段循环丢拍、提前量不小于段长、跳回延迟 500ms（OPT-08 Y1～Y3）。
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import 'opt03_first_beat_test.dart' as o3;

Duration ms(int v) => Duration(milliseconds: v);
Duration sec(num v) => Duration(microseconds: (v * 1e6).round());

/// 120 BPM，A、B 之间直接循环 [loops] 遍（不休息、不倒计时），跳回延迟 [seekMs]（估计准）。
o3.Sim loopSim(
  FakeAsync async, {
  required double a,
  required double seg,
  int seekMs = 0,
  double speed = 1.0,
  int leadMs = 0,
  int loops = 5,
}) {
  final s = o3.Sim(
    async,
    config: PracticeConfig(
      countdownType: CountdownType.off,
      repeatCount: loops,
      speed: speed,
    ),
    leadMs: leadMs,
  );
  s.player.seekLatency = ms(seekMs);
  s.engine.startLatency = (k) => k.name == 'seek' ? ms(seekMs) : Duration.zero;
  s.engine
    ..setA(sec(a))
    ..setB(sec(a + seg));
  return s;
}

/// 段里的拍子（120 BPM 一拍 0.5 秒，八拍一组），B 正好在拍子上时不算。
List<int> beatsIn(double a, double seg) => [
  for (var i = (a * 2).ceil(); i / 2 < a + seg - 1e-6; i++) i % 8 + 1,
];

void main() {
  y2y3Tests();
  seamTests();
  firstBeatRecentTests();
  group('Y1 非整拍短段：每一遍听到的数都等于段里的拍子', () {
    for (final a in [8.0, 8.5, 8.3]) {
      for (final speed in [1.0, 1.5, 0.5]) {
        for (final seek in [0, 100, 300]) {
          for (var t = 6; t <= 14; t++) {
            final seg = t / 10;
            test('A=$a、段长 $seg 秒、$speed×、跳回延迟 ${seek}ms', () {
              fakeAsync((async) {
                const loops = 5;
                final s = loopSim(
                  async,
                  a: a,
                  seg: seg,
                  seekMs: seek,
                  speed: speed,
                  loops: loops,
                );
                s.engine.togglePlay();
                s.run(sec((seg / speed + seek / 1000 + 0.3) * loops + 2));
                expect(s.engine.phase, PracticePhase.finished);
                final want = beatsIn(a, seg);
                final got = [for (final (_, n) in s.heard) n];
                expect(
                  got.length,
                  greaterThanOrEqualTo(want.length * loops),
                  reason: '$got',
                );
                for (var l = 0; l < loops; l++) {
                  expect(
                    got.sublist(l * want.length, (l + 1) * want.length),
                    want,
                    reason: '第 ${l + 1} 遍：$got',
                  );
                }
                // 每一拍离这一遍第一拍的时刻 = 视频里的间隔 ÷ 速度（±15ms）。
                final step = 500 / speed;
                for (var l = 0; l < loops; l++) {
                  final first = s.heard[l * want.length].$1;
                  for (var k = 1; k < want.length; k++) {
                    final gap =
                        (s.heard[l * want.length + k].$1 - first)
                            .inMicroseconds /
                        1000;
                    expect(
                      (gap - k * step).abs(),
                      lessThanOrEqualTo(15),
                      reason: '第 ${l + 1} 遍第 ${k + 1} 拍：${s.heard}',
                    );
                  }
                }
                // 相邻两遍的第一拍：提前跳时隔真实段长，段太短不提前跳时再加跳回延迟。
                final real = seg / speed * 1000;
                final slack = PracticeEngine.jumpSlack.inMilliseconds;
                // A 点不在拍子上：发跳转命令的时刻还要在这一遍第一拍之后（OPT-08 Y1）。
                final firstOffset = ((a * 2).ceil() / 2 - a) * 1000 / speed;
                final early =
                    real >= seek + slack &&
                    (firstOffset <= 0 || real - seek >= firstOffset + slack);
                final period = real + (early ? 0 : seek);
                for (var l = 1; l < loops; l++) {
                  final gap =
                      (s.heard[l * want.length].$1 -
                              s.heard[(l - 1) * want.length].$1)
                          .inMicroseconds /
                      1000;
                  expect(
                    (gap - period).abs(),
                    lessThanOrEqualTo(15),
                    reason: '第 $l→${l + 1} 遍：${s.heard}',
                  );
                }
              });
            });
          }
        }
      }
    }
  });
}

void y2y3Tests() {
  group('Y2 提前量不小于段长：任何一遍都不念两次，每遍一样，界面知道对不上', () {
    for (final (seg, lead) in [
      (0.5, 500), // 提前量 = 段长
      (0.5, 600), // 提前量 > 段长
      (0.6, 500), // 提前量 < 段长但超过上限（0.6 秒 − 30ms − 字起点）
      (0.5, 450), // 原来正常的，仍然对拍
    ]) {
      for (final seek in [150, 300]) {
        test('段长 $seg 秒、提前量 ${lead}ms、跳回延迟 ${seek}ms', () {
          fakeAsync((async) {
            const loops = 6;
            final s = loopSim(
              async,
              a: 8,
              seg: seg,
              seekMs: seek,
              leadMs: lead,
              loops: loops,
            );
            s.engine.togglePlay();
            s.run(sec(0.3));
            final beatLead = s.beatLeadMs; // 播放中界面用的提前量
            s.run(sec((seg + 0.4) * loops + 2));
            expect(s.engine.phase, PracticePhase.finished);
            final want = beatsIn(8, seg);
            final got = [for (final (_, n) in s.heard) n];
            for (var l = 0; l < loops; l++) {
              expect(
                got.sublist(l * want.length, (l + 1) * want.length),
                want,
                reason: '第 ${l + 1} 遍：${s.heard}',
              );
            }
            // 每遍的"一"间隔一样（= 一遍的真实时长），不会念两次、不会越来越早。
            final real = seg * 1000;
            final early =
                real >= seek + PracticeEngine.jumpSlack.inMilliseconds;
            final period = real + (early ? 0 : seek);
            final ones = [
              for (var l = 0; l < loops; l++) s.heard[l * want.length].$1,
            ];
            for (var l = 1; l < loops; l++) {
              final gap = (ones[l] - ones[l - 1]).inMicroseconds / 1000;
              expect(
                (gap - period).abs(),
                lessThanOrEqualTo(15),
                reason: '第 $l→${l + 1} 遍"一"间隔 $gap，应为 $period：${s.heard}',
              );
            }
            // 能对拍就对拍：提前量没超过上限时，"一"和视频到 A 点的时刻差 ≤ 15ms；
            // 超过时提示对不上（界面看 beatLeadMs < leadMs），"一"每遍一样晚。
            final limited = beatLead < lead;
            final offs = [
              for (final (n, o) in s.offsets())
                if (n == 1) o,
            ];
            // 上限 = 一遍的时长 − 30ms − "一"的字起点（a1 25ms）。
            final period0 = seg * 1000 + (early ? 0 : seek);
            expect(limited, lead > period0 - 55, reason: "$beatLead");
            if (!limited) {
              for (final o in offs) {
                expect(o.abs(), lessThanOrEqualTo(15), reason: '$offs');
              }
            }
          });
        });
      }
    }
  });

  group('Y3 跳回延迟 500～700ms：每遍的"一"和视频到 A 点对得上', () {
    for (final seek in [400, 500, 600, 700]) {
      for (final lead in [0, 300]) {
        test('段长 1 秒、跳回延迟 ${seek}ms、提前量 ${lead}ms', () {
          fakeAsync((async) {
            final s = loopSim(
              async,
              a: 8,
              seg: 1.0,
              seekMs: seek,
              leadMs: lead,
              loops: 5,
            );
            s.engine.togglePlay();
            s.run(sec(9));
            expect(s.engine.phase, PracticePhase.finished);
            expect(s.engine.jumpLead, Duration(milliseconds: seek));
            final heardOnes = [
              for (final (t, n) in s.heard)
                if (n == 1) t,
            ];
            final videoOnes = [
              for (final (t, n) in s.crossings)
                if (n == 1) t,
            ];
            expect(heardOnes.length, greaterThanOrEqualTo(5));
            for (var l = 0; l < 5; l++) {
              expect(
                (heardOnes[l] - videoOnes[l]).inMilliseconds.abs(),
                lessThanOrEqualTo(15),
                reason: '第 ${l + 1} 遍：听到 $heardOnes，视频 $videoOnes',
              );
            }
          });
        });
      }
    }
  });
}

void seamTests() {
  group('完整八拍的接缝：提前量 500ms、跳回延迟 ≤ 20ms 不多念"一"', () {
    for (final seek in [0, 10, 20]) {
      for (final speed in [1.0, 1.25]) {
        test('跳回延迟 ${seek}ms、$speed×', () {
          fakeAsync((async) {
            const loops = 4;
            final s = loopSim(
              async,
              a: 8,
              seg: 4,
              seekMs: seek,
              speed: speed,
              leadMs: 500,
              loops: loops,
            );
            s.engine.togglePlay();
            s.run(sec(4 / speed * loops + 3));
            final got = [for (final (_, n) in s.heard) n];
            for (var l = 0; l < loops; l++) {
              expect(got.sublist(l * 8, l * 8 + 8), [
                1,
                2,
                3,
                4,
                5,
                6,
                7,
                8,
              ], reason: '$got');
            }
          });
        });
      }
    }
  });
}

void firstBeatRecentTests() {
  test('第一拍在开始的计划时刻之前就念了，计划时刻过后跳转、下一次的计划也排上了：不再念一遍', () {
    fakeAsync((async) {
      const grid = o3.o3Grid; // 120 BPM，第 24 拍在 12 秒，是"1"
      final heard = <(Duration, int)>[];
      final driver = MetronomeDriver(
        (_, _, n) => heard.add((async.elapsed, n)),
        soundLead: (_, _) => ms(25), // 字的起点：比计划时刻早 25ms 念
      );
      const settings = MetronomeSettings(enabled: true);
      final at = async.elapsed + ms(100);
      driver.prime(
        grid: grid,
        settings: settings,
        from: sec(12),
        at: at,
        speed: 1,
        serial: 5,
        now: async.elapsed,
      );
      async.elapse(ms(100));
      expect(heard.map((h) => h.$2), [1]);
      // 下一次开始（另一段，A 在 8 秒）的计划先排上了，第一拍的下标不再是 24。
      driver.prime(
        grid: grid,
        settings: settings,
        from: sec(8),
        at: at + sec(5),
        speed: 1,
        serial: 6,
        now: async.elapsed,
      );
      // 视频在计划时刻走起来；第一帧时位置还差一点没到 12 秒 + 25ms（被当成刚跳过来）。
      for (var t = 10; t <= 300; t += 10) {
        driver.onFrame(
          grid: grid,
          settings: settings,
          position: sec(12) + ms(t - 15),
          speed: 1,
          playing: true,
          wall: at + ms(t),
        );
        async.elapse(ms(10));
      }
      expect(heard.where((h) => h.$2 == 1).length, 1, reason: '$heard');
    });
  });
}
