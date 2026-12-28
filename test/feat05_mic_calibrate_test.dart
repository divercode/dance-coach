// FEAT-05：麦克风自动校准（合成录音）。
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dance_coach/beat/calibrate.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/beat/mic_calibrate.dart';
import 'package:flutter_test/flutter_test.dart';

const int rate = 44100;

/// 分析合成录音。App 里总带着当前提前量和范围（FEAT-05 Z1 起必填）；没特别给时按当前 0、
/// 蓝牙的范围 −200～500。
MicResult analyze(
  Float32List pcm,
  int rate, {
  (int, int, int) leadRange = (0, kCalibrateMinMs, 500),
}) => analyzeMicRecording(pcm, rate, leadRange: leadRange);

Float64List _clickPcm(double hz) {
  final wav = ClickSound.clickWav(frequency: hz);
  final d = ByteData.sublistView(wav);
  final n = (wav.length - 44) ~/ 2;
  return Float64List.fromList([
    for (var i = 0; i < n; i++) d.getInt16(44 + i * 2, Endian.little) / 32768,
  ]);
}

/// 合成一次自动校准的录音。
///
/// 参考声从 [startMs] 起每 600ms 一下；"嗒"排在每下之后 200ms，实际晚 [lateMs]
/// （= 真实提前量 − 当前提前量），每下再随机抖 ±[jitterMs]。[inputDelayMs]：录音整体往后挪。
/// [clicks] 下"嗒"，[skipClicks]：哪几下"嗒"没录到。
Float32List synth({
  double lateMs = 0,
  double jitterMs = 2,
  double noise = 0.01,
  double inputDelayMs = 0,
  int clicks = kMicClicks,
  double clickGain = 0.4,
  double refGain = 0.5,
  double startMs = 300,
  Set<int> skipClicks = const {},
  int seed = 1,
}) {
  final rnd = math.Random(seed);
  final totalMs = startMs + 600 * (clicks + 2) + 400;
  final out = Float64List((totalMs * rate / 1000).round());
  void add(Float64List hit, double ms, double gain) {
    final s = ((ms + inputDelayMs) * rate / 1000).round();
    for (var i = 0; i < hit.length && s + i < out.length; i++) {
      if (s + i >= 0) out[s + i] += hit[i] * gain;
    }
  }

  final ref = referenceHit(rate);
  final peak = ref.fold(0.0, (m, v) => math.max(m, v.abs()));
  final refN = Float64List.fromList([for (final v in ref) v / peak]);
  final levels = [
    _clickPcm(1760),
    _clickPcm(1100),
    _clickPcm(1100),
    _clickPcm(1100),
  ];
  for (var k = 0; k * 600 + startMs < totalMs; k++) {
    add(refN, startMs + k * 600, refGain);
  }
  for (var c = 0; c < clicks; c++) {
    if (skipClicks.contains(c)) continue;
    final j = (rnd.nextDouble() * 2 - 1) * jitterMs;
    add(levels[c % 4], startMs + (c + 1) * 600 + 200 + lateMs + j, clickGain);
  }
  final pcm = Float32List(out.length);
  for (var i = 0; i < out.length; i++) {
    pcm[i] = (out[i] + (rnd.nextDouble() * 2 - 1) * noise).clamp(-1.0, 1.0);
  }
  return pcm;
}

void main() {
  group('UT-01 合成录音', () {
    for (final (lead, current) in [(80, 0), (200, 0), (350, 200), (30, 60)]) {
      test('真实提前量 $lead ms、当前 $current ms：误差 ≤ 5ms', () {
        final r = analyze(
          synth(lateMs: (lead - current).toDouble()),
          rate,
        );
        expect(r.ok, isTrue, reason: '$r');
        expect(micLeadMs(current, r), closeTo(lead, 5), reason: '$r');
        expect(r.valid, kMicClicks - kMicSkip);
      });
    }

    test('加大噪声、"嗒"比参考声小很多也能量', () {
      final r = analyze(
        synth(lateMs: 120, noise: 0.03, clickGain: 0.15, seed: 7),
        rate,
      );
      expect(r.ok, isTrue, reason: '$r');
      expect(r.offsetMs!, closeTo(120, 5));
    });

    test('能量范围两头：早 140ms、晚 340ms', () {
      for (final late in [kMicMinOffsetMs, kMicMaxOffsetMs]) {
        final r = analyze(synth(lateMs: late.toDouble()), rate);
        expect(r.ok, isTrue, reason: '$late: $r');
        expect(r.offsetMs!, closeTo(late, 5));
      }
    });
  });

  group('UT-02 判为失败', () {
    test('只有 6 下有效：不给值', () {
      // 16 下里录到 10 下，去掉前 4 下剩 6 下。
      final r = analyze(
        synth(lateMs: 80, skipClicks: {1, 3, 5, 7, 9, 11}),
        rate,
      );
      expect(r.ok, isFalse);
      expect(r.failure, MicFailure.tooFew);
      expect(r.valid, 6);
    });

    test('四分位距 > 15ms：不稳，不给值', () {
      final r = analyze(synth(lateMs: 80, jitterMs: 40), rate);
      expect(r.ok, isFalse, reason: '$r');
      expect(r.failure, MicFailure.unstable);
      expect(r.iqrMs, greaterThan(kMicMaxIqrMs));
    });

    test('麦克风只听到参考声（耳机里的"嗒"录不到）', () {
      final r = analyze(synth(clickGain: 0), rate);
      expect(r.ok, isFalse);
      expect(r.failure, MicFailure.tooFew);
    });

    test('什么都没录到', () {
      final r = analyze(synth(clickGain: 0, refGain: 0), rate);
      expect(r.failure, MicFailure.tooFew);
    });

    test('真实提前量和当前值差 450ms：超出量程，判失败，不给值', () {
      final r = analyze(synth(lateMs: 450), rate);
      expect(r.ok, isFalse, reason: '$r');
      expect(r.failure, MicFailure.outOfRange);
      expect(r.offsetMs, isNull);
    });

    // 差一个周期（600ms）分不清：按提前量范围判断两种结果是否都说得通。
    for (final (current, max, late, ok) in [
      (0, 200, 100, true), // 外放：100 或 −500，只有 100 在范围里
      (200, 500, 150, true), // 蓝牙默认 200、实际 350
      (400, 500, -400, false), // 看起来像 +200（偏差大、600 外也在范围里）→ 失败（X1）
      (100, 500, 400, false), // 看起来像 −200（−100 也在范围里）→ 失败（X1）
      (100, 500, -300, false), // 看起来像 +300（−200 也在范围里）→ 失败（X1）
      // Z1：蓝牙实际 395～500ms，粗调准了（偏差 0）或差一点（100），都要测对。
      (400, 500, 0, true),
      (420, 500, 0, true),
      (450, 500, 0, true),
      (500, 500, 0, true),
      (350, 500, 100, true),
      (-150, 500, -50, true), // 另一头：实际 −200，−200 + 600 也在范围里，偏差小取它
      (200, 200, -400, false), // 外放：实际 −200，看起来像 +200（400 超上限、−200 在范围里）→ 失败
    ]) {
      test('当前 $current、上限 $max、偏差 $late：${ok ? '能量' : '分不清，判失败'}', () {
        final r = analyze(
          synth(lateMs: late.toDouble(), seed: 5),
          rate,
          leadRange: (current, kCalibrateMinMs, max),
        );
        expect(r.ok, ok, reason: '$r');
        if (ok) {
          expect(r.offsetMs!, closeTo(late, 5));
        } else {
          expect(r.failure, MicFailure.outOfRange, reason: '$r');
        }
      });
    }

    for (final late in [360.0, 400.0, 455.0]) {
      test('差 ${late.round()}ms（量程外、贴着折叠边缘）：判失败', () {
        final r = analyze(synth(lateMs: late, seed: 3), rate);
        expect(r.ok, isFalse, reason: '$r');
        expect(
          r.failure,
          anyOf(MicFailure.outOfRange, MicFailure.unstable),
          reason: '$r',
        );
      });
    }
  });

  group('UT-03 输入延迟', () {
    test('录音整体晚 30ms（输入延迟）、晚 137ms：结果不变', () {
      for (final d in [30.0, 137.0]) {
        final r = analyze(synth(lateMs: 90, inputDelayMs: d), rate);
        expect(r.ok, isTrue, reason: '$r');
        expect(r.offsetMs!, closeTo(90, 5));
      }
    });

    test('新的提前量 = 当前 + 偏差', () {
      const r = MicResult(valid: 12, iqrMs: 3, offsetMs: 42.4);
      expect(micLeadMs(100, r), closeTo(142.4, 1e-9));
      const early = MicResult(valid: 12, iqrMs: 3, offsetMs: -30);
      expect(micLeadMs(100, early), 70);
    });
  });
}
