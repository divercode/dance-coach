import 'dart:async';
import 'dart:io';

import 'package:async/async.dart';

import 'package:camera_android_camerax/camera_android_camerax.dart';
import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../native_bridge.dart';

/// 录像、对比视频、B 站下载的临时文件放哪（BUG-11 2.1）。
///
/// 原来都在缓存里：手机剩余空间少的时候，安卓每分钟清一次所有 App 的缓存，正在用的也清，
/// 录完还没保存的那一条就没了。现在都放在 App 自己的目录（`getApplicationSupportDirectory`）
/// 下面，系统不会替我们清：该删的照样马上删，没来得及删的（App 被关掉、闪退）下次打开时
/// [clearLeftovers] 清掉。不放 `imported`、`bilibili`（会被当成视频列出来）。
class RecordFiles {
  RecordFiles._();

  /// 测试用：换成临时目录。
  @visibleForTesting
  static Future<Directory> Function() base = getApplicationSupportDirectory;

  static Future<Directory> _sub(String name) async {
    final d = Directory('${(await base()).path}${Platform.pathSeparator}$name');
    // 同步建：测试的假时钟里异步文件操作不会完成。
    d.createSync(recursive: true);
    return d;
  }

  /// 正在录的、录好的录像，合成好的对比视频。
  static Future<Directory> recordingsDir() => _sub('recordings');

  /// B 站下载时画面、声音的两个临时文件（合并完就删）。
  static Future<Directory> downloadTempDir() => _sub('bili_tmp');

  static int _serial = 0;

  static String _stamp() =>
      '${DateTime.now().microsecondsSinceEpoch}_${_serial++}';

  /// 新的一条录像的路径。
  static Future<String> newRecordingPath() async =>
      '${(await recordingsDir()).path}${Platform.pathSeparator}REC_${_stamp()}.mp4';

  /// 新的一版对比视频的路径。
  static Future<String> newComparePath() async =>
      '${(await recordingsDir()).path}${Platform.pathSeparator}compare_${_stamp()}.mp4';

  /// 下一次"开始录制"写到哪（录制页点"开始"、让摄像头开始录之前设好；[RecordingCameraX]
  /// 和测试里的假摄像头都按它写）。
  static String? nextRecordingPath;

  /// 是不是空间满了（BUG-11 2.3）：插件报的 `error code 3`、`finalized with error: 3`、ENOSPC，
  /// 或者出错以后马上查剩余空间不到 50 MB。
  static Future<bool> isNoSpace(Object e) async {
    final m = '$e';
    if (m.contains('error code 3') ||
        m.contains('finalized with error: 3') ||
        m.contains('ENOSPC') ||
        m.contains('No space left')) {
      return true;
    }
    final free = await NativeBridge.freeBytes();
    return free != null && free < 50 * 1024 * 1024;
  }

  /// 打开 App 时清掉上次没来得及删的：录像、对比视频、没下完的 B 站临时文件。只清这两个目录，
  /// 不碰导入和下载好的视频。第二批（2.4，找回上次没保存的那一条）做的时候要避开那一条。
  static Future<void> clearLeftovers() async {
    for (final get in [recordingsDir, downloadTempDir]) {
      try {
        final d = await get();
        for (final f in d.listSync()) {
          try {
            f.deleteSync(recursive: true);
          } catch (_) {}
        }
      } catch (_) {}
    }
    // 从旧包升级上来的：缓存里还留着以前的录像、对比视频，新版不会再碰它们，这里删一次。
    // 只删这两种名字的，缓存里的滴答声、校准视频、相册选择器的拷贝不动。
    try {
      final cache = await cacheBase();
      for (final f in cache.listSync()) {
        final name = f.uri.pathSegments.lastWhere(
          (s) => s.isNotEmpty,
          orElse: () => '',
        );
        if (f is File &&
            name.endsWith('.mp4') &&
            (name.startsWith('REC') || name.startsWith('compare_'))) {
          try {
            f.deleteSync();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  /// 测试用：换成临时目录。
  @visibleForTesting
  static Future<Directory> Function() cacheBase = getTemporaryDirectory;
}

/// 只在"开始录制"时补上录像路径（[RecordFiles.nextRecordingPath]），别的都照插件原样
/// （BUG-11 2.1：`CameraController.startVideoRecording` 不能指定路径，默认写进缓存；
/// `camera_android_camerax` 的 `startVideoCapturing` 认 `videoOutputPath`）。启动时换掉
/// `CameraPlatform.instance`，页面上还是用 `CameraController`。
class RecordingCameraX extends AndroidCameraCameraX {
  RecordingCameraX();

  @override
  Future<void> startVideoCapturing(VideoCaptureOptions options) {
    // 先掐断上一条还在等结束信号（Finalize）的停录，再开始新的一条（产品经理验收 259ea48）：
    // 插件等结束信号的循环每次都重新读这个字段，下一条开始时换了新队列、旧的 `cancel()` 又要等
    // 到事件才结束，于是一条永远等不到结束信号的停录会跟到新队列上，抢走下一条的 Finalize，
    // 之后每一条都"保存录像超时"，录好的还被当成晚到的删掉。`immediate: true` 让旧的那次
    // 马上报错结束。
    // ignore: invalid_use_of_visible_for_testing_member
    if (recording == null) {
      // ignore: invalid_use_of_visible_for_testing_member
      final old = videoRecordingEventStreamQueue;
      // ignore: invalid_use_of_visible_for_testing_member
      videoRecordingEventStreamQueue = StreamQueue(
        AndroidCameraCameraX.videoRecordingEventStreamController.stream,
      );
      unawaited(old.cancel(immediate: true));
    }
    return super.startVideoCapturing(
      VideoCaptureOptions(
        options.cameraId,
        streamCallback: options.streamCallback,
        streamOptions: options.streamOptions,
        enablePersistentRecording: options.enablePersistentRecording,
        videoOutputPath:
            options.videoOutputPath ?? RecordFiles.nextRecordingPath,
      ),
    );
  }

  /// 放掉摄像头之前先结束还开着的那条录像（产品经理验收：开录一直没回来、5 秒放弃以后，插件的
  /// `dispose` 不会结束它——它是持久录像，要等垃圾回收才结束——结束事件可能落到后面某一条好录像
  /// 的队列里，那条就报"没能保存"）。
  @override
  Future<void> dispose(int cameraId) async {
    try {
      // ignore: invalid_use_of_visible_for_testing_member
      await recording?.close().timeout(const Duration(seconds: 2));
    } catch (_) {}
    return super.dispose(cameraId);
  }
}
