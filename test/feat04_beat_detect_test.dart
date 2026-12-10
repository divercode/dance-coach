import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dance_coach/beat/beat_detect.dart';
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:flutter_test/flutter_test.dart';

import 'beat_synth.dart';

void main() {
  test('FFT：单频正弦落在对应的频点上', () {
    final re = Float64List(64);
    final im = Float64List(64);
    for (var i = 0; i < 64; i++) {
      re[i] = math.cos(2 * math.pi * 5 * i / 64);
    }
    fft(re, im);
    final mags = [
      for (var k = 0; k < 32; k++) math.sqrt(re[k] * re[k] + im[k] * im[k]),
    ];
    expect(mags.indexOf(mags.reduce(math.max)), 5);
    expect(mags[5], closeTo(32, 1e-6));
  });

  group('UT-01 固定速度', () {
    for (final (bpm, first) in [
      (120.0, 0.25),
      (124.0, 0.31),
      (98.5, 0.07),
      (140.0, 0.4),
    ]) {
      test('$bpm BPM、第一拍 ${first}s，加噪声：BPM 误差 ≤ 0.5，相位误差 ≤ 20ms，可信度高', () {
        final r = detectBeats(synth(segments: [(bpm, 60)], firstBeat: first));
        expect(r.ok, isTrue, reason: '$r');
        expect(r.grid!.bpm, closeTo(bpm, 0.5), reason: '$r');
        expect(
          phaseErrorMs(r.grid!, first, bpm).abs(),
          lessThanOrEqualTo(20),
          reason: '$r',
        );
        expect(r.confidence, DetectConfidence.high, reason: '$r');
      });
    }

    test('BPM 精确到 0.1（60 秒的歌）', () {
      final r = detectBeats(synth(segments: [(117.3, 60)], firstBeat: 0.1));
      expect(r.grid!.bpm, closeTo(117.3, 0.1), reason: '$r');
    });
  });

  test('UT-02 75 BPM（每拍起音明显）：识别成 75，不是 150', () {
    final r = detectBeats(synth(segments: [(75, 60)], kickEvery: 1));
    expect(r.grid!.bpm, closeTo(75, 0.1), reason: '$r');
    final r2 = detectBeats(synth(segments: [(100, 60)], kickEvery: 1));
    expect(r2.grid!.bpm, closeTo(100, 0.1), reason: '$r2');
  });

  test('UT-08 170 BPM（每拍起音明显）：识别成 170，不被减半成 85', () {
    final r = detectBeats(synth(segments: [(170, 60)], kickEvery: 1));
    expect(r.grid!.bpm, closeTo(170, 0.1), reason: '$r');
    // 底鼓隔拍、每拍都有"嗒"的 120 BPM 也不会被减半成 60
    final r2 = detectBeats(synth(segments: [(120, 60)], kickEvery: 2));
    expect(r2.grid!.bpm, closeTo(120, 0.1), reason: '$r2');
  });

  test('OPT-06 UT-02 150 BPM、半拍只有弱起音：识别成 150，不被改成 75', () {
    final r = detectBeats(synth(segments: [(150, 60)], kickEvery: 1));
    expect(r.grid!.bpm, closeTo(150, 0.1), reason: '$r');
  });

  test('OPT-06 UT-03 BPM 不取整：和拟合值一致', () {
    final r = detectBeats(synth(segments: [(117.3, 60)], firstBeat: 0.1));
    expect(r.grid!.bpm, closeTo(r.stats['bpm']!, 1e-6), reason: '$r');
  });

  test('UT-07 4 分钟 123.45 BPM：BPM 不取整，最后 30 秒拍点误差 ≤ 20ms', () {
    const bpm = 123.45;
    const first = 0.37;
    final r = detectBeats(synth(segments: [(bpm, 240)], firstBeat: first));
    final g = r.grid!;
    expect(g.bpm, isNot((g.bpm * 10).roundToDouble() / 10), reason: '不取整：$r');
    const p = 60 / bpm;
    for (var t = 210.0; t < 240; t += 5) {
      final idx = g
          .beatIndexAt(Duration(microseconds: (t * 1e6).round()))
          .round();
      final at = g.beatTime(idx).inMicroseconds / 1e6;
      final k = ((at - first) / p).round();
      final err = (at - (first + k * p)) * 1000;
      expect(
        err.abs(),
        lessThanOrEqualTo(20),
        reason: '${t}s 处偏 ${err.toStringAsFixed(1)}ms：$r',
      );
    }
  });

  test('OPT-06 AC-1 拍点不系统性偏早：几种速度和起点，平均误差 ≤ 5ms', () {
    for (final (bpm, first) in [(120.0, 1.0), (97.3, 0.613), (128.0, 0.5)]) {
      final r = detectBeats(synth(segments: [(bpm, 60)], firstBeat: first));
      final g = r.grid!;
      final p = 60 / bpm;
      var sum = 0.0;
      var n = 0;
      for (var t = 5.0; t < 58; t += 7) {
        final idx = g
            .beatIndexAt(Duration(microseconds: (t * 1e6).round()))
            .round();
        final at = g.beatTime(idx).inMicroseconds / 1e6;
        final k = ((at - first) / p).round();
        sum += (at - (first + k * p)) * 1000;
        n++;
      }
      expect(
        (sum / n).abs(),
        lessThanOrEqualTo(5),
        reason: '$bpm：平均 ${sum / n}ms，$r',
      );
    }
  });

  test('UT-03 前后两段速度不同（100 → 130 BPM）：判为可信度低，原因是变速', () {
    final r = detectBeats(synth(segments: [(100, 40), (130, 40)]));
    expect(r.ok, isFalse, reason: '$r');
    expect(r.confidence, DetectConfidence.low);
    expect(r.problem, DetectProblem.tempoChange, reason: '$r');
  });

  group('UT-04 失败', () {
    test('静音', () {
      final r = detectBeats(Float32List(kDetectRate * 30));
      expect(r.ok, isFalse);
      expect(r.problem, DetectProblem.silent);
    });

    test('纯噪声', () {
      final rnd = math.Random(3);
      final pcm = Float32List(kDetectRate * 40);
      for (var i = 0; i < pcm.length; i++) {
        pcm[i] = (rnd.nextDouble() * 2 - 1) * 0.3;
      }
      final r = detectBeats(pcm);
      expect(r.ok, isFalse, reason: '$r');
    });

    test('说话一样的不规则声音（没有音乐）', () {
      final rnd = math.Random(5);
      final pcm = Float32List(kDetectRate * 40);
      var t = 0.3;
      while (t < 39) {
        // 不规则间隔的"字"：200～700ms 一个
        final s0 = (t * kDetectRate).round();
        final len = (0.15 * kDetectRate).round();
        final f = 150 + rnd.nextDouble() * 150;
        for (var i = 0; i < len && s0 + i < pcm.length; i++) {
          final tt = i / kDetectRate;
          pcm[s0 + i] +=
              0.4 *
              math.sin(2 * math.pi * f * tt) *
              math.sin(math.pi * i / len);
        }
        t += 0.2 + rnd.nextDouble() * 0.5;
      }
      final r = detectBeats(pcm);
      expect(r.ok, isFalse, reason: '$r');
    });

    test('太短（5 秒）', () {
      final r = detectBeats(synth(segments: [(120, 5)]));
      expect(r.ok, isFalse);
    });
  });

  test('短片段（15 秒，不到 40 秒）：不比较前后两半，能识别，但可信度最多"中"', () {
    final r = detectBeats(synth(segments: [(120, 15)], firstBeat: 0.3));
    expect(r.ok, isTrue, reason: '$r');
    expect(r.grid!.bpm, closeTo(120, 0.5), reason: '$r');
    expect(r.confidence, DetectConfidence.medium, reason: '$r');
  });

  test('UT-05 每 8 拍第一拍加重："1"猜对，而且有把握', () {
    for (final first in [0.25, 0.9, 1.6]) {
      final r = detectBeats(synth(segments: [(120, 60)], firstBeat: first));
      // 合成音乐里 first 是"1"：网格的"1"应在 first + 8k 拍上。
      final p = 0.5;
      final d = r.grid!.downbeat.inMicroseconds / 1e6;
      final beats = ((d - first) / p).round();
      expect(beats % 8, 0, reason: 'first=$first $r');
      expect(r.downbeatSure, isTrue, reason: '$r');
    }
  });

  group('UT-06 "\'1\'不对？"', () {
    const g = BeatGrid(bpm: 120, downbeat: Duration(milliseconds: 250));
    test('点 k：现在念 k 的那一拍变成"1"', () {
      for (var k = 1; k <= 8; k++) {
        final moved = moveOneTo(g, k);
        // 原来第 k 拍（第一组）在 250 + (k-1)×500ms
        final t = Duration(milliseconds: 250 + (k - 1) * 500);
        expect(g.at(t).number, k);
        expect(moved.at(t).number, 1);
        expect(moved.bpm, g.bpm);
        // 拍点位置不变，只是编号变了
        expect(moved.beatIndexAt(t) % 1, closeTo(0, 1e-9));
      }
    });
    test('点 1 不变', () {
      expect(moveOneTo(g, 1).downbeat, g.downbeat);
    });
    test('4 拍一组：点 k（1～4）同样平移，组数不变', () {
      const g4 = BeatGrid(
        bpm: 120,
        downbeat: Duration(milliseconds: 250),
        beatsPerBar: 4,
      );
      for (var k = 1; k <= 4; k++) {
        final moved = moveOneTo(g4, k);
        final t = Duration(milliseconds: 250 + (k - 1) * 500);
        expect(g4.at(t).number, k);
        expect(moved.at(t).number, 1);
        expect(moved.beatsPerBar, 4);
      }
    });
  });

  test('速度：4 分钟音频识别用时（PC 上，仅供参考）', () {
    final pcm = synth(segments: [(124, 240)]);
    final sw = Stopwatch()..start();
    final r = detectBeats(pcm);
    sw.stop();
    // ignore: avoid_print
    print('4 分钟识别用时 ${sw.elapsedMilliseconds}ms：$r');
    expect(r.ok, isTrue);
    expect(sw.elapsed, lessThan(const Duration(seconds: 8)));
  });
}
