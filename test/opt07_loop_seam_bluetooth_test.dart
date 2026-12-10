import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/calibrate.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import 'opt03_first_beat_test.dart' as o3;
import 'opt04_calibrate_countdown_test.dart' as o4;

/// OPT-07 循环接缝不断拍；蓝牙下报数对拍；倒计时末尾取消回到 A 点。
///
/// 接缝部分沿用 OPT-03 的模拟（引擎 + 节拍器驱动 + 假播放器，假时钟逐毫秒推进，
/// 驱动的接法和界面一样：`holding`、`cutLead`）。

Duration ms(int v) => Duration(milliseconds: v);
Duration sec(num v) => Duration(microseconds: (v * 1e6).round());

const speaker = MetronomeSettings.speaker;
const wired = MetronomeSettings.wired;
const bt = MetronomeSettings.bluetooth;

/// A 在 8 秒的"一"、B 在 12 秒的"一"，不休息不倒计时，循环 [loops] 遍。
o3.Sim seamSim(
  FakeAsync async, {
  required int seekMs,
  double speed = 1.0,
  int loops = 5,
  bool learn = true,
}) {
  final s = o3.Sim(
    async,
    config: PracticeConfig(
      countdownType: CountdownType.off,
      repeatCount: loops,
      speed: speed,
    ),
  );
  s.player.seekLatency = ms(seekMs);
  if (learn) {
    // 和界面一样：按估计值补偿，每次跳回把实测记进去（第一次跳回用默认 100ms）。
    final m = StartLatencyModel();
    s.engine
      ..startLatency = ((k) => ms(m.estimateMs(speaker, k)))
      ..onStartLatency = ((k, d) => m.record(speaker, k, d.inMilliseconds));
  } else {
    s.engine.startLatency = (k) =>
        k == StartKind.seek ? ms(seekMs) : Duration.zero;
  }
  s.engine
    ..setA(sec(8))
    ..setB(sec(12));
  return s;
}

/// 相邻两个听到的字的间隔（毫秒），按顺序。
List<int> gaps(o3.Sim s) => [
  for (var i = 0; i + 1 < s.heard.length; i++)
    (s.heard[i + 1].$1 - s.heard[i].$1).inMilliseconds,
];

void main() {
  group('UT-01 / UT-03 循环接缝不断拍', () {
    for (final speed in [1.0, 0.75]) {
      for (final seek in [50, 150, 300]) {
        test('跳回延迟 ${seek}ms、$speed×：学到延迟后"八"→"一"和别的拍一样，"一"只念一次', () {
          fakeAsync((async) {
            const loops = 5;
            final s = seamSim(async, seekMs: seek, speed: speed, loops: loops);
            s.engine.togglePlay();
            s.run(sec(4 / speed * loops + 2));
            expect(s.engine.phase, PracticePhase.finished);
            // UT-03：每遍 8 拍，加最后停在 B 点那一拍；"一"每遍只念一次。
            expect(s.heard.length, loops * 8 + 1, reason: '${s.heard}');
            expect(s.countOnes(), loops + 1);
            final period = (500 / speed).round();
            final g = gaps(s);
            for (var i = 0; i < g.length; i++) {
              // 用默认值 100ms 的两处（OPT-05 F1）：第一次起播（下标 0，"一"→"二"），
              // 第一次跳回（"一"照原拍子念，但视频早 / 晚走了"实际 − 100ms"，偏差落在第 2 遍"一"→"二"，下标 8）。
              // 之后都是实测值。
              if (i == 0 || i == 8) continue;
              expect(
                (g[i] - period).abs(),
                lessThanOrEqualTo(15),
                reason: '第 $i 个间隔 ${g[i]}ms：$g',
              );
            }
          });
        });
      }
    }

    for (final seek in [50, 150, 300]) {
      test('跳回延迟 ${seek}ms、估计值准：每一个接缝都不断拍', () {
        fakeAsync((async) {
          final s = seamSim(async, seekMs: seek, loops: 3, learn: false);
          s.engine.togglePlay();
          s.run(sec(14));
          for (final g in gaps(s)) {
            expect(
              (g - 500).abs(),
              lessThanOrEqualTo(15),
              reason: '${gaps(s)}',
            );
          }
          // 接缝处每一拍都和视频对上（A 点第一拍按原拍子时刻念，不往后挪）。
          for (final (n, off) in s.offsets()) {
            expect(
              off.abs(),
              lessThanOrEqualTo(15),
              reason: '"$n" ${s.offsets()}',
            );
          }
        });
      });
    }
  });

  group('UT-02 / UT-04 跳转命令的时刻', () {
    for (final speed in [1.0, 0.75]) {
      test('跳转命令在"视频到 B 点 − 跳回延迟"发出（误差 ≤ 2ms），最后一遍不提前跳（$speed×）', () {
        fakeAsync((async) {
          const seek = 150;
          final s = seamSim(
            async,
            seekMs: seek,
            speed: speed,
            loops: 3,
            learn: false,
          );
          s.engine.togglePlay();
          s.run(sec(4 / speed * 3 + 2));
          // 每遍开头视频在 A 点走起来的时刻（"一"的经过时刻，B 点那一拍不会被经过，视频不到 B）。
          final starts = [
            for (final c in s.crossings)
              if (c.$2 == 1) c.$1,
          ];
          final jumps = [
            for (final (t, to) in s.player.seekCalls)
              if (to == sec(8) && t > ms(100)) t,
          ];
          // 3 遍：跳回 2 次。
          expect(jumps.length, 2, reason: '${s.player.seekCalls}');
          for (var k = 0; k < jumps.length; k++) {
            final expectAt = starts[k] + sec(4 / speed) - ms(seek);
            expect(
              (jumps[k] - expectAt).abs(),
              lessThanOrEqualTo(ms(2)),
              reason: 'jump $k at ${jumps[k]}, expected $expectAt',
            );
          }
          // UT-04：最后一遍不跳回，B 点那一拍照常念（最后一个是"一"）。
          expect(s.heard.last.$2, 1);
          expect(s.engine.phase, PracticePhase.finished);
        });
      });
    }

    test('提前跳回的计时器安排好以后用户暂停：不再跳，暂停在原地', () {
      fakeAsync((async) {
        final s = seamSim(async, seekMs: 200, loops: 3, learn: false);
        s.engine.togglePlay();
        s.run(ms(3500)); // 离 B 点 0.5 秒，跳转计时器已经排好
        s.engine.togglePlay();
        s.run(sec(1));
        expect(s.engine.phase, PracticePhase.paused);
        final jumps = [
          for (final (t, to) in s.player.seekCalls)
            if (to == sec(8) && t > ms(100)) t,
        ];
        expect(jumps, isEmpty);
      });
    });

    test('有休息的跳回不提前跳（OPT-05 方案 1 照旧）', () {
      fakeAsync((async) {
        final s = o3.Sim(
          async,
          config: const PracticeConfig(
            countdownType: CountdownType.off,
            restSeconds: 1,
            repeatCount: 2,
          ),
        );
        s.player.seekLatency = ms(200);
        s.engine.startLatency = (_) => ms(200);
        s.engine
          ..setA(sec(8))
          ..setB(sec(12));
        s.engine.togglePlay();
        s.run(ms(3900));
        expect(s.player.seekCalls.where((c) => c.$1 > ms(100)), isEmpty);
        s.run(sec(8));
        expect(s.engine.phase, PracticePhase.finished);
      });
    });
  });

  group('UT-05 / UT-06 声音提前量按输出方式分开', () {
    test('旧数据迁到外放，有线沿用外放；改有线不动外放', () {
      final old = MetronomeSettings.fromJson({
        'soundLeadMs': 40,
        'soundLeadCompatMs': -20,
      });
      expect(old.leadMsFor('pool'), 40);
      expect(old.leadMsFor('track'), -20);
      expect(old.leadMsFor('pool', output: wired), 40);
      expect(old.leadMsFor('track', output: wired), -20);
      expect(old.hasLeadFor('pool', speaker), isTrue);
      expect(old.hasLeadFor('pool', wired), isFalse);

      final w = old.withLeadFor('pool', 70, output: wired);
      expect(w.leadMsFor('pool', output: wired), 70);
      expect(w.leadMsFor('pool'), 40);
      expect(w.leadMsFor('track', output: wired), -20);
      final back = MetronomeSettings.fromJson(w.toJson());
      expect(back.leadMsFor('pool', output: wired), 70);
      expect(back.leadMsFor('pool'), 40);
    });

    test('蓝牙没校准过：用系统报的输出延迟，取不到时 200ms；+500ms 能存，超过截到 500', () {
      const s = MetronomeSettings(soundLeadMs: 30);
      expect(s.leadMsFor('pool', output: bt, bluetoothDefaultMs: 180), 180);
      expect(s.leadMsFor('pool', output: bt), 200);
      expect(s.leadMsFor('pool', output: bt, bluetoothDefaultMs: 900), 500);
      expect(s.hasLeadFor('pool', bt), isFalse);

      final b = s.withLeadFor('pool', 500, output: bt);
      expect(b.leadMsFor('pool', output: bt, bluetoothDefaultMs: 180), 500);
      expect(b.hasLeadFor('pool', bt), isTrue);
      expect(b.hasLeadFor('track', bt), isFalse);
      expect(b.leadMsFor('pool'), 30); // 外放不动
      expect(
        s.withLeadFor('pool', 600, output: bt).leadMsFor('pool', output: bt),
        500,
      );
      // 外放、有线上限还是 200。
      expect(s.withLeadFor('pool', 500).leadMsFor('pool'), 200);
      expect(
        s
            .withLeadFor('pool', 500, output: wired)
            .leadMsFor('pool', output: wired),
        200,
      );
      // 存下来再读回。
      final back = MetronomeSettings.fromJson(b.toJson());
      expect(back.leadMsFor('pool', output: bt), 500);
      expect(
        MetronomeSettings.fromJson({
          'outputLeads': {'pool:bluetooth': 900, 'pool:wired': 900, 'x': 'y'},
        }).outputLeads,
        {'pool:bluetooth': 500, 'pool:wired': 200},
      );
    });

    test('当前输出方式的提前量（界面用的 leadFor）跟着输出方式变', () {
      final t = StartLatencyTracker();
      final s = const MetronomeSettings(soundLeadMs: 30)
          .withLeadFor('pool', 60, output: wired);
      expect(t.leadFor(s, 'pool'), 30);
      t.output = wired;
      expect(t.leadFor(s, 'pool'), 60);
      t.output = bt;
      t.bluetoothDefaultMs = 240;
      expect(t.leadFor(s, 'pool'), 240);
      t.bluetoothDefaultMs = null;
      expect(t.leadFor(s, 'pool'), 200);
    });

    test('第一次提示后记住，不再提示', () {
      const s = MetronomeSettings();
      // FEAT-05 2.4 起按输出方式记（promptedOutputs）；OPT-07 存的 btPromptShown 读回来还算数。
      final shown = s.copyWith(promptedOutputs: {bt});
      expect(MetronomeSettings.fromJson(shown.toJson()).btPromptShown, isTrue);
      expect(MetronomeSettings.fromJson(s.toJson()).btPromptShown, isFalse);
      expect(
        MetronomeSettings.fromJson(const {'btPromptShown': true}).btPromptShown,
        isTrue,
      );
    });

    test('校准滑块：蓝牙上限 500，外放 200', () {
      fakeAsync((async) {
        CalibrationSession session(int max) => CalibrationSession(
          reference: o4.FakeReference(() => async.elapsed),
          driver: MetronomeDriver((_, _, _) {}),
          settings: () => const MetronomeSettings(),
          clock: () => async.elapsed,
          leadMs: 450,
          maxMs: max,
        );
        expect(session(kCalibrateMaxBluetoothMs).leadMs, 450);
        expect(session(kCalibrateMaxMs).leadMs, 200);
        final b = session(kCalibrateMaxBluetoothMs)..leadMs = 999;
        expect(b.leadMs, 500);
      });
    });
  });

  test('UT-07 输出方式变了：已安排的这一拍不重排，下一拍起用新提前量', () {
    fakeAsync((async) {
      final fired = <(int, int)>[]; // (发声时刻 ms, 拍序号)
      final d = MetronomeDriver(
        (_, _, n) => fired.add((async.elapsed.inMilliseconds, n)),
      );
      const grid = BeatGrid(bpm: 120);
      const settings = MetronomeSettings(enabled: true);
      var pos = ms(3800);
      var lead = 0;
      void frame() => d.onFrame(
        grid: grid,
        settings: settings,
        position: pos,
        speed: 1.0,
        playing: true,
        wall: async.elapsed,
        soundLeadMs: lead,
      );
      // 4 秒那一拍（"一"）在 3.97 秒时排好，200ms 后响。
      while (pos < ms(3970)) {
        frame();
        async.elapse(ms(10));
        pos += ms(10);
      }
      frame();
      // 这时连上了蓝牙：提前量 0 → 150ms。
      lead = 150;
      while (pos < ms(4600)) {
        async.elapse(ms(10));
        pos += ms(10);
        frame();
      }
      expect(fired.length, 2, reason: '$fired');
      // "一"按原来的安排在视频到 4 秒时响（开始于 3.8 秒，墙钟 200ms 处）。
      expect(fired[0], (200, 1));
      // "二"（4.5 秒）提前 150ms：墙钟 700 − 150 = 550。
      expect(fired[1].$2, 2);
      expect((fired[1].$1 - 550).abs(), lessThanOrEqualTo(10));
    });
  });

  group('UT-08 倒计时末尾取消回到 A 点', () {
    test('已经提前发了播放命令：暂停后位置回到 A', () {
      fakeAsync((async) {
        final s = o3.Sim(
          async,
          config: const PracticeConfig(
            countdownType: CountdownType.beats,
            countdownBeats: 4,
          ),
        );
        s.player.latency = ms(150);
        s.engine.startLatency = (_) => ms(300);
        s.engine
          ..setA(sec(8))
          ..setB(sec(12));
        s.engine.togglePlay();
        s.run(ms(20));
        final playAt = s.engine.countdownPlayAt;
        s.run(playAt - s.now - ms(60)); // 已经发了播放命令，视频走了 90ms
        expect(s.player.playCalls.length, 1);
        expect(s.player.pos, greaterThan(sec(8)));
        s.engine.togglePlay(); // 取消
        s.run(ms(100));
        expect(s.engine.phase, PracticePhase.idle);
        expect(s.player.playing, isFalse);
        expect(s.player.pos, sec(8));
        expect(s.engine.position.value, sec(8));
      });
    });

    test('还没发播放命令时取消：照旧停在原地', () {
      fakeAsync((async) {
        final s = o3.Sim(
          async,
          config: const PracticeConfig(
            countdownType: CountdownType.beats,
            countdownBeats: 4,
          ),
        );
        s.engine.startLatency = (_) => ms(100);
        s.engine
          ..setA(sec(8))
          ..setB(sec(12));
        s.engine.togglePlay();
        s.run(ms(500));
        final seeks = s.player.seekCalls.length;
        s.engine.togglePlay();
        s.run(ms(100));
        expect(s.engine.phase, PracticePhase.idle);
        expect(s.player.seekCalls.length, seeks);
        expect(s.player.pos, sec(8));
      });
    });
  });
}
