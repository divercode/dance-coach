// FEAT-04 自动识别节拍（手机本地）。纯计算，不依赖界面和平台，在 isolate 里跑。
//
// 输入：单声道 PCM（[kDetectRate] Hz）。输出：固定速度的节拍网格（BPM、起拍点"1"、8 拍一组）
// 和可信度。步骤：
// 1. 起音强度：512 点 FFT、每 128 点一帧（约 11.6ms），对数幅度谱的正向变化量之和；
//    另算一份只看 200Hz 以下的（低音、底鼓），用来猜"1"；再按四个频段各算一份，用来定速度；
// 2. 周期：四个频段的自相关，把一个周期和它的 2 倍、4 倍、8 倍合在一起打分，
//    先只定"周期家族"，不管是 60、120 还是 240（OPT-06 U1）；
// 3. 细格：按半拍的间隔做动态规划（Ellis 2007），沿起音强度找一串间隔接近半拍的点；
// 4. 固定速度的网格：对这些点做稳健的直线拟合（时刻 = 起点 + 序号 × 间隔），得到精确的速度和相位；
//    前后两半分别拟合，速度差太多就是中途变速；
// 5. 拍子层级和正拍：家族里 60～200 BPM 的每一层、每个可能的正拍位置都是候选，
//    按速度先验和节奏特征打分，取最高的（OPT-06 U1）；
// 6. "1"：8 个可能的位置里，低音起音平均最强的那个；
// 7. 可信度：拍点上的起音强度比平均高多少、细格的点落在直线上的比例、前后两半是否一致、
//    最高分的候选比第二名高多少。
import 'dart:math' as math;
import 'dart:typed_data';

import 'beat_grid.dart';

/// 识别用的采样率。原生端解码后降到这个采样率交给 Dart。
const int kDetectRate = 11025;

/// 最多分析多少秒（需求 2.5：长视频只分析前 5 分钟）。
const int kDetectMaxSeconds = 300;

/// 太短的音频不识别。
const int kDetectMinSeconds = 10;

/// 短于这个长度时不比较前后两半的速度（拍子太少），可信度最多"中"。
const int kHalvesMinSeconds = 40;

/// 有音乐的区间合计不到这么多秒：判为几乎没有音乐（OPT-09）。
const int kMusicMinSeconds = 20;

const int _fftSize = 512;
const int _hop = 128;

/// 每秒多少帧起音强度。
const double kOnsetFrameRate = kDetectRate / _hop;

/// 起音强度的峰比真正的起音早一点：窗口（46ms）刚碰到起音时，对数压缩后的变化量就最大了。
/// 在已知节拍的合成音频上测得早 5～9ms（电脑上，5 种起音、3 种速度），
/// 模拟器上 AAC 编码后的 mp4 早 12ms（AAC 的前回声让起音更早），取 8ms 补回来（OPT-06 AC-1）。
const int kOnsetLagUs = 8000;

enum DetectConfidence { high, medium, low }

/// 没识别出来的原因（可信度低时）。
enum DetectProblem {
  /// 太短或几乎没声音。
  silent,

  /// 找不到稳定的节拍（没有音乐、节奏太弱）。
  noBeat,

  /// 前后两段速度不一样。
  tempoChange,
}

class BeatDetection {
  const BeatDetection({
    required this.confidence,
    this.grid,
    this.problem,
    this.downbeatSure = false,
    this.stats = const {},
  });

  /// 可信度高、中时有网格；低时为 null。
  final BeatGrid? grid;
  final DetectConfidence confidence;
  final DetectProblem? problem;

  /// "1"猜得有把握（最强和第二强的位置差得明显）。
  final bool downbeatSure;

  /// 调试和测试集记录用的数值。
  final Map<String, double> stats;

  bool get ok => grid != null;

  @override
  String toString() =>
      'BeatDetection(${confidence.name}, ${grid?.bpm.toStringAsFixed(2)} BPM, '
      'downbeat ${grid?.downbeat.inMilliseconds}ms, $problem, $stats)';
}

// ---------------------------------------------------------------- 1. 起音强度

/// 定速度用的四个频段的上限（Hz，OPT-06 U1）：底鼓和贝斯、军鼓的鼓身、人声和弦、
/// 踩镲和军鼓的沙声。
const List<double> kBandEdges = [120, 400, 1500, 5500];

/// 起音强度，每帧一个值。
class OnsetEnvelope {
  OnsetEnvelope(this.full, this.low, this.bands);

  /// 全频段和 200Hz 以下，减去了局部平均、归一化到标准差 1。
  final Float64List full;
  final Float64List low;

  /// [kBandEdges] 四个频段各自的起音。幅度只开方、不取对数：对数会把轻的踩镲抬得和底鼓、
  /// 军鼓差不多，分不出哪些是正拍。没有减局部平均。
  final List<Float64List> bands;

  int get length => full.length;
}

/// 原地 FFT（基 2）。[re]、[im] 长度相同，是 2 的幂。
void fft(Float64List re, Float64List im) {
  final n = re.length;
  for (var i = 1, j = 0; i < n; i++) {
    var bit = n >> 1;
    for (; j & bit != 0; bit >>= 1) {
      j ^= bit;
    }
    j ^= bit;
    if (i < j) {
      final tr = re[i];
      re[i] = re[j];
      re[j] = tr;
      final ti = im[i];
      im[i] = im[j];
      im[j] = ti;
    }
  }
  for (var len = 2; len <= n; len <<= 1) {
    final ang = -2 * math.pi / len;
    final wr = math.cos(ang);
    final wi = math.sin(ang);
    final half = len >> 1;
    for (var i = 0; i < n; i += len) {
      var cr = 1.0;
      var ci = 0.0;
      for (var k = 0; k < half; k++) {
        final a = i + k;
        final b = a + half;
        final xr = re[b] * cr - im[b] * ci;
        final xi = re[b] * ci + im[b] * cr;
        re[b] = re[a] - xr;
        im[b] = im[a] - xi;
        re[a] += xr;
        im[a] += xi;
        final nr = cr * wr - ci * wi;
        ci = cr * wi + ci * wr;
        cr = nr;
      }
    }
  }
}

/// 起音强度：对数幅度谱逐帧的正向变化量。低频段只算 200Hz 以下。
OnsetEnvelope onsetEnvelope(Float32List pcm) {
  final frames = pcm.length < _fftSize
      ? 0
      : (pcm.length - _fftSize) ~/ _hop + 1;
  final full = Float64List(frames);
  final low = Float64List(frames);
  final bands = [for (final _ in kBandEdges) Float64List(frames)];
  if (frames == 0) return OnsetEnvelope(full, low, bands);
  final window = Float64List(_fftSize);
  for (var i = 0; i < _fftSize; i++) {
    window[i] = 0.5 - 0.5 * math.cos(2 * math.pi * i / _fftSize);
  }
  const bins = _fftSize ~/ 2;
  final lowBins = (200 * _fftSize / kDetectRate).ceil();
  // 每个频率格属于哪个频段（超出最后一个上限的不算）。
  final bandOf = Int32List(bins)..fillRange(0, bins, -1);
  for (var b = kBandEdges.length - 1; b >= 0; b--) {
    final end = (kBandEdges[b] * _fftSize / kDetectRate).round();
    bandOf.fillRange(0, math.min(end, bins), b);
  }
  var prev = Float64List(bins);
  var cur = Float64List(bins);
  var prevRoot = Float64List(bins);
  var curRoot = Float64List(bins);
  final re = Float64List(_fftSize);
  final im = Float64List(_fftSize);
  for (var f = 0; f < frames; f++) {
    final start = f * _hop;
    for (var i = 0; i < _fftSize; i++) {
      re[i] = pcm[start + i] * window[i];
      im[i] = 0;
    }
    fft(re, im);
    var sum = 0.0;
    var sumLow = 0.0;
    for (var k = 1; k < bins; k++) {
      final mag = math.sqrt(re[k] * re[k] + im[k] * im[k]);
      // 对数压缩：响的和轻的乐器都能贡献起音。
      final m = math.log(1 + 100 * mag);
      cur[k] = m;
      final d = m - prev[k];
      if (d > 0) {
        sum += d;
        if (k <= lowBins) sumLow += d;
      }
      final root = math.sqrt(mag);
      curRoot[k] = root;
      final dRoot = root - prevRoot[k];
      if (dRoot > 0 && f > 0 && bandOf[k] >= 0) bands[bandOf[k]][f] += dRoot;
    }
    if (f > 0) {
      full[f] = sum;
      low[f] = sumLow;
    }
    (prev, cur) = (cur, prev);
    (prevRoot, curRoot) = (curRoot, prevRoot);
  }
  return OnsetEnvelope(_novelty(full), _novelty(low), bands);
}

/// 减去局部平均（约 0.5 秒），只留正的部分，再归一化到标准差 1。
Float64List _novelty(Float64List x) {
  final n = x.length;
  final out = Float64List(n);
  const half = 22;
  final prefix = Float64List(n + 1);
  for (var i = 0; i < n; i++) {
    prefix[i + 1] = prefix[i] + x[i];
  }
  for (var i = 0; i < n; i++) {
    final a = math.max(0, i - half);
    final b = math.min(n, i + half + 1);
    final mean = (prefix[b] - prefix[a]) / (b - a);
    final v = x[i] - mean;
    out[i] = v > 0 ? v : 0;
  }
  var s = 0.0;
  for (final v in out) {
    s += v * v;
  }
  final sd = n == 0 ? 0.0 : math.sqrt(s / n);
  if (sd > 0) {
    for (var i = 0; i < n; i++) {
      out[i] /= sd;
    }
  }
  return out;
}

// ---------------------------------------------------------------- 2. 周期家族

/// 周期家族：一个周期和它的 2 倍、4 倍……合在一起（60、120、240 BPM 是同一个家族）。
/// [seconds] 是落在 [kFamilyMinSeconds]～2 倍之间的那个周期；[score] 是这个周期和它的 2、4、8 倍
/// 四个间隔上归一化自相关的平均（1 是完全重复）；[lead] 是比第二名的家族高多少。
typedef TempoFamily = ({double seconds, double score, double lead});

/// 家族里最短的周期。四个间隔合起来是 0.35～5.6 秒，盖住 1～8 拍。
const double kFamilyMinSeconds = 0.35;
const int _familyLags = 4;

/// 找得分最高的周期家族（OPT-06 U1）。太短或没有起伏时返回 null。
///
/// 以前直接在 60～200 BPM 里找自相关最高的速度，90 会测成 60、105 会测成 70：
/// 八分踩镲让 3 个八分音符的间隔也很强。现在：
/// - 一个家族要在 1、2、4、8 倍的间隔上都强才得高分，差 3:2 的周期只有一部分间隔对得上；
/// - [bands] 四个频段各算各的自相关再平均，踩镲再响也只占四分之一，底鼓、军鼓说了算。
///
/// [mask] 不为 null 时只用有音乐的帧。
TempoFamily? findTempoFamily(List<Float64List> bands, {Uint8List? mask}) {
  final maxLag =
      (kFamilyMinSeconds * (1 << _familyLags) * kOnsetFrameRate).ceil() + 2;
  final r = Float64List(maxLag + 1);
  for (final band in bands) {
    final a = _autocorrelation(_smooth(band), maxLag, mask);
    if (a == null) continue;
    for (var lag = 0; lag <= maxLag; lag++) {
      r[lag] += a[lag] / bands.length;
    }
  }
  if (r[0] <= 0) return null;
  double scoreOf(double seconds) {
    // 细调时可能越过范围的两头：折回同一个范围再算，不然同一个家族会算出两种分数。
    var p = seconds;
    if (p >= 2 * kFamilyMinSeconds) p /= 2;
    if (p < kFamilyMinSeconds) p *= 2;
    var s = 0.0;
    for (var i = 0; i < _familyLags; i++) {
      s += _at(r, p * (1 << i) * kOnsetFrameRate);
    }
    return s / _familyLags;
  }

  // 周期从 0.35 秒到 0.7 秒每 0.3% 算一次。首尾是同一个家族，按环形找峰，再细调。
  const step = 1.003;
  final grid = <double>[];
  for (var p = kFamilyMinSeconds; p < 2 * kFamilyMinSeconds; p *= step) {
    grid.add(p);
  }
  final scores = [for (final p in grid) scoreOf(p)];
  final n = grid.length;
  final peaks = <(double seconds, double score)>[];
  for (var i = 0; i < n; i++) {
    if (scores[i] < scores[(i + 1) % n] ||
        scores[i] <= scores[(i + n - 1) % n]) {
      continue;
    }
    var best = (grid[i], scores[i]);
    for (var p = grid[i] / step; p <= grid[i] * step; p *= 1.0005) {
      final s = scoreOf(p);
      if (s > best.$2) best = (p, s);
    }
    peaks.add(best);
  }
  if (peaks.isEmpty) return null;
  peaks.sort((a, b) => b.$2.compareTo(a.$2));
  final (seconds, score) = peaks.first;
  final second = peaks
      .skip(1)
      .where((p) => !sameFamily(p.$1, seconds))
      .firstOrNull;
  return (
    seconds: seconds,
    score: score,
    lead: second == null ? score : score - second.$2,
  );
}

/// 两个周期是不是同一个家族（相差 2 倍、一半都算，允许 3% 误差）。
bool sameFamily(double a, double b) {
  final octaves = math.log(a / b) / math.ln2;
  return (math.pow(2, octaves - octaves.round()) - 1).abs() <= 0.03;
}

/// 高斯平滑（标准差 1.5 帧，约 17ms）：真人演奏的起音前后差一两帧，自相关也对得上。
Float64List _smooth(Float64List o) {
  const sigma = 1.5;
  const radius = 5;
  final kernel = [
    for (var i = -radius; i <= radius; i++)
      math.exp(-0.5 * i * i / (sigma * sigma)),
  ];
  final total = kernel.reduce((a, b) => a + b);
  final out = Float64List(o.length);
  for (var i = 0; i < o.length; i++) {
    var s = 0.0;
    for (var j = -radius; j <= radius; j++) {
      final k = i + j;
      if (k >= 0 && k < o.length) s += o[k] * kernel[j + radius];
    }
    out[i] = s / total;
  }
  return out;
}

/// 归一化的自相关（减去平均，间隔 0 是 1）。[mask] 去掉的帧当作平均值。没有起伏时返回 null。
Float64List? _autocorrelation(Float64List o, int maxLag, Uint8List? mask) {
  final n = o.length;
  if (n <= maxLag) return null;
  var mean = 0.0;
  var count = 0;
  for (var i = 0; i < n; i++) {
    if (mask != null && mask[i] == 0) continue;
    mean += o[i];
    count++;
  }
  if (count == 0) return null;
  mean /= count;
  final d = Float64List(n);
  for (var i = 0; i < n; i++) {
    if (mask == null || mask[i] == 1) d[i] = o[i] - mean;
  }
  final r = Float64List(maxLag + 1);
  for (var lag = 0; lag <= maxLag; lag++) {
    var s = 0.0;
    for (var i = 0; i + lag < n; i++) {
      s += d[i] * d[i + lag];
    }
    r[lag] = s / (n - lag);
  }
  if (r[0] <= 0) return null;
  for (var lag = maxLag; lag >= 0; lag--) {
    r[lag] /= r[0];
  }
  return r;
}

// ---------------------------------------------------------------- 3. 细格（动态规划）

/// 动态规划找等间隔的起音（帧序号）。[period] 是间隔多少帧，[tightness] 越大越不许偏离这个间隔。
List<int> trackBeats(Float64List o, double period, {double tightness = 100}) {
  final n = o.length;
  if (n == 0) return const [];
  final score = Float64List(n);
  final back = Int32List(n)..fillRange(0, n, -1);
  final lo = (period / 2).round();
  final hi = (period * 2).round();
  for (var t = 0; t < n; t++) {
    var best = 0.0;
    var arg = -1;
    for (var tau = t - hi; tau <= t - lo; tau++) {
      if (tau < 0) continue;
      final r = math.log((t - tau) / period);
      final s = score[tau] - tightness * r * r;
      if (arg < 0 || s > best) {
        best = s;
        arg = tau;
      }
    }
    score[t] = o[t] + (arg >= 0 && best > 0 ? best : 0);
    back[t] = arg >= 0 && best > 0 ? arg : -1;
  }
  // 从最后一个间隔附近得分最高的地方往回找。
  var end = n - 1;
  var top = -double.infinity;
  for (var t = math.max(0, n - hi); t < n; t++) {
    if (score[t] > top) {
      top = score[t];
      end = t;
    }
  }
  final beats = <int>[];
  for (var t = end; t >= 0; t = back[t]) {
    beats.add(t);
    if (back[t] < 0) break;
  }
  return beats.reversed.toList();
}

// ---------------------------------------------------------------- 4. 固定速度的网格

/// 直线拟合结果：第 i 拍在 phase + i × period 帧。
typedef LineFit = ({
  double period,
  double phase,
  double inliers,
  double madFrames,
});

/// 把拍点编号（按间隔四舍五入成第几拍），再做稳健直线拟合：先最小二乘，
/// 去掉离直线超过 1/6 拍的点再拟合一次。
LineFit? fitGrid(List<int> beats, double period) {
  if (beats.length < 8) return null;
  final idx = <double>[];
  final t = <double>[];
  var k = 0;
  idx.add(0);
  t.add(beats.first.toDouble());
  for (var i = 1; i < beats.length; i++) {
    k += math.max(1, ((beats[i] - beats[i - 1]) / period).round());
    idx.add(k.toDouble());
    t.add(beats[i].toDouble());
  }
  ({double a, double b})? ls(List<int> use) {
    if (use.length < 4) return null;
    var sx = 0.0, sy = 0.0, sxx = 0.0, sxy = 0.0;
    for (final i in use) {
      sx += idx[i];
      sy += t[i];
      sxx += idx[i] * idx[i];
      sxy += idx[i] * t[i];
    }
    final n = use.length;
    final d = n * sxx - sx * sx;
    if (d == 0) return null;
    final b = (n * sxy - sx * sy) / d;
    return (a: (sy - b * sx) / n, b: b);
  }

  var use = List<int>.generate(idx.length, (i) => i);
  var line = ls(use);
  for (var round = 0; round < 3 && line != null; round++) {
    final l = line;
    final keep = [
      for (final i in use)
        if ((t[i] - (l.a + l.b * idx[i])).abs() <= l.b / 6) i,
    ];
    if (keep.length == use.length) break;
    use = keep;
    line = ls(use);
  }
  if (line == null) return null;
  final l = line;
  final res = [for (final i in use) (t[i] - (l.a + l.b * idx[i])).abs()]
    ..sort();
  return (
    period: l.b,
    phase: l.a,
    inliers: use.length / idx.length,
    madFrames: res.isEmpty ? 0 : res[res.length ~/ 2],
  );
}

/// 起音强度在小数帧位置的值（线性插值）。
double _at(Float64List o, double x) {
  if (x < 0 || x >= o.length - 1) return 0;
  final i = x.floor();
  final f = x - i;
  return o[i] * (1 - f) + o[i + 1] * f;
}

/// 在拟合结果附近细调相位（±1/8 拍、步长 0.1 帧）：网格上的起音强度之和最大。
double refinePhase(Float64List o, double period, double phase) {
  var best = phase;
  var bestScore = -1.0;
  final span = period / 8;
  for (var d = -span; d <= span; d += 0.1) {
    var s = 0.0;
    for (var x = phase + d; x < o.length; x += period) {
      if (x >= 0) s += _at(o, x);
    }
    if (s > bestScore) {
      bestScore = s;
      best = phase + d;
    }
  }
  return best;
}

// ---------------------------------------------------------------- 5. 拍子层级和正拍（OPT-06 U1）

/// 拍子的速度范围（BPM）。拟合出来的 60、200 可能差一点点，两头各放宽一点。
const double _minLevelBpm = 59.8;
const double _maxLevelBpm = 200.5;

/// 选出来的拍子：一拍 [period] 帧，某个正拍在第 [phase] 帧。
/// [margin] 是最高分的候选比第二名高多少（见 [_scoreOf]），越大越有把握。
/// [grid] 是细格的点（只留有音乐的），[fit] 是它们的直线拟合。
typedef TempoLevel = ({
  double period,
  double phase,
  double margin,
  List<int> grid,
  LineFit fit,
});

/// 选拍子的层级（要不要快一倍 / 慢一倍）和正拍位置（在哪个半拍上）。
///
/// 先按细格拟合出精确的速度：细格是 [family] 里最快一层（不超过 200 BPM）的半拍。
/// 动态规划放在半拍上，不放在拍上：反拍的开镲、贝斯和正拍一样响时，按拍找会半路从正拍
/// 跳到反拍；按半拍找，正拍、反拍都在格子上。
/// 再把 60～200 BPM 的每一层、每个可能的正拍位置各当一个候选，用 [_scoreOf] 打分，取最高的。
///
/// [o] 是去掉讲解段的起音强度，[mask] 是有音乐的帧。拟合不出来时返回 null。
TempoLevel? chooseLevel(
  OnsetEnvelope env,
  Float64List o,
  TempoFamily family, {
  Uint8List? mask,
}) {
  var fastest = family.seconds * kOnsetFrameRate;
  while (_bpmOf(fastest / 2) <= _maxLevelBpm) {
    fastest /= 2;
  }
  final grid = [
    for (final f in trackBeats(env.full, fastest / 2))
      if (mask == null || mask[f] == 1) f,
  ];
  final fit = fitGrid(grid, fastest / 2);
  if (fit == null) return null;
  final phase = refinePhase(o, fit.period, fit.phase);

  final floor = [for (final b in env.bands) _median(b, mask)];
  final candidates =
      <({double period, double phase, List<Float64List> profile})>[];
  for (final step in const [2, 4]) {
    final period = fit.period * step;
    final bpm = _bpmOf(period);
    if (bpm < _minLevelBpm || bpm > _maxLevelBpm) continue;
    for (var k = 0; k < step; k++) {
      final p = phase + k * fit.period;
      candidates.add((
        period: period,
        phase: p,
        profile: _profile(env.bands, floor, period, p, mask),
      ));
    }
  }
  if (candidates.isEmpty) return null;
  // 各频段按所有候选里最强的一格归一化，响的频段不会压过别的频段。
  final loudest = [
    for (var b = 0; b < env.bands.length; b++)
      candidates.expand((c) => c.profile[b]).reduce(math.max),
  ];
  final scored = [
    for (final c in candidates)
      (candidate: c, score: _scoreOf(_bpmOf(c.period), c.profile, loudest)),
  ]..sort((a, b) => b.score.compareTo(a.score));
  final best = scored.first;
  return (
    period: best.candidate.period,
    phase: best.candidate.phase,
    margin: best.score - scored[1].score,
    grid: grid,
    fit: fit,
  );
}

double _bpmOf(double period) => 60 * kOnsetFrameRate / period;

/// 候选的得分，4 项加权求和：
/// - 速度先验：离 120 BPM 越远越低（按倍数算，60 和 240 一样远）；
/// - 拍点比半拍处强多少（四个频段平均）；
/// - 隔拍交替：底鼓在单拍、军鼓（或拍手）在双拍，或者反过来。流行歌的"咚、嗒"；
/// - 每拍都有起音：单拍、双拍里弱的那一组有多强。快了一倍时会有一组很弱。
///
/// 权重用条件逻辑回归拟合：合成的歌（验收的 126 组、另外 17 种节奏型、300 组随机组合）加上
/// 一批标了速度的真实曲目。所以两个候选的分差就是"是这个、不是那个"的对数几率。
/// 数据和结果见 docs/testset-FEAT04.md 第 5 节。
double _scoreOf(double bpm, List<Float64List> profile, List<double> loudest) {
  final bands = loudest.length;
  double at(int band, int slot) =>
      loudest[band] <= 0 ? 0 : profile[band][slot] / loudest[band];
  // 双拍比单拍强多少。
  double swing(int band) =>
      (at(band, 2) + at(band, 6) - at(band, 0) - at(band, 4)) / 2;
  double strongest(int slot) {
    var m = 0.0;
    for (var b = 0; b < bands; b++) {
      m = math.max(m, at(b, slot));
    }
    return m;
  }

  final octaves = math.log(bpm / 120) / math.ln2;
  final prior = -0.5 * octaves * octaves;
  var onBeat = 0.0;
  for (var b = 0; b < bands; b++) {
    for (var slot = 0; slot < 8; slot += 2) {
      onBeat += (at(b, slot) - at(b, slot + 1)) / (4 * bands);
    }
  }
  final backbeat = ((swing(1) + swing(2) + swing(3)) / 3 - swing(0)).abs() / 2;
  final filled = math.min(
    (strongest(0) + strongest(4)) / 2,
    (strongest(2) + strongest(6)) / 2,
  );
  return 5.4 * prior + 2.2 * onBeat + 4.9 * backbeat + 5.0 * filled;
}

/// 连续 4 拍的拍点和半拍处（共 8 格）的平均起音（±1 帧里最强的），减去各频段的中位数 [floor]。
List<Float64List> _profile(
  List<Float64List> bands,
  List<double> floor,
  double period,
  double phase,
  Uint8List? mask,
) {
  final out = [for (final _ in bands) Float64List(8)];
  final count = List.filled(8, 0);
  final step = period / 2;
  final frames = bands.first.length;
  for (var k = (-phase / step).ceil(); ; k++) {
    final x = phase + k * step;
    if (x >= frames - 1) break;
    if (mask != null && mask[x.round()] == 0) continue;
    count[k % 8]++;
    for (var b = 0; b < bands.length; b++) {
      out[b][k % 8] += _peakNear(bands[b], x, 1);
    }
  }
  for (var b = 0; b < bands.length; b++) {
    for (var slot = 0; slot < 8; slot++) {
      out[b][slot] = count[slot] == 0
          ? 0
          : math.max(0, out[b][slot] / count[slot] - floor[b]);
    }
  }
  return out;
}

/// 中位数，只算有音乐的帧。
double _median(Float64List v, Uint8List? mask) {
  final s = [
    for (var i = 0; i < v.length; i++)
      if (mask == null || mask[i] == 1) v[i],
  ]..sort();
  return s.isEmpty ? 0 : s[s.length ~/ 2];
}

// ---------------------------------------------------------------- 有音乐的区间（OPT-09 K1）

/// 判断有没有音乐的窗口长度和步长（帧）。
const int kMusicWindowFrames = 8 * kDetectRate ~/ _hop;
const int kMusicStepFrames = 2 * kDetectRate ~/ _hop;

/// 一段起音强度的周期性：60～200 BPM 范围里，一拍和两拍两个间隔的归一化自相关的平均，取最大。
/// 音乐的起音一拍一拍重复，接近 1；讲解、口令的起音间隔不规则，低。
double periodicity(Float64List o, int from, int to) {
  if (to - from < 2) return 0;
  var m = 0.0;
  for (var i = from; i < to; i++) {
    m += o[i];
  }
  m /= to - from;
  // 减去窗口平均：起音强度没有负值，不减的话不规则的声音也有一截"相关"。
  final d = Float64List(to - from);
  var e = 0.0;
  for (var i = 0; i < d.length; i++) {
    d[i] = o[from + i] - m;
    e += d[i] * d[i];
  }
  if (e <= 0) return 0;
  double r(int lag) {
    var s = 0.0;
    for (var i = 0; i + lag < d.length; i++) {
      s += d[i] * d[i + lag];
    }
    return s / e;
  }

  final lo = (60 * kOnsetFrameRate / 200).floor();
  final hi = (60 * kOnsetFrameRate / 60).ceil();
  var best = 0.0;
  for (var lag = lo; lag <= hi; lag++) {
    final s = (r(lag) + r(2 * lag)) / 2;
    if (s > best) best = s;
  }
  return best;
}

/// 每一帧是不是"有音乐"：8 秒的窗口每 2 秒算一次 [periodicity]，
/// 达到门槛的窗口中间那 2 秒（两头的窗口连同边上）算有音乐。
///
/// 门槛 = 窗口得分第 90 百分位的一半（[kMusicRelative]）：同一个视频里有明显的音乐时，
/// 周期性不到音乐一半的段（讲解、静音）才去掉。门槛不到 [kMusicMinThreshold]
/// （整个视频都没有明显的周期性：没有音乐，或者音乐本身节奏弱）时不分区间，全部都算，
/// 和以前一样整段分析。返回 null 表示不分区间。
const double kMusicRelative = 0.5;
const double kMusicMinThreshold = 0.2;

Uint8List? musicMask(Float64List o, {List<double>? scores}) {
  final n = o.length;
  if (n < kMusicWindowFrames + kMusicStepFrames) return null;
  final starts = [
    for (var s = 0; s + kMusicWindowFrames <= n; s += kMusicStepFrames) s,
  ];
  final p = [for (final s in starts) periodicity(o, s, s + kMusicWindowFrames)];
  scores?.addAll(p);
  final sorted = [...p]..sort();
  final threshold =
      sorted[(0.9 * (sorted.length - 1)).round()] * kMusicRelative;
  if (threshold < kMusicMinThreshold) return null;
  final mask = Uint8List(n);
  for (var k = 0; k < starts.length; k++) {
    if (p[k] < threshold) continue;
    final c = starts[k] + kMusicWindowFrames ~/ 2;
    final a = k == 0 ? 0 : c - kMusicStepFrames ~/ 2;
    final b = k == starts.length - 1 ? n : c + kMusicStepFrames ~/ 2;
    mask.fillRange(a, math.min(n, b), 1);
  }
  // 几乎全是音乐：不分区间，和以前一样（短片段也照常识别）。
  var music = 0;
  for (final v in mask) {
    music += v;
  }
  return music >= 0.9 * n ? null : mask;
}

// ---------------------------------------------------------------- 主流程

/// 前后两半的周期家族得分都到这个数才比较（OPT-06 U1）：节奏弱的歌各自找出来的周期不可靠，
/// 不能因为它们不一样就说"中途变速"。
const double kClearFamilyScore = 0.4;

/// 可信度是"高"还要满足这三条（OPT-06 U1），达不到给"中"，提示用户核对：
/// - 最高分的候选比第二名高这么多，约合 96% 的把握。不然速度可能差一倍、差一半，
///   或者正拍和反拍反了；
/// - 周期家族的得分比第二名高这么多。不然速度可能差 3:2（例如 146 测成 97）；
/// - 不慢于 85 BPM（拟合出来可能是 84.99，留一点）。Trap、抒情歌底鼓、军鼓很稀，
///   按 70 数、按 140 数都说得通，分差再大也不算有把握。
const double kSureLevelMargin = 3.3;
const double kSureFamilyLead = 0.1;
const double kSureMinBpm = 84.5;

/// 识别节拍。[pcm] 是 [kDetectRate] Hz 单声道，范围 −1～1。
BeatDetection detectBeats(Float32List pcm) {
  final maxLen = kDetectRate * kDetectMaxSeconds;
  final x = pcm.length > maxLen ? Float32List.sublistView(pcm, 0, maxLen) : pcm;
  if (x.length < kDetectRate * kDetectMinSeconds) {
    return const BeatDetection(
      confidence: DetectConfidence.low,
      problem: DetectProblem.silent,
    );
  }
  var energy = 0.0;
  for (final v in x) {
    energy += v * v;
  }
  final rms = math.sqrt(energy / x.length);
  if (rms < 0.003) {
    return BeatDetection(
      confidence: DetectConfidence.low,
      problem: DetectProblem.silent,
      stats: {'rms': rms},
    );
  }

  final env = onsetEnvelope(x);
  final o = env.full;
  // OPT-09 K1：只在有音乐的区间里算（讲解、总结的起音会拉低拍点比例、扰乱前后两半比较）。
  final mask = musicMask(o);
  bool inMusic(num f) {
    if (mask == null) return true;
    final i = f.round();
    return i >= 0 && i < mask.length && mask[i] == 1;
  }

  // 讲解段的起音清零后的起音强度：算周期、相位、拍子层级、前后两半用。
  final om = mask == null ? o : Float64List(o.length);
  var musicFrames = o.length;
  var musicStart = 0;
  if (mask != null) {
    musicFrames = 0;
    musicStart = -1;
    for (var i = 0; i < o.length; i++) {
      if (mask[i] == 1) {
        om[i] = o[i];
        musicFrames++;
        if (musicStart < 0) musicStart = i;
      }
    }
  }
  final musicSeconds = musicFrames / kOnsetFrameRate;
  // 有音乐的区间合计不到 20 秒：几乎没有音乐。
  if (mask != null && musicSeconds < kMusicMinSeconds) {
    return BeatDetection(
      confidence: DetectConfidence.low,
      problem: DetectProblem.noBeat,
      stats: {'rms': rms, 'music': musicSeconds},
    );
  }
  // OPT-06 U1：先定周期家族，再定一半 / 原速 / 两倍里哪一层才是"拍"、哪个半拍是正拍。
  final family = findTempoFamily(env.bands, mask: mask);
  final level = family == null
      ? null
      : chooseLevel(env, om, family, mask: mask);
  if (family == null || level == null) {
    return BeatDetection(
      confidence: DetectConfidence.low,
      problem: DetectProblem.noBeat,
      stats: {'rms': rms, 'music': musicSeconds},
    );
  }
  final (:grid, :fit, :period, :margin, phase: _) = level;
  final phase = refinePhase(om, period, level.phase);

  // 前后两半分别拟合：速度差超过 1.5% 就是中途变速。两半按有音乐的时长平分。
  // 太短的片段（音乐每半不到 20 秒）前后两半拍子太少、估不准，不做这项检查，但最多给"中"。
  final short = musicSeconds < kHalvesMinSeconds;
  var mid = o.length ~/ 2;
  if (mask != null) {
    var c = 0;
    for (var i = 0; i < o.length; i++) {
      c += mask[i];
      if (c >= musicFrames ~/ 2) {
        mid = i;
        break;
      }
    }
  }
  final first = short
      ? null
      : fitGrid([
          for (final f in grid)
            if (f < mid) f,
        ], fit.period);
  final second = short
      ? null
      : fitGrid([
          for (final f in grid)
            if (f >= mid) f,
        ], fit.period);
  final drift = short
      ? 0.0
      : first == null || second == null
      ? 1.0
      : (first.period - second.period).abs() / fit.period;
  // 前后两半各自找周期家族：两半都有明显的周期、又不是同一个家族，就是变速。
  TempoFamily? familyIn(int from, int to) => findTempoFamily([
    for (final b in env.bands) Float64List.sublistView(b, from, to),
  ], mask: mask == null ? null : Uint8List.sublistView(mask, from, to));
  final half1 = short ? null : familyIn(0, mid);
  final half2 = short ? null : familyIn(mid, o.length);
  final halvesDiffer =
      half1 != null &&
      half2 != null &&
      math.min(half1.score, half2.score) >= kClearFamilyScore &&
      !sameFamily(half1.seconds, half2.seconds);

  // 网格上的起音强度比平均高多少（节奏越清楚越高）。只算有音乐的区间。
  var onBeat = 0.0;
  var offBeat = 0.0;
  var count = 0;
  for (var xk = phase; xk < o.length - 1; xk += period) {
    if (xk < 0 || !inMusic(xk)) continue;
    onBeat += _at(o, xk);
    offBeat += _at(o, xk + period / 2);
    count++;
  }
  var mean = 0.0;
  for (var i = 0; i < o.length; i++) {
    if (mask == null || mask[i] == 1) mean += o[i];
  }
  mean /= musicFrames;
  final pulse = count == 0 || mean == 0 ? 0.0 : onBeat / count / mean;
  final contrast = offBeat <= 0 ? 10.0 : onBeat / offBeat;

  final stats = <String, double>{
    'rms': rms,
    'family': 60 / family.seconds,
    'familyScore': family.score,
    'familyLead': family.lead,
    'margin': margin,
    'pulse': pulse,
    'contrast': contrast,
    'inliers': fit.inliers,
    'madMs': fit.madFrames / kOnsetFrameRate * 1000,
    'drift': drift,
    'half1': half1 == null ? 0 : 60 / half1.seconds,
    'half2': half2 == null ? 0 : 60 / half2.seconds,
    'music': musicSeconds,
    'musicStart': musicStart / kOnsetFrameRate,
  };

  final bpm = _bpmOf(period);
  if ((drift > 0.015 || halvesDiffer) && pulse >= 1.3) {
    return BeatDetection(
      confidence: DetectConfidence.low,
      problem: DetectProblem.tempoChange,
      stats: stats..['bpm'] = bpm,
    );
  }

  final DetectConfidence confidence;
  // 细格的点离拟合直线的中位偏差：音乐几毫秒，说话、口令几十毫秒。
  final madMs = fit.madFrames / kOnsetFrameRate * 1000;
  if (!short &&
      pulse >= 2.5 &&
      fit.inliers >= 0.85 &&
      madMs <= 12 &&
      drift <= 0.005 &&
      margin >= kSureLevelMargin &&
      family.lead >= kSureFamilyLead &&
      bpm >= kSureMinBpm) {
    confidence = DetectConfidence.high;
  } else if (pulse >= 1.6 &&
      fit.inliers >= 0.7 &&
      madMs <= 20 &&
      drift <= 0.01) {
    confidence = DetectConfidence.medium;
  } else {
    // OPT-09 K4：前后两半各自都很稳、只是速度对不上（小幅变速，一条直线拟合不好）：
    // 原因是"中途变速"，不是"没有稳定的节拍"。
    final steadyHalves =
        first != null &&
        second != null &&
        first.inliers >= 0.7 &&
        second.inliers >= 0.7 &&
        first.madFrames / kOnsetFrameRate * 1000 <= 20 &&
        second.madFrames / kOnsetFrameRate * 1000 <= 20;
    return BeatDetection(
      confidence: DetectConfidence.low,
      problem: drift > 0.015 || halvesDiffer || (drift > 0.01 && steadyHalves)
          ? DetectProblem.tempoChange
          : DetectProblem.noBeat,
      stats: stats..['bpm'] = bpm,
    );
  }

  // "1"：8 个位置里低音起音（加一点全频段）平均最强的。只看有音乐的区间。
  final strength = List<double>.filled(8, 0);
  final counts = List<int>.filled(8, 0);
  var i = 0;
  for (var xk = phase; xk < o.length - 1; xk += period, i++) {
    if (xk < 0 || !inMusic(xk)) continue;
    final s = _peakNear(env.low, xk, 2) + 0.3 * _peakNear(o, xk, 2);
    strength[i % 8] += s;
    counts[i % 8]++;
  }
  for (var m = 0; m < 8; m++) {
    if (counts[m] > 0) strength[m] /= counts[m];
  }
  final order = List<int>.generate(8, (m) => m)
    ..sort((a, b) => strength[b].compareTo(strength[a]));
  final bar = order.first;
  final sure =
      strength[order[1]] <= 0 ||
      strength[order.first] / strength[order[1]] >= 1.15;

  final downFrames = phase + bar * period;
  // 第 f 帧代表窗口中心的时刻（窗口从 f × hop 开始，长 512 点），再加 [kOnsetLagUs]。
  final downbeat = Duration(
    microseconds:
        ((downFrames * _hop + _fftSize / 2) / kDetectRate * 1e6).round() +
        kOnsetLagUs,
  );
  return BeatDetection(
    confidence: confidence,
    // 修订 V1：BPM 不取整（每差 0.01，4 分钟末尾就偏约 20ms）。
    grid: BeatGrid(bpm: bpm, downbeat: downbeat),
    downbeatSure: sure,
    stats: stats
      ..['bpm'] = bpm
      ..['bar'] = bar.toDouble(),
  );
}

/// [x] 附近 ±[r] 帧里的最大值（拍点估计有一两帧误差）。
double _peakNear(Float64List o, double x, int r) {
  var m = 0.0;
  final c = x.round();
  for (var i = c - r; i <= c + r; i++) {
    if (i >= 0 && i < o.length && o[i] > m) m = o[i];
  }
  return m;
}

/// "'1'不对？"（需求 2.4）：播放时听到报数念 [heard] 的那一拍其实应该是"一"。
/// 网格整体平移，让现在念 [heard] 的拍子变成"1"。
BeatGrid moveOneTo(BeatGrid grid, int heard) {
  final k = (heard - 1) % grid.beatsPerBar;
  return BeatGrid(
    bpm: grid.bpm,
    downbeat: grid.beatTime(k),
    beatsPerBar: grid.beatsPerBar,
  );
}

/// 原生端交过来的 16 位小端 PCM → [-1, 1] 的浮点数。
Float32List pcm16ToFloat(Uint8List bytes) {
  final n = bytes.length ~/ 2;
  final data = ByteData.sublistView(bytes);
  final out = Float32List(n);
  for (var i = 0; i < n; i++) {
    out[i] = data.getInt16(i * 2, Endian.little) / 32768;
  }
  return out;
}

/// 识别结果的缓存标记（按视频保存，需求 2.1 同一个视频只识别一次）。
/// 可信度高 / 中时是 `high` / `medium`；低时是原因 `silent` / `noBeat` / `tempoChange`；
/// 解码出错是 `error`。
String detectOutcome(BeatDetection r) =>
    r.ok ? r.confidence.name : (r.problem ?? DetectProblem.noBeat).name;

/// 同一个视频连续解码出错这么多次才停止自动识别（OPT-09 K3）。
const int kDetectMaxErrors = 3;

/// 没识别出来时给用户的提示（需求 2.3、2.6）。
String detectFailMessage(String outcome) => switch (outcome) {
  'tempoChange' => '这首歌中途变速，建议分段跟拍设置',
  'silent' => '视频里几乎没有声音，没法识别节拍，可以跟着敲来设置',
  'error' => '读不出这个视频的声音，没法识别节拍，可以跟着敲来设置',
  _ => '没识别出稳定的节拍，可以跟着敲来设置',
};
