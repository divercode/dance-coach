// BUG-03：跳回慢或换段以后，"一"每一遍都偏早（或偏晚）。
// 用 App 里真正的学习模型（StartLatencyTracker，按"视频 + A 点"记），接线和界面一样。
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/models.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'opt03_first_beat_test.dart' as o3;

Duration ms(int v) => Duration(milliseconds: v);
Duration sec(num v) => Duration(microseconds: (v * 1e6).round());

/// 120 BPM，A=[a]，段长 4 秒（一个八拍），直接循环 [loops] 遍，起播延迟 120ms。
/// 第 k 次跳回的真实延迟是 [seekFor](k)（k 从 1 起）。返回每次跳回后"一"比画面早（−）/晚（+）多少毫秒。
List<int> loopSeg(
  StartLatencyTracker t,
  double a,
  int Function(int k) seekFor,
  int loops, {
  double seg = 4,
  int leadMs = 0,
}) {
  final offs = <int>[];
  fakeAsync((async) {
    const grid = BeatGrid(bpm: 120);
    final s = o3.Sim(
      async,
      grid: grid,
      leadMs: leadMs,
      config: PracticeConfig(
        countdownType: CountdownType.off,
        repeatCount: loops,
      ),
    );
    var jump = 1;
    s.player.seekLatency = ms(seekFor(jump));
    s.player.latency = ms(120);
    s.engine.startLatency = (k) => t.estimate(k, a: s.engine.nextStartPoint);
    s.engine.onStartLatency = (k, d) {
      t.record(k, d, a: s.engine.startPoint);
      if (k == StartKind.seek) s.player.seekLatency = ms(seekFor(++jump));
    };
    s.engine
      ..setA(sec(a))
      ..setB(sec(a + seg));
    s.engine.togglePlay();
    s.run(sec((seg + 0.6 + 2.0) * loops + 2));
    final arrivals = <int>[];
    var k = 1;
    for (final (at, to) in s.player.seekCalls.skip(1)) {
      if ((to - sec(a)).inMilliseconds.abs() < 3) {
        arrivals.add(at.inMilliseconds + seekFor(k++));
      }
    }
    final ones = [
      for (final (at, n) in s.heard)
        if (n == 1) at.inMilliseconds,
    ];
    for (final st in arrivals) {
      var best = 99999;
      for (final o in ones) {
        if ((o - st).abs() < best.abs()) best = o - st;
      }
      offs.add(best);
    }
  });
  return offs;
}

StartLatencyTracker tracker([String video = '/videos/a.mp4']) =>
    StartLatencyTracker()..video = video;

void expectFrom(List<int> offs, int from, {String what = ''}) {
  for (var i = from - 1; i < offs.length; i++) {
    expect(
      offs[i].abs(),
      lessThanOrEqualTo(20),
      reason: '$what 第 ${i + 1} 次跳回偏 ${offs[i]}ms：$offs',
    );
  }
}

void main() {
  drillTests();
  shortSegTests();
  group('AC-1 跳回 100～1000ms：第 2 次跳回起每遍偏差 ≤ 20ms', () {
    for (final seek in [100, 200, 300, 390, 420, 500, 600, 800, 1000]) {
      test('跳回 ${seek}ms', () {
        final offs = loopSeg(tracker(), 8, (_) => seek, 8);
        expect(offs.length, 7, reason: '$offs');
        expectFrom(offs, 2);
      });
    }
  });

  group('AC-2 按"视频 + A 点"记：换段后第 2 次跳回起准，换回练过的段第 1 次就准', () {
    test('第 1 段 120ms → 第 2 段 380ms → 回第 1 段', () {
      final t = tracker();
      expectFrom(loopSeg(t, 8, (_) => 120, 10), 2, what: '第 1 段');
      expectFrom(loopSeg(t, 16, (_) => 380, 10), 2, what: '第 2 段');
      expectFrom(loopSeg(t, 8, (_) => 120, 10), 1, what: '回第 1 段');
    });

    test('逐个八拍，每个练 3 遍，跳回延迟 100 / 350 / 180 / 300 / 90 / 390ms', () {
      final t = tracker();
      for (final (i, seek) in [100, 350, 180, 300, 90, 390].indexed) {
        expectFrom(
          loopSeg(t, 8.0 + 4 * i, (_) => seek, 3),
          2,
          what: '第 ${i + 1} 个八拍',
        );
      }
    });

    test('换个视频：同样的 A 点不混在一起', () {
      final a = tracker('/videos/a.mp4');
      loopSeg(a, 8, (_) => 120, 4);
      final model = a.model;
      final b = StartLatencyTracker()
        ..load(model)
        ..video = '/videos/b.mp4';
      expectFrom(loopSeg(b, 8, (_) => 500, 4), 2, what: '视频 b');
      a.load(b.model);
      expectFrom(loopSeg(a, 8, (_) => 120, 3), 1, what: '回视频 a');
    });

    test('A 点微调几十毫秒还算同一段（按 0.25 秒取整）', () {
      const v = 'abc';
      expect(
        StartLatencyModel.segmentOf(v, sec(8)),
        StartLatencyModel.segmentOf(v, sec(8.04)),
      );
      expect(
        StartLatencyModel.segmentOf(v, sec(8)),
        isNot(StartLatencyModel.segmentOf(v, sec(8.5))),
      );
    });
  });

  test('AC-3 偶发一次很慢（平时 150ms，第 4 次 900ms）：只影响那一遍', () {
    final offs = loopSeg(tracker(), 8, (k) => k == 4 ? 900 : 150, 8);
    for (var i = 1; i < offs.length; i++) {
      if (i == 3) continue; // 第 4 次跳回本身偏了
      expect(offs[i].abs(), lessThanOrEqualTo(20), reason: '$offs');
    }
  });

  // BUG-09 复查第 7 条：段短时还在量这一次就要排下一次跳回。这次特别慢（卡了一下）也不能马上
  // 拿它提前下一次跳回（这一段已经有 3 个以上样本时只信估计），不然下一圈只放一点点。
  for (final seg in [1.0, 1.5]) {
    test('AC-3 段长 $seg 秒、平时 264ms、第 7 次 900ms：只影响那一遍', () {
      final t = tracker();
      final gaps = <int>[];
      fakeAsync((async) {
        final s = o3.Sim(
          async,
          grid: const BeatGrid(bpm: 120),
          config: const PracticeConfig(
            countdownType: CountdownType.off,
            repeatCount: 14,
          ),
        );
        int jumpNo() => s.player.seekCalls.where((c) => c.$2 == sec(8)).length;
        int latOf(int n) => n == 7 ? 900 : 264;
        s.player.latency = ms(120);
        s.player.seekLatencyFor = (_) => ms(latOf(jumpNo()));
        s.engine
          ..startLatency = ((k) => t.estimate(k, a: s.engine.nextStartPoint))
          ..latencySettled = ((k) => t.settled(k, a: s.engine.nextStartPoint))
          ..onStartLatency = ((k, d) =>
              t.record(k, d, a: s.engine.measuredStart))
          ..setA(sec(8))
          ..setB(sec(8 + seg));
        s.engine.togglePlay();
        s.run(sec((seg + 1) * 14 + 3));
        final arrivals = [
          for (final (i, (at, _))
              in s.player.seekCalls.where((c) => c.$2 == sec(8)).indexed)
            at.inMilliseconds + latOf(i + 1),
        ];
        for (var i = 1; i < arrivals.length; i++) {
          gaps.add(arrivals[i] - arrivals[i - 1]);
        }
      });
      final want = (seg * 1000).round();
      // 前两圈在学；之后只有慢的那一次本身（晚 636ms）。
      final bad = [
        for (final g in gaps.skip(2))
          if ((g - want).abs() > 20) g,
      ];
      expect(bad, hasLength(1), reason: '圈与圈的间隔 $gaps');
      expect(
        (bad.single - want - 636).abs(),
        lessThanOrEqualTo(20),
        reason: '$gaps',
      );
    });
  }

  test('AC-4 真的变慢了（第 4 次起一直 500ms）：最多 3 遍跟上', () {
    final offs = loopSeg(tracker(), 8, (k) => k >= 4 ? 500 : 150, 9);
    expectFrom(offs.sublist(0, 3), 2, what: '变慢前');
    // 第 4、5 次跳回还按旧值；第 6 次起（变慢后的第 3 遍）准。
    expectFrom(offs, 6, what: '变慢后');
  });

  group('AC-5 存档', () {
    // BUG-09 2.4 改过：旧的跳回样本（`seek`）是走起来那一刻量的，偏小，读进来就丢掉；
    // 现在这套量法的（`seek3`）照样能读。
    test('现在这套量法存的样本能读；旧版本的（只有"输出方式:种类"）不再用', () {
      final gone = StartLatencyModel.fromJson({
        'speaker:resume': [110, 120, 130],
        'speaker:seek': [200, 210, 220],
        'bluetooth:seek': [300],
      });
      expect(gone.estimateMs('speaker', StartKind.seek), 100);
      expect(gone.toJson(), isEmpty);
      final old = StartLatencyModel.fromJson({
        'speaker:seek3': [200, 210, 220],
        'bluetooth:seek3': [300],
      });
      expect(old.estimateMs('speaker', StartKind.seek), 210);
      // 新的一段没有样本：这个视频没有 → 全局的跳回 → 起播。
      expect(
        old.estimateMs(
          'speaker',
          StartKind.seek,
          video: 'v',
          segment: StartLatencyModel.segmentOf('v', sec(8)),
        ),
        210,
      );
      expect(old.estimateMs('wired', StartKind.seek), 100);
    });

    test('按段、按视频的键有上限，旧的先删；读回来一样', () {
      final m = StartLatencyModel();
      for (var v = 0; v < 50; v++) {
        for (var a = 0; a < 5; a++) {
          final video = 'v$v';
          m.record(
            'speaker',
            StartKind.seek,
            100 + a,
            video: video,
            segment: StartLatencyModel.segmentOf(video, sec(a * 4)),
          );
        }
      }
      final keys = m.toJson().keys;
      expect(
        keys.where((k) => k.contains('@s:')).length,
        StartLatencyModel.maxSegments,
      );
      expect(
        keys.where((k) => k.contains('@v:')).length,
        StartLatencyModel.maxVideos,
      );
      // 最近的还在，最早的删了。
      final last = StartLatencyModel.segmentOf('v49', sec(16));
      final first = StartLatencyModel.segmentOf('v0', sec(0));
      final back = StartLatencyModel.fromJson(m.toJson());
      expect(back.count('speaker', StartKind.seek, segment: last), 1);
      expect(back.count('speaker', StartKind.seek, segment: first), 0);
    });
  });

  test('AC-7 日志写上实测值、用的估计值、属于哪一段', () {
    final logs = <String>[];
    final old = debugPrint;
    debugPrint = (m, {wrapWidth}) => logs.add(m ?? '');
    addTearDown(() => debugPrint = old);
    final t = tracker();
    t.record(StartKind.seek, ms(640), a: sec(8));
    expect(logs.single, contains('kind=seek measured=640ms'));
    expect(logs.single, contains('estimate=100ms'));
    expect(logs.single, contains('segment='));
  });

  test('离群判断：只有一两个样本时先相信新值；三个以上、差得太多先不记，连着两次才换', () {
    final m = StartLatencyModel();
    const o = 'speaker';
    const k = StartKind.seek;
    expect(m.record(o, k, 150), isTrue);
    expect(m.record(o, k, 600), isTrue); // 只有一个样本，相信它
    final n = StartLatencyModel();
    for (final v in [150, 152, 148]) {
      n.record(o, k, v);
    }
    expect(n.record(o, k, 900), isFalse);
    expect(n.estimateMs(o, k), 150);
    expect(n.record(o, k, 151), isTrue); // 偶发的，忘掉
    expect(n.record(o, k, 500), isFalse);
    expect(n.record(o, k, 510), isTrue); // 连着两次差不多：情况变了
    expect(n.estimateMs(o, k), 505);
  });
}

// UT-02：短一点的段。段比"跳回延迟 + 20ms"短时到 B 点再跳，"一"仍然跟着画面。
void shortSegTests() {
  group('UT-02 段长 1 / 2 秒、跳回 450 / 550ms、提前量 0 / 300ms', () {
    for (final seg in [1.0, 2.0]) {
      for (final seek in [450, 550]) {
        for (final lead in [0, 300]) {
          test('段长 $seg 秒、跳回 ${seek}ms、提前量 ${lead}ms', () {
            final offs = loopSeg(
              tracker(),
              8,
              (_) => seek,
              6,
              seg: seg,
              leadMs: lead,
            );
            expect(offs.length, 5, reason: '$offs');
            expectFrom(offs, 2);
          });
        }
      }
    }
  });
}

// 分解练习：每个八拍的跳回延迟不同。换到下一步时按要跳去的那一段取估计值（产品经理验收发现）。
void drillTests() {
  const table = {8: 100, 12: 350, 16: 180, 20: 300, 24: 90, 28: 390};
  int latOf(Duration a) => table[(a.inMilliseconds / 1000).round()] ?? 150;

  for (final rest in [0, 2]) {
    test('逐个八拍每步 3 遍（休息 $rest 秒）：第二次练时每次跳回都 ≤ 20ms，换步的第一遍也一样', () {
      final t = tracker();
      for (var pass = 1; pass <= 2; pass++) {
        fakeAsync((async) {
          final s = o3.Sim(
            async,
            config: PracticeConfig(
              countdownType: CountdownType.off,
              repeatCount: 3,
              drillMode: DrillMode.each,
              restSeconds: rest,
            ),
          );
          s.player.latency = ms(120);
          s.player.seekLatencyFor = (p) => ms(latOf(p));
          s.engine.startLatency = (k) =>
              t.estimate(k, a: s.engine.nextStartPoint);
          s.engine.onStartLatency = (k, d) =>
              t.record(k, d, a: s.engine.startPoint);
          s.engine
            ..setA(sec(8))
            ..setB(sec(32));
          s.engine.togglePlay();
          s.run(sec(rest == 0 ? 110 : 160));
          if (pass == 1 || rest > 0) return; // 休息后是起播，不是跳回
          final ones = [
            for (final (at, n) in s.heard)
              if (n == 1) at.inMilliseconds,
          ];
          final bad = <String>[];
          for (final (at, to) in s.player.seekCalls) {
            if (at == Duration.zero || to >= sec(32)) continue; // 开头、练完停下
            final st = at.inMilliseconds + latOf(to);
            var best = 99999;
            for (final o in ones) {
              if ((o - st).abs() < best.abs()) best = o - st;
            }
            if (best.abs() > 20) bad.add('${to.inSeconds}秒:$best');
          }
          expect(bad, isEmpty, reason: '偏差超过 20ms 的跳回：$bad');
        });
      }
    });
  }

  test('A 点微调跨过 0.25 秒取整的边界：这一段没样本时用相邻一格的', () {
    final m = StartLatencyModel();
    const o = 'speaker';
    const v = 'vid';
    m.record(
      o,
      StartKind.seek,
      380,
      video: v,
      segment: StartLatencyModel.segmentOf(v, sec(8.10)),
    );
    m.record(
      o,
      StartKind.seek,
      120,
      video: 'other',
      segment: StartLatencyModel.segmentOf('other', sec(3)),
    );
    final moved = StartLatencyModel.segmentOf(v, sec(8.15));
    expect(moved, isNot(StartLatencyModel.segmentOf(v, sec(8.10))));
    expect(m.estimateMs(o, StartKind.seek, video: v, segment: moved), 380);
    // 差两格（0.5 秒）以上就不算同一段，退到这个视频的。
    m.record(
      o,
      StartKind.seek,
      200,
      video: v,
      segment: StartLatencyModel.segmentOf(v, sec(20)),
    );
    final far = StartLatencyModel.segmentOf(v, sec(9));
    expect(
      m.estimateMs(o, StartKind.seek, video: v, segment: far),
      290,
    ); // 这个视频的中位数
  });
}
