// FEAT-04 自动识别节拍（手机本地）。纯计算，不依赖界面和平台，在 isolate 里跑。
//
// 输入：单声道 PCM（[kDetectRate] Hz）。输出：固定速度的节拍网格（BPM、起拍点"1"、8 拍一组）
// 和可信度。步骤：
// 1. 起音强度：512 点 FFT、每 128 点一帧（约 11.6ms），对数幅度谱的正向变化量之和；
//    另算一份只看 200Hz 以下的（低音、底鼓），用来猜"1"；
// 2. 速度：起音强度的自相关，在 60～200 BPM 里找；遇到 2 倍 / 一半的歧义时选落在 80～160 的；
// 3. 拍点：动态规划（Ellis 2007）沿起音强度找一串间隔接近一拍的拍点；
// 4. 固定速度的网格：对拍点做稳健的直线拟合（时刻 = 起点 + 序号 × 一拍），得到精确的 BPM 和相位；
//    前后两半分别拟合，速度差太多就是中途变速；
// 5. "1"：8 个可能的位置里，低音起音平均最强的那个；
// 6. 可信度：拍点上的起音强度比平均高多少、动态规划拍点落在网格上的比例、前后两半是否一致。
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

/// 起音强度：每帧一个值（全频段、低频段）。
class OnsetEnvelope {
  OnsetEnvelope(this.full, this.low);

  final Float64List full;
  final Float64List low;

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
  if (frames == 0) return OnsetEnvelope(full, low);
  final window = Float64List(_fftSize);
  for (var i = 0; i < _fftSize; i++) {
    window[i] = 0.5 - 0.5 * math.cos(2 * math.pi * i / _fftSize);
  }
  const bins = _fftSize ~/ 2;
  final lowBins = (200 * _fftSize / kDetectRate).ceil();
  var prev = Float64List(bins);
  var cur = Float64List(bins);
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
      // 对数压缩：响的和轻的乐器都能贡献起音。
      final m = math.log(1 + 100 * math.sqrt(re[k] * re[k] + im[k] * im[k]));
      cur[k] = m;
      final d = m - prev[k];
      if (d > 0) {
        sum += d;
        if (k <= lowBins) sumLow += d;
      }
    }
    if (f > 0) {
      full[f] = sum;
      low[f] = sumLow;
    }
    final t = prev;
    prev = cur;
    cur = t;
  }
  return OnsetEnvelope(_novelty(full), _novelty(low));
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

// ---------------------------------------------------------------- 2. 速度

/// 起音强度在 [lag] 帧的自相关（线性插值，lag 可以是小数）。
double _acf(Float64List o, double lag) {
  final l0 = lag.floor();
  final f = lag - l0;
  var s0 = 0.0;
  var s1 = 0.0;
  for (var i = 0; i + l0 + 1 < o.length; i++) {
    s0 += o[i] * o[i + l0];
    s1 += o[i] * o[i + l0 + 1];
  }
  return (s0 * (1 - f) + s1 * f) / o.length;
}

/// 每个候选速度的得分：一拍、两拍、四拍的自相关加权和（把"一半速度"的峰也压下去一点）。
double tempoScore(Float64List o, double bpm) {
  final lag = 60 * kOnsetFrameRate / bpm;
  return _acf(o, lag) + 0.5 * _acf(o, 2 * lag) + 0.25 * _acf(o, 4 * lag);
}

/// 估计速度（BPM）：60～200 每 0.5 BPM 算一次得分，取最高；2 倍 / 一半的歧义选 80～160 的。
double estimateTempo(Float64List o) {
  var best = 0.0;
  var bestBpm = 120.0;
  final scores = <double, double>{};
  for (var bpm = 60.0; bpm <= 200; bpm += 0.5) {
    final s = tempoScore(o, bpm);
    scores[bpm] = s;
    if (s > best) {
      best = s;
      bestBpm = bpm;
    }
  }
  // 局部细化到 0.1
  for (var bpm = bestBpm - 0.5; bpm <= bestBpm + 0.5; bpm += 0.1) {
    final s = tempoScore(o, bpm);
    if (s > best) {
      best = s;
      bestBpm = bpm;
    }
  }
  // 2 倍 / 一半的选择在 [chooseLevel] 里做（要看拍点和半拍处的起音强度）。
  return bestBpm;
}

// ---------------------------------------------------------------- 3. 拍点（动态规划）

/// 动态规划找拍点（帧序号）。[period] 是一拍多少帧，[tightness] 越大越不许偏离这个间隔。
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
  // 从最后一拍附近得分最高的地方往回找。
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

// ---------------------------------------------------------------- 2 倍 / 一半

/// 一层拍子"半拍处"的起音强度和拍点上的比（拍点上明显更强时远小于 1）。
double midRatio(Float64List o, double period, double phase) {
  var on = 0.0;
  var off = 0.0;
  for (var x = phase; x < o.length - 1; x += period) {
    if (x < 0) continue;
    on += _peakNear(o, x, 2);
    off += _peakNear(o, x + period / 2, 2);
  }
  return on <= 0 ? 1.0 : off / on;
}

/// 半拍处的强度达到拍点上的这个比例，就认为快一倍那一层每拍一样强
/// （两层拍点上的平均起音强度相差约 10% 以内）。
const double kLevelUpRatio = 0.8;

typedef TempoLevel = ({
  double period,
  double phase,
  double midSlow,
  double midBase,
});

/// 修订 V2：2 倍 / 一半都说得通时选哪个。
///
/// 从最慢的一层往快走：这一层的半拍处和拍点上差不多强（≥ [kLevelUpRatio]），
/// 说明快一倍那一层每拍都有明显起音，就换成快一倍的；半拍处明显弱就停在这一层。
/// 所以每拍都有明显起音的 75 BPM 是 75（150 的反拍弱），170 BPM 是 170（85 的半拍处一样强）。
/// 一直走到 200 BPM 还分不出（每个半拍都一样强）时，才偏向舞曲常见的 80～160。
TempoLevel chooseLevel(Float64List o, double period, double phase) {
  double bpmOf(double p) => 60 * kOnsetFrameRate / p;
  final levels = <(double, double)>[];
  final slow = period * 2;
  if (bpmOf(slow) >= 60) {
    // 慢一倍的拍子落在原来的单数拍还是双数拍上：midRatio ≤ 1 说明 phase 这组更强。
    final a = midRatio(o, slow, phase);
    levels.add((slow, a <= 1 ? phase : phase + period));
  }
  final base = levels.length;
  levels.add((period, phase));
  if (bpmOf(period / 2) <= 200) levels.add((period / 2, phase));
  final ratios = [for (final (p, ph) in levels) midRatio(o, p, ph)];
  var i = 0;
  while (i + 1 < levels.length && ratios[i] >= kLevelUpRatio) {
    i++;
  }
  if (ratios[i] >= kLevelUpRatio) {
    // 分不出：在走过的层里选落在 80～160 的。
    for (var k = i; k >= 0; k--) {
      final b = bpmOf(levels[k].$1);
      if (b >= 80 && b <= 160) {
        i = k;
        break;
      }
    }
  }
  return (
    period: levels[i].$1,
    phase: levels[i].$2,
    midSlow: base > 0 ? ratios[base - 1] : -1,
    midBase: ratios[base],
  );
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

  // 讲解段的起音清零后的起音强度：算速度、相位、2 倍 / 一半、前后两半用。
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
  final bpm0 = estimateTempo(om);
  final period0 = 60 * kOnsetFrameRate / bpm0;
  final beats = [
    for (final b in trackBeats(o, period0))
      if (inMusic(b)) b,
  ];
  final fit = fitGrid(beats, period0);
  if (fit == null) {
    return BeatDetection(
      confidence: DetectConfidence.low,
      problem: DetectProblem.noBeat,
      stats: {'rms': rms, 'bpm0': bpm0, 'music': musicSeconds},
    );
  }
  final fitPeriod = fit.period;
  final fitPhase = refinePhase(om, fitPeriod, fit.phase);
  // 修订 V2：一半 / 原速 / 两倍里哪一层才是"拍"。
  final level = chooseLevel(om, fitPeriod, fitPhase);
  final period = level.period;
  final phase = level.phase;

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
          for (final b in beats)
            if (b < mid) b,
        ], fitPeriod);
  final second = short
      ? null
      : fitGrid([
          for (final b in beats)
            if (b >= mid) b,
        ], fitPeriod);
  final drift = short
      ? 0.0
      : first == null || second == null
      ? 1.0
      : (first.period - second.period).abs() / fitPeriod;
  // 前后两半各自估速度：差 3% 以上（又不是正好 2 倍 / 一半）就是变速。
  final half1 = short
      ? 0.0
      : estimateTempo(Float64List.sublistView(om, 0, mid));
  final half2 = short ? 0.0 : estimateTempo(Float64List.sublistView(om, mid));
  bool near(double r, double target) => (r / target - 1).abs() <= 0.03;
  final halvesDiffer =
      !short &&
      !(near(half1 / half2, 1) ||
          near(half1 / half2, 2) ||
          near(half1 / half2, 0.5));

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
    'bpm0': bpm0,
    'pulse': pulse,
    'contrast': contrast,
    'inliers': fit.inliers,
    'madMs': fit.madFrames / kOnsetFrameRate * 1000,
    'drift': drift,
    'half1': half1,
    'half2': half2,
    'midSlow': level.midSlow,
    'midBase': level.midBase,
    'music': musicSeconds,
    'musicStart': musicStart / kOnsetFrameRate,
  };

  final bpm = 60 * kOnsetFrameRate / period;
  if (bpm < 60 || bpm > 200) {
    return BeatDetection(
      confidence: DetectConfidence.low,
      problem: DetectProblem.noBeat,
      stats: stats..['bpm'] = bpm,
    );
  }
  if ((drift > 0.015 || halvesDiffer) && pulse >= 1.3) {
    return BeatDetection(
      confidence: DetectConfidence.low,
      problem: DetectProblem.tempoChange,
      stats: stats..['bpm'] = bpm,
    );
  }

  final DetectConfidence confidence;
  // 拍点离拟合直线的中位偏差：音乐几毫秒，说话、口令几十毫秒。
  final madMs = fit.madFrames / kOnsetFrameRate * 1000;
  if (!short &&
      pulse >= 2.5 &&
      fit.inliers >= 0.85 &&
      madMs <= 12 &&
      drift <= 0.005) {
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
