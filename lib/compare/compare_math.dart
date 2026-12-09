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

/// 合成视频的尺寸：宽 720，上面原视频、下面录像都按原比例占满宽度；
/// 总高超过 1920 就整体缩小。返回（宽，上半高，下半高），都是偶数（编码器要求）。
(int, int, int) stackLayout(double sourceAspect, double recordingAspect) {
  int even(double v) => (v / 2).round() * 2;
  final srcAspect = sourceAspect > 0 ? sourceAspect : 16 / 9;
  final recAspect = recordingAspect > 0 ? recordingAspect : 9 / 16;
  var width = 720.0;
  var top = width / srcAspect;
  var bottom = width / recAspect;
  if (top + bottom > 1920) {
    final k = 1920 / (top + bottom);
    width *= k;
    top *= k;
    bottom *= k;
  }
  return (even(width), even(top), even(bottom));
}
