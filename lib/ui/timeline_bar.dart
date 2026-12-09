import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../skin/skin.dart';

/// 时间轴：显示播放进度、A/B 点和 AB 区间，点按或拖动可跳转。
/// 颜色和形状跟着当前皮肤走。
class TimelineBar extends StatelessWidget {
  const TimelineBar({
    super.key,
    required this.duration,
    required this.position,
    required this.onSeek,
    this.a,
    this.b,
    this.height = 50,
  });

  final Duration duration;
  final ValueListenable<Duration> position;
  final ValueChanged<Duration> onSeek;
  final Duration? a;
  final Duration? b;
  final double height;

  static const double _inset = 14;

  void _seekAt(double dx, double width) {
    final usable = width - _inset * 2;
    if (usable <= 0 || duration <= Duration.zero) return;
    final fraction = ((dx - _inset) / usable).clamp(0.0, 1.0);
    onSeek(
      Duration(milliseconds: (duration.inMilliseconds * fraction).round()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final skin = SkinScope.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) => _seekAt(d.localPosition.dx, width),
          onHorizontalDragStart: (d) => _seekAt(d.localPosition.dx, width),
          onHorizontalDragUpdate: (d) => _seekAt(d.localPosition.dx, width),
          child: ValueListenableBuilder<Duration>(
            valueListenable: position,
            builder: (context, pos, _) => CustomPaint(
              size: Size(width, height),
              painter: _TimelinePainter(
                duration: duration,
                position: pos,
                a: a,
                b: b,
                inset: _inset,
                skin: skin,
                scheme: Theme.of(context).colorScheme,
              ),
            ),
          ),
        );
      },
    );
  }
}

class _TimelinePainter extends CustomPainter {
  _TimelinePainter({
    required this.duration,
    required this.position,
    required this.a,
    required this.b,
    required this.inset,
    required this.skin,
    required this.scheme,
  });

  final Duration duration;
  final Duration position;
  final Duration? a;
  final Duration? b;
  final double inset;
  final Skin skin;
  final ColorScheme scheme;

  double _x(Duration d, Size size) {
    final total = duration.inMilliseconds;
    if (total <= 0) return inset;
    final f = (d.inMilliseconds / total).clamp(0.0, 1.0);
    return inset + (size.width - inset * 2) * f;
  }

  /// 经典界面：改版前的细轨道、小圆头、小号粗体字母。
  void _paintClassic(Canvas canvas, Size size) {
    final cy = size.height / 2 + 6;
    const trackH = 6.0;
    final left = inset;
    final right = size.width - inset;

    RRect bar(double x0, double x1, double h) => RRect.fromRectAndRadius(
      Rect.fromLTRB(x0, cy - h / 2, x1, cy + h / 2),
      Radius.circular(h / 2),
    );

    canvas.drawRRect(
      bar(left, right, trackH),
      Paint()..color = scheme.surfaceContainerHighest,
    );

    final hasA = a != null;
    final hasB = b != null;
    if (hasA || hasB) {
      final xa = hasA ? _x(a!, size) : left;
      final xb = hasB ? _x(b!, size) : right;
      canvas.drawRRect(
        bar(xa, xb, trackH + 8),
        Paint()..color = skin.colorA.withValues(alpha: 0.22),
      );
    }

    final xp = _x(position, size);
    canvas.drawRRect(bar(left, xp, trackH), Paint()..color = scheme.primary);

    var nudge = 0.0;
    if (hasA && hasB) {
      final gap = _x(b!, size) - _x(a!, size);
      if (gap < 14) nudge = (14 - gap) / 2;
    }

    void marker(Duration d, Color color, String text, double shift) {
      final x = _x(d, size);
      canvas.drawLine(
        Offset(x, 14),
        Offset(x, size.height - 2),
        Paint()
          ..color = color
          ..strokeWidth = 2.5,
      );
      final painter = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            color: color,
            fontSize: 11,
            fontWeight: FontWeight.w800,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final dx = (x + shift - painter.width / 2)
          .clamp(0.0, size.width - painter.width)
          .toDouble();
      painter.paint(canvas, Offset(dx, 0));
    }

    if (hasA) marker(a!, skin.colorA, 'A', -nudge);
    if (hasB) marker(b!, skin.colorB, 'B', nudge);

    canvas.drawCircle(Offset(xp, cy), 8, Paint()..color = scheme.onSurface);
    canvas.drawCircle(Offset(xp, cy), 4, Paint()..color = scheme.primary);
  }

  void _label(Canvas canvas, String text, double x, Color color, Size size) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: color,
          fontSize: 14,
          fontFamily: skin.displayFont,
          fontFamilyFallback: skin.displayFallback,
          height: 1,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final dx = (x - painter.width / 2)
        .clamp(0.0, size.width - painter.width)
        .toDouble();
    painter.paint(canvas, Offset(dx, 0));
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (skin.id == SkinId.classic) {
      _paintClassic(canvas, size);
      return;
    }
    final cy = size.height / 2 + 7;
    final manga = skin.id == SkinId.manga;
    final trackH = manga ? 10.0 : 8.0;
    final left = inset;
    final right = size.width - inset;

    RRect bar(double x0, double x1, double h) => RRect.fromRectAndRadius(
      Rect.fromLTRB(x0, cy - h / 2, x1, cy + h / 2),
      Radius.circular(manga ? 2 : h / 2),
    );

    // 轨道
    final trackColor = switch (skin.id) {
      SkinId.classic || SkinId.stage => skin.surfaceHigh,
      SkinId.manga => Colors.white,
      SkinId.candy => Colors.white,
    };
    canvas.drawRRect(bar(left, right, trackH), Paint()..color = trackColor);

    // AB 区间
    final hasA = a != null;
    final hasB = b != null;
    if (hasA || hasB) {
      final xa = hasA ? _x(a!, size) : left;
      final xb = hasB ? _x(b!, size) : right;
      canvas.drawRRect(
        bar(xa, xb, trackH + 10),
        Paint()..color = skin.colorA.withValues(alpha: manga ? 0.3 : 0.25),
      );
    }

    // 已播放部分
    final xp = _x(position, size);
    final played = Paint();
    if (skin.id == SkinId.stage) {
      played.shader = LinearGradient(colors: [skin.primary, skin.secondary])
          .createShader(Rect.fromLTRB(left, 0, right, size.height));
    } else {
      played.color = skin.primary;
    }
    if (xp > left) {
      if (skin.glow) {
        canvas.drawRRect(
          bar(left, xp, trackH),
          Paint()
            ..color = skin.primary.withValues(alpha: 0.6)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
        );
      }
      canvas.drawRRect(bar(left, xp, trackH), played);
    }

    if (manga) {
      canvas.drawRRect(
        bar(left, right, trackH),
        Paint()
          ..color = skin.ink
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    }

    // A、B 挨得太近时把两个字母往两边推开，免得叠在一起。
    var nudge = 0.0;
    if (hasA && hasB) {
      final gap = _x(b!, size) - _x(a!, size);
      if (gap < 16) nudge = (16 - gap) / 2;
    }

    void marker(Duration d, Color color, String text, double labelShift) {
      final x = _x(d, size);
      canvas.drawLine(
        Offset(x, 17),
        Offset(x, size.height - 2),
        Paint()
          ..color = manga ? skin.ink : color
          ..strokeWidth = manga ? 4.5 : 3,
      );
      if (manga) {
        canvas.drawLine(
          Offset(x, 18),
          Offset(x, size.height - 3),
          Paint()
            ..color = color
            ..strokeWidth = 2.5,
        );
      }
      _label(canvas, text, x + labelShift, color, size);
    }

    if (hasA) marker(a!, skin.colorA, 'A', -nudge);
    if (hasB) marker(b!, skin.colorB, 'B', nudge);

    // 播放头
    final head = Offset(xp, cy);
    switch (skin.id) {
      case SkinId.classic || SkinId.stage:
        canvas.drawCircle(
          head,
          12,
          Paint()
            ..color = skin.secondary.withValues(alpha: 0.7)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8),
        );
        canvas.drawCircle(head, 8, Paint()..color = Colors.white);
      case SkinId.manga:
        canvas.drawCircle(head, 10, Paint()..color = Colors.white);
        canvas.drawCircle(
          head,
          10,
          Paint()
            ..color = skin.ink
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3,
        );
      case SkinId.candy:
        canvas.drawCircle(
          head + const Offset(0, 2),
          11,
          Paint()
            ..color = skin.primary.withValues(alpha: 0.35)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
        );
        canvas.drawCircle(head, 11, Paint()..color = Colors.white);
        canvas.drawCircle(head, 6, Paint()..color = skin.primary);
    }
  }

  @override
  bool shouldRepaint(_TimelinePainter old) =>
      old.position != position ||
      old.duration != duration ||
      old.a != a ||
      old.b != b ||
      old.skin.id != skin.id;
}
