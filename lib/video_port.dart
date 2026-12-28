import 'package:video_player/video_player.dart';

import 'practice_engine.dart';
import 'video_speed.dart';

/// 把 video_player 的控制器接到练习引擎上。
///
/// BUG-07：`video_player` 没在播时设的速度只记在 Dart 这边，`play()` 之后才发到安卓端，
/// 那时已经按旧速度缓冲了约 0.5 秒声音，开头半秒就是旧速度。所以这里记下安卓端现在真正
/// 用的速度，开始播之前发现不一样，就先用 [applySpeedNow] 让新速度生效、清掉旧缓冲；
/// 速度没变时不多跳一次，暂停再继续和以前一样快。引擎那边不用管，开始、继续、每遍跳回
/// 都走这里。
class VideoPlayerPort implements PlayerPort {
  VideoPlayerPort(this.controller);

  final VideoPlayerController controller;

  /// 安卓端现在真正用的速度（播放器刚建好时是 1×）。
  double _nativeSpeed = 1;

  @override
  Duration get duration => controller.value.duration;

  @override
  Future<Duration> position() async =>
      await controller.position ?? controller.value.position;

  @override
  Future<void> play() async {
    final want = controller.value.playbackSpeed;
    if (!controller.value.isPlaying && want != _nativeSpeed) {
      // 跳回原位（applySpeedNow 会先跳到旁边再跳回来：跳到同一毫秒播放器不清缓冲）。
      final here = await controller.position ?? controller.value.position;
      await applySpeedNow(controller, want, seekTo: here);
    }
    await controller.play();
    _nativeSpeed = want;
  }

  @override
  Future<void> pause() => controller.pause();

  @override
  Future<void> seekTo(Duration position) => controller.seekTo(position);

  @override
  Future<void> setSpeed(double speed) async {
    await controller.setPlaybackSpeed(speed);
    // 正在播时插件马上就发到安卓端了（声音还要过约 0.5 秒才变，那是系统缓冲，见需求 2.4）。
    if (controller.value.isPlaying) _nativeSpeed = speed;
  }
}
