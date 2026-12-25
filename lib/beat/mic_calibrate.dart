// FEAT-05：麦克风自动校准声音提前量。
//
// 校准页的参考声（视频播放器放的"笃"，代表拍子真正在的地方）照常放；节拍器按当前提前量
// 在每拍之后 [kMicClickOffset] 处发"嗒"，同时用麦克风录音。在录音里找出两种声音的起音，
// 看"嗒"比"笃 + [kMicClickOffset]"晚了多少，提前量加上这么多就对齐了。
//
// 两路声音经过同一个麦克风、在同一段录音里比较，录音的输入延迟和开始录音的时刻都抵消了，
// 不用量输入延迟（需求 2.2 的评估见需求文档第 5 节）。量的正是"听两声对齐"用耳朵比的东西。
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'calibrate.dart';

/// 自动校准放多少下"嗒"。
const int kMicClicks = 16;

/// 去掉前几下（刚开始发声、刚开始录音时不稳）。
const int kMicSkip = 4;

/// 有效的至少要这么多下。
const int kMicMinValid = 8;

/// 偏差的四分位距超过这么多（毫秒）就算不稳。
const double kMicMaxIqrMs = 15;

/// "嗒"排在每拍之后多久。两声错开才分得清；不放在半拍（300ms），放在 200ms：
/// 实际延迟通常比当前提前量大（还没校准过），能量的范围往"晚"那边多留一些。
const int kMicClickOffsetMs = 200;
const Duration kMicClickOffset = Duration(milliseconds: kMicClickOffsetMs);

/// 两个起音至少隔这么久才算两下（更近的当作同一下的回声）。
const double _minGapMs = 60;

/// 能量的范围：相对当前提前量，最多早 [kMicMinOffsetMs]、晚 [kMicMaxOffsetMs]。
/// 超出时"嗒"会和前后的"笃"挨得太近，分不开。
const int kMicMinOffsetMs = -140;
const int kMicMaxOffsetMs = 340;

/// 量出的偏差不超过这么多时，差一个周期的另一种解释即使也在范围里，也取偏差小的（FEAT-05 Z1）。
const int kMicTrustMs = 150;

/// 自动校准录多久：16 下"嗒"再加一点余量（约 10 秒）。
Duration get kMicRecordFor =>
    kReferencePeriod * kMicClicks + const Duration(milliseconds: 300);

/// 录音里找到的一下声音。
class MicHit {
  const MicHit(this.ms, this.high, [this.highAround = 0]);

  /// 起音时刻（毫秒，从录音开头算）。
  final double ms;

  /// 高频（1kHz 以上）能量占的比例：节拍器的"嗒"高，参考声的"笃"低。
  final double high;

  /// 起音前 [_aroundBeforeMs]、后 [_aroundAfterMs] 毫秒里高频能量占的比例。"嗒"和参考声挨得太近
  /// （偏差超出量程）、被当成同一下时，"笃"的这个值会明显变高（量程保护）。
  final double highAround;

  @override
  String toString() =>
      'MicHit(${ms.toStringAsFixed(1)}, ${high.toStringAsFixed(2)})';
}

/// 失败的原因。
enum MicFailure {
  /// 录到的声音太少（太小声、耳机里的声音麦克风听不到）。
  tooFew,

  /// 偏差忽大忽小（环境太吵）。
  unstable,

  /// 偏差超出量程（[kMicMinOffsetMs]～[kMicMaxOffsetMs]）：现在的提前量差得太多，"嗒"可能
  /// 配到了相邻那一下参考声，量出来的值不可信。先用"听两声对齐"粗调再自动校准。
  outOfRange,
}

/// 一次自动校准的分析结果。
class MicResult {
  const MicResult({
    required this.valid,
    required this.iqrMs,
    this.offsetMs,
    this.failure,
    this.hits = const [],
  });

  /// "嗒"比应在的位置晚多少毫秒（中位数，负数是早）；失败时为 null。提前量要加上它。
  final double? offsetMs;

  /// 有效的"嗒"有几下（去掉前 [kMicSkip] 下以后）。
  final int valid;

  /// 偏差的四分位距（毫秒）。
  final double iqrMs;

  final MicFailure? failure;

  /// 找到的所有声音（调试、写日志用）。
  final List<MicHit> hits;

  bool get ok => failure == null && offsetMs != null;

  @override
  String toString() =>
      'MicResult(offset=${offsetMs?.toStringAsFixed(1)}ms valid=$valid '
      'iqr=${iqrMs.toStringAsFixed(1)}ms failure=${failure?.name} hits=${hits.length})';
}

/// 用当前提前量 [leadMs] 自动校准时量到 [r]：新的提前量（还没按步长取整、没限制范围）。
/// "嗒"晚了就要多提前。
double micLeadMs(int leadMs, MicResult r) => leadMs + (r.offsetMs ?? 0);

// ---------------------------------------------------------------- 滤波

/// 二阶滤波器（RBJ 公式）。
class _Biquad {
  _Biquad(this.b0, this.b1, this.b2, this.a1, this.a2);

  factory _Biquad.highPass(double f, int rate, {double q = 0.707}) {
    final w = 2 * math.pi * f / rate;
    final alpha = math.sin(w) / (2 * q);
    final c = math.cos(w);
    final a0 = 1 + alpha;
    return _Biquad(
      (1 + c) / 2 / a0,
      -(1 + c) / a0,
      (1 + c) / 2 / a0,
      -2 * c / a0,
      (1 - alpha) / a0,
    );
  }

  factory _Biquad.lowPass(double f, int rate, {double q = 0.707}) {
    final w = 2 * math.pi * f / rate;
    final alpha = math.sin(w) / (2 * q);
    final c = math.cos(w);
    final a0 = 1 + alpha;
    return _Biquad(
      (1 - c) / 2 / a0,
      (1 - c) / a0,
      (1 - c) / 2 / a0,
      -2 * c / a0,
      (1 - alpha) / a0,
    );
  }

  final double b0, b1, b2, a1, a2;

  Float64List run(Float64List x) {
    final y = Float64List(x.length);
    var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0;
    for (var i = 0; i < x.length; i++) {
      final v = b0 * x[i] + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2;
      x2 = x1;
      x1 = x[i];
      y2 = y1;
      y1 = v;
      y[i] = v;
    }
    return y;
  }
}

/// 每毫秒一个值的均方根，按前后各 2 毫秒平滑（高频的声音在 1 毫秒里只有一两个周期，起伏大）。
Float64List _envelope(Float64List x, int block) {
  final n = x.length ~/ block;
  final p = Float64List(n);
  for (var b = 0; b < n; b++) {
    var s = 0.0;
    for (var i = b * block; i < (b + 1) * block; i++) {
      s += x[i] * x[i];
    }
    p[b] = s / block;
  }
  final e = Float64List(n);
  for (var b = 0; b < n; b++) {
    var s = 0.0, c = 0;
    for (var j = math.max(0, b - 2); j <= math.min(n - 1, b + 2); j++) {
      s += p[j];
      c++;
    }
    e[b] = math.sqrt(s / c);
  }
  return e;
}

/// [MicHit.highAround] 的窗口：起音前后各多少毫秒（比合并两下的 [_minGapMs] 宽）。
const double _aroundBeforeMs = 80;
const double _aroundAfterMs = 120;

/// 参考声那一团的 [MicHit.highAround] 中位数超过它，就是"嗒"被盖在参考声里了。
/// 纯参考声约 0.03，"嗒"挨着参考声时 0.1 以上。
const double _mergedHigh = 0.08;

/// 判断"涨起来"时往回比的毫秒数。
const int _rise = 5;

double _quantile(List<double> sorted, double q) {
  if (sorted.isEmpty) return 0;
  final x = q * (sorted.length - 1);
  final i = x.floor();
  final f = x - i;
  if (i + 1 >= sorted.length) return sorted.last;
  return sorted[i] + (sorted[i + 1] - sorted[i]) * f;
}

// ---------------------------------------------------------------- 找声音

/// 在录音里找每一下声音的起音。[pcm] 是单声道 −1～1，[rate] 采样率。
///
/// 每毫秒算一次能量（先滤掉 200Hz 以下的低频噪声），比噪声底大很多的局部最大值算一下；
/// 起音取能量从峰值往回第一次低于峰值 30% 的位置（插值到小于 1 毫秒）。
List<MicHit> findMicHits(Float32List pcm, int rate) {
  final block = math.max(1, rate ~/ 1000);
  final raw = Float64List(pcm.length);
  for (var i = 0; i < pcm.length; i++) {
    raw[i] = pcm[i];
  }
  final x = _Biquad.highPass(200, rate).run(raw);
  final e = _envelope(x, block);
  if (e.isEmpty) return const [];
  // 高频（1kHz 以上）、低频（1kHz 以下）的能量，用来分"嗒"和"笃"。
  final hi = _Biquad.highPass(
    1000,
    rate,
  ).run(_Biquad.highPass(1000, rate).run(x));
  final lo = _Biquad.lowPass(
    1000,
    rate,
  ).run(_Biquad.lowPass(1000, rate).run(x));

  final sorted = List<double>.of(e)..sort();
  final floor = _quantile(sorted, 0.2);
  final top = sorted.last;
  final thr = math.max(floor * 3, top * 0.08);
  if (top <= 0 || thr <= 0) return const [];

  final gap = _minGapMs.round();
  final hits = <MicHit>[];
  var lastPeak = -1000;
  // 一下声音从"能量在 5 毫秒里涨了一倍以上、超过门限"开始（余音只会往下走）。
  var b = _rise;
  while (b < e.length) {
    if (e[b] < thr || e[b] < 2 * e[b - _rise]) {
      b++;
      continue;
    }
    // 这一下的峰：往后 gap 毫秒里最大的。
    var p = b;
    for (var j = b; j < math.min(e.length, b + gap); j++) {
      if (e[j] > e[p]) p = j;
    }
    final peak = e[p];
    final level = peak * 0.3;
    var o = p;
    while (o > 0 &&
        o > b - 2 * _rise &&
        o > lastPeak + 20 &&
        e[o - 1] >= level) {
      o--;
    }
    // e[o-1] < level <= e[o]：插值到 level 的位置（块的中点算块的时刻）。
    double ms;
    if (o == 0) {
      ms = 0.5;
    } else {
      final a = e[o - 1], c = e[o];
      final f = c > a ? ((level - a) / (c - a)).clamp(0.0, 1.0) : 1.0;
      ms = o - 1 + f + 0.5;
    }
    // 起音后 30ms 里高低频的能量。
    final s0 = (ms * rate / 1000).floor().clamp(0, x.length);
    final s1 = math.min(x.length, s0 + rate * 30 ~/ 1000);
    var eh = 0.0, el = 0.0;
    for (var i = s0; i < s1; i++) {
      eh += hi[i] * hi[i];
      el += lo[i] * lo[i];
    }
    // 前后宽一点的窗口里高频的比例（量程保护：被"笃"盖住的"嗒"）。
    final w0 = ((ms - _aroundBeforeMs) * rate / 1000).floor().clamp(
      0,
      x.length,
    );
    final w1 = ((ms + _aroundAfterMs) * rate / 1000).floor().clamp(0, x.length);
    var wh = 0.0, wl = 0.0;
    for (var i = w0; i < w1; i++) {
      wh += hi[i] * hi[i];
      wl += lo[i] * lo[i];
    }
    hits.add(
      MicHit(
        ms,
        eh + el > 0 ? eh / (eh + el) : 0,
        wh + wl > 0 ? wh / (wh + wl) : 0,
      ),
    );
    lastPeak = p;
    // 这一下的余音里不再找：至少隔 gap 毫秒。
    b = math.max(p + 1, o + gap);
  }
  return hits;
}

// ---------------------------------------------------------------- 分析

/// 分析一次自动校准的录音：参考声每 [period] 一下，"嗒"排在每下之后 [clickOffset]。
///
/// [leadRange]（当前提前量, 下限, 上限，必填）：再做一层量程保护。参考声、"嗒"都按周期重复，
/// 偏差差整整一个周期（600ms）在录音里看起来一样；量出的偏差 ± 一个周期算出来的提前量也在
/// 范围里时分不清是哪一个：偏差不超过 [kMicTrustMs] 时取偏差小的（当前值粗调过、或者是系统给的
/// 默认值，差得少的可信得多，FEAT-05 Z1），更大时判失败（[MicFailure.outOfRange]）。
MicResult analyzeMicRecording(
  Float32List pcm,
  int rate, {
  Duration period = kReferencePeriod,
  Duration clickOffset = kMicClickOffset,
  required (int, int, int) leadRange,
}) => analyzeMicHits(
  findMicHits(pcm, rate),
  period: period,
  clickOffset: clickOffset,
  leadRange: leadRange,
);

/// 按找到的声音算偏差（见 [analyzeMicRecording]）。
MicResult analyzeMicHits(
  List<MicHit> hits, {
  Duration period = kReferencePeriod,
  Duration clickOffset = kMicClickOffset,
  required (int, int, int) leadRange,
}) {
  final p = period.inMicroseconds / 1000;
  MicResult fail(MicFailure f, {int valid = 0, double iqr = 0}) =>
      MicResult(valid: valid, iqrMs: iqr, failure: f, hits: hits);
  if (hits.length < 6) return fail(MicFailure.tooFew);

  // 按拍子周期折叠：参考声、"嗒"各自聚成一团。
  double phase(double t) => t - p * (t / p).floor();
  double dist(double a, double b) {
    final d = (a - b).abs() % p;
    return math.min(d, p - d);
  }

  const width = 30.0;
  List<int> densest(Iterable<int> pool) {
    var best = <int>[];
    for (final i in pool) {
      final c = phase(hits[i].ms);
      final members = [
        for (final j in pool)
          if (dist(phase(hits[j].ms), c) <= width) j,
      ];
      if (members.length > best.length) best = members;
    }
    return best;
  }

  final all = [for (var i = 0; i < hits.length; i++) i];
  final a = densest(all);
  final b = densest([
    for (final i in all)
      if (!a.contains(i)) i,
  ]);
  if (a.length < 3 || b.length < 3) {
    // 只聚出参考声一团、但它周围高频很多："嗒"贴着参考声（偏差超出量程），被当成了同一下。
    final around = [for (final i in a) hits[i].highAround]..sort();
    if (a.length >= kMicMinValid && _quantile(around, 0.5) > _mergedHigh) {
      return fail(MicFailure.outOfRange);
    }
    return fail(MicFailure.tooFew);
  }
  double meanHigh(List<int> g) =>
      g.map((i) => hits[i].high).reduce((x, y) => x + y) / g.length;
  final refIdx = meanHigh(a) <= meanHigh(b) ? a : b;
  final clickIdx = identical(refIdx, a) ? b : a;

  // 参考声的直线：第 k 下在 t0 + k × 周期（按实际周期拟合，录音采样率略有偏差也不怕）。
  final refs = [for (final i in refIdx) hits[i].ms]..sort();
  final t0 = refs.first;
  final ks = [for (final t in refs) ((t - t0) / p).round().toDouble()];
  final n = refs.length;
  final mk = ks.reduce((x, y) => x + y) / n;
  final mt = refs.reduce((x, y) => x + y) / n;
  var sxx = 0.0, sxy = 0.0;
  for (var i = 0; i < n; i++) {
    sxx += (ks[i] - mk) * (ks[i] - mk);
    sxy += (ks[i] - mk) * (refs[i] - mt);
  }
  final slope = sxx > 0 ? sxy / sxx : p;
  final base = mt - slope * mk;

  // 每下"嗒"离它前面那下参考声 + clickOffset 差多少。
  final off = clickOffset.inMicroseconds / 1000;
  final clicks = [for (final i in clickIdx) hits[i].ms]..sort();
  final devs = <double>[];
  for (final t in clicks.skip(kMicSkip)) {
    // 偏差落在 [kMicMinOffsetMs, kMicMinOffsetMs + 周期) 里（"晚"那边留得多）。
    final k = ((t - base - off - kMicMinOffsetMs) / slope).floor();
    devs.add(t - (base + slope * k) - off);
  }
  if (devs.length < kMicMinValid) {
    return fail(MicFailure.tooFew, valid: devs.length);
  }
  final sorted = List<double>.of(devs)..sort();
  final iqr = _quantile(sorted, 0.75) - _quantile(sorted, 0.25);
  if (iqr > kMicMaxIqrMs) {
    return fail(MicFailure.unstable, valid: devs.length, iqr: iqr);
  }
  // 量程保护：折叠窗口比量程宽（周期 600ms，窗口 −140～+460），落在 +340 以外的、或者
  // 一半以上的"嗒"不在量程里（贴着边缘、配到了相邻那一下参考声），都判失败，不给值。
  final median = _quantile(sorted, 0.5);
  const tol = 5.0; // 抖动余量
  final inRange = devs
      .where((d) => d >= kMicMinOffsetMs - tol && d <= kMicMaxOffsetMs + tol)
      .length;
  if (median < kMicMinOffsetMs - tol ||
      median > kMicMaxOffsetMs + tol ||
      inRange * 2 < devs.length) {
    return fail(MicFailure.outOfRange, valid: devs.length, iqr: iqr);
  }
  // 差一个周期也说得通：偏差小时取偏差小的（Z1：蓝牙范围 700ms 比周期宽，实际 395～500ms 时
  // "实际 − 600" 也在范围里，原来每次都判失败，粗调准了也一样），偏差大时分不清，判失败。
  final (current, lo, hi) = leadRange;
  if (median.abs() > kMicTrustMs) {
    for (final shift in [-p, p]) {
      final other = current + median + shift;
      if (other >= lo - tol && other <= hi + tol) {
        return fail(MicFailure.outOfRange, valid: devs.length, iqr: iqr);
      }
    }
  }
  return MicResult(
    offsetMs: median,
    valid: devs.length,
    iqrMs: iqr,
    hits: hits,
  );
}

// ---------------------------------------------------------------- 录音

/// 录音权限。
enum MicPermission {
  granted,

  /// 用户拒绝了（下次还能再问）。
  denied,

  /// 用户选了"不再询问"，只能去系统设置里打开。
  blocked,
}

/// 一段录音：16 位单声道转成 −1～1。
typedef MicRecording = ({Float32List pcm, int rate});

/// 录音。界面里是原生端的 AudioRecord，测试里是假的。录音只在内存里，分析完就丢掉。
abstract class MicPort {
  /// 有没有录音权限，没有就向用户申请。
  Future<MicPermission> permission();

  /// 开始录音。
  Future<void> start();

  /// 停下，返回录到的声音。
  Future<MicRecording> stop();
}

/// 原生端的录音（`MicRecorder.kt`）。
class NativeMicPort implements MicPort {
  NativeMicPort([MethodChannel? channel])
    : _ch = channel ?? const MethodChannel('dance_coach/native');

  final MethodChannel _ch;

  @override
  Future<MicPermission> permission() async {
    final r = await _ch.invokeMethod<String>('micPermission');
    return switch (r) {
      'granted' => MicPermission.granted,
      'blocked' => MicPermission.blocked,
      _ => MicPermission.denied,
    };
  }

  @override
  Future<void> start() => _ch.invokeMethod<void>('micStart');

  @override
  Future<MicRecording> stop() async {
    final r = await _ch.invokeMapMethod<String, Object?>('micStop');
    final bytes = r?['pcm'] as Uint8List? ?? Uint8List(0);
    final rate = (r?['rate'] as num?)?.toInt() ?? 44100;
    final d = ByteData.sublistView(bytes);
    final n = bytes.length ~/ 2;
    final pcm = Float32List(n);
    for (var i = 0; i < n; i++) {
      pcm[i] = d.getInt16(i * 2, Endian.little) / 32768;
    }
    return (pcm: pcm, rate: rate);
  }
}
