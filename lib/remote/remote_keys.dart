// FEAT-08 免手遥控：按键对应哪个动作、连按、去重、长按。纯逻辑，时间从外面传进来。

import 'package:flutter/services.dart';

/// 遥控器能做的四件事。
enum RemoteAction {
  playPause('播放 / 暂停'),
  restart('从头再来'),
  next('下一个'),
  previous('上一个');

  const RemoteAction(this.label);

  final String label;
}

/// 按键从哪条路来：安卓端拦下来转过来的（音量键、拍照键），还是 Flutter 自己收到的。
enum RemoteKeySource { native, flutter }

/// 第一次收到遥控器按键时提示的话（需求 2.5 第 2 条）。
const remoteFirstHint = '遥控器已连上：按一下播放 / 暂停，连按两下从头再来';

final _actions = <LogicalKeyboardKey, RemoteAction>{
  LogicalKeyboardKey.audioVolumeUp: RemoteAction.playPause,
  LogicalKeyboardKey.audioVolumeDown: RemoteAction.playPause,
  LogicalKeyboardKey.camera: RemoteAction.playPause,
  LogicalKeyboardKey.enter: RemoteAction.playPause,
  LogicalKeyboardKey.numpadEnter: RemoteAction.playPause,
  LogicalKeyboardKey.space: RemoteAction.playPause,
  LogicalKeyboardKey.mediaPlayPause: RemoteAction.playPause,
  LogicalKeyboardKey.mediaPlay: RemoteAction.playPause,
  LogicalKeyboardKey.mediaPause: RemoteAction.playPause,
  LogicalKeyboardKey.pageDown: RemoteAction.next,
  LogicalKeyboardKey.arrowRight: RemoteAction.next,
  LogicalKeyboardKey.arrowDown: RemoteAction.next,
  LogicalKeyboardKey.mediaTrackNext: RemoteAction.next,
  LogicalKeyboardKey.pageUp: RemoteAction.previous,
  LogicalKeyboardKey.arrowLeft: RemoteAction.previous,
  LogicalKeyboardKey.arrowUp: RemoteAction.previous,
  LogicalKeyboardKey.mediaTrackPrevious: RemoteAction.previous,
  LogicalKeyboardKey.f5: RemoteAction.restart,
  LogicalKeyboardKey.keyB: RemoteAction.restart,
  LogicalKeyboardKey.period: RemoteAction.restart,
  LogicalKeyboardKey.home: RemoteAction.restart,
  // 有的翻页笔的放映键轮流发 F5 和 Esc（开始、结束放映），不认 Esc 的话隔一下就没反应。
  LogicalKeyboardKey.escape: RemoteAction.restart,
};

/// 手机、耳机上也有的键。只有安卓端能分清是不是外接设备按的，它确认过的才会从
/// [RemoteKeySource.native] 来；从 Flutter 那条路来的都是"没拦"的，照常调音量，不当遥控。
final _needsNative = <LogicalKeyboardKey>{
  LogicalKeyboardKey.audioVolumeUp,
  LogicalKeyboardKey.audioVolumeDown,
  LogicalKeyboardKey.camera,
  LogicalKeyboardKey.cameraFocus,
};

/// 手机、耳机自带的音量键、拍照键（没被安卓端拦下来的）。
bool isLocalDeviceKey(LogicalKeyboardKey key, RemoteKeySource source) =>
    source == RemoteKeySource.flutter && _needsNative.contains(key);

/// 这个键对应的动作（需求 2.2）；没有对应的返回 null。连按在 [RemoteKeyLogic] 里算。
RemoteAction? remoteActionFor(
  LogicalKeyboardKey key, {
  RemoteKeySource source = RemoteKeySource.flutter,
}) => isLocalDeviceKey(key, source) ? null : _actions[key];

/// 安卓端转来的按键码 → Flutter 的键。只会有音量键、拍照键、对焦键。
LogicalKeyboardKey? remoteKeyFromAndroid(int keyCode) => switch (keyCode) {
  24 => LogicalKeyboardKey.audioVolumeUp,
  25 => LogicalKeyboardKey.audioVolumeDown,
  27 => LogicalKeyboardKey.camera,
  80 => LogicalKeyboardKey.cameraFocus,
  _ => null,
};

final _names = <LogicalKeyboardKey, String>{
  LogicalKeyboardKey.audioVolumeUp: '音量加',
  LogicalKeyboardKey.audioVolumeDown: '音量减',
  LogicalKeyboardKey.audioVolumeMute: '静音',
  LogicalKeyboardKey.camera: '拍照键',
  LogicalKeyboardKey.cameraFocus: '对焦（拍照键按一半）',
  LogicalKeyboardKey.enter: '回车',
  LogicalKeyboardKey.numpadEnter: '小键盘回车',
  LogicalKeyboardKey.space: '空格',
  LogicalKeyboardKey.mediaPlayPause: '媒体播放 / 暂停',
  LogicalKeyboardKey.mediaPlay: '媒体播放',
  LogicalKeyboardKey.mediaPause: '媒体暂停',
  LogicalKeyboardKey.mediaStop: '媒体停止',
  LogicalKeyboardKey.mediaTrackNext: '媒体下一首',
  LogicalKeyboardKey.mediaTrackPrevious: '媒体上一首',
  LogicalKeyboardKey.headsetHook: '耳机线控键',
  LogicalKeyboardKey.pageDown: '翻页（Page Down）',
  LogicalKeyboardKey.pageUp: '翻页（Page Up）',
  LogicalKeyboardKey.arrowRight: '右方向键',
  LogicalKeyboardKey.arrowDown: '下方向键',
  LogicalKeyboardKey.arrowLeft: '左方向键',
  LogicalKeyboardKey.arrowUp: '上方向键',
  LogicalKeyboardKey.period: '句点（.）',
  LogicalKeyboardKey.home: 'Home',
  LogicalKeyboardKey.end: 'End',
  LogicalKeyboardKey.escape: 'Esc',
  LogicalKeyboardKey.select: '确定键',
  LogicalKeyboardKey.zoomIn: '放大',
  LogicalKeyboardKey.zoomOut: '缩小',
};

/// 给用户看的键名。不认识的键用系统的英文名，再没有就给出键码，方便反馈
/// （正式包里 debugName 是空的，所以先看 keyLabel）。
String remoteKeyName(LogicalKeyboardKey key) {
  final known = _names[key];
  if (known != null) return known;
  final label = key.keyLabel.trim();
  if (label.isNotEmpty) return label;
  final id = key.keyId;
  if (id & LogicalKeyboardKey.planeMask == LogicalKeyboardKey.androidPlane) {
    return '键码 ${id & LogicalKeyboardKey.valueMask}';
  }
  return key.debugName ?? '键码 0x${id.toRadixString(16)}';
}

/// 一次按下的结果。
enum RemotePressKind {
  /// 触发了动作。
  action,

  /// 和刚才那一下是同一次按键，不再触发。
  duplicate,

  /// 连按两下已经算作"从头再来"，后面多按的不算。
  extraTap,

  /// 手机或耳机自带的音量键、拍照键，不归遥控管。
  localKey,

  /// 没有对应的动作，或者现在不响应。
  none,
}

class RemotePress {
  const RemotePress(this.kind, {this.action, this.consumed = false});

  final RemotePressKind kind;

  /// 只有 [RemotePressKind.action] 时有值。
  final RemoteAction? action;

  /// 这一下要不要吃掉，不让系统和页面上有焦点的按钮再处理。
  final bool consumed;
}

/// 按键 → 动作。
///
/// - 播放键按第一下立即生效；[doubleTapWindow] 以内（含）再按一下 = 从头再来，两下可以是不同的播放键。
///   中间按过别的动作键就重新数。
/// - 连按三下及以上：第二下已经从头再来，后面每一下只要离前一下不超过 [doubleTapWindow] 就不算。
///   不然手快多按一下，刚开始的倒计时又被取消了。
/// - 不同的键、不同的来源在 [duplicateWindow] 以内给出同一个动作，当作同一次按键：
///   同一个键从两条路各来一次；有的自拍器按一下同时发回车和音量加，兼顾苹果和安卓。
///   同一个键、同一条路再来一次按下，说明中间松开过，是真的又按了一下。
/// - 长按的重复不算；吃掉了按下，对应的重复和抬起也要吃掉，不然系统只收到半截。
class RemoteKeyLogic {
  static const doubleTapWindow = Duration(milliseconds: 450);

  /// 要比人连按两下的最短间隔（约 100ms）短，才不会误伤真的连按；
  /// 又不能太短，蓝牙自拍器的两个键码可能隔几十毫秒才到。
  static const duplicateWindow = Duration(milliseconds: 80);

  /// 吃掉了按下、还没抬起的键。
  final _held = <Object>{};

  Duration? _tapAt;
  int _taps = 0;

  ({
    LogicalKeyboardKey key,
    RemoteKeySource source,
    RemoteAction action,
    Duration at,
  })?
  _last;

  /// 按下。[at] 是按下的时刻，单调的时间；[id] 是物理按键，用来和重复、抬起配对，安卓端转来的只有按下，不用给。
  /// [respond] 为 false 时只放行。[takeAll]（按一下试试）时除返回键和手机自带的键外都吃掉。
  RemotePress down(
    LogicalKeyboardKey key, {
    required Duration at,
    Object? id,
    RemoteKeySource source = RemoteKeySource.flutter,
    bool respond = true,
    bool takeAll = false,
  }) {
    // 切到后台时抬起可能丢了，新的按下以这一次为准。
    if (id != null) _held.remove(id);
    // 返回键在任何时候都是返回。
    if (key == LogicalKeyboardKey.goBack) {
      return const RemotePress(RemotePressKind.none);
    }
    if (!respond && !takeAll) return const RemotePress(RemotePressKind.none);
    if (isLocalDeviceKey(key, source)) {
      return const RemotePress(RemotePressKind.localKey);
    }
    final base = remoteActionFor(key, source: source);
    if (base == null && !takeAll) {
      return const RemotePress(RemotePressKind.none);
    }
    if (id != null) _held.add(id);
    if (base == null) {
      return const RemotePress(RemotePressKind.none, consumed: true);
    }

    final last = _last;
    if (last != null &&
        last.action == base &&
        (last.key != key || last.source != source) &&
        _within(last.at, at, duplicateWindow)) {
      return const RemotePress(RemotePressKind.duplicate, consumed: true);
    }
    _last = (key: key, source: source, action: base, at: at);

    if (base != RemoteAction.playPause) {
      _tapAt = null;
      return RemotePress(RemotePressKind.action, action: base, consumed: true);
    }
    final before = _tapAt;
    _taps = before != null && _within(before, at, doubleTapWindow)
        ? _taps + 1
        : 1;
    _tapAt = at;
    return switch (_taps) {
      1 => RemotePress(RemotePressKind.action, action: base, consumed: true),
      2 => const RemotePress(
        RemotePressKind.action,
        action: RemoteAction.restart,
        consumed: true,
      ),
      _ => const RemotePress(RemotePressKind.extraTap, consumed: true),
    };
  }

  /// 长按的重复：不触发动作，返回要不要吃掉。
  bool repeat(Object id) => _held.contains(id);

  /// 抬起：返回要不要吃掉。没吃过按下的抬起放行。
  bool up(Object id) => _held.remove(id);

  /// 重新数连按（进出"按一下试试"时）。还没抬起的键不清，它们的抬起仍然要吃掉。
  void resetTaps() {
    _tapAt = null;
    _last = null;
  }

  /// 不管先后：两条路互不等待，先按下的可能后送到。
  static bool _within(Duration a, Duration b, Duration window) =>
      (b - a).abs() <= window;
}
