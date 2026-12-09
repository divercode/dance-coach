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

/// 偏差在这个范围内算对齐。
const Duration kSyncDeadZone = Duration(milliseconds: 40);

/// 偏差超过这个值就跳转，不再靠调速追。
const Duration kSyncSeekThreshold = Duration(milliseconds: 500);

/// 每差 1 秒速度调整多少（0.5 即差 100ms 调 5%）。
const double kSyncGain = 0.5;

/// 调速上限：最多快慢 10%。
const double kSyncMaxAdjust = 0.10;

/// 按偏差决定怎么校正录像。[drift] = 录像实际位置 − 录像应在的位置；
/// 正数表示录像超前，要放慢。
SyncAction recordingCorrection(Duration drift) {
  final abs = drift.abs();
  if (abs <= kSyncDeadZone) return const SyncSetRate(1.0);
  if (abs > kSyncSeekThreshold) return const SyncSeek();
  final seconds = drift.inMicroseconds / 1e6;
  final rate = (1 - seconds * kSyncGain)
      .clamp(1 - kSyncMaxAdjust, 1 + kSyncMaxAdjust)
      .toDouble();
  // 保留三位小数，避免浮点尾巴导致反复设置同一个速度。
  return SyncSetRate((rate * 1000).round() / 1000);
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
