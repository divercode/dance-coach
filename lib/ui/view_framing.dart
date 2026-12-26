// 画面放大的位置（FEAT-06 2.3）：InteractiveViewer 的变换矩阵和"看着视频的哪里"互相换算。
//
// 矩阵里的平移量是屏幕像素，换个视口大小、切个镜像就不是同一个地方了，所以记的是取景 [Framing]，
// 用的时候再按当时的视口算回矩阵。这里只有纯函数，不碰界面。
//
// 接线时记住一份 Framing：用户缩放、拖动（包括松手后的惯性）让矩阵变了，才用 framingFromMatrix 更新它；
// 进出全屏、转屏、切镜像、重新打开视频都只用它算新矩阵，不要再从矩阵倒推。
// 小视口里靠边的位置换到别的视口可能会被边界夹住，倒推一次就把夹过的位置记下来，来回几次画面就漂走了。
//
// 换矩阵都放在 LayoutBuilder 里，照着 test/view_framing_test.dart 的 _HostState 接：
// - 切镜像、恢复原始大小只改状态、立一个"要重算"的标记，builder 里见到标记或者视口变了才换矩阵。
//   标记立着的时候矩阵变了也不更新 Framing：惯性比重建先跑，还会写一次旧位置。
// - 换矩阵时给 InteractiveViewer 换一个 key。拖动后的惯性每一帧都写自己算好的位置，不停掉它，
//   切镜像会跳到另一边的人，恢复了原始大小也会又被写回去。
// - 外面不能有组件直接监听 TransformationController，在 builder 里换矩阵时会报 setState during build。
//   要按有没有放大显示按钮，另用一个 ValueNotifier<bool>，等这一帧画完再改它。

import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// 画面最多放大几倍，和 InteractiveViewer 的 maxScale 一致。
const double kMaxViewScale = 4;

/// 放大不到这么多就当没有放大：手指碰一下留下的一点点放大，不值得记住。
const double kMinFramingScale = 1.01;

/// 取景：屏幕中心对着视频的哪一点、放大了几倍。没有放大用 null 表示。
@immutable
class Framing {
  const Framing({required this.cx, required this.cy, required this.scale});

  /// 屏幕中心在视频里的位置，占视频宽、高的比例（0～1），按没有镜像的画面算。
  final double cx;
  final double cy;

  /// 放大倍数。
  final double scale;

  Map<String, Object?> toJson() => {'cx': cx, 'cy': cy, 'scale': scale};

  /// 缺字段、类型不对、NaN、超出范围都返回 null，按没有放大处理。
  static Framing? fromJson(Object? j) {
    if (j is! Map) return null;
    double? read(String key, double min, double max) {
      final v = j[key];
      // 写成"在范围内才要"，NaN 也就一起挡掉了。
      return v is num && v >= min && v <= max ? v.toDouble() : null;
    }

    final cx = read('cx', 0, 1);
    final cy = read('cy', 0, 1);
    final scale = read('scale', kMinFramingScale, kMaxViewScale);
    if (cx == null || cy == null || scale == null) return null;
    return Framing(cx: cx, cy: cy, scale: scale);
  }

  @override
  bool operator ==(Object other) =>
      other is Framing &&
      other.cx == cx &&
      other.cy == cy &&
      other.scale == scale;

  @override
  int get hashCode => Object.hash(cx, cy, scale);

  @override
  String toString() => 'Framing($cx, $cy, ×$scale)';
}

/// 没放大时视频在视口里占的矩形：按比例缩放、居中，四周留黑。
/// 宽高比还不知道（0、NaN）时按 16:9，和播放页一致。
Rect videoRectIn(Size viewport, double aspect) {
  final a = aspect.isFinite && aspect > 0 ? aspect : 16 / 9;
  final width = math.min(viewport.width, viewport.height * a);
  return Rect.fromCenter(
    center: viewport.center(Offset.zero),
    width: width,
    height: width / a,
  );
}

/// 从 InteractiveViewer 的矩阵算出取景；没有放大、视口还没有大小时返回 null。
///
/// [viewport] 是 InteractiveViewer 的大小，[aspect] 是视频宽高比，[mirrored] 是画面现在有没有镜像。
/// 屏幕中心落在视频外面的黑边上时，取视频最靠近它的边。
Framing? framingFromMatrix(
  Matrix4 matrix, {
  required Size viewport,
  required double aspect,
  required bool mirrored,
}) {
  final scale = matrix.storage[0];
  // 反过来写，NaN 也算没有放大。
  if (!(scale >= kMinFramingScale) || !_usable(viewport)) return null;
  final video = videoRectIn(viewport, aspect);
  // 屏幕上的点 = 平移 + 倍数 × 画面上的点，反过来求屏幕中心对着画面上哪一点。
  final center = viewport.center(Offset.zero);
  final x = (center.dx - matrix.storage[12]) / scale;
  final y = (center.dy - matrix.storage[13]) / scale;
  final cx = (x - video.left) / video.width;
  final cy = (y - video.top) / video.height;
  if (!cx.isFinite || !cy.isFinite) return null;
  return Framing(
    // 镜像在 InteractiveViewer 里面、绕着视频中线翻，左右反过来就是没镜像时的位置。
    cx: _clamp(mirrored ? 1 - cx : cx, 0, 1),
    cy: _clamp(cy, 0, 1),
    scale: math.min(scale, kMaxViewScale),
  );
}

/// 从取景算回 InteractiveViewer 的矩阵；[framing] 是 null 时是单位矩阵（没有放大）。
///
/// 靠边时夹在 InteractiveViewer 自己允许的范围里，不会露出视口外面的空白；
/// 这时屏幕中心对着的位置会和 [framing] 差一点，用户再动手指画面也不会跳。
Matrix4 matrixFromFraming(
  Framing? framing, {
  required Size viewport,
  required double aspect,
  required bool mirrored,
}) {
  if (framing == null || !_usable(viewport)) return Matrix4.identity();
  final Framing(:cx, :cy, :scale) = framing;
  if (!cx.isFinite || !cy.isFinite || !(scale >= kMinFramingScale)) {
    return Matrix4.identity();
  }
  final s = math.min(scale, kMaxViewScale);
  final video = videoRectIn(viewport, aspect);
  final x = video.left + (mirrored ? 1 - cx : cx) * video.width;
  final y = video.top + cy * video.height;
  final center = viewport.center(Offset.zero);
  // InteractiveViewer 的内容和视口一样大、没留边距：放大后左上角不能进到视口里，右下角也不能。
  final tx = _clamp(center.dx - s * x, viewport.width * (1 - s), 0);
  final ty = _clamp(center.dy - s * y, viewport.height * (1 - s), 0);
  // 三个轴一起放大，和 InteractiveViewer 自己缩放时一样，它读倍数时取三个轴里最大的。
  return Matrix4.diagonal3Values(s, s, s)..setTranslationRaw(tx, ty, 0);
}

bool _usable(Size viewport) => viewport.isFinite && !viewport.isEmpty;

double _clamp(double v, double min, double max) =>
    math.max(min, math.min(max, v));
