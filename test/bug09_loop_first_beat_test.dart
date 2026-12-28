// BUG-09 循环每次回到开头：第一声"一"不比音乐早，"八"到"一"不拖（真正的播放页 + 引擎 + 节拍器）。
//
// 假播放器照模拟器：走起来（起播、播放中跳转）以后头一会儿报给 App 的位置偏前
// （[HarnessVideo.earlyReport]），之后变准。断言用视频真正放到哪里（[PlayerHarness.position]），
// 不用它报的。
//
// "和其他拍比"：这一拍念的时刻 − 视频真正放到这一拍的时刻，再减去同一次模拟里所有拍的中位数。
import 'dart:convert';
import 'dart:io';

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/models.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/feat07_play.dart';
import 'support/player_harness.dart';

final Map<int, int> _number = {
  for (var n = 1; n <= 8; n++)
    for (final level in ClickLevel.values)
      ClickSound.indexFor(MetronomeSound.voice, n, level): n,
};

/// 每个声音的听感起点（毫秒，App 发声时提前这么多，assets/voice/onsets.json）：念的时刻按
/// "发声 + 起点"算，不然每个字差几十毫秒。
final Map<int, int> _onset = () {
  final ms =
      (jsonDecode(File('assets/voice/onsets.json').readAsStringSync())
              as Map)['onsetMs']
          as Map;
  int at(String k) => (ms[k] as num).toInt();
  return {
    for (var n = 1; n <= 8; n++)
      for (final level in ClickLevel.values)
        ClickSound.indexFor(MetronomeSound.voice, n, level): () {
          final i = ClickSound.indexFor(MetronomeSound.voice, n, level);
          return i == 3 + 8
              ? at('a1')
              : i == 3 + 9
              ? at('a5')
              : at('n${i - 2}');
        }(),
  };
}();

void say(String s) => debugPrint('BUG-09| $s');

/// 视频真正放过的一拍。[start]：这一拍是走起来的那一刻（起播、跳回的落点正好在拍子上）。
typedef Cross = ({Duration at, Duration beat, int n, bool start});

/// 每 5ms 走一步，记下视频真正放过每一拍的时刻（按这一步里真正走了多少插值）。
Future<List<Cross>> trace(PlayerHarness p, Duration total) async {
  final out = <Cross>[];
  final end = p.now + total;
  while (p.now < end) {
    final t = p.now;
    final from = p.position;
    await p.advance(ms(5), step: ms(5));
    final to = p.position;
    if (!p.player.playing || to <= from || to - from > ms(60)) continue;
    final moved = p.player.movedAt;
    final startAt = moved == null
        ? null
        : p.now - p.video.clock.now().difference(moved);
    var k = grid120.beatIndexAt(from).ceil();
    while (true) {
      final bt = grid120.beatTime(k);
      if (bt >= to) break;
      final start =
          startAt != null &&
          startAt > t &&
          bt == p.player.movedFrom &&
          bt == from;
      final at = start
          ? startAt
          : t +
                Duration(
                  microseconds:
                      ((bt - from).inMicroseconds *
                              5000 /
                              (to - from).inMicroseconds)
                          .round(),
                );
      out.add((at: at, beat: bt, n: grid120.at(bt).number, start: start));
      k++;
    }
  }
  return out;
}

/// 一次模拟的结果：每一拍真正放到的时刻、念的差（和其他拍比）、每遍开头。
class Run {
  Run(this.cross, this.rel, this.starts, this.ones);

  final List<Cross> cross;

  /// 和 [cross] 一一对应：念的时刻 − 放到的时刻 − 中位数（毫秒）；没念是 null。
  final List<int?> rel;

  /// 每一遍的"一"在 [cross] 里的下标（第 0 个是按播放开始的那一遍）。
  final List<int> starts;

  /// 念了几次"一"。
  final int ones;

  /// 第 [i] 遍开头"八"到"一"的间隔（毫秒），上一拍不是"八"或不是直接跳回时 null。
  int? gap(int i) {
    final k = starts[i];
    if (k == 0 || cross[k - 1].n != 8) return null;
    return (cross[k].at - cross[k - 1].at).inMilliseconds;
  }

  String describe(int from) => [
    for (var i = from; i < starts.length; i++)
      '第${i + 1}遍：八→一 ${gap(i)}ms，一 ${rel[starts[i]]}，二 '
          '${starts[i] + 1 < rel.length ? rel[starts[i] + 1] : null}',
  ].join('；');
}

Run analyze(PlayerHarness p, List<Cross> cross, int clicks0, Duration a) {
  final clicks = p.clicks.skip(clicks0).toList();
  final diffs = <int?>[];
  for (final c in cross) {
    int? best;
    for (final k in clicks) {
      if (_number[k.sound] != c.n) continue;
      final d = (k.at - c.at).inMilliseconds + (_onset[k.sound] ?? 0);
      if (d.abs() <= 250 && (best == null || d.abs() < best.abs())) best = d;
    }
    diffs.add(best);
  }
  final sorted = diffs.whereType<int>().toList()..sort();
  final med = sorted.isEmpty ? 0 : sorted[sorted.length ~/ 2];
  final starts = [
    for (var i = 0; i < cross.length; i++)
      if (cross[i].n == 1 && (cross[i].start || cross[i].beat == a)) i,
  ];
  // 落点不正好在 A 点（分解练习换步）时，每遍开头是走起来的那一拍。
  return Run(
    cross,
    [for (final d in diffs) d == null ? null : d - med],
    starts,
    clicks.where((c) => _number[c.sound] == 1).length,
  );
}

/// 第 [from] 遍起（0 是按播放开始的那一遍，1 是第一次跳回），"八"到"一"和一拍差、
/// "一""二"和其他拍比都 ≤ [tol]。
void expectLoops(
  Run r,
  int from,
  double speed, {
  int tol = 15,
  bool gap = true,
}) {
  final period = (500 / speed).round();
  expect(r.starts.length, greaterThan(from), reason: r.describe(0));
  for (var i = from; i < r.starts.length; i++) {
    final k = r.starts[i];
    final g = r.gap(i);
    if (gap && g != null) {
      expect((g - period).abs(), lessThanOrEqualTo(tol), reason: r.describe(0));
    }
    expect(r.rel[k], isNotNull, reason: '第${i + 1}遍没念"一"：${r.describe(0)}');
    expect(r.rel[k]!.abs(), lessThanOrEqualTo(tol), reason: r.describe(0));
    if (k + 1 < r.rel.length && r.cross[k + 1].n == 2) {
      expect(r.rel[k + 1], isNotNull, reason: r.describe(0));
      expect(
        r.rel[k + 1]!.abs(),
        lessThanOrEqualTo(tol),
        reason: r.describe(0),
      );
    }
  }
}

/// A 点 8 秒（"一"）、B 点 12 秒，开着报数。
Future<PlayerHarness> openLoop(
  WidgetTester tester, {
  num a = 8,
  num b = 12,
  PracticeConfig config = noCountdown,
  int seekMs = 150,
  int earlyMs = 70,
  int earlyForMs = 100,
  bool gradual = false,
}) async {
  final p = await open(
    tester,
    a: a,
    b: b,
    config: config,
    duration: sec(120),
    metronome: ticking,
  );
  p.video
    ..seekLatency = ms(seekMs)
    ..earlyReport = ms(earlyMs)
    ..earlyFor = ms(earlyForMs)
    ..earlyGradual = gradual;
  return p;
}

Future<void> done(WidgetTester tester, PlayerHarness p) async {
  await tester.pumpWidget(const SizedBox());
  await p.advance(sec(3));
}

/// 点播放，循环 [loops] 遍，量每一拍。
Future<Run> loopRun(
  PlayerHarness p, {
  required int loops,
  double speed = 1,
  num a = 8,
  double perLoop = 4,
}) async {
  final clicks0 = p.clicks.length;
  await pressPlay(p);
  final cross = await trace(p, sec(perLoop / speed * loops + 2));
  return analyze(p, cross, clicks0, sec(a));
}

PracticeConfig loopsAt(double speed, int loops) => PracticeConfig(
  countdownType: CountdownType.off,
  repeatCount: loops,
  speed: speed,
);

StartLatencyTracker get tracker => StartLatencyTracker.instance;

int seekEstimate(num a) =>
    tracker.estimate(StartKind.seek, a: sec(a)).inMilliseconds;
int resumeEstimate() => tracker.estimate(StartKind.resume).inMilliseconds;

void main() {
  group('UT-01 / AC-1 报的位置头 100ms 偏前 70ms', () {
    for (final speed in [1.0, 0.5, 1.25]) {
      for (final seek in [50, 150, 300]) {
        testWidgets('跳回 ${seek}ms、$speed×，6 遍：第 2 次跳回起都 ≤ 15ms', (
          tester,
        ) async {
          final p = await openLoop(
            tester,
            config: loopsAt(speed, 6),
            seekMs: seek,
          );
          final r = await loopRun(p, loops: 6, speed: speed);
          say('跳回 ${seek}ms、$speed×：${r.describe(1)}；估计 ${seekEstimate(8)}ms');
          expect(r.starts.length, 6, reason: r.describe(0));
          expect(r.ones, 6 + 1, reason: '每遍"一"只念一次（加停在 B 点那一下）');
          expectLoops(r, 2, speed);
          expect((seekEstimate(8) - seek).abs(), lessThanOrEqualTo(3));
          await done(tester, p);
        });
      }
    }
  });

  group('UT-02 / AC-2 偏前的 70ms 用 0.8 秒慢慢改对', () {
    for (final speed in [1.0, 0.5, 1.25]) {
      for (final seek in [50, 300]) {
        testWidgets('跳回 ${seek}ms、$speed×：第 2 次跳回起都 ≤ 15ms', (tester) async {
          final p = await openLoop(
            tester,
            config: loopsAt(speed, 6),
            seekMs: seek,
            earlyForMs: 800,
            gradual: true,
          );
          final r = await loopRun(p, loops: 6, speed: speed);
          say(
            '慢慢改对，跳回 ${seek}ms、$speed×：${r.describe(1)}；估计 ${seekEstimate(8)}ms',
          );
          expectLoops(r, 2, speed);
          expect((seekEstimate(8) - seek).abs(), lessThanOrEqualTo(15));
          await done(tester, p);
        });
      }
    }
  });

  group('UT-03 / AC-3 报得一直准（偏前 0）', () {
    for (final speed in [1.0, 0.5]) {
      testWidgets('$speed×：估计值就是真正的，第 2 次跳回起每一拍 ≤ 5ms', (tester) async {
        final p = await openLoop(tester, config: loopsAt(speed, 5), earlyMs: 0);
        final r = await loopRun(p, loops: 5, speed: speed);
        say('偏前 0、$speed×：${r.describe(1)}');
        expect((seekEstimate(8) - 150).abs(), lessThanOrEqualTo(2));
        expect((resumeEstimate() - 100).abs(), lessThanOrEqualTo(2));
        for (var i = r.starts[2]; i < r.rel.length; i++) {
          if (r.rel[i] == null) continue;
          expect(r.rel[i]!.abs(), lessThanOrEqualTo(5), reason: r.describe(0));
        }
        await done(tester, p);
      });
    }
  });

  group('UT-04 / AC-4 走起来以后很快又被打断', () {
    final actions = <String, Future<void> Function(PlayerHarness p)>{
      '暂停': (p) => pressPlay(p),
      '点 ⟲': (p) => p.tapTooltip('从 A 点重来'),
      '退一个八拍': (p) => p.tapTooltip('退一个八拍'),
      '改速度': (p) => p.engine.setSpeed(0.75),
    };
    for (final MapEntry(key: name, value: act) in actions.entries) {
      for (final after in [50, 150, 400]) {
        testWidgets('走起来 ${after}ms 后$name：${after < 200 ? '不记' : '记打断前的'}', (
          tester,
        ) async {
          final p = await openLoop(tester, a: 12, b: 20);
          // 先练出一个起播的估计，再停在 16 秒。
          await pressPlay(p);
          await p.advance(sec(2));
          await pressPlay(p);
          await p.advance(ms(300));
          final before = tracker.model.samples(
            tracker.output,
            StartKind.resume,
          );
          expect(before, [100], reason: '第一次起播站稳以后量到的是真正的 100ms');
          await pressPlay(p);
          await p.advanceUntil(
            () => p.engine.positionSettled,
            step: ms(1),
            timeout: sec(2),
          );
          await p.advance(ms(after), step: ms(5));
          await act(p);
          await p.advance(ms(60), step: ms(5));
          final now = tracker.model.samples(tracker.output, StartKind.resume);
          say('$name @${after}ms：$before → $now');
          if (after < 200) {
            expect(now, before, reason: '0.2 秒以内被打断，不记');
          } else {
            expect(now.length, before.length + 1, reason: '$now');
            expect(
              (now.last - 100).abs(),
              lessThanOrEqualTo(3),
              reason: '$now',
            );
          }
          expect((resumeEstimate() - 100).abs(), lessThanOrEqualTo(3));
          await done(tester, p);
        });
      }
    }
  });

  group('UT-05 / AC-5 样本是空的，打开就停在 A 点，按拍倒计时后开始', () {
    for (final speed in [1.0, 0.5]) {
      testWidgets('$speed×：第一次跳回的"一""二" ≤ 30ms；估计 = 停着量的 + 起播的', (
        tester,
      ) async {
        final p = await openLoop(
          tester,
          config: PracticeConfig(
            countdownType: CountdownType.beats,
            countdownTrigger: CountdownTrigger.firstLoopOnly,
            repeatCount: 4,
            speed: speed,
          ),
        );
        // 模拟器上的样子：跳转要从前一个关键帧解码（A=8 离关键帧 3 秒，约 200ms），解码完
        // 还要一个起播延迟才出声。
        p.video
          ..seekThenStart = true
          ..seekDecodeFor = (t) {
            final key = (t.inMilliseconds ~/ 5000) * 5000;
            final frames = (t.inMilliseconds - key) * 30 / 1000;
            return Duration(microseconds: ((65 + 1.5 * frames) * 1000).round());
          };
        expect(tracker.model.toJson(), isEmpty);
        final r = await loopRun(p, loops: 4, speed: speed);
        final seg = StartLatencyModel.segmentOf(
          StartLatencyModel.videoId(p.videoKey),
          sec(8),
        );
        final probe = tracker.model.probes(tracker.output, seg);
        say('$speed×：停着量的 $probe、${r.describe(1)}');
        expect(probe, hasLength(1));
        expectLoops(r, 1, speed, tol: 30);
        await done(tester, p);
      });
    }
  });

  group('UT-06 / AC-7 旧存档里的起播、跳回样本不再用', () {
    test('resume2、seek、seek@v、seek@s 读进来就丢；probe 留着；存回去也没有了', () {
      const v = 'abcd1234';
      final seg = StartLatencyModel.segmentOf(v, sec(8));
      final m = StartLatencyModel.fromJson({
        'speaker:resume': [240],
        'speaker:resume2': [10, 12],
        'speaker:seek': [180, 190],
        'speaker:seek@v:$v': [185],
        'speaker:seek@s:$seg': [182],
        'bluetooth:AirPods:seek@s:$seg': [300],
        'speaker:probe@s:$seg': [210],
      });
      expect(m.toJson().keys, ['speaker:probe@s:$seg']);
      expect(m.count(AudioOutput.speaker, StartKind.resume), 0);
      expect(m.count(AudioOutput.speaker, StartKind.seek), 0);
      expect(
        m.estimateMs(
          AudioOutput.speaker,
          StartKind.seek,
          video: v,
          segment: seg,
        ),
        210 + StartLatencyModel.defaultMs,
        reason: '第一圈按 AC-5：停着量的 + 起播的',
      );
      final back = StartLatencyModel.fromJson(m.toJson());
      expect(back.toJson().keys, ['speaker:probe@s:$seg']);
    });

    test('现在这套的（resume3、seek3…）照样能读回来', () {
      final m = StartLatencyModel()
        ..record(AudioOutput.speaker, StartKind.resume, 64)
        ..record(
          AudioOutput.speaker,
          StartKind.seek,
          250,
          video: 'v',
          segment: 'v#32',
        );
      final back = StartLatencyModel.fromJson(m.toJson());
      expect(back.toJson(), m.toJson());
      expect(
        back.estimateMs(AudioOutput.speaker, StartKind.seek, segment: 'v#32'),
        250,
      );
    });
  });

  group('UT-07 / AC-8 一两拍的短段', () {
    for (final beats in [1, 2, 3]) {
      testWidgets('段长 $beats 拍，8 遍：每遍"一"只念一次', (tester) async {
        final p = await openLoop(
          tester,
          b: 8 + beats * 0.5,
          config: loopsAt(1, 8),
        );
        final r = await loopRun(p, loops: 8, perLoop: beats * 0.5 + 0.3);
        say('$beats 拍：念了 ${r.ones} 次"一"，${r.starts.length} 遍');
        // B 点不在"一"上，停在 B 点时不念"一"：8 遍正好 8 次。
        expect(r.ones, 8, reason: r.describe(0));
        await done(tester, p);
      });
    }
  });

  group('UT-08 / AC-8 别的练法', () {
    final cases = <String, (PracticeConfig, num, num, double)>{
      '渐进加速每遍换速度': (
        const PracticeConfig(
          countdownType: CountdownType.off,
          repeatCount: 4,
          trainerEnabled: true,
          trainerStart: 0.8,
          trainerTarget: 1.0,
          trainerStep: 0.05,
          trainerEveryLoops: 1,
        ),
        8,
        12,
        5,
      ),
      '分解练习换步': (
        const PracticeConfig(
          countdownType: CountdownType.off,
          repeatCount: 2,
          drillMode: DrillMode.each,
        ),
        8,
        16,
        4,
      ),
      '每遍休息 1 秒': (
        const PracticeConfig(
          countdownType: CountdownType.off,
          repeatCount: 4,
          restSeconds: 1,
        ),
        8,
        12,
        5.5,
      ),
      '每遍倒计时': (
        const PracticeConfig(
          countdownType: CountdownType.beats,
          countdownTrigger: CountdownTrigger.everyLoop,
          repeatCount: 4,
        ),
        8,
        12,
        6.5,
      ),
    };
    for (final MapEntry(key: name, value: (config, a, b, perLoop))
        in cases.entries) {
      testWidgets('$name：第 3 遍起"一""二" ≤ 15ms', (tester) async {
        final p = await openLoop(tester, a: a, b: b, config: config);
        final r = await loopRun(p, loops: 4, a: a, perLoop: perLoop);
        say('$name：${r.describe(0)}');
        expectLoops(r, 2, 1, gap: false);
        await done(tester, p);
      });
    }
  });

  group('UT-09 起播也看站稳以后的', () {
    testWidgets('偏前 40ms，暂停再继续 4 次：第一拍 ≤ 15ms', (tester) async {
      final p = await openLoop(tester, a: 8, b: 40, earlyMs: 40);
      final clicks0 = p.clicks.length;
      final cross = <Cross>[];
      for (var i = 0; i < 5; i++) {
        await pressPlay(p);
        cross.addAll(await trace(p, ms(1600)));
        await pressPlay(p);
        await p.advance(ms(400));
      }
      final r = analyze(p, cross, clicks0, sec(8));
      // 每次继续以后的第一拍：暂停以后放到的第一拍。
      final firsts = <int>[];
      for (var i = 1; i < cross.length; i++) {
        if (cross[i].at - cross[i - 1].at > ms(700)) firsts.add(i);
      }
      say(
        '继续后第一拍：${[for (final i in firsts) r.rel[i]]}，估计 ${resumeEstimate()}ms',
      );
      expect(firsts, hasLength(4));
      for (final i in firsts.skip(1)) {
        expect(r.rel[i], isNotNull);
        expect(r.rel[i]!.abs(), lessThanOrEqualTo(15), reason: '${r.rel}');
      }
      expect((resumeEstimate() - 100).abs(), lessThanOrEqualTo(3));
      await done(tester, p);
    });
  });
}
