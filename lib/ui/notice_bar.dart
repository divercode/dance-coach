// 播放页的提示条（BUG-06 2.3）：显示在画面区域的上部，不挡下面的操作，时间到了一定消失。
//
// 不用 SnackBar：它贴底，压住播放键和全屏底栏；带按钮时 material_ui 默认一直不消失。

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../skin/skin.dart';

/// 一条提示。
@immutable
class Notice {
  const Notice(this.message, {this.actionLabel, this.onAction});

  final String message;

  /// 按钮上的字；没有按钮时为 null。
  final String? actionLabel;
  final VoidCallback? onAction;
}

/// 管着现在显示哪一条、什么时候消失。同一时间只有一条，新的直接换掉旧的。
class NoticeController extends ChangeNotifier {
  static const Duration shortTime = Duration(seconds: 4);
  static const Duration longTime = Duration(seconds: 8);

  Notice? _current;
  Timer? _timer;
  final ValueNotifier<double> _extent = ValueNotifier(0);

  /// 现在显示的提示；没有时为 null。
  Notice? get current => _current;

  /// 提示条下沿离它所在画面（Stack）顶边多远，没有提示时是 0。
  /// 画面上别的东西（远看模式的大字板）照着它往下让。
  /// 跟着控件滑动的那一小会儿，报的是滑到以后的位置：照着让的只要挪一次，不用一帧帧跟着动。
  ValueListenable<double> get extent => _extent;

  /// 显示一条提示。带按钮的、[long] 的留 8 秒，其他 4 秒。
  void show(
    String message, {
    String? actionLabel,
    VoidCallback? onAction,
    bool long = false,
  }) {
    final hasAction = actionLabel != null && onAction != null;
    _timer?.cancel();
    _timer = Timer(long || hasAction ? longTime : shortTime, hide);
    _current = Notice(
      message,
      actionLabel: hasAction ? actionLabel : null,
      onAction: hasAction ? onAction : null,
    );
    notifyListeners();
  }

  void hide() {
    _timer?.cancel();
    _timer = null;
    if (_current == null) return;
    _current = null;
    _extent.value = 0;
    notifyListeners();
  }

  /// 收起没有按钮的提示；有按钮的留着，还要点它。
  void hidePlain() {
    if (_current?.actionLabel == null) hide();
  }

  /// 排版完才知道多高；这时提示可能已经没了，不能再把 0 改回去。
  void _measured(double value) {
    if (_current != null) _extent.value = value;
  }

  @override
  void dispose() {
    _timer?.cancel();
    _current = null;
    _extent.dispose();
    super.dispose();
  }
}

/// 提示条本身：放在画面的 Stack 里，铺满整个 Stack，卡片居中靠上。
///
/// 背景和文字不接点击，点上去等于点下面的东西；只有按钮能点。
class NoticeBar extends StatelessWidget {
  const NoticeBar({
    super.key,
    required this.controller,
    this.top = 12,
    this.bottom = 12,
    this.maxWidth = 480,
    this.compact = false,
  });

  final NoticeController controller;

  /// 离 Stack 顶边多远：让开顶部按钮、拍号。改了会跟着滑过去。
  final double top;

  /// 底下留多少：让开底栏。放不下时文字少显示几行，不会压上去。
  final double bottom;

  final double maxWidth;

  /// 倒计时、休息时挪到最上面，给大数字让地方（FEAT-07 2.3）：最多两行，长的省略，按钮还在。
  /// 这时它盖着顶上那排按钮。带按钮的，点在字上什么都不做，免得点偏了点到底下看不见的；
  /// 没有按钮的照旧不拦点击（BUG-06 2.3 第 2 条）。
  final bool compact;

  static const double _fontSize = 14;
  static const double _lineHeight = 1.35;
  static const double _textPad = 9;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final notice = controller.current;
      if (notice == null) return const SizedBox.shrink();
      return Padding(
        padding: EdgeInsets.only(bottom: bottom),
        child: Align(
          alignment: Alignment.topCenter,
          // 和大字板的移动同一个时长，全屏控件显示 / 隐藏时两个不会撞上。
          child: AnimatedPadding(
            duration: const Duration(milliseconds: 200),
            padding: EdgeInsets.fromLTRB(12, top, 12, 0),
            child: ReportHeight(
              onHeight: (h) => controller._measured(top + h),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxWidth),
                // 再大的字体，窄屏上一条提示就要占掉半个画面了。
                child: MediaQuery.withClampedTextScaling(
                  maxScaleFactor: 1.3,
                  child: LayoutBuilder(
                    builder: (context, box) =>
                        _card(context, notice, box.maxHeight),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );

  Widget _card(BuildContext context, Notice notice, double maxHeight) {
    final skin = SkinScope.of(context);
    // 不透明：视频画面亮的暗的都有，半透明的看不清。
    final stage = skin.id == SkinId.stage;
    final background = stage ? skin.surfaceHigh : skin.ink;
    final foreground = stage ? skin.ink : skin.background;
    // 排版时每行会取整，往大了算，不然行数多时最后一行被切掉半截。
    final line = (MediaQuery.textScalerOf(context).scale(_fontSize) * _lineHeight)
        .ceilToDouble();
    final fits = maxHeight.isFinite
        ? ((maxHeight - 2 * _textPad) / line).floor()
        : 6;
    final lines = compact ? math.min(fits, 2) : fits;
    return Stack(
      key: const ValueKey('notice-card'),
      children: [
        Positioned.fill(
          child: IgnorePointer(
            ignoring: !compact || notice.actionLabel == null,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: background,
                borderRadius: BorderRadius.circular(
                  skin.id == SkinId.manga ? skin.radius : 18,
                ),
                // 画面是黑的时候靠这圈边认出来
                border: Border.all(color: foreground.withValues(alpha: 0.3)),
              ),
            ),
          ),
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: IgnorePointer(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    16,
                    _textPad,
                    notice.actionLabel == null ? 16 : 8,
                    _textPad,
                  ),
                  child: Semantics(
                    container: true,
                    liveRegion: true,
                    child: Text(
                      notice.message,
                      maxLines: lines < 1 ? 1 : lines,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: foreground,
                        fontSize: _fontSize,
                        height: _lineHeight,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (notice.actionLabel case final label?)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: TextButton(
                  onPressed: () {
                    controller.hide();
                    notice.onAction?.call();
                  },
                  style: TextButton.styleFrom(
                    backgroundColor: skin.primary,
                    foregroundColor: skin.onPrimary,
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    textStyle: const TextStyle(
                      fontSize: _fontSize,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  child: Text(label, maxLines: 1, softWrap: false),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// 排版后报告自己的高度（画完这一帧才报）。提示条、全屏的顶栏和底栏用它。
class ReportHeight extends SingleChildRenderObjectWidget {
  const ReportHeight({super.key, required this.onHeight, required super.child});

  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderReportHeight(onHeight);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderObject renderObject,
  ) => (renderObject as _RenderReportHeight)
    ..onHeight = onHeight
    .._report(); // 高度没变也再报一次：提示条换了位置，报的数要跟着变
}

class _RenderReportHeight extends RenderProxyBox {
  _RenderReportHeight(this.onHeight);

  ValueChanged<double> onHeight;

  @override
  void performLayout() {
    super.performLayout();
    _report();
  }

  // 排版途中不能让别人重建，等这一帧画完再报。
  void _report() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (attached && hasSize) onHeight(size.height);
  });
}
