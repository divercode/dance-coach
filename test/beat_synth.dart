// 自动识别节拍测试用的合成音频（FEAT-04、OPT-06、OPT-09 共用）。
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dance_coach/beat/beat_detect.dart';
import 'package:dance_coach/beat/beat_grid.dart';

/// FEAT-04 自动识别节拍：用合成的"音乐"（已知 BPM 和相位）检查识别结果（AC-8）。

/// 合成一段节拍音乐。
/// - 每拍：短促的"嗒"（1.5kHz 衰减）和一点噪声；
/// - 底鼓（60Hz 衰减）：[kickEvery] 拍一次，从"1"开始；[accentOne] 时"1"上的底鼓更重；
/// - 反拍（半拍处）轻的沙锤；
/// - 全程白噪声 [noise]。
/// [segments] 可以给几段不同速度（变速歌）。
Float32List synth({
  List<(double bpm, double seconds)> segments = const [(120, 60)],
  double firstBeat = 0.25,
  int kickEvery = 2,
  bool accentOne = true,
  double noise = 0.05,
  int seed = 1,
}) {
  const rate = kDetectRate;
  final total = segments.fold(0.0, (s, e) => s + e.$2);
  final out = Float32List((total * rate).round());
  final rnd = math.Random(seed);
  for (var i = 0; i < out.length; i++) {
    out[i] = (rnd.nextDouble() * 2 - 1) * noise;
  }
  void add(
    double at,
    double freq,
    double decay,
    double gain, {
    double hiss = 0,
  }) {
    final s0 = (at * rate).round();
    final len = (0.15 * rate).round();
    for (var i = 0; i < len && s0 + i < out.length; i++) {
      if (s0 + i < 0) continue;
      final t = i / rate;
      final env = math.exp(-t * decay);
      out[s0 + i] +=
          gain *
          env *
          (math.sin(2 * math.pi * freq * t) +
              hiss * (rnd.nextDouble() * 2 - 1));
    }
  }

  var t = firstBeat;
  var segStart = 0.0;
  var beat = 0;
  for (final (bpm, secs) in segments) {
    final p = 60 / bpm;
    final end = segStart + secs;
    while (t < end) {
      add(t, 1500, 60, 0.25, hiss: 0.6);
      if (beat % kickEvery == 0) {
        final one = beat % 8 == 0;
        add(t, 60, 18, accentOne && one ? 0.9 : 0.45);
      }
      add(t + p / 2, 6000, 90, 0.06, hiss: 1);
      t += p;
      beat++;
    }
    segStart = end;
  }
  return out;
}

/// 网格的拍点和真实拍点（first + k × 一拍）差多少毫秒（取最近的一拍）。
double phaseErrorMs(BeatGrid g, double firstBeat, double bpm) {
  final p = 60 / bpm;
  // 在 30 秒处比较：网格那一拍离真实拍点多远
  final idx = g.beatIndexAt(const Duration(seconds: 30)).round();
  final t = g.beatTime(idx).inMicroseconds / 1e6;
  final k = ((t - firstBeat) / p).round();
  return (t - (firstBeat + k * p)) * 1000;
}

/// 讲解（测试报告 FEAT-04 第 4 节）：说话一样的不规则声音，每个"字"80～250ms，
/// 间隔 150～600ms，偶尔停顿 0.8～2 秒。音高 120～300Hz 带一点谐波。
Float32List speech(double seconds, {int seed = 7, double gain = 0.35}) {
  const rate = kDetectRate;
  final out = Float32List((seconds * rate).round());
  final rnd = math.Random(seed);
  for (var i = 0; i < out.length; i++) {
    out[i] = (rnd.nextDouble() * 2 - 1) * 0.01;
  }
  var t = 0.2;
  while (t < seconds) {
    final len = 0.08 + rnd.nextDouble() * 0.17;
    final f = 120 + rnd.nextDouble() * 180;
    final s0 = (t * rate).round();
    final n = (len * rate).round();
    for (var i = 0; i < n && s0 + i < out.length; i++) {
      final tt = i / rate;
      final env = math.sin(math.pi * i / n);
      out[s0 + i] +=
          gain *
          env *
          (math.sin(2 * math.pi * f * tt) +
              0.5 * math.sin(2 * math.pi * 2 * f * tt) +
              0.3 * math.sin(2 * math.pi * 3 * f * tt)) /
          1.8;
    }
    t += len + 0.15 + rnd.nextDouble() * 0.45;
    if (rnd.nextDouble() < 0.08) t += 0.8 + rnd.nextDouble() * 1.2;
  }
  return out;
}

/// 首尾拼接几段音频。
Float32List concat(List<Float32List> parts) {
  final out = Float32List(parts.fold(0, (s, p) => s + p.length));
  var o = 0;
  for (final p in parts) {
    out.setAll(o, p);
    o += p.length;
  }
  return out;
}

/// 常见的鼓点型（OPT-06 U1）。都带八分音符踩镲。
enum DrumPattern {
  /// 流行歌：底鼓 1、3 拍，军鼓 2、4 拍。
  pop,

  /// 舞曲"四踩"：每拍底鼓，军鼓 2、4 拍。
  fourOnFloor,

  /// 切分底鼓（K-pop 常见）：底鼓在 1 拍、2 拍半、3 拍半，军鼓 2、4 拍。
  syncopated,

  /// 半速感（Trap 常见）：底鼓 1 拍，军鼓 3 拍。按 140 数和按 70 数都说得通。
  halfTime,
}

/// 合成一段鼓点：底鼓 60Hz、军鼓 200Hz 加噪声、踩镲纯噪声，各自的音量可调。
/// 第一拍在 [firstBeat] 秒。
Float32List drums(
  double bpm, {
  DrumPattern pattern = DrumPattern.pop,
  double seconds = 60,
  double firstBeat = 0.4,
  double kick = 0.8,
  double snare = 0.55,
  double hat = 0.25,
  double noise = 0.02,
  int seed = 1,
}) {
  const rate = kDetectRate;
  final out = Float32List((seconds * rate).round());
  final rnd = math.Random(seed);
  for (var i = 0; i < out.length; i++) {
    out[i] = (rnd.nextDouble() * 2 - 1) * noise;
  }
  void hit(
    double at,
    double freq,
    double decay,
    double gain,
    double hiss,
    double length,
  ) {
    final s0 = (at * rate).round();
    final n = (length * rate).round();
    for (var i = 0; i < n && s0 + i < out.length; i++) {
      if (s0 + i < 0) continue;
      final t = i / rate;
      out[s0 + i] +=
          gain *
          math.exp(-t * decay) *
          ((1 - hiss) * math.sin(2 * math.pi * freq * t) +
              hiss * (rnd.nextDouble() * 2 - 1));
    }
  }

  void kickAt(double at, [double gain = 1]) =>
      hit(at, 60, 18, kick * gain, 0, 0.2);
  void snareAt(double at) => hit(at, 200, 25, snare, 0.6, 0.18);

  final p = 60 / bpm;
  for (var b = 0; firstBeat + b * p < seconds; b++) {
    final t = firstBeat + b * p;
    switch (pattern) {
      case DrumPattern.pop:
        b.isEven ? kickAt(t) : snareAt(t);
      case DrumPattern.fourOnFloor:
        kickAt(t);
        if (b.isOdd) snareAt(t);
      case DrumPattern.syncopated:
        if (b % 4 == 0) kickAt(t);
        if (b % 4 == 1) {
          snareAt(t);
          kickAt(t + p / 2, 0.8);
        }
        if (b % 4 == 2) kickAt(t + p / 2, 0.7);
        if (b % 4 == 3) snareAt(t);
      case DrumPattern.halfTime:
        if (b % 4 == 0) kickAt(t);
        if (b % 4 == 2) snareAt(t);
    }
    hit(t, 0, 70, hat, 1, 0.08);
    hit(t + p / 2, 0, 70, hat, 1, 0.08);
  }
  return out;
}
