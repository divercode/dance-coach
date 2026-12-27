import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'remote_native.dart';

/// 遥控器的设置（FEAT-08 2.6）：音量键当不当遥控、首次提示出现过没有。
class RemoteSettings extends ChangeNotifier {
  static const _volumeKey = 'remote.volumeKeys';
  static const _hintKey = 'remote.hintShown';

  bool _loaded = false;
  bool _externalSupported = false;
  bool _volumeKeys = false;
  bool _hintShown = false;
  Future<void>? _loading;

  /// 读完之前先不拦音量键，也不提示。
  bool get loaded => _loaded;

  /// 手机能不能分清按键来自外接设备（Android 10 及以上）。
  bool get externalSupported => _externalSupported;

  /// 音量键当遥控。用户没动过时：分得清就开，分不清就关（不然机身音量键调不了音量）。
  bool get volumeKeys => _volumeKeys;

  /// “遥控器已连上”提示过了。
  bool get hintShown => _hintShown;

  /// 多次调用只读一次。
  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    final external = await RemoteNative.isExternalSupported();
    final p = await SharedPreferences.getInstance();
    _externalSupported = external;
    // 默认值不存：以后手机升级到 Android 10，没动过开关的人跟着变成开。
    _volumeKeys = p.getBool(_volumeKey) ?? external;
    _hintShown = p.getBool(_hintKey) ?? false;
    _loaded = true;
    notifyListeners();
  }

  Future<void> setVolumeKeys(bool value) async {
    await load();
    _volumeKeys = value;
    notifyListeners();
    final p = await SharedPreferences.getInstance();
    await p.setBool(_volumeKey, value);
  }

  Future<void> markHintShown() async {
    _hintShown = true;
    final p = await SharedPreferences.getInstance();
    await p.setBool(_hintKey, true);
  }
}
