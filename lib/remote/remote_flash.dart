import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../skin/skin.dart';
import 'remote_keys.dart';

/// 动作的图标。播放 / 暂停默认用播放图标，知道结果时由调用方换成暂停。
IconData remoteActionIcon(RemoteAction action) => switch (action) {
  RemoteAction.playPause => Icons.play_arrow_rounded,
  RemoteAction.restart => Icons.replay_rounded,
  RemoteAction.next => Icons.skip_next_rounded,
  RemoteAction.previous => Icons.skip_previous_rounded,
};

/// 遥控动作提示：[show] 一次，[RemoteFlash] 就在画面中间闪 [duration]。
class RemoteFlashController extends ChangeNotifier {
  static const duration = Duration(milliseconds: 600);

  Timer? _timer;
  IconData? _icon;
  String _label = '';

  bool get visible => _icon != null;
  IconData? get icon => _icon;
  String get label => _label;

  /// [label]、[icon] 不给就用动作自己的。最好给出结果，例如“暂停”“下一段”，离得远也知道发生了什么。
  void show(RemoteAction action, {String? label, IconData? icon}) {
    _icon = icon ?? remoteActionIcon(action);
    _label = label ?? action.label;
    _timer?.cancel();
    _timer = Timer(duration, () {
      _icon = null;
      notifyListeners();
    });
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

/// 盖在画面上的动作提示，放进 Stack 里（外面套 Positioned.fill）。不拦点击。
///
/// 直接出现、直接消失，不做淡入淡出：播放和起播时半透明过渡会让画面卡一下（OPT-06）。
class RemoteFlash extends StatelessWidget {
  const RemoteFlash({super.key, required this.controller});

  final RemoteFlashController controller;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final icon = controller.icon;
          if (icon == null) return const SizedBox.shrink();
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(8),
              // 竖屏时视频很矮、字又大，装不下就整体缩小。
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: _FlashCard(icon: icon, label: controller.label),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _FlashCard extends StatelessWidget {
  const _FlashCard({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final skin = SkinScope.of(context);
    // 按屏幕短边算，横竖屏一样大；不看视频框，小视频框里才不会变成看不清的小字。
    final side = MediaQuery.sizeOf(context).shortestSide;
    final textSize = side * 0.14;
    final foreground = switch (skin.id) {
      SkinId.classic || SkinId.stage => Colors.white,
      SkinId.manga => skin.ink,
      SkinId.candy => skin.primary,
    };
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: side * 0.08,
        vertical: side * 0.035,
      ),
      decoration: _decoration(skin, side),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: side * 0.24, color: foreground),
          Text(
            label,
            maxLines: 1,
            // 已经按屏幕放到很大了，不再跟着系统字体放大。
            textScaler: TextScaler.noScaling,
            style: TextStyle(
              fontFamily: skin.displayFont,
              fontFamilyFallback: skin.displayFallback,
              fontSize: textSize,
              height: 1.15,
              fontWeight: skin.displayFont == null ? FontWeight.w800 : null,
              color: foreground,
              // 播放页外层没有 Material 时文字会带黄色下划线。
              decoration: TextDecoration.none,
            ),
          ),
        ],
      ),
    );
  }

  BoxDecoration _decoration(Skin skin, double side) => switch (skin.id) {
    // 快到不透明：倒计时的大数字也是白的，透出来就和动作名混在一起。
    SkinId.classic => BoxDecoration(
      color: Colors.black.withValues(alpha: 0.92),
      borderRadius: BorderRadius.circular(side * 0.06),
    ),
    SkinId.stage => BoxDecoration(
      color: skin.background.withValues(alpha: 0.85),
      borderRadius: BorderRadius.circular(side * 0.06),
      border: Border.all(color: skin.secondary, width: 2),
      boxShadow: [
        BoxShadow(
          color: skin.secondary.withValues(alpha: 0.5),
          blurRadius: 12,
        ),
      ],
    ),
    SkinId.manga => BoxDecoration(
      color: Colors.white,
      border: Border.all(color: skin.ink, width: 3),
      boxShadow: [BoxShadow(color: skin.ink, offset: const Offset(5, 5))],
    ),
    SkinId.candy => BoxDecoration(
      color: Colors.white.withValues(alpha: 0.94),
      borderRadius: BorderRadius.circular(side * 0.1),
      boxShadow: [
        BoxShadow(
          color: skin.primary.withValues(alpha: 0.35),
          blurRadius: 10,
          offset: const Offset(0, 3),
        ),
      ],
    ),
  };
}
