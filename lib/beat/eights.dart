// 按八拍练习（FEAT-03）的纯计算：吸附、按拍移动、按八拍切分、分解练习步骤、
// 倒计时起拍、时间轴刻度省略、声音提前量校准。不依赖播放器和界面，方便测试（AC-9）。

import 'dart:math' as math;

import '../models.dart';
import 'beat_grid.dart';

// ---------------------------------------------------------------- 吸附（2.2）

/// 吸附结果：对齐后的位置和那一拍。
class SnapResult {
  const SnapResult(this.time, this.beat);
  final Duration time;
  final BeatInfo beat;
}

/// 设 A/B 点时把 [t] 对齐到最近的"1"（[SnapMode.one]）或最近的拍子（[SnapMode.beat]）。
///
/// 最近的那个超出视频范围 [0, duration] 时改用另一边最近的；都不行或不吸附时返回 null。
SnapResult? snapPoint(
  BeatGrid grid,
  Duration t,
  SnapMode mode,
  Duration duration,
) {
  if (mode == SnapMode.off) return null;
  final step = mode == SnapMode.one ? grid.beatsPerBar : 1;
  final pos = grid.beatIndexAt(t) / step;
  final near = pos.round();
  // 最近的、另一边的。
  final other = pos >= near ? near + 1 : near - 1;
  for (final k in [near, other]) {
    final b = grid.beat(k * step);
    if (b.time >= Duration.zero && b.time <= duration) {
      return SnapResult(b.time, b);
    }
  }
  return null;
}

/// 吸附后的提示文字。
String snapMessage(SnapResult r, BeatGrid grid) {
  final group = grid.beatsPerBar == 8 ? '八拍' : '四拍';
  if (r.beat.bar < 1) {
    // 起拍点之前没有"第几个八拍"的说法。
    return r.beat.number == 1 ? '已对齐到"1"' : '已对齐到第 ${r.beat.number} 拍';
  }
  if (r.beat.number == 1) return '已对齐到第 ${r.beat.bar} 个$group';
  return '已对齐到第 ${r.beat.bar} 个$group的第 ${r.beat.number} 拍';
}

// ---------------------------------------------------------------- 按拍移动（2.3）

/// 把 [t] 往后（正数）或往前（负数）移动 [beats] 拍，限制在 [0, duration] 内。
Duration shiftByBeats(BeatGrid grid, Duration t, int beats, Duration duration) {
  final moved = t + Duration(microseconds: (beats * grid.beatMicros).round());
  if (moved < Duration.zero) return Duration.zero;
  if (moved > duration) return duration;
  return moved;
}

// ---------------------------------------------------------------- 按八拍切分（2.5）

/// 段落里的一组（一个八拍或四拍）。
class EightRange {
  const EightRange(this.start, this.end);
  final Duration start;
  final Duration end;

  @override
  bool operator ==(Object other) =>
      other is EightRange && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);

  @override
  String toString() => 'EightRange($start–$end)';
}

/// 从 A 点起每 [BeatGrid.beatsPerBar] 拍切一组；最后不满一组的按实际长度。
///
/// 吸附后 A、B 在拍子上，但位置换算到毫秒会有一点误差，所以余下不到半拍的并到最后一组，
/// 不会多出一个几毫秒的"组"。整段不到一组（差半拍以上）时返回空列表。
List<EightRange> splitEights(BeatGrid grid, Duration a, Duration b) {
  if (b <= a) return const [];
  final bar = grid.beatMicros * grid.beatsPerBar;
  final half = grid.beatMicros / 2;
  final len = (b - a).inMicroseconds.toDouble();
  if (len < bar - half) return const [];
  var full = (len / bar).floor();
  final rest = len - full * bar;
  // 差一点点就满一组的，算满。
  if (rest >= bar - half) full++;
  final out = <EightRange>[];
  for (var i = 0; i < full; i++) {
    final s = a + Duration(microseconds: (i * bar).round());
    final e = i == full - 1
        ? b
        : a + Duration(microseconds: ((i + 1) * bar).round());
    out.add(EightRange(s, e > b ? b : e));
  }
  // 余下超过半拍、不到一组：单独成为最后一组。
  if (rest >= half && rest < bar - half) {
    final s = a + Duration(microseconds: (full * bar).round());
    out[out.length - 1] = EightRange(out.last.start, s);
    out.add(EightRange(s, b));
  }
  return out;
}

/// 分解练习的一步：从第 [first] 组到第 [last] 组（从 0 开始，含两端）。
class DrillStep {
  const DrillStep(this.first, this.last);
  final int first;
  final int last;

  @override
  bool operator ==(Object other) =>
      other is DrillStep && other.first == first && other.last == last;

  @override
  int get hashCode => Object.hash(first, last);

  @override
  String toString() => '${first + 1}～${last + 1}';
}

/// 分解练习的步骤顺序。
///
/// - 逐个八拍：1、2、3、4，最后整段（只有一组时没有"整段"这一步）；
/// - 累加：1、1～2、1～3、1～4。
List<DrillStep> drillSteps(int groups, DrillMode mode) {
  if (groups <= 0 || mode == DrillMode.off) return const [];
  return switch (mode) {
    DrillMode.each => [
      for (var i = 0; i < groups; i++) DrillStep(i, i),
      if (groups > 1) DrillStep(0, groups - 1),
    ],
    DrillMode.build => [for (var i = 0; i < groups; i++) DrillStep(0, i)],
    DrillMode.off => const [],
  };
}

/// 累加模式下超过这么多组时提示拆段。
const int kLongDrillGroups = 16;

/// 进度里的"1～2 八拍"。
String drillStepLabel(DrillStep s, int beatsPerBar) {
  final group = beatsPerBar == 8 ? '八拍' : '四拍';
  return s.first == s.last
      ? '第 ${s.first + 1} 个$group'
      : '${s.first + 1}～${s.last + 1} $group';
}

// ---------------------------------------------------------------- 倒计时起拍（2.4）

/// 从 [start] 开始播放后，到第一拍（不早于 start）还有多久（视频时间）。
/// [start] 正好在拍子上（误差 1ms 内）时为 0。
Duration gapToFirstBeat(BeatGrid grid, Duration start) {
  final idx = grid.beatIndexAt(start - const Duration(milliseconds: 1)).ceil();
  final gap = grid.beatTime(idx) - start;
  return gap.isNegative ? Duration.zero : gap;
}

/// 倒计时每一下念的数：4 拍念"五六七八"，8 拍念"一……八"，最后一下总是"八"，
/// 紧接着 A 点那一拍"一"。
List<int> countdownNumbers(int beats) => [
  for (var i = 0; i < beats; i++) ((8 - beats + i) % 8 + 8) % 8 + 1,
];

/// 倒计时第 k 下（从 0 开始）相对开始播放那一刻的时间（真实时间，负数表示在播放之前）。
///
/// 倒计时最后一下之后正好一拍就是 [start] 之后的第一拍：
/// 第一拍在播放后 gap / speed 响，所以第 k 下在 gap/speed − (beats − k) × 一拍。
List<Duration> countdownOffsets(
  BeatGrid grid,
  Duration start,
  int beats,
  double speed,
) {
  final beatReal = grid.beatMicros / speed;
  final gap = gapToFirstBeat(grid, start).inMicroseconds / speed;
  return [
    for (var k = 0; k < beats; k++)
      Duration(microseconds: (gap - (beats - k) * beatReal).round()),
  ];
}

// ---------------------------------------------------------------- 时间轴刻度（2.1）

/// 刻度画法：[allBeats] 为 true 时每拍都画；否则只画每 [barStride] 组的"1"。
typedef TickPlan = ({bool allBeats, int barStride});

/// 相邻刻度至少隔这么多像素。
const double kMinTickGap = 6;

/// 按一拍在屏幕上的宽度决定怎么画：每拍都画；只画"1"；"1"也太密时每隔几组画一个。
TickPlan tickPlan(double beatPx, int beatsPerBar) {
  if (beatPx >= kMinTickGap) return (allBeats: true, barStride: 1);
  final barPx = beatPx * beatsPerBar;
  if (barPx <= 0) return (allBeats: false, barStride: 1 << 20);
  var stride = 1;
  while (barPx * stride < kMinTickGap) {
    stride *= 2;
  }
  return (allBeats: false, barStride: stride);
}

// ---------------------------------------------------------------- 声音提前量校准（2.6）

const double kCalibrateBpm = 100;
const int kCalibrateBeats = 16;
const int kCalibrateSkip = 4;

/// 四分位距超过这么多就算敲得不稳。
const int kCalibrateMaxIqrMs = 60;

sealed class Calibration {
  const Calibration();
}

/// 有效敲击太少。
class CalibrationTooFew extends Calibration {
  const CalibrationTooFew(this.count);
  final int count;
}

/// 敲得不太稳。
class CalibrationUnstable extends Calibration {
  const CalibrationUnstable(this.iqrMs);
  final int iqrMs;
}

class CalibrationOk extends Calibration {
  const CalibrationOk({
    required this.leadMs,
    required this.iqrMs,
    required this.used,
  });

  /// 建议的声音提前量（毫秒，已限制在 −200～200）。
  final int leadMs;
  final int iqrMs;
  final int used;
}

/// 线性插值的分位数，[sorted] 已排序。
double _quantile(List<double> sorted, double q) {
  final pos = (sorted.length - 1) * q;
  final lo = pos.floor();
  final hi = pos.ceil();
  return sorted[lo] + (sorted[hi] - sorted[lo]) * (pos - lo);
}

/// 校准：每下敲击配到最近的一拍（离得超过半拍的不算），去掉前 [skip] 拍，
/// 取敲击比拍子晚多少的中位数作为建议提前量；四分位距超过 60ms 时算不稳。
Calibration calibrate(
  List<Duration> beats,
  List<Duration> taps, {
  int skip = kCalibrateSkip,
}) {
  if (beats.length < 2) return const CalibrationTooFew(0);
  final period = (beats.last - beats.first).inMicroseconds / (beats.length - 1);
  final byBeat = <int, double>{};
  for (final tap in taps) {
    var best = -1;
    var bestErr = double.infinity;
    for (var i = 0; i < beats.length; i++) {
      final err = (tap - beats[i]).inMicroseconds.toDouble();
      if (err.abs() < bestErr.abs()) {
        bestErr = err;
        best = i;
      }
    }
    if (best < skip || bestErr.abs() > period / 2) continue;
    // 同一拍敲了两下，只留第一下。
    byBeat.putIfAbsent(best, () => bestErr / 1000);
  }
  final offsets = byBeat.values.toList()..sort();
  final need = math.max(4, (beats.length - skip) ~/ 2);
  if (offsets.length < need) return CalibrationTooFew(offsets.length);
  final iqr = (_quantile(offsets, 0.75) - _quantile(offsets, 0.25)).round();
  if (iqr > kCalibrateMaxIqrMs) return CalibrationUnstable(iqr);
  final median = _quantile(offsets, 0.5).round().clamp(-200, 200);
  return CalibrationOk(leadMs: median, iqrMs: iqr, used: offsets.length);
}
