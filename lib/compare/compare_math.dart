// 对比页的时间换算和合成尺寸，单独放出来方便测试。

/// 原视频的 A→B 段和录像怎么对齐。
///
/// 对比时间轴 t 从 0 到 [length]，按真实时间走：原视频在 [srcAt] (t)，录像在 [recAt] (t)。
class CompareTiming {
  const CompareTiming({
    required this.sourceStart,
    required this.sourceEnd,
    required this.speed,
    required this.recordingDuration,
    required this.lead,
  });

  /// 原视频段落的起止（原视频自己的时间）。
  final Duration sourceStart;
  final Duration sourceEnd;

  /// 原视频的播放速度。
  final double speed;
  final Duration recordingDuration;

  /// 原视频开始播的那一刻，录像已经录了多久。可以是负数（手动微调后录像反而晚了）。
  final Duration lead;

  /// 录像从这里开始用。
  Duration get recordingStart => lead > Duration.zero ? lead : Duration.zero;

  /// 原视频从这里开始用。lead 是负数时，录像开头对应的是原视频稍后的位置。
  Duration get sourceFrom => lead < Duration.zero
      ? sourceStart + _scale(-lead, speed)
      : sourceStart;

  /// 两边都有画面的时长。
  Duration get length {
    final src = _scale(sourceEnd - sourceFrom, 1 / speed);
    final rec = recordingDuration - recordingStart;
    final l = src < rec ? src : rec;
    return l < Duration.zero ? Duration.zero : l;
  }

  Duration srcAt(Duration t) => sourceFrom + _scale(t, speed);

  Duration recAt(Duration t) => recordingStart + t;

  /// 原视频在 [sourcePosition] 时，对比时间轴走到了哪（[srcAt] 的反函数）。
  Duration tAtSource(Duration sourcePosition) =>
      _scale(sourcePosition - sourceFrom, 1 / speed);

  CompareTiming withLead(Duration lead) => CompareTiming(
    sourceStart: sourceStart,
    sourceEnd: sourceEnd,
    speed: speed,
    recordingDuration: recordingDuration,
    lead: lead,
  );

  static Duration _scale(Duration d, double k) =>
      Duration(microseconds: (d.inMicroseconds * k).round());
}

// ---------------------------------------------------------------- 回放同步

/// 对比回放时怎么把录像拉回到应在的位置。原视频带声音、用户在跟，播放中不动它，
/// 只校正静音的录像。
sealed class SyncAction {
  const SyncAction();
}

/// 把录像的播放速度设为 [rate]（相对正常速度）。
class SyncSetRate extends SyncAction {
  const SyncSetRate(this.rate);
  final double rate;

  @override
  bool operator ==(Object other) => other is SyncSetRate && other.rate == rate;

  @override
  int get hashCode => rate.hashCode;

  @override
  String toString() => 'SyncSetRate($rate)';
}

/// 偏差太大，录像直接跳到应在的位置。
class SyncSeek extends SyncAction {
  const SyncSeek();

  @override
  bool operator ==(Object other) => other is SyncSeek;

  @override
  int get hashCode => 0;

  @override
  String toString() => 'SyncSeek()';
}

// 同步策略：录像的播放速度尽量少改。安卓播放器每改一次速度都会重置出帧节奏，
// 频繁改（例如每 0.1 秒按偏差改一次）会让录像一顿一顿的。所以：
// 偏差小于 [kSyncStartThreshold] 就不管；超过了用固定的 [kSyncAdjust] 快/慢一点追，
// 追到 [kSyncStopThreshold] 以内（或追过头）再改回 1×。一次校正只改两次速度。

/// 偏差超过这个值才开始校正（两帧多一点，看不出来）。
const Duration kSyncStartThreshold = Duration(milliseconds: 80);

/// 校正中，偏差回到这个范围内就停。
const Duration kSyncStopThreshold = Duration(milliseconds: 20);

/// 偏差超过这个值就跳转，不再靠调速追。
const Duration kSyncSeekThreshold = Duration(milliseconds: 500);

/// 校正时快慢多少（5%，看不出来，80ms 约 1.6 秒追平）。
const double kSyncAdjust = 0.05;

/// 按偏差和录像当前速度决定怎么校正。[drift] = 录像实际位置 − 录像应在的位置；
/// 正数表示录像超前，要放慢。返回的速度和 [currentRate] 相同就表示不用改。
SyncAction recordingCorrection(Duration drift, {double currentRate = 1.0}) {
  final abs = drift.abs();
  if (abs > kSyncSeekThreshold) return const SyncSeek();
  final correcting = (currentRate - 1.0).abs() > 0.001;
  if (!correcting) {
    if (abs <= kSyncStartThreshold) return const SyncSetRate(1.0);
    return SyncSetRate(drift.isNegative ? 1 + kSyncAdjust : 1 - kSyncAdjust);
  }
  // 正在追：追平了，或者追过头了（放慢时录像已经落后，加快时已经超前），就恢复。
  final slowingDown = currentRate < 1.0;
  final overshot = slowingDown ? drift.isNegative : drift > Duration.zero;
  if (abs <= kSyncStopThreshold || overshot) return const SyncSetRate(1.0);
  return SyncSetRate(currentRate);
}

/// 取最近几次偏差的中位数，去掉单次读数的抖动。
Duration medianDrift(List<Duration> samples) {
  if (samples.isEmpty) return Duration.zero;
  final sorted = [...samples]..sort();
  return sorted[sorted.length ~/ 2];
}

/// 画面里的一块区域（像素，左上角为原点）。
class PixelRect {
  const PixelRect(this.x, this.y, this.width, this.height);
  final int x;
  final int y;
  final int width;
  final int height;

  int get right => x + width;
  int get bottom => y + height;

  @override
  bool operator ==(Object other) =>
      other is PixelRect &&
      other.x == x &&
      other.y == y &&
      other.width == width &&
      other.height == height;

  @override
  int get hashCode => Object.hash(x, y, width, height);

  @override
  String toString() => 'PixelRect($x, $y, ${width}x$height)';
}

/// 合成视频的布局（OPT-01）：固定 9:16 竖屏，和对比页一样上下等分，
/// 中间一条分隔线；每一路按原比例完整放进自己那一半，居中，空的地方是黑边。
class StackLayout {
  const StackLayout({
    required this.width,
    required this.height,
    required this.half,
    required this.divider,
    required this.top,
    required this.bottom,
  });

  /// 整体尺寸：1080×1920，编码器不支持时 720×1280。
  final int width;
  final int height;

  /// 上下两半各自的高度。
  final int half;

  /// 分隔线高度。
  final int divider;

  /// 原视频在整个画面里的位置和大小。
  final PixelRect top;

  /// 录像在整个画面里的位置和大小。
  final PixelRect bottom;

  /// 上半区域（原视频那一半）。
  PixelRect get topArea => PixelRect(0, 0, width, half);

  /// 下半区域（录像那一半）。
  PixelRect get bottomArea => PixelRect(0, half + divider, width, half);
}

const int kStackDivider = 4;

/// [fullHd] 为 false 表示手机编码器不支持 1080×1920，改用 720×1280。
/// 宽高比为 0 或无效时，原视频按 16:9、录像按 9:16。所有尺寸、坐标都是偶数。
StackLayout stackLayout(
  double sourceAspect,
  double recordingAspect, {
  bool fullHd = true,
}) {
  bool valid(double v) => v.isFinite && v > 0;
  final srcAspect = valid(sourceAspect) ? sourceAspect : 16 / 9;
  final recAspect = valid(recordingAspect) ? recordingAspect : 9 / 16;
  final width = fullHd ? 1080 : 720;
  final height = fullHd ? 1920 : 1280;
  const divider = kStackDivider;
  final half = (height - divider) ~/ 2;

  int even(double v) => (v / 2).round() * 2;

  /// 在 [areaY] 开始、高 [half] 的区域里完整放下、居中。
  PixelRect fit(double aspect, int areaY) {
    var w = width.toDouble();
    var h = w / aspect;
    if (h > half) {
      h = half.toDouble();
      w = h * aspect;
    }
    final ew = even(w).clamp(2, width);
    final eh = even(h).clamp(2, half);
    // 居中后的偏移也取偶数；区域本身是偶数，所以不会超出。
    final x = ((width - ew) ~/ 4) * 2;
    final y = areaY + ((half - eh) ~/ 4) * 2;
    return PixelRect(x, y, ew, eh);
  }

  return StackLayout(
    width: width,
    height: height,
    half: half,
    divider: divider,
    top: fit(srcAspect, 0),
    bottom: fit(recAspect, half + divider),
  );
}
