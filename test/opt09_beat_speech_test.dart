import 'package:dance_coach/beat/beat_detect.dart';
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'beat_synth.dart';

/// OPT-09：有讲解的教学视频（K1、H2）、"1"没把握（K2）、小幅变速（K4）。
void main() {
  stateTests();

  void expectMusic(BeatDetection r, double bpm) {
    expect(r.ok, isTrue, reason: '$r');
    expect(r.grid!.bpm, closeTo(bpm, 0.5), reason: '$r');
    expect(r.problem, isNull, reason: '$r');
  }

  test('UT-01 讲解 60 秒 + 120 BPM 音乐 120 秒：识别成 120，可信度不低于"中"', () {
    final r = detectBeats(
      concat([
        speech(60),
        synth(segments: [(120, 120)]),
      ]),
    );
    expectMusic(r, 120);
  });

  test('UT-02 讲解 100 秒 + 音乐 80 秒：识别成功，不是"中途变速"', () {
    final r = detectBeats(
      concat([
        speech(100),
        synth(segments: [(120, 80)]),
      ]),
    );
    expectMusic(r, 120);
  });

  test('UT-03 音乐 120 秒 + 总结 60 秒：识别成功', () {
    final r = detectBeats(
      concat([
        synth(segments: [(124, 120)]),
        speech(60, seed: 9),
      ]),
    );
    expectMusic(r, 124);
  });

  test('讲解 + 音乐 + 讲解 + 音乐 + 总结（中间穿插）：识别成功', () {
    final r = detectBeats(
      concat([
        speech(40),
        synth(segments: [(110, 60)]),
        speech(30, seed: 11),
        synth(segments: [(110, 60)], seed: 4),
        speech(30, seed: 12),
      ]),
    );
    expect(r.ok, isTrue, reason: '$r');
    expect(r.grid!.bpm, closeTo(110, 0.5), reason: '$r');
  });

  test('网格覆盖整个视频：音乐在 60 秒以后，拍点仍在音乐的拍子上', () {
    const first = 0.3;
    final r = detectBeats(
      concat([
        speech(60),
        synth(segments: [(120, 120)], firstBeat: first),
      ]),
    );
    final g = r.grid!;
    // 音乐从 60 秒开始，第一拍在 60.3 秒，之后每 0.5 秒一拍。
    final idx = g.beatIndexAt(const Duration(seconds: 120)).round();
    final at = g.beatTime(idx).inMicroseconds / 1e6;
    final err =
        ((at - 60 - first) / 0.5 - ((at - 60 - first) / 0.5).round()) * 500;
    expect(err.abs(), lessThanOrEqualTo(20), reason: '偏 ${err}ms：$r');
  });

  group('UT-04 几乎没有音乐：失败', () {
    test('只有讲解', () {
      final r = detectBeats(speech(120));
      expect(r.ok, isFalse, reason: '$r');
    });
    test('讲解 100 秒 + 音乐 15 秒', () {
      final r = detectBeats(
        concat([
          speech(100),
          synth(segments: [(120, 15)]),
        ]),
      );
      expect(r.ok, isFalse, reason: '$r');
    });
  });

  test('讲解声盖在音乐上：仍然识别', () {
    final m = synth(segments: [(120, 90)]);
    final s = speech(90, gain: 0.25);
    for (var i = 0; i < m.length; i++) {
      m[i] += s[i];
    }
    expectMusic(detectBeats(m), 120);
  });

  test('UT-07 120 → 121.5 BPM（1.25%）：原因是"中途变速"', () {
    final r = detectBeats(synth(segments: [(120, 60), (121.5, 60)]));
    expect(r.ok, isFalse, reason: '$r');
    expect(r.problem, DetectProblem.tempoChange, reason: '$r');
  });
}

/// K2、K3：结果标记和缓存。
void stateTests() {
  const grid = BeatGrid(bpm: 120, downbeat: Duration(milliseconds: 250));

  group('UT-05 "1"没把握', () {
    test('可信度高但"1"没把握：标记 oneUnsure，第一次开节拍器提示核对', () {
      final c = BeatController()..load(null);
      c.setDetected('high', grid: grid, oneUnsure: true);
      expect(c.detected, 'high', reason: '可信度本身不降级');
      expect(c.autoConfidence, 'oneUnsure');
      expect(c.needsReviewPrompt, isTrue);
      c.markReviewPrompted();
      expect(c.needsReviewPrompt, isFalse);
    });
    test('"1"有把握的可信度高：不提示', () {
      final c = BeatController()..load(null);
      c.setDetected('high', grid: grid);
      expect(c.autoConfidence, 'high');
      expect(c.needsReviewPrompt, isFalse);
    });
    test('标记重开后保留', () {
      const s = PracticeState(beatGrid: grid, beatAuto: 'oneUnsure');
      final back = PracticeState.fromJson(s.toJson());
      expect(back.beatAuto, 'oneUnsure');
    });
    test('识别结果：每 8 拍的"1"没有加重时，"1"没把握', () {
      final r = detectBeats(synth(segments: [(120, 60)], accentOne: false));
      expect(r.ok, isTrue, reason: '$r');
      expect(r.downbeatSure, isFalse, reason: '$r');
    });
  });

  group('UT-06 解码出错', () {
    test('出错不记"识别过"，连续 3 次后才停', () {
      final c = BeatController()..load(null);
      c.setDetecting(true);
      expect(c.recordDetectError(), 1);
      expect(c.detected, isNull);
      expect(c.detecting, isFalse);
      expect(c.recordDetectError(), 2);
      expect(c.recordDetectError(), kDetectMaxErrors);
      c.setDetected('error');
      expect(c.detected, 'error');
    });
    test('识别成功后清零', () {
      final c = BeatController()..load(null, detectErrors: 2);
      expect(c.detectErrors, 2);
      c.setDetected('high', grid: grid);
      expect(c.detectErrors, 0);
    });
    test('出错次数按视频存下来，旧数据没有时是 0', () {
      const s = PracticeState(beatDetectErrors: 2);
      expect(PracticeState.fromJson(s.toJson()).beatDetectErrors, 2);
      expect(PracticeState.fromJson(const {}).beatDetectErrors, 0);
    });
  });
}
