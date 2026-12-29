// 跟着皮肤变化的组件：背景、倒计时、循环计数、视频角落按钮、播放键、风格选择器。

import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'skin.dart';

// ================================================================ 背景

/// 页面背景：舞台是聚光灯，漫画是网点，糖果是小星星。
class SkinBackdrop extends StatelessWidget {
  const SkinBackdrop({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final skin = SkinScope.of(context);
    return CustomPaint(painter: _BackdropPainter(skin), child: child);
  }
}

class _BackdropPainter extends CustomPainter {
  _BackdropPainter(this.skin);
  final Skin skin;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    switch (skin.id) {
      case SkinId.classic:
        canvas.drawRect(rect, Paint()..color = skin.background);
      case SkinId.stage:
        _stage(canvas, size, rect);
      case SkinId.manga:
        _manga(canvas, size, rect);
      case SkinId.candy:
        _candy(canvas, size, rect);
    }
  }

  void _stage(Canvas canvas, Size size, Rect rect) {
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [skin.backgroundAlt, skin.background],
          stops: const [0, 0.55],
        ).createShader(rect),
    );
    // 两束斜打的追光：左粉右青。
    void beam(double fromX, double toX, Color c) {
      final path = Path()
        ..moveTo(fromX - 10, -10)
        ..lineTo(fromX + 10, -10)
        ..lineTo(toX + size.width * 0.22, size.height * 0.9)
        ..lineTo(toX - size.width * 0.22, size.height * 0.9)
        ..close();
      canvas.drawPath(
        path,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [c.withValues(alpha: 0.30), c.withValues(alpha: 0)],
          ).createShader(rect),
      );
    }

    beam(size.width * 0.12, size.width * 0.55, skin.primary);
    beam(size.width * 0.88, size.width * 0.45, skin.secondary);
    // 远处的小星星（固定种子，每次画在同样的位置）。
    final rnd = math.Random(7);
    final star = Paint()..color = Colors.white.withValues(alpha: 0.55);
    for (var i = 0; i < 40; i++) {
      final p = Offset(
        rnd.nextDouble() * size.width,
        rnd.nextDouble() * size.height * 0.6,
      );
      canvas.drawCircle(p, rnd.nextDouble() * 1.2 + 0.3, star);
    }
  }

  void _manga(Canvas canvas, Size size, Rect rect) {
    canvas.drawRect(rect, Paint()..color = skin.background);
    // 网点：从右上角往外逐渐变小，像漫画里的渐变网。
    const step = 11.0;
    final dot = Paint()..color = skin.backgroundAlt;
    final corner = Offset(size.width, 0);
    final reach = size.shortestSide * 0.95;
    for (var y = step / 2; y < size.height; y += step) {
      final shift = ((y / step).floor().isOdd) ? step / 2 : 0.0;
      for (var x = step / 2 + shift; x < size.width; x += step) {
        final d = (Offset(x, y) - corner).distance;
        final t = 1 - d / reach;
        if (t <= 0) continue;
        canvas.drawCircle(Offset(x, y), 0.6 + 3.2 * t, dot);
      }
    }
  }

  void _candy(Canvas canvas, Size size, Rect rect) {
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [skin.background, skin.backgroundAlt],
        ).createShader(rect),
    );
    final rnd = math.Random(11);
    for (var i = 0; i < 16; i++) {
      final p = Offset(
        rnd.nextDouble() * size.width,
        rnd.nextDouble() * size.height,
      );
      final c = (i.isEven ? skin.primary : skin.secondary).withValues(
        alpha: 0.18,
      );
      final s = 6 + rnd.nextDouble() * 10;
      if (i % 3 == 0) {
        paintHeart(canvas, p, s, Paint()..color = c);
      } else {
        paintSparkle(canvas, p, s, Paint()..color = c);
      }
    }
  }

  @override
  bool shouldRepaint(_BackdropPainter old) => old.skin.id != skin.id;
}

/// 四角星 ✦
void paintSparkle(Canvas canvas, Offset c, double r, Paint paint) {
  final w = r * 0.28;
  final path = Path()
    ..moveTo(c.dx, c.dy - r)
    ..quadraticBezierTo(c.dx + w * 0.3, c.dy - w * 0.3, c.dx + r, c.dy)
    ..quadraticBezierTo(c.dx + w * 0.3, c.dy + w * 0.3, c.dx, c.dy + r)
    ..quadraticBezierTo(c.dx - w * 0.3, c.dy + w * 0.3, c.dx - r, c.dy)
    ..quadraticBezierTo(c.dx - w * 0.3, c.dy - w * 0.3, c.dx, c.dy - r)
    ..close();
  canvas.drawPath(path, paint);
}

/// 小爱心 ♡
void paintHeart(Canvas canvas, Offset c, double r, Paint paint) {
  final path = Path()
    ..moveTo(c.dx, c.dy + r * 0.9)
    ..cubicTo(
      c.dx - r * 1.4,
      c.dy - r * 0.1,
      c.dx - r * 0.6,
      c.dy - r * 1.1,
      c.dx,
      c.dy - r * 0.35,
    )
    ..cubicTo(
      c.dx + r * 0.6,
      c.dy - r * 1.1,
      c.dx + r * 1.4,
      c.dy - r * 0.1,
      c.dx,
      c.dy + r * 0.9,
    )
    ..close();
  canvas.drawPath(path, paint);
}

// ================================================================ 倒计时

/// 居中摆放；居中会碰到顶上 [clearTop] 高的提示条、底下 [clearBottom] 高的按钮时让开，还放不下
/// 就缩小。
class _BelowNotice extends SingleChildLayoutDelegate {
  const _BelowNotice(this.clearTop, [this.clearBottom = 0]);

  final double clearTop;
  final double clearBottom;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints box) =>
      BoxConstraints.loose(
        Size(box.maxWidth, math.max(0, box.maxHeight - clearTop - clearBottom)),
      );

  @override
  Offset getPositionForChild(Size size, Size child) => Offset(
    (size.width - child.width) / 2,
    math.max(
      math.min(
        (size.height - child.height) / 2,
        size.height - clearBottom - child.height,
      ),
      clearTop,
    ),
  );

  @override
  bool shouldRelayout(_BelowNotice old) =>
      old.clearTop != clearTop || old.clearBottom != clearBottom;
}

/// 盖在视频上的大数字：倒计时和休息共用。
class CountdownOverlay extends StatelessWidget {
  const CountdownOverlay({
    super.key,
    required this.number,
    required this.caption,
    this.clearTop = 0,
    this.clearBottom = 0,
  });

  final String number;
  final String caption;

  /// 顶上这么高被提示条占着，字要让开；没有提示时是 0。
  final double clearTop;

  /// 底下这么高放着按钮（录制页走位、数拍时），字要让开；底色照样铺满。
  final double clearBottom;

  @override
  Widget build(BuildContext context) {
    final skin = SkinScope.of(context);
    return IgnorePointer(
      child: switch (skin.id) {
        SkinId.classic => _classic(),
        SkinId.stage => _stage(skin),
        SkinId.manga => _manga(skin),
        SkinId.candy => _candy(skin),
      },
    );
  }

  Widget _centered(Widget words) => CustomSingleChildLayout(
    delegate: _BelowNotice(clearTop, clearBottom),
    child: FittedBox(fit: BoxFit.scaleDown, child: words),
  );

  Widget _classic() {
    return ColoredBox(
      color: Colors.black.withValues(alpha: 0.55),
      child: _centered(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (caption.isNotEmpty)
              Text(
                caption,
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 28,
                  fontWeight: FontWeight.w600,
                ),
              ),
            Text(
              number,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 170,
                height: 1.05,
                fontWeight: FontWeight.w900,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _stage(Skin skin) {
    // 浅色画面上也看得清（OPT-14 2.1）：数字和小字后面先垫一层够深的底（中间深、四个角淡，
    // 人还看得出原画面），字的一圈描深色的边，粉色的光单独画在最底下（不跟着渐变染色，也不会
    // 被方框切出斜的边）。渐变、霓虹、斜体都保留。
    final ink = skin.background;
    TextStyle numberStyle([Paint? foreground]) => TextStyle(
      fontFamily: skin.displayFont,
      fontFamilyFallback: skin.displayFallback,
      fontSize: 190,
      height: 1.0,
      foreground: foreground,
    );
    TextStyle captionStyle([Paint? foreground]) => TextStyle(
      fontFamily: skin.displayFont,
      fontFamilyFallback: skin.displayFallback,
      fontSize: 30,
      letterSpacing: 4,
      color: foreground == null ? skin.secondary : null,
      foreground: foreground,
    );
    Paint outline(double width) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeJoin = StrokeJoin.round
      ..color = ink;
    Paint glow(Color color, double blur) => Paint()
      ..color = color.withValues(alpha: 0.85)
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, blur);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: RadialGradient(
          colors: [
            ink.withValues(alpha: 0.92),
            ink.withValues(alpha: 0.86),
            ink.withValues(alpha: 0.5),
          ],
          stops: const [0, 0.55, 1],
          radius: 0.9,
        ),
      ),
      child: _centered(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              alignment: Alignment.center,
              children: [
                _layer(caption, captionStyle(glow(skin.secondary, 12))),
                _layer(caption, captionStyle(outline(8))),
                Text(caption, style: captionStyle()),
              ],
            ),
            Transform(
              alignment: Alignment.center,
              transform: Matrix4.skewX(-0.18),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  // 光：只画一圈模糊的粉色，在描边外面。
                  _layer(number, numberStyle(glow(skin.primary, 26))),
                  _layer(number, numberStyle(outline(22))),
                  ShaderMask(
                    blendMode: BlendMode.srcIn,
                    shaderCallback: (r) => LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [skin.primary, Colors.white, skin.secondary],
                      stops: const [0.1, 0.5, 0.9],
                    ).createShader(r),
                    child: Text(number, style: numberStyle()),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 字底下的一层（光、描边）：只是画出来，读屏不念、也不算一段文字。
  /// 字号跟着系统放大（和上面的 Text 一样大，才对得齐）。
  static Widget _layer(String text, TextStyle style) => ExcludeSemantics(
    child: Builder(
      builder: (context) => RichText(
        textAlign: TextAlign.center,
        textScaler: MediaQuery.textScalerOf(context),
        text: TextSpan(text: text, style: style),
      ),
    ),
  );

  Widget _manga(Skin skin) {
    return ColoredBox(
      color: Colors.white.withValues(alpha: 0.25),
      child: _centered(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 旁白框
            Transform.rotate(
              angle: -0.04,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: Colors.white,
                  border: Border.all(color: skin.ink, width: 2.5),
                ),
                child: Text(
                  caption,
                  style: TextStyle(
                    fontFamily: skin.displayFont,
                    fontFamilyFallback: skin.displayFallback,
                    fontSize: 24,
                    color: skin.ink,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            SizedBox(
              width: 250,
              height: 230,
              child: CustomPaint(
                painter: _BurstPainter(skin),
                child: Center(
                  child: Text(
                    number,
                    style: TextStyle(
                      fontFamily: skin.displayFont,
                      fontFamilyFallback: skin.displayFallback,
                      fontSize: 120,
                      height: 1.0,
                      color: skin.ink,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _candy(Skin skin) {
    return ColoredBox(
      color: skin.videoBackground.withValues(alpha: 0.5),
      child: _centered(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                caption,
                style: TextStyle(
                  fontFamily: skin.displayFont,
                  fontFamilyFallback: skin.displayFallback,
                  fontSize: 22,
                  // 白底上原来的粉只有 2.6 : 1，换深一点的玫红（OPT-14 2.1）。
                  color: _candyDeep,
                ),
              ),
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: 210,
              height: 210,
              child: CustomPaint(
                painter: _CandyRingPainter(skin),
                child: Center(
                  child: Text(
                    number,
                    style: TextStyle(
                      fontFamily: skin.displayFont,
                      fontFamilyFallback: skin.displayFallback,
                      fontSize: 110,
                      height: 1.0,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 漫画里的爆炸对话框：锯齿圆 + 墨线 + 错位硬阴影。
class _BurstPainter extends CustomPainter {
  _BurstPainter(this.skin);
  final Skin skin;

  Path _burst(Size size, Offset shift) {
    final c = size.center(shift);
    const spikes = 14;
    final rOut = size.shortestSide / 2 - 8;
    final rIn = rOut * 0.78;
    final path = Path();
    for (var i = 0; i < spikes * 2; i++) {
      final r = i.isEven ? rOut : rIn;
      // 让尖角长短不一，更像手绘。
      final wobble = i.isEven ? (i % 4 == 0 ? 1.0 : 0.9) : 1.0;
      final a = -math.pi / 2 + i * math.pi / spikes;
      final p =
          c + Offset(math.cos(a) * r * wobble * 1.08, math.sin(a) * r * wobble);
      if (i == 0) {
        path.moveTo(p.dx, p.dy);
      } else {
        path.lineTo(p.dx, p.dy);
      }
    }
    return path..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawPath(
      _burst(size, const Offset(6, 6)),
      Paint()..color = skin.ink,
    );
    final shape = _burst(size, Offset.zero);
    canvas.drawPath(shape, Paint()..color = Colors.white);
    canvas.drawPath(
      shape,
      Paint()
        ..color = skin.ink
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4
        ..strokeJoin = StrokeJoin.miter,
    );
  }

  @override
  bool shouldRepaint(_BurstPainter old) => false;
}

/// 糖果风倒计时：粉色圆 + 白圈 + 周围小星星。
/// 软萌糖果大数字用的深一点的粉、紫（OPT-14 2.1：白字在上面要看得清）。
const Color _candyDeep = Color(0xFFC2387A);
const Color _candyDeepPurple = Color(0xFF7B5CE0);

class _CandyRingPainter extends CustomPainter {
  _CandyRingPainter(this.skin);
  final Skin skin;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2 - 22;
    canvas.drawCircle(
      c,
      r + 8,
      Paint()
        ..color = skin.primary.withValues(alpha: 0.45)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 14),
    );
    canvas.drawCircle(
      c,
      r,
      Paint()
        // 粉、紫加深一点，白色数字到处都有 4.5 : 1 以上（原来最浅的地方 2.7 : 1，OPT-14 2.1）。
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [_candyDeep, _candyDeepPurple],
        ).createShader(Rect.fromCircle(center: c, radius: r)),
    );
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6,
    );
    final white = Paint()..color = Colors.white;
    paintSparkle(canvas, c + Offset(r * 0.95, -r * 0.85), 16, white);
    paintSparkle(canvas, c + Offset(-r * 1.0, r * 0.7), 11, white);
    paintHeart(canvas, c + Offset(-r * 0.85, -r * 0.9), 10, white);
  }

  @override
  bool shouldRepaint(_CandyRingPainter old) => false;
}

// ================================================================ 小部件

/// 视频上方的标签：循环计数、“已镜像”。
class SkinBadge extends StatelessWidget {
  const SkinBadge(this.text, {super.key, this.small = false});

  final String text;
  final bool small;

  @override
  Widget build(BuildContext context) {
    final skin = SkinScope.of(context);
    final style = TextStyle(
      fontFamily: skin.displayFont,
      fontFamilyFallback: skin.displayFallback,
      fontSize: small ? 13 : 18,
      height: 1.1,
    );
    final pad = EdgeInsets.symmetric(
      horizontal: small ? 10 : 16,
      vertical: small ? 4 : 7,
    );
    switch (skin.id) {
      case SkinId.classic:
        return DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.6),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: small ? 10 : 14,
              vertical: small ? 4 : 6,
            ),
            child: Text(
              text,
              style: TextStyle(
                color: Colors.white,
                fontSize: small ? 12 : 16,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        );
      case SkinId.stage:
        return Container(
          padding: pad,
          decoration: BoxDecoration(
            color: skin.background.withValues(alpha: 0.75),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: skin.secondary, width: 1.5),
            boxShadow: [
              BoxShadow(
                color: skin.secondary.withValues(alpha: 0.5),
                blurRadius: 12,
              ),
            ],
          ),
          child: Text(
            text,
            style: style.copyWith(color: Colors.white, letterSpacing: 1),
          ),
        );
      case SkinId.manga:
        return Transform.rotate(
          angle: small ? 0 : -0.035,
          child: Container(
            padding: pad,
            decoration: BoxDecoration(
              color: Colors.white,
              border: Border.all(color: skin.ink, width: 2.5),
              boxShadow: [
                BoxShadow(color: skin.ink, offset: const Offset(3, 3)),
              ],
            ),
            child: Text(text, style: style.copyWith(color: skin.ink)),
          ),
        );
      case SkinId.candy:
        return Container(
          padding: pad,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.92),
            borderRadius: BorderRadius.circular(999),
            boxShadow: [
              BoxShadow(
                color: skin.primary.withValues(alpha: 0.35),
                blurRadius: 10,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: Text(text, style: style.copyWith(color: skin.primary)),
        );
    }
  }
}

/// 视频角落的圆按钮。
class SkinOverlayButton extends StatelessWidget {
  const SkinOverlayButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final skin = SkinScope.of(context);
    final (Color bg, Color fg, BorderSide side) = switch (skin.id) {
      SkinId.classic => (
        Colors.black.withValues(alpha: 0.55),
        active ? skin.colorA : Colors.white,
        BorderSide.none,
      ),
      SkinId.stage => (
        skin.background.withValues(alpha: 0.6),
        active ? skin.secondary : Colors.white,
        BorderSide(
          color: active ? skin.secondary : Colors.white.withValues(alpha: 0.25),
        ),
      ),
      SkinId.manga => (
        active ? skin.backgroundAlt : Colors.white,
        skin.ink,
        BorderSide(color: skin.ink, width: 2.5),
      ),
      SkinId.candy => (
        active ? skin.primary : Colors.white.withValues(alpha: 0.9),
        active ? Colors.white : skin.primary,
        BorderSide.none,
      ),
    };
    return IconButton(
      icon: Icon(icon),
      tooltip: tooltip,
      onPressed: onPressed,
      style: IconButton.styleFrom(
        backgroundColor: bg,
        foregroundColor: fg,
        side: side,
        shape: skin.id == SkinId.manga
            ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(8))
            : const CircleBorder(),
      ),
    );
  }
}

/// 大播放键。
class SkinPlayButton extends StatelessWidget {
  const SkinPlayButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.compact = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  /// 屏幕上放不下时用小一号的（60dp），给其他几行让地方。
  final bool compact;

  static const double _compactSize = 60;

  /// 平常的大小。
  static double fullSize(Skin skin) => skin.id == SkinId.classic ? 72 : 76;

  @override
  Widget build(BuildContext context) {
    final skin = SkinScope.of(context);
    if (skin.id == SkinId.classic) {
      final scheme = Theme.of(context).colorScheme;
      final size = compact ? _compactSize : fullSize(skin);
      return SizedBox(
        width: size,
        height: size,
        child: IconButton.filled(
          icon: Icon(icon),
          tooltip: tooltip,
          iconSize: compact ? 34 : 40,
          style: IconButton.styleFrom(
            backgroundColor: scheme.primary,
            foregroundColor: scheme.onPrimary,
          ),
          onPressed: onPressed,
        ),
      );
    }
    final size = compact ? _compactSize : fullSize(skin);
    final BoxDecoration deco = switch (skin.id) {
      SkinId.classic => const BoxDecoration(), // 上面已经处理
      SkinId.stage => BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [skin.primary, const Color(0xFF8B5CFF)],
        ),
        boxShadow: [
          BoxShadow(color: skin.primary.withValues(alpha: 0.6), blurRadius: 22),
        ],
      ),
      SkinId.manga => BoxDecoration(
        color: skin.primary,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: skin.ink, width: 3),
        boxShadow: [BoxShadow(color: skin.ink, offset: const Offset(4, 4))],
      ),
      SkinId.candy => BoxDecoration(
        shape: BoxShape.circle,
        color: skin.primary,
        border: Border.all(color: Colors.white, width: 5),
        boxShadow: [
          BoxShadow(
            color: skin.primary.withValues(alpha: 0.45),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
    };
    return Tooltip(
      message: tooltip,
      // 阴影/光晕画在 DecoratedBox 上；Ink 的阴影会被裁成方块。
      child: DecoratedBox(
        decoration: deco,
        child: Material(
          type: MaterialType.transparency,
          shape: skin.id == SkinId.manga
              ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))
              : const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: SizedBox(
              width: size,
              height: size,
              child: Icon(icon, size: compact ? 34 : 42, color: Colors.white),
            ),
          ),
        ),
      ),
    );
  }
}

// ================================================================ 首页标题

/// 首页的大标题，每个皮肤一种做法。
class SkinHeroTitle extends StatelessWidget {
  const SkinHeroTitle(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final skin = SkinScope.of(context);
    final base = TextStyle(
      fontFamily: skin.displayFont,
      fontFamilyFallback: skin.displayFallback,
      fontSize: 58,
      height: 1.1,
    );
    switch (skin.id) {
      case SkinId.classic:
        final theme = Theme.of(context);
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.music_video_outlined,
              size: 88,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: 16),
            Text(text, style: theme.textTheme.headlineMedium),
          ],
        );
      case SkinId.stage:
        return ShaderMask(
          blendMode: BlendMode.srcIn,
          shaderCallback: (r) => LinearGradient(
            colors: [skin.primary, Colors.white, skin.secondary],
            stops: const [0.05, 0.5, 0.95],
          ).createShader(r),
          child: Text(
            text,
            style: base.copyWith(
              shadows: [Shadow(color: skin.primary, blurRadius: 24)],
            ),
          ),
        );
      case SkinId.manga:
        return SizedBox(
          width: 320,
          height: 210,
          child: CustomPaint(
            painter: _SpeedLinesPainter(skin),
            child: Center(
              child: CustomPaint(
                painter: _BubblePainter(skin),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(26, 14, 26, 30),
                  child: Text(text, style: base.copyWith(color: skin.ink)),
                ),
              ),
            ),
          ),
        );
      case SkinId.candy:
        return SizedBox(
          width: 320,
          height: 120,
          child: CustomPaint(
            painter: _HeroSparklesPainter(skin),
            child: Center(
              child: Text(
                text,
                style: base.copyWith(
                  color: skin.primary,
                  shadows: [
                    const Shadow(color: Colors.white, offset: Offset(0, 3)),
                    Shadow(
                      color: skin.primary.withValues(alpha: 0.35),
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
    }
  }
}

/// 漫画的集中线：从四周射向中心，中间留白。
class _SpeedLinesPainter extends CustomPainter {
  _SpeedLinesPainter(this.skin);
  final Skin skin;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final rnd = math.Random(3);
    final paint = Paint()..color = skin.ink;
    final outer = size.longestSide * 0.75;
    for (var i = 0; i < 64; i++) {
      final a = i * 2 * math.pi / 64 + rnd.nextDouble() * 0.05;
      final inner = size.shortestSide * (0.42 + rnd.nextDouble() * 0.12);
      final w = 0.6 + rnd.nextDouble() * 1.8;
      final dir = Offset(math.cos(a), math.sin(a));
      final perp = Offset(-dir.dy, dir.dx) * w;
      final p0 = c + dir * inner;
      final p1 = c + dir * outer;
      // 细长三角形：里尖外粗。
      final path = Path()
        ..moveTo(p0.dx, p0.dy)
        ..lineTo(p1.dx + perp.dx, p1.dy + perp.dy)
        ..lineTo(p1.dx - perp.dx, p1.dy - perp.dy)
        ..close();
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(_SpeedLinesPainter old) => false;
}

/// 漫画对话框：圆角框 + 小尾巴 + 墨线 + 硬阴影。
class _BubblePainter extends CustomPainter {
  _BubblePainter(this.skin);
  final Skin skin;

  Path _shape(Size size, Offset shift) {
    final body = RRect.fromRectAndRadius(
      Rect.fromLTWH(shift.dx, shift.dy, size.width, size.height - 16),
      const Radius.circular(40),
    );
    final tailX = size.width * 0.3 + shift.dx;
    final tail = Path()
      ..moveTo(tailX, size.height - 18 + shift.dy)
      ..lineTo(tailX - 14, size.height + shift.dy)
      ..lineTo(tailX + 18, size.height - 18 + shift.dy)
      ..close();
    return Path.combine(PathOperation.union, Path()..addRRect(body), tail);
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawPath(
      _shape(size, const Offset(5, 5)),
      Paint()..color = skin.ink,
    );
    final s = _shape(size, Offset.zero);
    canvas.drawPath(s, Paint()..color = Colors.white);
    canvas.drawPath(
      s,
      Paint()
        ..color = skin.ink
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.5,
    );
  }

  @override
  bool shouldRepaint(_BubblePainter old) => false;
}

class _HeroSparklesPainter extends CustomPainter {
  _HeroSparklesPainter(this.skin);
  final Skin skin;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()..color = skin.secondary;
    final h = Paint()..color = skin.primary;
    paintSparkle(canvas, Offset(size.width * 0.06, size.height * 0.25), 14, p);
    paintSparkle(canvas, Offset(size.width * 0.94, size.height * 0.75), 12, p);
    paintSparkle(canvas, Offset(size.width * 0.85, size.height * 0.12), 7, h);
    paintHeart(canvas, Offset(size.width * 0.12, size.height * 0.82), 9, h);
  }

  @override
  bool shouldRepaint(_HeroSparklesPainter old) => false;
}

// ================================================================ 风格选择

/// 风格小卡片，两个一行，点一下立即换风格。
class SkinPicker extends StatelessWidget {
  const SkinPicker({super.key});

  @override
  Widget build(BuildContext context) {
    final current = SkinScope.of(context);
    final controller = SkinScope.controllerOf(context);
    Widget card(Skin s) => Expanded(
      child: _SkinCard(
        skin: s,
        selected: s.id == current.id,
        onTap: () => controller.select(s.id),
      ),
    );
    const all = Skin.all;
    return Column(
      children: [
        for (var i = 0; i < all.length; i += 2) ...[
          if (i > 0) const SizedBox(height: 10),
          Row(
            children: [
              card(all[i]),
              const SizedBox(width: 10),
              if (i + 1 < all.length) card(all[i + 1]) else const Spacer(),
            ],
          ),
        ],
      ],
    );
  }
}

class _SkinCard extends StatelessWidget {
  const _SkinCard({
    required this.skin,
    required this.selected,
    required this.onTap,
  });

  final Skin skin;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final outer = SkinScope.of(context);
    return Semantics(
      selected: selected,
      button: true,
      label: '界面风格：${skin.name}',
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          height: 84,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected
                  ? outer.primary
                  : outer.muted.withValues(alpha: 0.3),
              width: selected ? 3 : 1.5,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: SkinScope(
            controller: _FixedSkin.of(skin),
            child: SkinBackdrop(
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        _dot(skin.primary),
                        const SizedBox(width: 4),
                        _dot(skin.secondary),
                        const Spacer(),
                        if (selected)
                          Icon(
                            Icons.check_circle,
                            size: 20,
                            color: skin.primary,
                          ),
                      ],
                    ),
                    const Spacer(),
                    Text(
                      skin.name,
                      maxLines: 2,
                      style: TextStyle(
                        fontFamily: skin.displayFont,
                        fontFamilyFallback: skin.displayFallback,
                        fontSize: 16,
                        height: 1.15,
                        color: skin.ink,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _dot(Color c) => Container(
    width: 14,
    height: 14,
    decoration: BoxDecoration(
      color: c,
      shape: BoxShape.circle,
      border: skin.id == SkinId.manga
          ? Border.all(color: skin.ink, width: 1.5)
          : null,
    ),
  );
}

/// 选择卡片里预览别的皮肤用。
class _FixedSkin extends SkinController {
  _FixedSkin(Skin skin) {
    value = skin;
  }

  static final Map<SkinId, _FixedSkin> _cache = {};
  static _FixedSkin of(Skin skin) =>
      _cache.putIfAbsent(skin.id, () => _FixedSkin(skin));
}

/// 底部导航栏跟着皮肤走（OPT-14 2.3）：深色皮肤深底浅图标，浅色皮肤（漫画、糖果）浅底深图标。
/// 不要系统自己垫的那条灰色（Android 15 起三键导航时按窗口底色垫一层半透明的条，图标却按深色
/// 界面画成白的，浅色系统主题下几乎看不见）。Android 14 及以下照旧由系统画。
SystemUiOverlayStyle navBarStyle(Skin skin) {
  final dark = skin.brightness == Brightness.dark;
  return SystemUiOverlayStyle(
    systemNavigationBarColor: skin.background,
    systemNavigationBarDividerColor: Colors.transparent,
    systemNavigationBarIconBrightness: dark
        ? Brightness.light
        : Brightness.dark,
    systemNavigationBarContrastEnforced: false,
  );
}

/// 录制页、对比页、全屏：黑底浅图标。
const SystemUiOverlayStyle darkNavBarStyle = SystemUiOverlayStyle(
  systemNavigationBarColor: Colors.black,
  systemNavigationBarDividerColor: Colors.transparent,
  systemNavigationBarIconBrightness: Brightness.light,
  systemNavigationBarContrastEnforced: false,
);
