// FEAT-04：识别一个视频的节拍。原生端解码声音（单声道 11025Hz，最多前 5 分钟），
// Dart 在后台 isolate 里分析，不卡界面（需求 2.5）。
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../native_bridge.dart';
import '../test_log.dart';
import 'beat_detect.dart';

/// 在 isolate 里分析。单独一个函数，闭包只带上 [bytes]（带上界面的回调会发不过去）。
Future<BeatDetection> _analyze(Uint8List bytes) =>
    Isolate.run(() => detectBeats(pcm16ToFloat(bytes)));

/// 播放时、刚打开视频时识别，先等这么久再开始解码（OPT-06 TC-09：开头播放器最忙）。
const Duration kDetectStartDelay = Duration(milliseconds: 1500);

/// 播放中开始识别要先等多久（OPT-06 TC-09）。[sincePlayStart]：离最近一次开始播放多久，
/// 没在播放传 null（不等）。已经播放了 [kDetectStartDelay] 以上就不等，否则只等剩下的时间。
Duration playingDetectDelay(Duration? sincePlayStart) {
  if (sincePlayStart == null) return Duration.zero;
  final left = kDetectStartDelay - sincePlayStart;
  return left.isNegative ? Duration.zero : left;
}

class BeatDetectService {
  static bool _cancelled = false;

  /// 识别 [path] 的节拍。视频没有声音轨道时返回"静音"；
  /// 取消时抛 [DecodeCancelled]；解码出错时抛异常。
  /// [onProgress]：0～100（解码占 90%，分析占最后 10%）。
  /// [playing]：视频正在播放（OPT-06 TC-09）：同时只解一两段（6 核及以上 2 段，否则 1 段），
  /// 中途停下或开始播放时跟着变（见 [setPlaying]）。[delay]：先等一下再开始解码（刚打开视频、
  /// 刚开始播放时用 [kDetectStartDelay]、[playingDetectDelay]），不和播放器抢开头那几秒。
  static Future<BeatDetection> detectVideo(
    String path, {
    bool playing = false,
    Duration delay = Duration.zero,
    void Function(int percent)? onProgress,
  }) async {
    _cancelled = false;
    final sw = Stopwatch()..start();
    await setPlaying(playing);
    if (delay > Duration.zero) {
      await Future<void>.delayed(delay);
      if (_cancelled) throw const DecodeCancelled();
    }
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
    final line =
        'DanceCoach beat detect: decode ${decodeMs}ms, '
        'total ${sw.elapsedMilliseconds}ms, '
        '${(bytes.length / 2 / kDetectRate).toStringAsFixed(1)}s audio: $r';
    debugPrint(line);
    TestLog.instance.add(TestLog.detect, line);
    return r;
  }

  /// 视频开始 / 停止播放：开始时同时解的段数减少，停下后剩下的几段一起解（OPT-06 TC-09、M2）。
  /// 没在识别时也可以调，开销很小。
  static Future<void> setPlaying(bool playing) =>
      NativeBridge.setDecodePlaying(playing);

  /// 取消正在进行的识别（修订 V7）。分析那一步停不下来，结果丢掉。
  static Future<void> cancel() async {
    _cancelled = true;
    await NativeBridge.cancelDecode();
  }
}
