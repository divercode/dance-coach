import 'package:video_player/video_player.dart';

import 'practice_engine.dart';

/// 把 video_player 的控制器接到练习引擎上。
class VideoPlayerPort implements PlayerPort {
  VideoPlayerPort(this.controller);

  final VideoPlayerController controller;

  @override
  Duration get duration => controller.value.duration;

  @override
  Future<Duration> position() async =>
      await controller.position ?? controller.value.position;

  @override
  Future<void> play() => controller.play();

  @override
  Future<void> pause() => controller.pause();

  @override
  Future<void> seekTo(Duration position) => controller.seekTo(position);

  @override
  Future<void> setSpeed(double speed) => controller.setPlaybackSpeed(speed);
}
