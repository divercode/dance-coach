// FEAT-04：识别一个视频的节拍。原生端解码声音（单声道 11025Hz，最多前 5 分钟），
// Dart 在后台 isolate 里分析，不卡界面（需求 2.5）。
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../native_bridge.dart';
import 'beat_detect.dart';

/// 在 isolate 里分析。单独一个函数，闭包只带上 [bytes]（带上界面的回调会发不过去）。
Future<BeatDetection> _analyze(Uint8List bytes) =>
    Isolate.run(() => detectBeats(pcm16ToFloat(bytes)));

class BeatDetectService {
  static bool _cancelled = false;

  /// 识别 [path] 的节拍。视频没有声音轨道时返回"静音"；
  /// 取消时抛 [DecodeCancelled]；解码出错时抛异常。
  /// [onProgress]：0～100（解码占 90%，分析占最后 10%）。
  static Future<BeatDetection> detectVideo(
    String path, {
    void Function(int percent)? onProgress,
  }) async {
    _cancelled = false;
    final sw = Stopwatch()..start();
    final bytes = await NativeBridge.decodeAudio(
      path,
      rate: kDetectRate,
      maxSeconds: kDetectMaxSeconds,
      onProgress: (p) => onProgress?.call(p * 9 ~/ 10),
    );
    final decodeMs = sw.elapsedMilliseconds;
    if (_cancelled) throw const DecodeCancelled();
    if (bytes == null) {
      return const BeatDetection(
        confidence: DetectConfidence.low,
        problem: DetectProblem.silent,
      );
    }
    onProgress?.call(90);
    final r = await _analyze(bytes);
    if (_cancelled) throw const DecodeCancelled();
    debugPrint(
      'DanceCoach beat detect: decode ${decodeMs}ms, '
      'total ${sw.elapsedMilliseconds}ms, '
      '${(bytes.length / 2 / kDetectRate).toStringAsFixed(1)}s audio: $r',
    );
    return r;
  }

  /// 取消正在进行的识别（修订 V7）。分析那一步停不下来，结果丢掉。
  static Future<void> cancel() async {
    _cancelled = true;
    await NativeBridge.cancelDecode();
  }
}
