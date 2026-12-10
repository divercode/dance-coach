// FEAT-04：识别一个视频的节拍。原生端解码声音（单声道 11025Hz，最多前 5 分钟），
// Dart 在后台 isolate 里分析，不卡界面（需求 2.5）。
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../native_bridge.dart';
import 'beat_detect.dart';

class BeatDetectService {
  /// 识别 [path] 的节拍。视频没有声音轨道时返回"静音"；解码出错时抛异常。
  static Future<BeatDetection> detectVideo(String path) async {
    final sw = Stopwatch()..start();
    final bytes = await NativeBridge.decodeAudio(
      path,
      rate: kDetectRate,
      maxSeconds: kDetectMaxSeconds,
    );
    final decodeMs = sw.elapsedMilliseconds;
    if (bytes == null) {
      return const BeatDetection(
        confidence: DetectConfidence.low,
        problem: DetectProblem.silent,
      );
    }
    final r = await Isolate.run(() => detectBeats(pcm16ToFloat(bytes)));
    debugPrint(
      'DanceCoach beat detect: decode ${decodeMs}ms, '
      'total ${sw.elapsedMilliseconds}ms, '
      '${(bytes.length / 2 / kDetectRate).toStringAsFixed(1)}s audio: $r',
    );
    return r;
  }
}
