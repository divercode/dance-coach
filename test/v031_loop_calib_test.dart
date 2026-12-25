// v0.3.1：短段循环丢拍、提前量不小于段长、跳回延迟 500ms（OPT-08 Y1～Y3）。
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
  group('Y1 非整拍短段：每一遍听到的数都等于段里的拍子', () {
    for (final a in [8.0, 8.5]) {
      for (final speed in [1.0, 1.5]) {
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
                final early =
                    real >= seek + PracticeEngine.jumpSlack.inMilliseconds;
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
