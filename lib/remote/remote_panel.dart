import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'remote_controller.dart';
import 'remote_flash.dart';
import 'remote_keys.dart';
import 'remote_settings.dart';

/// 打开“遥控器”面板（设置面板里的入口点这里）。
Future<void> showRemotePanel(BuildContext context, RemoteController remote) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => DraggableScrollableSheet(
      expand: false,
      // 横屏时七成高只够放开头的说明，试键的结果在屏幕外，按了看不到反应。
      initialChildSize: MediaQuery.sizeOf(context).height < 480 ? 0.92 : 0.7,
      maxChildSize: 0.92,
      builder: (context, scroll) => PrimaryScrollController(
        controller: scroll,
        child: RemotePanel(remote: remote),
      ),
    ),
  );
}

/// “按一下试试”收到按键后，键名下面的那句话。
String remoteTrialText(RemoteTrialKey pressed, RemoteSettings settings) {
  switch (pressed.kind) {
    case RemotePressKind.action:
    case RemotePressKind.duplicate:
      return pressed.action?.label ?? '';
    case RemotePressKind.extraTap:
      return '连按两下已经算“从头再来”，多按的不算';
    case RemotePressKind.localKey:
      if (pressed.key == LogicalKeyboardKey.camera ||
          pressed.key == LogicalKeyboardKey.cameraFocus) {
        // 分不清来源时可能是外接自拍器按的，拍照键也跟着开关走（2.3 第 4 条）。
        return settings.externalSupported || settings.volumeKeys
            ? '手机自带的拍照键，不当遥控'
            : '拍照键现在不当遥控，打开下面的开关才能用';
      }
      return settings.volumeKeys
          ? '手机或耳机上的音量键，只调音量'
          : '音量键现在只调音量，打开下面的开关才能当遥控';
    case RemotePressKind.none:
      return '这个键没有对应的动作';
  }
}

/// “遥控器”面板：能用什么、按一下试试、音量键开关、每个键做什么。
///
/// 试键放在按键说明前面：说明很长，小屏、大字体时放后面会在屏幕外，按了看不到反应。
class RemotePanel extends StatefulWidget {
  const RemotePanel({super.key, required this.remote});

  final RemoteController remote;

  @override
  State<RemotePanel> createState() => _RemotePanelState();
}

class _RemotePanelState extends State<RemotePanel> {
  RemoteTrialKey? _pressed;

  /// 收到几次。连着按同一个键时文字不变，靠它看出又收到了一次。
  int _count = 0;

  @override
  void initState() {
    super.initState();
    widget.remote.startTrial((pressed) {
      setState(() {
        _pressed = pressed;
        _count++;
      });
    });
  }

  @override
  void dispose() {
    widget.remote.stopTrial();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final note = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return ListenableBuilder(
      listenable: widget.remote.settings,
      builder: (context, _) {
        final settings = widget.remote.settings;
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const _Title('遥控器'),
                Text(
                  '蓝牙自拍器、翻页笔、蓝牙键盘都能用。在手机的蓝牙设置里连上，'
                  '站在两三米外就能暂停、重来、换段，不用走回来点屏幕。',
                  style: theme.textTheme.bodyMedium,
                ),
                const _Title('按一下试试'),
                _TrialCard(
                  pressed: _pressed,
                  count: _count,
                  settings: settings,
                ),
                const SizedBox(height: 6),
                Text('在这里按只看结果，不会影响练习。按返回键离开。', style: note),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('音量键当遥控'),
                  subtitle: Text(
                    settings.externalSupported
                        ? '自拍器大多发的是音量键。只认外接设备，手机和耳机上的音量键照常调音量。'
                        : '自拍器大多发的是音量键。这台手机分不清音量键是谁按的：'
                              '打开后，在播放页按手机自己的音量键也会变成播放 / 暂停，调不了音量。',
                  ),
                  value: settings.volumeKeys,
                  onChanged: settings.loaded ? settings.setVolumeKeys : null,
                ),
                const _Title('每个键做什么'),
                const _ActionRow(
                  action: RemoteAction.playPause,
                  effect: '和点播放键一样。',
                  keys: '自拍器的拍照键；键盘的回车、空格、播放键',
                ),
                const _ActionRow(
                  action: RemoteAction.restart,
                  effect: '从 A 点重新开始；没设 A、B 就从视频开头。',
                  keys:
                      '上面那些键快速连按两下；翻页笔的放映键、黑屏键；'
                      '键盘的 F5、B、句点、Home、Esc',
                ),
                const _ActionRow(
                  action: RemoteAction.next,
                  effect: '分解练习时到下一步；设了 A、B 就换到下一段；都没有就前进一个八拍（没对过拍子时是 3 秒）。',
                  keys: '翻页笔的下一页；键盘的右、下方向键，Page Down，下一首',
                ),
                const _ActionRow(
                  action: RemoteAction.previous,
                  effect: '和“下一个”相反。',
                  keys: '翻页笔的上一页；键盘的左、上方向键，Page Up，上一首',
                ),
                const SizedBox(height: 4),
                Text(
                  '只在播放页有效，打开设置、弹窗或正在打字时不响应。'
                  '耳机上的播放键不保证能用。',
                  style: note,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _TrialCard extends StatelessWidget {
  const _TrialCard({
    required this.pressed,
    required this.count,
    required this.settings,
  });

  final RemoteTrialKey? pressed;
  final int count;
  final RemoteSettings settings;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pressed = this.pressed;
    final action = pressed?.action;
    return Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: theme.colorScheme.primary.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: theme.colorScheme.primary.withValues(alpha: 0.4),
          ),
        ),
        child: Row(
          children: [
            Icon(
              action == null
                  ? Icons.settings_remote_outlined
                  : remoteActionIcon(action),
              size: 36,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: pressed == null
                  ? Text('按一下遥控器上的键', style: theme.textTheme.titleMedium)
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '收到：${remoteKeyName(pressed.key)}',
                          style: theme.textTheme.titleMedium,
                        ),
                        Text(remoteTrialText(pressed, settings)),
                      ],
                    ),
            ),
            if (count > 0) ...[
              const SizedBox(width: 8),
              Text('第 $count 次', style: theme.textTheme.bodySmall),
            ],
          ],
        ),
      ),
    );
  }
}

/// 一个动作：图标、名字、效果、哪些键。
class _ActionRow extends StatelessWidget {
  const _ActionRow({
    required this.action,
    required this.effect,
    required this.keys,
  });

  final RemoteAction action;
  final String effect;
  final String keys;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(remoteActionIcon(action), color: theme.colorScheme.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(action.label, style: theme.textTheme.titleSmall),
                Text(effect, style: theme.textTheme.bodyMedium),
                Text(
                  keys,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Title extends StatelessWidget {
  const _Title(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 20, bottom: 8),
      child: Text(
        text,
        style: theme.textTheme.titleMedium?.copyWith(
          color: theme.colorScheme.primary,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
