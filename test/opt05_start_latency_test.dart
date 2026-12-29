import 'dart:math' as math;

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/calibrate.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'opt03_first_beat_test.dart' as o3;
import 'opt04_calibrate_countdown_test.dart' as o4;

/// OPT-05 起播延迟补偿和校准参考声。
///
/// 起播部分沿用 OPT-03 的模拟（引擎 + 节拍器驱动 + 假播放器，假时钟逐毫秒推进），
/// 假播放器发播放 / 跳转命令后过 [o3.FakePlayer.latency] / [o3.FakePlayer.seekLatency] 才走起来。

Duration ms(int v) => Duration(milliseconds: v);
Duration sec(num v) => Duration(microseconds: (v * 1e6).round());

const speaker = AudioOutput.speaker;
const bt = AudioOutput.bluetooth;

/// 把引擎接到一个起播延迟模型上，像界面里那样：按估计值补偿，每次起播把实测记进去。
StartLatencyModel learn(o3.Sim s, {StartLatencyModel? model}) {
  final m = model ?? StartLatencyModel();
  s.engine
    ..startLatency = ((k) => ms(m.estimateMs(speaker, k)))
    ..onStartLatency = ((k, d) => m.record(speaker, k, d.inMilliseconds));
  return m;
}

/// 每遍开头那一拍（拍号 1）听到的时刻和视频播到它的时刻差多少毫秒。
List<int> firstOffsets(o3.Sim s) => [
  for (final (n, off) in s.offsets())
    if (n == 1) off,
];

void main() {
  group('UT-01 / UT-06 起播延迟估计', () {
    test('没有数据时默认 100ms；有一个实测值后就用它（E4）', () {
      final m = StartLatencyModel();
      expect(m.estimateMs(speaker, StartKind.resume), 100);
      m.record(speaker, StartKind.resume, 20);
      expect(m.estimateMs(speaker, StartKind.resume), 20);
    });

    test('取最近 8 次的中位数，不满 8 次按已有样本', () {
      final m = StartLatencyModel();
      for (final v in [10, 200, 30]) {
        m.record(speaker, StartKind.resume, v);
      }
      expect(m.estimateMs(speaker, StartKind.resume), 30);
      m.record(speaker, StartKind.resume, 40);
      expect(m.estimateMs(speaker, StartKind.resume), 35); // 偶数个取中间两个的平均
      for (var i = 0; i < 8; i++) {
        m.record(speaker, StartKind.resume, 150);
      }
      expect(m.count(speaker, StartKind.resume), 8);
      expect(m.estimateMs(speaker, StartKind.resume), 150); // 早的都挤出去了
    });

    test('单次超过 2000ms 不计入（BUG-03 从 400 放宽），负数当作 0；估计值在 0～2000ms', () {
      final m = StartLatencyModel();
      expect(m.record(speaker, StartKind.resume, 2001), isFalse);
      expect(m.count(speaker, StartKind.resume), 0);
      expect(m.record(speaker, StartKind.resume, 2000), isTrue);
      expect(m.estimateMs(speaker, StartKind.resume), 2000);
      final n = StartLatencyModel();
      n.record(speaker, StartKind.resume, -12);
      expect(n.estimateMs(speaker, StartKind.resume), 0);
      // 一次偶发的慢解码被中位数挡住。
      final o = StartLatencyModel();
      for (final v in [60, 62, 350, 61, 59]) {
        o.record(speaker, StartKind.resume, v);
      }
      expect(o.estimateMs(speaker, StartKind.resume), 61);
    });

    test('起播和跳回分开记', () {
      final m = StartLatencyModel();
      m.record(speaker, StartKind.resume, 150);
      // BUG-08 2.4：跳回还没有样本时不再借用起播的估计值（FEAT-05 3.2 改掉），用默认 100ms。
      expect(
        m.estimateMs(speaker, StartKind.seek),
        StartLatencyModel.defaultMs,
      );
      m.record(speaker, StartKind.seek, 30);
      expect(m.estimateMs(speaker, StartKind.resume), 150);
      expect(m.estimateMs(speaker, StartKind.seek), 30);
    });

    test('TC-08：存下来再读回来（重启 App）一样；坏数据忽略', () {
      final m = StartLatencyModel();
      for (var i = 0; i < 10; i++) {
        m.record(speaker, StartKind.resume, 50 + i);
      }
      m.record(bt, StartKind.seek, 220);
      final back = StartLatencyModel.fromJson(m.toJson());
      expect(back.samples(speaker, StartKind.resume), [
        for (var i = 2; i < 10; i++) 50 + i,
      ]);
      expect(back.estimateMs(bt, StartKind.seek), 220);
      final bad = StartLatencyModel.fromJson({
        'speaker:resume3': [30, 'x', 2500, -5],
        'x': 3,
      });
      expect(bad.samples(speaker, StartKind.resume), [30]);
      // BUG-08 2.3：升级前的起播样本（`speaker:resume`）混着跳转的时间，读进来就丢掉；
      // BUG-09 2.4：`resume2` 是走起来那一刻量的，偏小，也丢掉。
      final old = StartLatencyModel.fromJson({
        'speaker:resume': [240, 250, 230],
        'speaker:resume2': [10, 12, 9],
      });
      expect(old.count(speaker, StartKind.resume), 0);
      expect(
        old.estimateMs(speaker, StartKind.resume),
        StartLatencyModel.defaultMs,
      );
      expect(
        StartLatencyModel.fromJson('oops').count(speaker, StartKind.resume),
        0,
      );
    });
  });

  group('UT-08 按输出方式分开记（E3）', () {
    test('换了输出方式就用那种方式自己的样本，没有就用默认值', () {
      final t = StartLatencyTracker();
      for (var i = 0; i < 10; i++) {
        t.record(StartKind.resume, ms(40));
      }
      expect(t.estimate(StartKind.resume), ms(40));
      t.output = bt;
      expect(t.estimate(StartKind.resume), ms(100));
      expect(t.count(StartKind.resume), 0);
      t.record(StartKind.resume, ms(250));
      expect(t.estimate(StartKind.resume), ms(250));
      t.output = speaker;
      expect(t.estimate(StartKind.resume), ms(40));
    });

    test('TC-07：每次记一行 start latency 日志，记了就保存', () {
      final logs = <String>[];
      final old = debugPrint;
      debugPrint = (m, {wrapWidth}) => logs.add(m ?? '');
      addTearDown(() => debugPrint = old);
      var saved = 0;
      final t = StartLatencyTracker()..save = (_) => saved++;
      t.record(StartKind.resume, ms(152));
      t.record(StartKind.seek, ms(2500));
      expect(
        logs[0],
        startsWith('start latency kind=resume measured=152ms estimate=100ms'),
      );
      expect(logs[0], contains('next=152ms'));
      expect(logs[1], startsWith('start latency kind=seek measured=2500ms'));
      expect(logs[1], contains('不计入'));
      expect(saved, 2); // 不计入的也存一次（离群的那一份只在内存里）
    });
  });

  group('UT-02 / UT-03 补偿后第一拍对上视频', () {
    for (final lat in [50, 150, 300]) {
      for (final (name, config) in [
        (
          '倒计时',
          const PracticeConfig(
            countdownType: CountdownType.beats,
            countdownBeats: 4,
            repeatCount: 3,
          ),
        ),
        (
          '休息',
          const PracticeConfig(
            countdownType: CountdownType.off,
            restSeconds: 1,
            repeatCount: 3,
          ),
        ),
        (
          '直接跳回',
          const PracticeConfig(
            countdownType: CountdownType.off,
            repeatCount: 3,
          ),
        ),
      ]) {
        test('起播延迟 ${lat}ms、$name：学到延迟后每遍第一拍 ≤ 15ms，第 1→2 拍间隔正常', () {
          fakeAsync((async) {
            final s = o3.Sim(async, config: config);
            s.player.latency = ms(lat);
            final m = learn(s);
            s.engine
              ..setA(sec(8))
              ..setB(sec(12));
            s.engine.togglePlay();
            s.run(sec(22));
            expect(s.engine.phase, PracticePhase.finished);
            // 量到的延迟（含一帧的查询误差）。
            for (final k in StartKind.values) {
              for (final v in m.samples(speaker, k)) {
                expect(v, inInclusiveRange(lat - 2, lat + 12), reason: '$k $v');
              }
            }
            final firsts = firstOffsets(s);
            expect(
              firsts.length,
              greaterThanOrEqualTo(3),
              reason: '${s.heard}',
            );
            // 第一遍按默认值 100ms 补偿；直接跳回时第一次跳回也还没有跳回的样本（分开记）。
            // 之后都用实测值。
            final defaults = name == '直接跳回' ? 2 : 1;
            for (final o in firsts.skip(defaults)) {
              expect(o.abs(), lessThanOrEqualTo(15), reason: '$firsts');
            }
            // 每拍只念一次：3 遍 × 8 拍 + 停在 B 点那一拍。
            expect(s.heard.length, 3 * 8 + 1, reason: '${s.heard}');
            // UT-03：学到延迟以后，每遍第 1→2 拍间隔和正常一拍（500ms）差 ≤ 15ms，不"挤一下"。
            final h = s.heard;
            var ones = 0;
            for (var i = 0; i + 1 < h.length; i++) {
              if (h[i].$2 != 1) continue;
              if (ones++ < defaults) continue;
              final gap = (h[i + 1].$1 - h[i].$1).inMilliseconds;
              expect((gap - 500).abs(), lessThanOrEqualTo(15), reason: '$h');
            }
          });
        });
      }
    }

    for (final lat in [50, 150, 300]) {
      test('起播延迟 ${lat}ms、点播放（估计值准）：第一拍 ≤ 15ms', () {
        fakeAsync((async) {
          final s = o3.Sim(async);
          s.player.latency = ms(lat);
          s.engine.startLatency = (_) => ms(lat);
          s.engine.seek(sec(8));
          s.run(ms(50));
          s.engine.togglePlay();
          s.run(sec(2));
          expect(s.heard.first.$2, 1);
          for (final (_, off) in s.offsets()) {
            expect(off.abs(), lessThanOrEqualTo(15), reason: '${s.offsets()}');
          }
        });
      });
    }

    test('TC-09：第一次用，连续起播 3 次，第 2 次之后估计值和实测值相差 ≤ 20ms', () {
      fakeAsync((async) {
        final s = o3.Sim(
          async,
          config: const PracticeConfig(
            countdownType: CountdownType.off,
            restSeconds: 1,
            repeatCount: 3,
          ),
        );
        s.player.latency = ms(30);
        final m = learn(s);
        s.engine
          ..setA(sec(8))
          ..setB(sec(10));
        s.engine.togglePlay();
        s.run(sec(9));
        final got = m.samples(speaker, StartKind.resume);
        expect(got.length, 3);
        expect(
          (m.estimateMs(speaker, StartKind.resume) - 30).abs(),
          lessThanOrEqualTo(20),
        );
      });
    });
  });

  group('UT-05 起播用"提前起播"，跳回用"第一拍往后挪"（E2）', () {
    test('倒计时：提前起播延迟那么久发播放命令，倒计时照常走完；计划的开始时刻不变', () {
      fakeAsync((async) {
        final s = o3.Sim(
          async,
          config: const PracticeConfig(
            countdownType: CountdownType.beats,
            countdownBeats: 4,
          ),
        );
        s.player.latency = ms(120);
        s.engine.startLatency = (k) =>
            k == StartKind.resume ? ms(120) : ms(300);
        s.engine
          ..setA(sec(8))
          ..setB(sec(12));
        s.engine.togglePlay();
        s.run(ms(20));
        final playAt = s.engine.countdownPlayAt;
        expect(s.engine.plannedStart!.at, playAt); // 跳回的延迟不影响起播
        s.run(playAt - s.now - ms(140));
        expect(s.player.playCalls, isEmpty);
        s.run(ms(40));
        expect(s.player.playCalls.length, 1);
        expect(
          (s.player.playCalls.single - (playAt - ms(120))).abs(),
          lessThanOrEqualTo(ms(10)),
        );
        expect(s.engine.phase, PracticePhase.countdown); // 倒计时还在走
        s.run(ms(200));
        expect(s.engine.phase, PracticePhase.playing);
        expect(s.player.playCalls.length, 1); // 不再发第二次
        s.run(sec(1));
        expect(firstOffsets(s).single.abs(), lessThanOrEqualTo(15));
      });
    });

    test('直接跳回：视频不提前，第一拍按跳回延迟往后挪；起播延迟不影响跳回', () {
      fakeAsync((async) {
        final s = o3.Sim(
          async,
          config: const PracticeConfig(
            countdownType: CountdownType.off,
            repeatCount: 3,
          ),
        );
        s.player
          ..latency = ms(40)
          ..seekLatency = ms(200);
        s.engine.startLatency = (k) => k == StartKind.resume ? ms(40) : ms(200);
        final measured = <(StartKind, int)>[];
        s.engine.onStartLatency = (k, d) => measured.add((k, d.inMilliseconds));
        s.engine
          ..setA(sec(8))
          ..setB(sec(12));
        s.engine.togglePlay();
        s.run(sec(14));
        expect(s.engine.phase, PracticePhase.finished);
        expect(s.player.playCalls.length, 1); // 跳回不发播放命令
        final firsts = firstOffsets(s);
        expect(firsts.length, 4); // 3 遍开头 + 停在 B 点
        for (final o in firsts) {
          expect(o.abs(), lessThanOrEqualTo(15), reason: '$firsts');
        }
        expect(measured.where((m) => m.$1 == StartKind.resume).length, 1);
        expect(measured.where((m) => m.$1 == StartKind.seek).length, 2);
        for (final (k, v) in measured) {
          expect(
            v,
            inInclusiveRange(
              k == StartKind.seek ? 198 : 38,
              k == StartKind.seek ? 212 : 52,
            ),
          );
        }
      });
    });

    test('用户拖动不算起播，不量延迟', () {
      fakeAsync((async) {
        final s = o3.Sim(async);
        s.player.latency = ms(80);
        final measured = <StartKind>[];
        s.engine.onStartLatency = (k, _) => measured.add(k);
        s.engine.seek(sec(8));
        s.run(ms(50));
        s.engine.togglePlay();
        s.run(sec(1));
        s.engine.seek(sec(20));
        s.run(sec(1));
        expect(measured, [StartKind.resume]);
      });
    });
  });

  group('UT-07 大提前量点播放（E1、O1）', () {
    for (final lat in [0, 300]) {
      test('提前量 200ms + 起播延迟 ${lat}ms：预备等待够长，第一拍 ≤ 15ms', () {
        fakeAsync((async) {
          final s = o3.Sim(async, leadMs: 200);
          s.player.latency = ms(lat);
          s.engine.startLatency = (_) => ms(lat);
          s.engine.seek(sec(8));
          s.run(ms(50));
          s.engine.togglePlay();
          s.run(sec(2));
          expect(s.heard.first.$2, 1);
          expect(s.offsets().first.$2.abs(), lessThanOrEqualTo(15));
        });
      });
    }

    test('预备等待上限 = 提前量上限 + 最长听感起点 + 起播延迟（提前量上限 OPT-07 起是蓝牙的 500ms）', () {
      final d = MetronomeDriver((_, _, _) {}, soundLead: o3.onsetOf);
      final onsetMax = o3.onsets.values.reduce(math.max);
      expect(d.maxStartWait(ms(150)), ms(500 + onsetMax + 150));
      // 从"一"开始、提前量 200ms：要等 200 + "一"的起点，原来会被 200ms 截掉。
      final wait = d.startDelay(
        grid: o3.grid,
        settings: const MetronomeSettings(enabled: true, soundLeadMs: 200),
        from: sec(8),
        speed: 1.0,
      );
      expect(wait, ms(200 + o3.onsets['a1']!));
      // 起播延迟够长时不用再等。
      expect(
        d.startDelay(
          grid: o3.grid,
          settings: const MetronomeSettings(enabled: true, soundLeadMs: 200),
          from: sec(8),
          speed: 1.0,
          latency: ms(400),
        ),
        Duration.zero,
      );
    });
  });

  group('UT-04 参考声（3.2）', () {
    /// [x] 在 [lo, hi] Hz 之间的能量占比（直接 DFT）。
    double bandShare(Float64List x, int rate, double lo, double hi) {
      const n = 2048;
      final buf = Float64List(n)..setRange(0, math.min(n, x.length), x);
      var band = 0.0, total = 0.0;
      for (var k = 1; k < n ~/ 2; k++) {
        var re = 0.0, im = 0.0;
        for (var i = 0; i < n; i++) {
          final a = 2 * math.pi * k * i / n;
          re += buf[i] * math.cos(a);
          im -= buf[i] * math.sin(a);
        }
        final e = re * re + im * im;
        total += e;
        final f = k * rate / n;
        if (f >= lo && f <= hi) band += e;
      }
      return band / total;
    }

    test('500Hz～2kHz 的能量占一半以上', () {
      final share = bandShare(referenceHit(), kReferenceRate, 500, 2000);
      expect(share, greaterThan(0.5), reason: '$share');
    });

    test('和节拍器嗒嗒声（1100～1760Hz）音高明显不同：参考声的能量主要在 1kHz 以下（E6）', () {
      final low = bandShare(referenceHit(), kReferenceRate, 500, 1000);
      expect(low, greaterThan(0.8), reason: '$low');
    });

    test('参考声文件：拍子位置和起音不变', () {
      final wav = referenceWav();
      final d = ByteData.sublistView(wav);
      double at(Duration t) =>
          d.getInt16(
            44 + 2 * (kReferenceRate * t.inMicroseconds ~/ 1000000),
            Endian.little,
          ) /
          32768;
      // 拍子前 10ms 是静音，拍子后 1ms 已经响了。
      expect(at(kReferenceFirstBeat - ms(10)), 0);
      var peak = 0.0;
      for (var i = 0; i < 44; i++) {
        peak = math.max(
          peak,
          at(kReferenceFirstBeat + Duration(microseconds: 25 * i)).abs(),
        );
      }
      expect(peak, greaterThan(0.3));
    });
  });

  group('TC-16 / AC-9 只听一路（E6）', () {
    test('只听参考声：节拍器照样数拍子但音量 0；只听节拍器：参考声音量 0', () {
      fakeAsync((async) {
        final volumes = <double>[];
        final ref = o4.FakeReference(() => async.elapsed);
        final driver = MetronomeDriver((_, v, _) => volumes.add(v));
        final session = CalibrationSession(
          reference: ref,
          driver: driver,
          settings: () => const MetronomeSettings(volume: 0.8),
          clock: () => async.elapsed,
          leadMs: 0,
        );
        session.start();
        void run(Duration d) {
          final end = async.elapsed + d;
          while (async.elapsed < end) {
            async.elapse(ms(10));
            session.frame();
          }
        }

        run(sec(2));
        expect(volumes, isNotEmpty);
        expect(volumes.every((v) => v == 0.8), isTrue);
        expect(ref.volume, 1);

        session.listen = CalibrateListen.reference;
        volumes.clear();
        run(sec(2));
        expect(volumes, isNotEmpty);
        expect(volumes.every((v) => v == 0), isTrue);
        expect(ref.volume, 1);

        session.listen = CalibrateListen.metronome;
        volumes.clear();
        run(sec(2));
        expect(volumes.every((v) => v == 0.8), isTrue);
        expect(ref.volume, 0);

        session.listen = CalibrateListen.both;
        run(ms(100));
        expect(ref.volume, 1);
        session.stop();
      });
    });
  });
}
