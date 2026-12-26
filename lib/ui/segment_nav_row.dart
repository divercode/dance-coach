// 换段行（FEAT-07 2.2）和播放键两侧按钮的图标选择（2.1）。

import 'package:material_ui/material_ui.dart';

import '../beat/beat_grid.dart';
import '../practice_engine.dart' show PracticePhase;
import '../practice_moves.dart';

/// 上一段、练这个八拍、下一段。放在分解练习进度那一行的位置，高度也一样，两者换着显示时控制区不跳。
class SegmentNavRow extends StatelessWidget {
  const SegmentNavRow({
    super.key,
    required this.nav,
    required this.onShift,
    required this.onPracticeHere,
  });

  final SegmentNav nav;

  /// 换段：-1 上一段，1 下一段。
  final ValueChanged<int> onShift;
  final VoidCallback onPracticeHere;

  @override
  Widget build(BuildContext context) {
    if (!nav.visible) return const SizedBox.shrink();
    final prev = nav.prev;
    final here = nav.here;
    final next = nav.next;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: SizedBox(
        height: 48,
        child: Row(
          spacing: 6,
          children: [
            if (prev != null)
              Expanded(
                child: _NavItem(
                  button: prev,
                  leading: Icons.chevron_left,
                  onPressed: () => onShift(-1),
                ),
              ),
            if (here != null)
              Expanded(
                child: _NavItem(
                  button: here,
                  outlined: true,
                  onPressed: onPracticeHere,
                ),
              ),
            if (next != null)
              Expanded(
                child: _NavItem(
                  button: next,
                  trailing: Icons.chevron_right,
                  onPressed: () => onShift(1),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.button,
    required this.onPressed,
    this.leading,
    this.trailing,
    this.outlined = false,
  });

  final NavButton button;
  final VoidCallback onPressed;
  final IconData? leading;
  final IconData? trailing;
  final bool outlined;

  @override
  Widget build(BuildContext context) {
    // 字体、颜色、形状都用皮肤主题里的，这里只收紧尺寸，三个按钮才能并排放进 360dp。
    const style = ButtonStyle(
      padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 4)),
      minimumSize: WidgetStatePropertyAll(Size(0, 40)),
      // 看起来 40 高，点击范围补到 48。
      tapTargetSize: MaterialTapTargetSize.padded,
      visualDensity: VisualDensity.standard,
    );
    final onPressed = button.enabled ? this.onPressed : null;
    // 字体调大、皮肤字体偏宽时整体缩小，不换行、不截断。
    final child = FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (leading != null) Icon(leading, size: 22),
          Text(button.label, maxLines: 1, style: const TextStyle(fontSize: 15)),
          if (trailing != null) Icon(trailing, size: 22),
        ],
      ),
    );
    // 合成一个节点，读屏软件把名字和说明一起读，不会停两次。
    return MergeSemantics(
      child: Tooltip(
        message: button.tooltip,
        child: outlined
            ? OutlinedButton(onPressed: onPressed, style: style, child: child)
            : TextButton(onPressed: onPressed, style: style, child: child),
      ),
    );
  }
}

// ---------------------------------------------------------------- 播放键两侧的按钮

/// 播放键两侧的按钮做什么。
enum SideAction { eight, frame }

class SideButton {
  const SideButton(this.icon, this.tooltip, this.action);

  final IconData icon;
  final String tooltip;
  final SideAction action;
}

/// 播放键左边（[direction] 为负）或右边（为正）的按钮现在是什么。
///
/// 练着的时候是退、进一个八拍，停着时是逐帧；全屏不放逐帧，一直是八拍。
/// 八拍用双三角，逐帧沿用原来带竖线的图标，换了状态一眼能看出来。
SideButton sideButton({
  required int direction,
  required PracticePhase phase,
  required BeatGrid? grid,
  required bool fullscreen,
}) {
  final back = direction < 0;
  final stopped = switch (phase) {
    PracticePhase.idle ||
    PracticePhase.paused ||
    PracticePhase.finished => true,
    PracticePhase.playing ||
    PracticePhase.countdown ||
    PracticePhase.resting => false,
  };
  if (stopped && !fullscreen) {
    return back
        ? const SideButton(Icons.skip_previous, '上一帧', SideAction.frame)
        : const SideButton(Icons.skip_next, '下一帧', SideAction.frame);
  }
  final what = switch (grid?.beatsPerBar) {
    null => ' ${kMoveStep.inSeconds} 秒',
    8 => '一个八拍',
    _ => '一个四拍',
  };
  return back
      ? SideButton(Icons.fast_rewind, '退$what', SideAction.eight)
      : SideButton(Icons.fast_forward, '进$what', SideAction.eight);
}
