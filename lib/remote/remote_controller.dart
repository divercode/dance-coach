import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'remote_keys.dart';
import 'remote_native.dart';
import 'remote_settings.dart';

/// 正在输入文字：这时按键是打字，不当遥控。
bool isTextInputFocused() {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null || !context.mounted) return false;
  return context.widget is EditableText ||
      context.findAncestorWidgetOfExactType<EditableText>() != null;
}

/// “按一下试试”收到的一次按键。
class RemoteTrialKey {
  const RemoteTrialKey(this.key, this.kind, this.action);

  final LogicalKeyboardKey key;
  final RemotePressKind kind;

  /// 对应的动作，连按两下时是“从头再来”；没有对应的为 null。
  final RemoteAction? action;
}

/// 把 Flutter 的按键事件和安卓端转来的音量键、拍照键接到 [RemoteKeyLogic] 上。
///
/// Flutter 那条路用 early handler：比焦点系统先收到，返回 handled 后按键不会再去点屏幕上有焦点的按钮、
/// 不会移动焦点（需求 2.5 第 3 条）。
class RemoteController {
  RemoteController({
    required this.canRespond,
    required this.onAction,
    this.onFirstKey,
    RemoteSettings? settings,
  }) : settings = settings ?? RemoteSettings();

  /// 现在要不要响应：播放页在最前面、没有弹窗、没开跟拍面板。正在输入文字由这里自己判断。
  ///
  /// 按键到来时、焦点变化时（开关页面和弹窗都会引起）都会问，不会在 build 或 initState 里同步问，
  /// 所以可以用 `ModalRoute.of(context)`。
  final bool Function() canRespond;

  final void Function(RemoteAction action) onAction;

  /// 第一次收到外接设备的按键（只有一次，存在设置里），在动作之后调用。
  final VoidCallback? onFirstKey;

  final RemoteSettings settings;

  /// 测试用：单调时间。
  @visibleForTesting
  static Duration Function()? debugClock;

  static final _watch = Stopwatch()..start();

  /// 算连按、去重用的时刻。用系统记的按下时间，不用收到的时间：起播会卡住界面，后面的按键处理时已经晚了，
  /// 同一次按键的两个键码会算成两下，连按两下会算成各按一下。没有按下时间时才用收到的时间。
  static Duration _pressedAt(int? uptimeMs) {
    final clock = debugClock;
    if (clock != null) return clock();
    return uptimeMs != null && uptimeMs > 0
        ? Duration(milliseconds: uptimeMs)
        : _watch.elapsed;
  }

  /// 安卓引擎把毫秒数（KeyEvent.getEventTime）原样填进 timeStamp，Dart 端当微秒读：这里的微秒数其实是
  /// 毫秒数，和 [RemoteNativeKey.uptimeMs] 同一个时钟。升级 Flutter 时要核对还是不是这样。
  static int? _uptimeMs(KeyEvent event) =>
      defaultTargetPlatform == TargetPlatform.android
      ? event.timeStamp.inMicroseconds
      : null;

  final _logic = RemoteKeyLogic();
  bool _attached = false;
  void Function(RemoteTrialKey key)? _trial;

  /// 上次告诉安卓端的；null 表示还没说过（安卓端可能留着热重启之前的状态，第一次总要说）。
  ({bool active, bool volumeKeys})? _sent;

  /// 开始接收，和 [detach] 成对。
  void attach() {
    if (_attached) return;
    _attached = true;
    FocusManager.instance.addEarlyKeyEventHandler(_onKey);
    // 开关弹窗、换页面、输入框得到和失去焦点，焦点都会变：顺便重算要不要拦音量键。
    FocusManager.instance.addListener(sync);
    settings.addListener(sync);
    RemoteNative.listen(this, _onNative, onRegain: _onRegain);
    settings.load().then((_) => sync());
  }

  /// 停止接收，音量键恢复正常。
  void detach() {
    if (!_attached) return;
    _attached = false;
    _trial = null;
    FocusManager.instance.removeEarlyKeyEventHandler(_onKey);
    FocusManager.instance.removeListener(sync);
    settings.removeListener(sync);
    if (RemoteNative.unlisten(this)) {
      RemoteNative.setIntercept(active: false, volumeKeys: false);
    }
    _sent = null;
  }

  bool get _responding => canRespond() && !isTextInputFocused();

  /// 重算要不要让安卓端拦音量键、拍照键。[canRespond] 变了而焦点没变时（例如页面里直接切出跟拍面板）
  /// 要手动调一次，否则面板开着时外接音量键没有反应、也不调音量。
  void sync() {
    if (!_attached || !settings.loaded) return;
    // 上面叠着另一个播放页时由它说了算，这里再说一次“别拦”会盖掉它的。
    if (!RemoteNative.isReceiver(this)) return;
    final active = _trial != null || _responding;
    final next = (active: active, volumeKeys: active && settings.volumeKeys);
    if (next == _sent) return;
    _sent = next;
    RemoteNative.setIntercept(active: next.active, volumeKeys: next.volumeKeys);
  }

  /// 叠在上面的播放页关了，按键又归这里收。安卓端留着的是它说的状态，要重新说一次。
  void _onRegain() {
    _sent = null;
    // 正在它的 dispose 里，等这一帧收拾完再问 canRespond。
    scheduleMicrotask(sync);
  }

  /// 进入“按一下试试”：收到的键交给 [onKey]，不触发动作，不认识的键也吃掉。返回键照常返回。
  void startTrial(void Function(RemoteTrialKey key) onKey) {
    _trial = onKey;
    _logic.resetTaps();
    scheduleMicrotask(sync);
  }

  /// 退出“按一下试试”。
  void stopTrial() {
    _trial = null;
    _logic.resetTaps();
    // 多半在面板的 dispose 里调用，等这一帧收拾完再问 canRespond。
    scheduleMicrotask(sync);
  }

  KeyEventResult _onKey(KeyEvent event) {
    final id = event.physicalKey;
    final bool consumed;
    switch (event) {
      case KeyDownEvent():
        // 引擎补发的按下（用来对齐键盘状态）不是用户刚按的。
        consumed =
            !event.synthesized &&
            _down(event.logicalKey, id: id, uptimeMs: _uptimeMs(event));
      case KeyRepeatEvent():
        // 按住回车关掉弹窗后手还没松：按下不是这里吃的，重复也不能放给页面上有焦点的按钮。
        consumed =
            _logic.repeat(id) ||
            ((_trial != null || _responding) &&
                remoteActionFor(event.logicalKey) != null);
      case KeyUpEvent():
        consumed = _logic.up(id);
      default:
        consumed = false;
    }
    return consumed ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  void _onNative(RemoteNativeKey event) {
    if (!_attached) return;
    _down(
      event.key,
      source: RemoteKeySource.native,
      external: event.external,
      uptimeMs: event.uptimeMs,
    );
    // 状态刚变、安卓端还没收到停止的消息时会多拦一下，这里顺便对齐。
    sync();
  }

  /// [external]：Flutter 这条路分不清是不是外接设备（KeyEvent.deviceType 只说是键盘、方向键还是手柄）。
  /// 不过能当遥控的那些键（回车、翻页、方向、F5……）手机机身上没有，软键盘只在输入文字时才会发，
  /// 那时已经不响应了，所以都算外接。机身也有的音量键、拍照键在 [isLocalDeviceKey] 里排除了。
  bool _down(
    LogicalKeyboardKey key, {
    Object? id,
    RemoteKeySource source = RemoteKeySource.flutter,
    bool? external = true,
    int? uptimeMs,
  }) {
    final trial = _trial;
    final press = _logic.down(
      key,
      at: _pressedAt(uptimeMs),
      id: id,
      source: source,
      respond: trial == null && _responding,
      takeAll: trial != null,
    );
    if (trial != null) {
      if (key != LogicalKeyboardKey.goBack &&
          press.kind != RemotePressKind.duplicate) {
        trial(RemoteTrialKey(key, press.kind, press.action));
      }
      return press.consumed;
    }
    final action = press.action;
    if (action != null) {
      onAction(action);
      if (external == true && settings.loaded && !settings.hintShown) {
        settings.markHintShown();
        onFirstKey?.call();
      }
    }
    return press.consumed;
  }
}
