import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dance_coach/beat/beat_detect.dart';
import 'package:flutter_test/flutter_test.dart';

import 'beat_synth.dart';

/// OPT-06 U1：常见节奏型不能测成一半、两倍、2/3，拿不准时可信度不能是"高"。

/// 一段合成鼓点的参数和标准答案。
class Song {
  const Song(
    this.pattern,
    this.bpm, {
    this.firstBeat = 0.4,
    this.kick = 0.8,
    this.snare = 0.55,
    this.hat = 0.25,
    this.noise = 0.02,
    this.seed = 1,
  });

  final DrumPattern pattern;
  final double bpm;
  final double firstBeat;
  final double kick;
  final double snare;
  final double hat;
  final double noise;
  final int seed;

  @override
  String toString() =>
      '${pattern.name} ${bpm.toStringAsFixed(1)} BPM '
      '底鼓${kick.toStringAsFixed(2)} 军鼓${snare.toStringAsFixed(2)} '
      '踩镲${hat.toStringAsFixed(2)}';
}

enum Verdict { right, wrongHigh, wrongMedium, none }

/// 对：BPM 差不到 1%，30 秒处的拍点差不到 30ms。
(Verdict, String) judge(Song s) {
  final r = detectBeats(
    drums(
      s.bpm,
      pattern: s.pattern,
      firstBeat: s.firstBeat,
      kick: s.kick,
      snare: s.snare,
      hat: s.hat,
      noise: s.noise,
      seed: s.seed,
    ),
  );
  final g = r.grid;
  if (g == null) return (Verdict.none, '$s → ${r.problem}');
  if ((g.bpm / s.bpm - 1).abs() < 0.01 &&
      phaseErrorMs(g, s.firstBeat, s.bpm).abs() <= 30) {
    return (Verdict.right, '');
  }
  return (
    r.confidence == DetectConfidence.high
        ? Verdict.wrongHigh
        : Verdict.wrongMedium,
    '$s → ${g.bpm.toStringAsFixed(1)}（${r.confidence.name}）',
  );
}

/// 分到几个 isolate 里算，结果按原来的顺序。
Future<List<(Verdict, String)>> judgeAll(List<Song> songs) async {
  final workers = (Platform.numberOfProcessors ~/ 2).clamp(1, 8);
  final parts = await Future.wait([
    for (var w = 0; w < workers; w++)
      Isolate.run(
        () => [for (var i = w; i < songs.length; i += workers) judge(songs[i])],
      ),
  ]);
  return [
    for (var i = 0; i < songs.length; i++) parts[i % workers][i ~/ workers],
  ];
}

/// 验收的 126 组（产品经理的 accept_pop_test.dart），音频逐个采样相同。
final acceptance = <String, List<Song>>{
  '测试报告里的 9 组': [
    for (final bpm in [90.0, 100.0, 120.0])
      for (final hat in [0.1, 0.25, 0.5]) Song(DrumPattern.pop, bpm, hat: hat),
  ],
  '流行歌 90 组': [
    for (final bpm in [
      80.0, 85.0, 95.0, 105.0, 110.0, 115.0, 124.0, 128.0, 135.0, 140.0, //
    ])
      for (final hat in [0.1, 0.3, 0.6])
        for (final snare in [0.35, 0.55, 0.8])
          Song(DrumPattern.pop, bpm, hat: hat, snare: snare, seed: 3),
  ],
  '四踩底鼓 12 组': [
    for (final bpm in [100.0, 118.0, 124.0, 128.0])
      for (final hat in [0.1, 0.3, 0.6])
        Song(DrumPattern.fourOnFloor, bpm, hat: hat, seed: 5),
  ],
  '切分底鼓 15 组': [
    for (final bpm in [90.0, 100.0, 110.0, 120.0, 130.0])
      for (final hat in [0.1, 0.3, 0.6])
        Song(DrumPattern.syncopated, bpm, hat: hat, seed: 6),
  ],
};

void main() {
  test('U1 验收 126 组：错且可信度高的为 0，测对不少于 85%', () async {
    final songs = [for (final g in acceptance.values) ...g];
    expect(songs, hasLength(126));
    final results = await judgeAll(songs);
    var i = 0;
    for (final e in acceptance.entries) {
      final part = results.sublist(i, i += e.value.length);
      int count(Verdict v) => part.where((r) => r.$1 == v).length;
      debugPrintSummary(e.key, count);
      expect(
        [
          for (final r in part)
            if (r.$1 == Verdict.wrongHigh) r.$2,
        ],
        isEmpty,
        reason: '${e.key}：错且可信度高',
      );
    }
    final right = results.where((r) => r.$1 == Verdict.right).length;
    expect(
      right,
      greaterThanOrEqualTo((126 * 0.85).ceil()),
      reason: [
        for (final r in results)
          if (r.$1 != Verdict.right) r.$2,
      ].join('\n'),
    );
  });

  test('U1 随机的速度、音量、起点、噪声：错且可信度高的为 0，测对不少于 85%', () async {
    // 种子和调参用的不一样。90～145 BPM 是舞曲常见的速度，再快、再慢时按一半、两倍数也说得通。
    final rnd = math.Random(20261225);
    double pick(double a, double b) => a + (b - a) * rnd.nextDouble();
    final songs = [
      for (var i = 0; i < 90; i++)
        Song(
          DrumPattern.values[i % 3],
          pick(90, 145),
          firstBeat: pick(0, 1.5),
          kick: pick(0.5, 1),
          snare: pick(0.25, 0.9),
          hat: pick(0.05, 0.65),
          noise: pick(0.005, 0.055),
          seed: rnd.nextInt(1 << 20),
        ),
    ];
    final results = await judgeAll(songs);
    int count(Verdict v) => results.where((r) => r.$1 == v).length;
    debugPrintSummary('随机 90 组', count);
    final wrong = [
      for (final r in results)
        if (r.$1 != Verdict.right) r.$2,
    ];
    expect(count(Verdict.wrongHigh), 0, reason: wrong.join('\n'));
    expect(
      count(Verdict.right),
      greaterThanOrEqualTo((90 * 0.85).ceil()),
      reason: wrong.join('\n'),
    );
  });

  group('U1 每拍都有底鼓：不改成 2 倍 / 一半', () {
    for (final bpm in [75.0, 78.0, 150.0, 165.0, 170.0]) {
      test('$bpm BPM', () {
        final r = detectBeats(synth(segments: [(bpm, 60)], kickEvery: 1));
        expect(r.grid?.bpm, closeTo(bpm, 0.1), reason: '$r');
      });
    }
  });

  group('U1 差 3:2 的错：周期家族要对', () {
    // 八分踩镲让 3 个八分音符的间隔也很强：以前 90 测成 60、105 测成 70。
    for (final (bpm, pattern, hat) in [
      (90.0, DrumPattern.pop, 0.25),
      (105.0, DrumPattern.pop, 0.6),
      (128.0, DrumPattern.fourOnFloor, 0.6),
      (146.0, DrumPattern.syncopated, 0.5),
      (172.0, DrumPattern.fourOnFloor, 0.55),
    ]) {
      test('${pattern.name} $bpm BPM，踩镲 $hat', () {
        final env = onsetEnvelope(drums(bpm, pattern: pattern, hat: hat));
        final f = findTempoFamily(env.bands)!;
        expect(sameFamily(f.seconds, 60 / bpm), isTrue, reason: '$f');
        expect(f.lead, greaterThan(0));
      });
    }

    test('sameFamily：差 2 倍、一半算同一个，差 3:2、4:3 不算', () {
      expect(sameFamily(0.5, 1), isTrue);
      expect(sameFamily(0.5, 0.125), isTrue);
      expect(sameFamily(0.5, 0.51), isTrue);
      expect(sameFamily(0.5, 0.99), isTrue);
      expect(sameFamily(0.5, 0.75), isFalse);
      expect(sameFamily(0.5, 0.375), isFalse);
      expect(sameFamily(0.5, 0.525), isFalse);
    });

    test('没有起伏、太短时没有周期', () {
      expect(findTempoFamily([Float64List(2000)]), isNull);
      expect(findTempoFamily([Float64List(100)]), isNull);
    });
  });

  test('U1 半速感（按 140 数、按 70 数都说得通）：可信度不能是"高"', () {
    for (final bpm in [130.0, 140.0, 150.0]) {
      for (final hat in [0.1, 0.3, 0.6]) {
        final r = detectBeats(
          drums(bpm, pattern: DrumPattern.halfTime, hat: hat),
        );
        expect(
          r.confidence,
          isNot(DetectConfidence.high),
          reason: '$bpm 踩镲$hat $r',
        );
      }
    }
  });

  test('U1 流行歌中途变速，包括差 3:2、4:3 的：判为中途变速', () {
    for (final (a, b) in [
      (100.0, 130.0),
      (120.0, 126.0),
      (90.0, 135.0),
      (80.0, 120.0),
      (120.0, 90.0),
      (128.0, 96.0),
    ]) {
      final r = detectBeats(
        concat([drums(a, seconds: 40), drums(b, seconds: 40, firstBeat: 0.1)]),
      );
      expect(r.grid, isNull, reason: '$a→$b $r');
      expect(r.problem, DetectProblem.tempoChange, reason: '$a→$b $r');
    }
  });
}

void debugPrintSummary(String name, int Function(Verdict) count) {
  // ignore: avoid_print
  print(
    '$name：测对 ${count(Verdict.right)}，错且可信度高 ${count(Verdict.wrongHigh)}，'
    '错但不是高 ${count(Verdict.wrongMedium)}，没识别出 ${count(Verdict.none)}',
  );
}
