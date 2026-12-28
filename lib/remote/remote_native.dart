import 'dart:async';

import 'package:flutter/services.dart';

import 'remote_keys.dart';

/// 安卓端拦下来的一次按下。
class RemoteNativeKey {
  const RemoteNativeKey(this.key, {this.external, this.uptimeMs});

  final LogicalKeyboardKey key;

  /// 是不是外接设备按的；Android 10 以下分不清，为 null。
  final bool? external;

  /// 按下的时刻：开机后的毫秒数（安卓的 KeyEvent.getEventTime）。
  final int? uptimeMs;
}

/// 和安卓端 RemoteKeys.kt 通信。只管音量键、拍照键，其他键走 Flutter 自己的按键事件。
class RemoteNative {
  static const _ch = MethodChannel('dance_coach/remote');

  /// 能不能分清按键来自外接设备（Android 10 及以上）。查不到时当作不能。
  static Future<bool> isExternalSupported() async {
    try {
      return await _ch.invokeMethod<bool>('externalSupported') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 开始 / 停止拦截。[volumeKeys] 为 false 时只拦外接设备的拍照键，音量键照常调音量。
  static Future<void> setIntercept({
    required bool active,
    required bool volumeKeys,
  }) async {
    try {
      await _ch.invokeMethod<void>('intercept', {
        'active': active,
        'volumeKeys': volumeKeys,
      });
    } on MissingPluginException {
      // 测试环境没有安卓端。
    } on PlatformException {
      // 拦不了就当没有音量键遥控，其他键照常能用。
    }
  }

  /// 后来的排在后面，只有最后一个收得到按键。
  static final _receivers =
      <
        ({
          Object owner,
          void Function(RemoteNativeKey key) onKey,
          void Function() onRegain,
        })
      >[];

  /// 开始接收按键。同一时间只有一个接收者，后来的顶替先来的；后来的不收了，再还给先来的，
  /// 这时调用 [onRegain]（可能正在后来那个页面的 dispose 里）。
  static void listen(
    Object owner,
    void Function(RemoteNativeKey key) onKey, {
    required void Function() onRegain,
  }) {
    _receivers.add((owner: owner, onKey: onKey, onRegain: onRegain));
    // 处理函数设上以后不再去掉：去掉后引擎会把没人收的按键存着，等下次有人收时补发，变成凭空多按一下。
    _ch.setMethodCallHandler((call) async {
      if (call.method != 'key') return null;
      final receiver = _receivers.lastOrNull;
      if (receiver == null) return false; // 告诉安卓端没人要，别再拦了
      final args = call.arguments;
      if (args is! Map) return true;
      final code = args['keyCode'];
      final key = code is int ? remoteKeyFromAndroid(code) : null;
      if (key != null) {
        receiver.onKey(
          RemoteNativeKey(
            key,
            external: args['external'] as bool?,
            uptimeMs: args['time'] as int?,
          ),
        );
      }
      return true;
    });
  }

  /// 现在按键是不是归 [owner] 收。
  static bool isReceiver(Object owner) =>
      identical(_receivers.lastOrNull?.owner, owner);

  /// 不再接收。返回 false 表示还有别的接收者，这时不能去停安卓端的拦截。
  static bool unlisten(Object owner) {
    final wasReceiver = isReceiver(owner);
    _receivers.removeWhere((r) => identical(r.owner, owner));
    if (_receivers.isEmpty) return true;
    if (wasReceiver) _receivers.last.onRegain();
    return false;
  }
}
