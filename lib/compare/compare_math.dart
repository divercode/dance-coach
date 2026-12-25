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

/// 录像开头比原视频开播早了多少（BUG-04 1.1）。
///
/// 摄像头插件等第一帧写进文件才返回，返回的时刻比录像的第 0 秒晚，晚多少不固定。
/// 所以不用"返回的时刻"，而是倒推：录像文件的时长 [recordingDuration] 就是从第 0 帧
/// 到停录的时间，原视频从开播到停录走了 [sourceRun]（真实时间），两者相减就是开头多出来的那段。
///
/// [fallback] 是旧算法（从返回的时刻算起）。没有 [sourceRun]，或者倒推出来的结果不合理
/// （比旧算法还小 50ms 以上：第 0 帧不可能比返回还晚；或者比旧算法大 2 秒以上）时用旧算法。
Duration recordingLeadFromStop({
  required Duration recordingDuration,
  required Duration? sourceRun,
  required Duration fallback,
}) {
  if (sourceRun == null) return fallback;
  final lead = recordingDuration - sourceRun;
  if (lead < fallback - const Duration(milliseconds: 50) ||
      lead > fallback + const Duration(seconds: 2)) {
    return fallback;
  }
  return lead < Duration.zero ? Duration.zero : lead;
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
