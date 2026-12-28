// BUG-09 循环每次回到开头：第一声"一"不比音乐早，"八"到"一"不拖（真正的播放页 + 引擎 + 节拍器）。
//
// 假播放器照模拟器：走起来（起播、播放中跳转）以后头一会儿报给 App 的位置偏前
// （[HarnessVideo.earlyReport]），之后变准。断言用视频真正放到哪里（[PlayerHarness.position]），
// 不用它报的。
//
// "和其他拍比"：这一拍念的时刻 − 视频真正放到这一拍的时刻，再减去同一次模拟里所有拍的中位数。
import 'dart:async';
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
Future<List<Cross>> trace(
  PlayerHarness p,
  Duration total, {
  BeatGrid grid = grid120,
  int stepMs = 5,
}) async {
  final out = <Cross>[];
  final end = p.now + total;
  while (p.now < end) {
    final t = p.now;
    final from = p.position;
    await p.advance(ms(stepMs), step: ms(stepMs));
    final to = p.position;
    if (!p.player.playing || to <= from || to - from > ms(60)) continue;
    final moved = p.player.movedAt;
    final startAt = moved == null
        ? null
        : p.now - p.video.clock.now().difference(moved);
    var k = grid.beatIndexAt(from).ceil();
    while (true) {
      final bt = grid.beatTime(k);
      if (bt >= to) break;
      final start =
          startAt != null &&
          startAt >= t &&
          bt == p.player.movedFrom &&
          bt == from;
      final at = start
          ? startAt
          : t +
                Duration(
                  microseconds:
                      ((bt - from).inMicroseconds *
                              stepMs *
                              1000 /
                              (to - from).inMicroseconds)
                          .round(),
                );
      out.add((at: at, beat: bt, n: grid.at(bt).number, start: start));
      k++;
    }
  }
  return out;
}

/// 一次模拟的结果：每一拍真正放到的时刻、念的差（和其他拍比）、每遍开头。
class Run {
  Run(this.cross, this.rel, this.starts, this.ones, this.raw);

  /// 念的时刻 − 放到的时刻（毫秒，没减中位数）。
  final List<int?> raw;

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

/// [lead]：声音提前量（毫秒），念的时刻本来就比拍子早这么多；配对时按"差 + 提前量"找最近的。
Run analyze(
  PlayerHarness p,
  List<Cross> cross,
  int clicks0,
  Duration a, {
  int lead = 0,
}) {
  final clicks = p.clicks.skip(clicks0).toList();
  final diffs = <int?>[];
  for (final c in cross) {
    int? best;
    for (final k in clicks) {
      if (_number[k.sound] != c.n) continue;
      final d = (k.at - c.at).inMilliseconds + (_onset[k.sound] ?? 0);
      if ((d + lead).abs() <= 250 &&
          (best == null || (d + lead).abs() < (best + lead).abs())) {
        best = d;
      }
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
    diffs,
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
  double bpm = 120,
}) {
  final period = (60000 / bpm / speed).round();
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
  MetronomeSettings metronome = ticking,
  BeatGrid grid = grid120,
}) async {
  final p = await open(
    tester,
    a: a,
    b: b,
    config: config,
    duration: sec(120),
    metronome: metronome,
    grid: grid,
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
  BeatGrid grid = grid120,
  int lead = 0,
  int stepMs = 5,
}) async {
  final clicks0 = p.clicks.length;
  await pressPlay(p);
  final cross = await trace(
    p,
    sec(perLoop / speed * loops + 2),
    grid: grid,
    stepMs: stepMs,
  );
  return analyze(p, cross, clicks0, sec(a), lead: lead);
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

  // 第三版 2.7 第 4 条：查询正好落在 1.000 秒上时躲开了"满 1 秒的那次直接丢掉"。真手机一帧 16、17ms，
  // 下一次查询已经过了 1 秒；0.5× 时几乎一次都记不下，一直用默认的 100ms。
  group('UT-18 / AC-14 UT-02 每 8、16、17ms 一帧', () {
    for (final stepMs in [8, 16, 17]) {
      for (final speed in [1.0, 0.5, 1.25]) {
        testWidgets('一帧 ${stepMs}ms、跳回 300ms、$speed×：第 2 次跳回起都 ≤ 15ms', (
          tester,
        ) async {
          final p = await openLoop(
            tester,
            config: loopsAt(speed, 6),
            seekMs: 300,
            earlyForMs: 800,
            gradual: true,
          );
          final r = await loopRun(p, loops: 6, speed: speed, stepMs: stepMs);
          say(
            '一帧 ${stepMs}ms、$speed×：${r.describe(1)}；估计 ${seekEstimate(8)}ms',
          );
          expectLoops(r, 2, speed);
          expect((seekEstimate(8) - 300).abs(), lessThanOrEqualTo(15));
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
          // 第二次是播着暂停再继续，记在"接着播"那一份（第三版 2.6），两份一起看。
          List<int> both() => [
            ...tracker.model.samples(tracker.output, StartKind.resume),
            ...tracker.model.samples(tracker.output, StartKind.cont),
          ];
          final before = both();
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
          final now = both();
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
    // UT-20（第三版 2.7 第 5 条）：命令要 45ms 时，停着量的从命令做完以后开始计，不然第一次跳回把
    // 命令的时间算两遍，"一"晚 45ms。
    for (final (speed, cmd) in [(1.0, 0), (0.5, 0), (1.0, 45), (0.5, 45)]) {
      testWidgets('$speed×、命令 ${cmd}ms：第一次跳回的"一""二" ≤ 30ms；估计 = 停着量的 + 起播的', (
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
          }
          ..commandLatency = ms(cmd);
        expect(tracker.model.toJson(), isEmpty);
        final r = await loopRun(p, loops: 4, speed: speed);
        final seg = StartLatencyModel.segmentOf(
          StartLatencyModel.videoId(p.videoKey),
          sec(8),
        );
        final probe = tracker.model.probes(tracker.output, seg);
        say('$speed×、命令 ${cmd}ms：停着量的 $probe、${r.describe(1)}');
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

  // AC-9：模拟的是"慢手机"（停着跳 200ms，跳好以后出声还要 64ms，一共 264ms）和"快手机"
  // （60 + 30ms），声音提前量 0 / 100 / 200ms（校准过的手机提前量大，"一"早就响过了，一确认走起来
  // 就排下一次跳回，最容易少算）。起播已经量过一次（第一次用 App 以后就是这样；一个样本都没有时
  // 第一次起播按默认 100ms，头两三圈会差"100ms − 真正的起播"，见需求 5.6）。
  group('UT-07 / AC-9 一两拍的短段：第 2 圈起圈长、"一"都 ≤ 15ms', () {
    final early = {
      '偏前 0': (0, 100, false),
      '偏前 70': (70, 100, false),
      '偏前 70 慢慢改对': (70, 800, true),
    };
    Future<void> shortLoop(
      WidgetTester tester, {
      required int beats,
      required double speed,
      required (int, int, bool) e,
      required bool slowPhone,
      required int lead,
      bool seeded = true,
      int from = 1,
    }) async {
      final b = 8 + beats * 0.5;
      final p = await openLoop(
        tester,
        b: b,
        config: PracticeConfig(
          countdownType: CountdownType.beats,
          countdownTrigger: CountdownTrigger.firstLoopOnly,
          repeatCount: 8,
          speed: speed,
        ),
        earlyMs: e.$1,
        earlyForMs: e.$2,
        gradual: e.$3,
        metronome: MetronomeSettings(
          enabled: true,
          promptedOutputs: const {'speaker'},
          soundLeadMs: lead,
        ),
      );
      final play = slowPhone ? 64 : 30;
      p.video
        ..seekThenStart = true
        ..playLatency = ms(play)
        ..seekDecodeFor = slowPhone ? gop5 : (_) => ms(60);
      if (seeded) tracker.record(StartKind.resume, ms(play));
      final r = await loopRun(
        p,
        loops: 8,
        speed: speed,
        perLoop: beats * 0.5 + 0.6,
        lead: lead,
      );
      final lap = (beats * 500 / speed).round();
      final laps = [
        for (var i = from; i + 1 < r.starts.length; i++)
          (r.cross[r.starts[i + 1]].at - r.cross[r.starts[i]].at)
                  .inMilliseconds -
              lap,
      ];
      final ones = [
        for (final k in r.starts.skip(from))
          r.raw[k] == null ? null : r.raw[k]! + lead,
      ];
      // 整串字（产品经理复查第 5 条）：第 2 圈起每一拍都念了、只念一次、和拍子差 ≤ 15ms。
      final k0 = r.starts[from];
      // 半拍（真实时间）：念的时刻离这一拍半拍以内的算这一拍的（停在 B 点那一拍不算）。
      final half = (250 / speed).round();
      final heard = p.clicks
          .where(
            (c) =>
                c.at >= r.cross[k0].at - ms(lead + half) &&
                c.at <= r.cross.last.at - ms(lead) + ms(half),
          )
          .length;
      final beatsLeft = r.cross.length - k0;
      final off = [
        for (var k = k0; k < r.cross.length; k++)
          r.raw[k] == null ? null : r.raw[k]! + lead,
      ];
      say(
        '$beats 拍 $speed× ${slowPhone ? '慢' : '快'}手机 提前量 $lead 偏前 $e：'
        '第 2 圈起圈长差 $laps，"一" $ones，念了 ${r.ones} 次"一"',
      );
      expect(r.starts.length, 8, reason: r.describe(0));
      expect(r.ones, 8, reason: '每圈"一"只念一次');
      for (final d in laps) {
        expect(d.abs(), lessThanOrEqualTo(15), reason: '圈长差 $laps');
      }
      for (final d in ones) {
        expect(d, isNotNull, reason: '"一" $ones');
        expect(d!.abs(), lessThanOrEqualTo(15), reason: '"一" $ones');
      }
      expect(heard, beatsLeft, reason: '念了 $heard 声，放了 $beatsLeft 拍：$off');
      for (final d in off) {
        expect(d, isNotNull, reason: '有一拍没念：$off');
        expect(d!.abs(), lessThanOrEqualTo(15), reason: '每一拍 $off');
      }
      await done(tester, p);
    }

    for (final beats in [1, 2, 3, 4]) {
      for (final speed in [0.5, 0.75, 1.0, 1.25, 1.5]) {
        for (final MapEntry(key: name, value: e) in early.entries) {
          testWidgets('$beats 拍 $speed× $name（慢手机、提前量 100）', (tester) async {
            await shortLoop(
              tester,
              beats: beats,
              speed: speed,
              e: e,
              slowPhone: true,
              lead: 100,
            );
          });
        }
      }
    }
    // 一个起播样本都没有（第一次用这种输出方式）：头两三圈按默认 100ms 算会差几十毫秒，但不能
    // 漏念、重念（第二版复查：节拍器把上一圈的"四"当成刚念过，这一圈不念了）。第 4 圈起要准。
    for (final (beats, speed) in [(2, 1.25), (2, 1.5), (3, 1.25), (3, 1.5)]) {
      testWidgets('$beats 拍 $speed× 起播没有样本：第 4 圈起准，每一拍都念', (tester) async {
        await shortLoop(
          tester,
          beats: beats,
          speed: speed,
          e: early['偏前 70']!,
          slowPhone: true,
          lead: 100,
          seeded: false,
          from: 3,
        );
      });
    }
    for (final beats in [1, 2]) {
      for (final speed in [0.5, 1.5]) {
        for (final slowPhone in [true, false]) {
          for (final lead in [0, 200]) {
            testWidgets(
              '$beats 拍 $speed× ${slowPhone ? '慢' : '快'}手机、提前量 $lead（偏前 70）',
              (tester) async {
                await shortLoop(
                  tester,
                  beats: beats,
                  speed: speed,
                  e: early['偏前 70']!,
                  slowPhone: slowPhone,
                  lead: lead,
                );
              },
            );
          }
        }
      }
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

    // 产品经理复查第 1 条：每一步跳回要的时间不一样（关键帧 5 秒一个，8 / 12 / 16 秒解码 200 /
    // 155 / 110ms，再加出声 64ms），每步最后一遍量跳回时不能拿下一步的估计推算。
    for (final lead in [0, 100]) {
      testWidgets('分解练习每步跳回不一样（提前量 $lead）：第 2 遍起每一遍"一""二""三" ≤ 15ms', (
        tester,
      ) async {
        final p = await openLoop(
          tester,
          b: 20,
          config: const PracticeConfig(
            countdownType: CountdownType.beats,
            countdownTrigger: CountdownTrigger.firstLoopOnly,
            repeatCount: 2,
            drillMode: DrillMode.each,
          ),
          metronome: MetronomeSettings(
            enabled: true,
            promptedOutputs: const {'speaker'},
            soundLeadMs: lead,
          ),
        );
        p.video
          ..seekThenStart = true
          ..playLatency = ms(64)
          ..seekDecodeFor = gop5;
        tracker.record(StartKind.resume, ms(64));
        final clicks0 = p.clicks.length;
        await pressPlay(p);
        final cross = await trace(p, sec(6 * 4.4 + 4));
        final r = analyze(p, cross, clicks0, sec(8), lead: lead);
        // 每一步的开头：8、12、16 秒。
        final starts = [
          for (var i = 0; i < cross.length; i++)
            if (cross[i].n == 1 && (cross[i].start || cross[i].beat == sec(8)))
              i,
        ];
        final rows = [
          for (final k in starts)
            '${cross[k].beat.inMilliseconds}: '
                '${[for (var j = k; j < k + 3 && j < cross.length; j++) r.raw[j] == null ? null : r.raw[j]! + lead]}',
        ];
        say('分解练习 提前量 $lead：${rows.join('；')}');
        expect(starts, hasLength(6), reason: rows.join('；'));
        for (final k in starts.skip(1)) {
          for (var j = k; j < k + 3; j++) {
            expect(r.raw[j], isNotNull, reason: rows.join('；'));
            expect(
              (r.raw[j]! + lead).abs(),
              lessThanOrEqualTo(15),
              reason: rows.join('；'),
            );
          }
        }
        await done(tester, p);
      });
    }
  });

  group('UT-09 起播也看站稳以后的', () {
    for (final cmd in [0, 45]) {
      testWidgets('偏前 40ms，命令 ${cmd}ms 做完，暂停再继续 4 次：第一拍 ≤ 15ms', (
        tester,
      ) async {
        final p = await openLoop(tester, a: 8, b: 40, earlyMs: 40);
        // 复查第 2 条：暂停命令要一会儿才做完，真正停下的位置比最后一帧的晚。
        p.video.commandLatency = ms(cmd);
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
        // 起播 = 播放命令做完 + 走起来。
        expect((resumeEstimate() - 100 - cmd).abs(), lessThanOrEqualTo(3));
        await done(tester, p);
      });
    }
  });
  // 第三版 2.6 第 3 条：暂停 → 改速度 → 马上继续，用的是暂停前最后一帧的位置，第一声晚约 50ms。
  // 停着改速度会跳一次（要设解码时间才碰得到），再播是普通起播，不算接着播。
  testWidgets('UT-09 暂停 → 改 0.75× → 80ms 后继续（命令 30ms、解码 200ms）：第一拍 ≤ 15ms', (
    tester,
  ) async {
    final p = await openLoop(tester, a: 8, b: 40, earlyMs: 0);
    p.video
      ..commandLatency = ms(30)
      ..seekDecode = ms(200);
    for (var i = 0; i < 3; i++) {
      tracker.record(StartKind.resume, ms(130));
    }
    await pressPlay(p);
    await p.advance(sec(2));
    await pressPlay(p);
    await p.advance(ms(300));
    // 命令要时间：不能 await（假时钟不往前走，命令做不完）。
    unawaited(p.engine.setSpeed(0.75));
    await p.advance(ms(80));
    final clicks0 = p.clicks.length;
    await pressPlay(p);
    final cross = await trace(p, ms(2500));
    final r = analyze(p, cross, clicks0, sec(8));
    final resume = tracker.model.samples(tracker.output, StartKind.resume);
    say('暂停改 0.75× 继续：头几拍 ${r.raw.take(3).toList()}，起播样本 $resume');
    expect(r.raw.first, isNotNull);
    expect(r.raw.first!.abs(), lessThanOrEqualTo(15), reason: '${r.raw}');
    expect(
      tracker.model.samples(tracker.output, StartKind.cont),
      isEmpty,
      reason: '停着改过速度，不算接着播',
    );
    expect((resume.last - 130).abs(), lessThanOrEqualTo(3), reason: '$resume');
    await done(tester, p);
  });

  // 第三版 2.7 第 3 条：没有样本时一走起来就点暂停，不能把起播记成 0。
  testWidgets('UT-04 一个样本都没有、0.5×，走起来 50ms 就暂停：不记', (tester) async {
    final p = await openLoop(tester, a: 12, b: 20, config: loopsAt(0.5, 3));
    await pressPlay(p);
    await p.advanceUntil(
      () => p.engine.positionSettled,
      step: ms(1),
      timeout: sec(2),
    );
    await p.advance(ms(50), step: ms(5));
    await pressPlay(p);
    await p.advance(ms(300));
    expect(tracker.model.toJson(), isEmpty);
    await done(tester, p);
  });

  group('UT-10 / AC-10 快歌、跳回慢："二"不早', () {
    final cases = [
      for (final bpm in [140.0, 170.0, 200.0]) (bpm, 1.0),
      (120.0, 1.5),
    ];
    for (final (bpm, speed) in cases) {
      for (final seek in [164, 264, 404, 564]) {
        testWidgets('$bpm BPM $speed×、跳回 ${seek}ms：第 2 次跳回起"二" ≤ 15ms', (
          tester,
        ) async {
          final grid = BeatGrid(bpm: bpm);
          final beat = 60 / bpm;
          // 一个八拍：A 在第 2 个八拍的"一"。
          final a = beat * 8;
          final p = await openLoop(
            tester,
            a: a,
            b: a + beat * 8,
            config: loopsAt(speed, 5),
            seekMs: seek,
            grid: grid,
          );
          final r = await loopRun(
            p,
            loops: 5,
            speed: speed,
            a: a,
            perLoop: beat * 8,
            grid: grid,
          );
          final twos = [
            for (final k in r.starts.skip(2))
              if (k + 1 < r.rel.length && r.cross[k + 1].n == 2) r.rel[k + 1],
          ];
          say('$bpm BPM $speed× 跳回 $seek："二" $twos；${r.describe(2)}');
          expect(twos, isNotEmpty);
          for (final d in twos) {
            expect(d, isNotNull);
            expect(d!.abs(), lessThanOrEqualTo(15), reason: '"二" $twos');
          }
          expectLoops(r, 2, speed, bpm: bpm);
          // 有的一圈里没有"八"（跳回早于"八"），"八"到"一"比不出来：比整圈的长度（第三版）。
          final lap = (8 * 60000 / bpm / speed).round();
          for (var i = 3; i < r.starts.length; i++) {
            final d =
                (r.cross[r.starts[i]].at - r.cross[r.starts[i - 1]].at)
                    .inMilliseconds -
                lap;
            expect(d.abs(), lessThanOrEqualTo(15), reason: r.describe(2));
          }
          await done(tester, p);
        });
      }
    }
  });
  // 复查第 3 条：估计比真的大很多（播着设新的 A、B，这一段没量过，用的是别的段的）。改之前
  // "二""三"跟着晚，大 150ms 以上时漏念；现在按估计推算最多比确认那一刻量到的大 90ms。
  group('UT-11 估计比真的大很多：每一拍都念、只念一次', () {
    // 段长 8 拍，再加 2、3 拍的短段：估计偏大时跳回比计划早走起来，确认在计划时刻之前，
    // 节拍器不能把上一圈念过的拍子当成"刚念过"而漏念（第二版草稿复查发现的）。
    for (final (bpm, seed, beats) in [
      (138.0, 364, 8),
      (138.0, 430, 8),
      (150.0, 364, 8),
      (150.0, 430, 8),
      (120.0, 364, 2),
      (120.0, 364, 3),
      (150.0, 364, 2),
      (150.0, 364, 3),
    ]) {
      {
        testWidgets('$bpm BPM $beats 拍，估计 ${seed}ms、真正 264ms', (tester) async {
          final grid = BeatGrid(bpm: bpm);
          final beat = 60 / bpm;
          final a = beat * 8;
          final p = await openLoop(
            tester,
            a: a,
            b: a + beat * beats,
            config: loopsAt(1, 6),
            grid: grid,
          );
          p.video
            ..seekThenStart = true
            ..playLatency = ms(64)
            ..seekDecodeFor = (_) => ms(200);
          tracker.record(StartKind.resume, ms(64));
          for (var i = 0; i < 4; i++) {
            tracker.record(StartKind.seek, ms(seed), a: sec(a));
          }
          final r = await loopRun(
            p,
            loops: 6,
            a: a,
            perLoop: beat * beats,
            grid: grid,
          );
          final k0 = r.starts[1];
          // "二"按估计推算，最多晚"确认时量到的 + 90ms − 真正的"（没封顶时晚 100ms）。
          final twos = [
            for (final k in r.starts.skip(1))
              // 和真正的拍子比，不减中位数（整圈都偏时减掉就看不出来了，第三版）。
              if (k + 1 < r.cross.length && r.cross[k + 1].n == 2) r.raw[k + 1],
          ];
          final missing = [
            for (var k = k0; k < r.cross.length; k++)
              if (r.raw[k] == null) '${r.cross[k].n}',
          ];
          // 同一拍念了两次：离这一拍半拍以内、同一个字的不止一声。
          final half = ms((beat * 500).round());
          final twice = [
            for (var k = k0; k < r.cross.length; k++)
              if (p.clicks
                      .where(
                        (c) =>
                            _number[c.sound] == r.cross[k].n &&
                            (c.at - r.cross[k].at).abs() <= half,
                      )
                      .length >
                  1)
                '${r.cross[k].n}',
          ];
          say('估计 $seed、$bpm BPM：${r.describe(1)}；漏 $missing，重 $twice');
          expect(missing, isEmpty, reason: r.describe(1));
          expect(twice, isEmpty, reason: r.describe(1));
          for (final d in twos) {
            expect(d, isNotNull, reason: '"二" $twos');
            expect(d!, lessThanOrEqualTo(25), reason: '"二" $twos');
          }
          await done(tester, p);
        });
      }
    }
  });

  // 复查第 4 条：跳回命令发出、还没走起来时改速度，量到的按新速度算不对，不记。
  group('UT-12 跳回途中改速度：这次不记', () {
    for (final (from, to) in [(1.0, 0.75), (1.0, 0.5), (0.75, 1.0)]) {
      testWidgets('$from× 改 $to×', (tester) async {
        final p = await openLoop(tester, config: loopsAt(from, 6));
        p.video
          ..seekThenStart = true
          ..playLatency = ms(64)
          ..seekDecodeFor = (_) => ms(200);
        tracker.record(StartKind.resume, ms(64));
        await pressPlay(p);
        // 第 1 次跳回量完（记下一个样本）以后，第 2 次跳回的命令发出、走起来之前改速度
        // （第三版：原来没等到真的跳回就断言了）。
        List<int> seeks() =>
            tracker.model.samples(tracker.output, StartKind.seek);
        await p.advanceUntil(
          () => seeks().isNotEmpty,
          step: ms(5),
          timeout: sec(20),
        );
        final n = p.player.seeks.length;
        await p.advanceUntil(
          () => p.player.seeks.length > n,
          step: ms(5),
          timeout: sec(20),
        );
        await p.advance(ms(60), step: ms(5));
        await p.engine.setSpeed(to);
        await p.advance(sec(1.5));
        final seek = seeks();
        final resume = tracker.model.samples(tracker.output, StartKind.resume);
        say('$from× 改 $to×：跳回样本 $seek，起播样本 $resume');
        expect(seek, hasLength(1), reason: '改速度的那次不记');
        expect(
          (seek.single - 264).abs(),
          lessThanOrEqualTo(3),
          reason: '$seek',
        );
        expect(resume, hasLength(2), reason: '$resume');
        for (final v in resume) {
          expect((v - 64).abs(), lessThanOrEqualTo(3), reason: '$resume');
        }
        await done(tester, p);
      });
    }
  });
  // 复查 M7：报数关、段很短、别的段的估计大很多。每圈刚走起来就又跳回，一直量不到站稳的；
  // 量到的比估计小得太多时照记，估计两三圈就改过来（0676569 会一直快速跳回停不下来）。
  group('UT-13 段短、估计大很多、报数关：几圈以后圈长对', () {
    // 第三版：再加开着报数、报的位置偏前 70ms、估计是真正的 1.3～1.9 倍的。
    for (final (seg, seed, real, voice) in [
      (0.6, 500, 130, false),
      (1.0, 950, 200, false),
      (0.5, 420, 200, false),
      (0.6, 343, 264, true),
      (1.0, 400, 264, true),
      (0.5, 380, 200, true),
      (1.0, 300, 200, true),
    ]) {
      testWidgets(
        '段 ${seg}s、别的段存着 ${seed}ms、真正 ${real}ms、${voice ? '报数开、偏前 70' : '报数关'}',
        (tester) async {
          final p = await open(
            tester,
            a: 8,
            b: 8 + seg,
            config: loopsAt(1, 12),
            duration: sec(120),
            metronome: voice ? ticking : quiet,
          );
          p.video.seekLatency = ms(real);
          if (voice) {
            p.video
              ..earlyReport = ms(70)
              ..earlyFor = ms(100);
          }
          tracker.record(StartKind.resume, ms(100));
          for (var i = 0; i < 4; i++) {
            tracker.record(StartKind.seek, ms(seed), a: sec(30));
          }
          await pressPlay(p);
          final starts = <Duration>[];
          DateTime? last;
          final end = p.now + sec(seg * 12 + 4);
          while (p.now < end) {
            await p.advance(ms(5), step: ms(5));
            final mv = p.player.movedAt;
            if (mv != null && mv != last) {
              last = mv;
              starts.add(p.now - p.video.clock.now().difference(mv));
            }
          }
          final gaps = [
            for (var i = 1; i < starts.length; i++)
              (starts[i] - starts[i - 1]).inMilliseconds,
          ];
          say('段 ${seg}s 估计 $seed 真正 $real：间隔 $gaps');
          final want = (seg * 1000).round();
          expect(gaps.length, greaterThanOrEqualTo(8), reason: '$gaps');
          for (final g in gaps.skip(2)) {
            expect((g - want).abs(), lessThanOrEqualTo(15), reason: '$gaps');
          }
          // 这一段记到了自己的样本，估计改成了真正的。
          final seg8 = StartLatencyModel.segmentOf(
            StartLatencyModel.videoId(p.videoKey),
            sec(8),
          );
          final own = tracker.model.samples(
            tracker.output,
            StartKind.seek,
            segment: seg8,
          );
          expect(own, isNotEmpty);
          expect(
            (seekEstimate(8) - real).abs(),
            lessThanOrEqualTo(15),
            reason: '$own',
          );
          await done(tester, p);
        },
      );
    }
  });

  // 复查第 6 条：逐个八拍、倒计时关、不休息，下一步起点就是这一步的 B，位置连着不算跳转。
  // 先确认走起来时，节拍器不能在提前排好的"一"之外再排一个（两声同时响，更响一截）。
  group('UT-14 分解练习换步："一"只响一声', () {
    for (final bpm in [120.0, 150.0]) {
      for (final (lead, leadIn) in [
        (0, 0.0),
        (40, 0.0),
        (100, 0.0),
        (0, 0.5),
        (90, 1.0),
      ]) {
        for (final sound in [MetronomeSound.voice, MetronomeSound.click]) {
          testWidgets('$bpm BPM、提前量 $lead、提前进入 ${leadIn}s、${sound.name}', (
            tester,
          ) async {
            final grid = BeatGrid(bpm: bpm);
            final beat = 60 / bpm;
            final a = beat * 8;
            final p = await openLoop(
              tester,
              a: a,
              b: a + beat * 24,
              config: PracticeConfig(
                countdownType: CountdownType.off,
                repeatCount: 2,
                drillMode: DrillMode.each,
                leadInSeconds: leadIn,
              ),
              grid: grid,
              metronome: MetronomeSettings(
                enabled: true,
                promptedOutputs: const {'speaker'},
                soundLeadMs: lead,
                sound: sound,
              ),
            );
            final clicks0 = p.clicks.length;
            await pressPlay(p);
            await p.advance(sec(beat * 8 * 6 + 3), step: ms(16));
            final at = [for (final c in p.clicks.skip(clicks0)) c.at];
            final close = [
              for (var i = 1; i < at.length; i++)
                if (at[i] - at[i - 1] < ms(30))
                  '${at[i - 1].inMilliseconds}/${at[i].inMilliseconds}',
            ];
            say(
              '分解练习 $bpm BPM 提前量 $lead ${sound.name}：${at.length} 声，挨得太近的 $close',
            );
            expect(close, isEmpty);
            expect(at.length, greaterThanOrEqualTo(8 * 6 - 2));
            await done(tester, p);
          });
        }
      }
    }
  });
}

/// 每 5 秒一个关键帧：从前一个关键帧解码到 [t] 要 65ms + 每帧 1.5ms（30 帧）。A=8 时约 200ms。
Duration gop5(Duration t) {
  final key = (t.inMilliseconds ~/ 5000) * 5000;
  final frames = (t.inMilliseconds - key) * 30 / 1000;
  return Duration(microseconds: ((65 + 1.5 * frames) * 1000).round());
}
