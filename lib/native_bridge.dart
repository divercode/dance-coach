import 'package:flutter/services.dart';

/// 用户取消了合成。
class StackExportCancelled implements Exception {
  const StackExportCancelled();
}

/// 用户取消了节拍识别（FEAT-04 修订 V7）。
class DecodeCancelled implements Exception {
  const DecodeCancelled();
}

/// 和安卓端 MainActivity 通信：合并音视频、接收分享过来的链接、合成对比视频。
class NativeBridge {
  static const _ch = MethodChannel('dance_coach/native');

  /// 版本号、手机型号、安卓版本（OPT-13）。问不到的是 null。
  static Future<AppInfo?> appInfo() async {
    try {
      final m = await _ch.invokeMapMethod<String, Object?>('appInfo');
      if (m == null) return null;
      return AppInfo(
        versionName: m['versionName'] as String?,
        versionCode: (m['versionCode'] as num?)?.toInt(),
        model: m['model'] as String?,
        android: m['android'] as String?,
      );
    } catch (_) {
      return null;
    }
  }

  /// App 自己的目录所在的分区还剩多少字节（BUG-11 2.2）；问不到是 null。
  static Future<int?> freeBytes() async {
    try {
      // 一直不回的当作够用（BUG-11 UT-08），不卡住"开始"。
      return (await _ch
              .invokeMethod<num>('freeBytes')
              .timeout(const Duration(seconds: 1)))
          ?.toInt();
    } catch (_) {
      return null;
    }
  }

  /// 冷启动时别的 App 分享过来的文字（只能取一次）。
  static Future<String?> takeSharedText() async {
    try {
      return await _ch.invokeMethod<String>('takeSharedText');
    } on MissingPluginException {
      return null;
    }
  }

  static void Function(String text)? _shareHandler;
  static void Function(int percent)? _stackProgress;
  static void Function(Object? output)? _outputChanged;
  static void Function(int percent)? _decodeProgress;

  static void _listen() {
    _ch.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'sharedText' when call.arguments is String:
          _shareHandler?.call(call.arguments as String);
        case 'audioOutputChanged':
          _outputChanged?.call(call.arguments);
        case 'stackProgress' when call.arguments is int:
          _stackProgress?.call(call.arguments as int);
        case 'decodeProgress' when call.arguments is int:
          _decodeProgress?.call(call.arguments as int);
      }
    });
  }

  /// 插拔耳机、连上 / 断开蓝牙后，声音输出方式变了（OPT-07 3.2）。
  static void onAudioOutputChanged(void Function(Object? output) handler) {
    _outputChanged = handler;
    _listen();
  }

  /// App 已经在运行时，又收到分享。
  static void onSharedText(void Function(String text) handler) {
    _shareHandler = handler;
    _listen();
  }

  /// 手机编码器能不能输出这个尺寸。查不到时当作能。
  static Future<bool> canEncode(int width, int height) async {
    try {
      return await _ch.invokeMethod<bool>('canEncode', {
            'width': width,
            'height': height,
          }) ??
          true;
    } catch (_) {
      return true;
    }
  }

  /// 把原视频的 A→B 段（上）和录像（下）拼成一个视频，写到 [out]。
  static Future<void> stackExport({
    required String source,
    required Duration sourceStart,
    required Duration sourceEnd,
    required double speed,
    required bool sourceMirror,
    required String recording,
    required Duration recordingStart,
    required Duration recordingEnd,
    required bool recordingMirror,
    required int width,
    required int half,
    required int divider,
    required bool labels,
    required String out,
    void Function(int percent)? onProgress,
  }) async {
    _stackProgress = onProgress;
    _listen();
    try {
      await _ch.invokeMethod<void>('stackExport', {
        'source': source,
        'sourceStartMs': sourceStart.inMilliseconds,
        'sourceEndMs': sourceEnd.inMilliseconds,
        'speed': speed,
        'sourceMirror': sourceMirror,
        'recording': recording,
        'recordingStartMs': recordingStart.inMilliseconds,
        'recordingEndMs': recordingEnd.inMilliseconds,
        'recordingMirror': recordingMirror,
        'width': width,
        'half': half,
        'divider': divider,
        'labels': labels,
        'sourceLabel': '原视频',
        'recordingLabel': '我的录像',
        'out': out,
      });
    } on PlatformException catch (e) {
      if (e.message == 'CANCELLED') throw const StackExportCancelled();
      throw Exception('合成失败：${e.message}');
    } finally {
      _stackProgress = null;
    }
  }

  static Future<void> cancelStackExport() async {
    try {
      await _ch.invokeMethod<void>('stackCancel');
    } on PlatformException {
      // 已经结束了
    }
  }

  /// 复制到系统相册，返回保存位置的说明。
  static Future<String> saveToGallery(String path, String name) async {
    try {
      final where = await _ch.invokeMethod<String>('saveToGallery', {
        'path': path,
        'name': name,
      });
      return where ?? name;
    } on PlatformException catch (e) {
      throw Exception('保存到相册失败：${e.message}');
    }
  }

  /// 视频的帧率；读不出来时返回 null。
  static Future<double?> frameRate(String path) async {
    try {
      final v = await _ch.invokeMethod<num>('frameRate', {'path': path});
      return v?.toDouble();
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// FEAT-04：把视频的声音解码成单声道 [rate] Hz 的 16 位小端 PCM，最多 [maxSeconds] 秒。
  /// 视频没有声音轨道时返回 null；其他错误抛异常。
  static Future<Uint8List?> decodeAudio(
    String path, {
    required int rate,
    required int maxSeconds,
    void Function(int percent)? onProgress,
  }) async {
    _decodeProgress = onProgress;
    _listen();
    try {
      return await _ch.invokeMethod<Uint8List>('decodeAudio', {
        'path': path,
        'rate': rate,
        'maxSeconds': maxSeconds,
      });
    } on PlatformException catch (e) {
      if (e.code == 'NO_AUDIO') return null;
      if (e.code == 'CANCELLED') throw const DecodeCancelled();
      throw Exception('读取声音失败：${e.message}');
    } finally {
      _decodeProgress = null;
    }
  }

  /// 告诉解码那边视频是不是正在播放（OPT-06 TC-09：播放时同时少解几段，见 AudioDecoder.playingParts）。
  static Future<void> setDecodePlaying(bool playing) async {
    try {
      await _ch.invokeMethod<void>('decodePlaying', playing);
    } on PlatformException {
      // 旧版本原生端
    } on MissingPluginException {
      // 测试环境
    }
  }

  /// 取消正在进行的 [decodeAudio]。
  static Future<void> cancelDecode() async {
    try {
      await _ch.invokeMethod<void>('decodeCancel');
    } on PlatformException {
      // 已经结束了
    } on MissingPluginException {
      // 测试环境
    }
  }

  /// 把视频流和音频流合并成一个 MP4（只重新封装，不转码）。
  static Future<void> mux({
    required String video,
    required String audio,
    required String out,
  }) async {
    try {
      await _ch.invokeMethod<void>('mux', {
        'video': video,
        'audio': audio,
        'out': out,
      });
    } on PlatformException catch (e) {
      throw Exception('合并音视频失败：${e.message}');
    }
  }
}

/// 安装包和手机的情况（OPT-13）。
class AppInfo {
  const AppInfo({this.versionName, this.versionCode, this.model, this.android});

  final String? versionName;
  final int? versionCode;
  final String? model;
  final String? android;

  /// "0.4.1-test.2（2006）"；问不到时"未知"。
  String get version => versionName == null
      ? '未知'
      : '$versionName${versionCode == null ? '' : '（$versionCode）'}';
}
