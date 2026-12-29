import 'dart:async';

import 'package:video_player/video_player.dart';

import 'practice_engine.dart';
import 'video_speed.dart';

/// 把 video_player 的控制器接到练习引擎上。
///
/// BUG-07：`video_player` 没在播时设的速度只记在 Dart 这边，`play()` 之后才发到安卓端，
/// 那时已经按旧速度缓冲了约 0.5 秒声音，开头半秒就是旧速度。所以这里记下安卓端现在真正
/// 用的速度：停着（暂停、倒计时、休息、刚打开）改速度的**当时**就用 [applySpeedNow] 让它
/// 生效、清掉旧缓冲——不能等到开始播时才跳转，跳转要从前一个关键帧解码，视频会晚走起来，
/// 而第一拍是按预计起播时刻提前排好的（验收：关键帧每 8 秒的视频"一"早 0.26 秒）。
/// 开始播时安卓端的速度还不对（兜底），才在 [play] 里跳，并告诉引擎这次的起播延迟别记。
///
/// BUG-08：跳转后播放器要从前一个关键帧解码到目标，`isBuffering` 在跳转命令返回时已经是
/// true，跳好变 false（停着也会变）。引擎靠 [seekBusy]、[untilSeekDone] 先跳好再开始。
class VideoPlayerPort implements PlayerPort, StartSeekHint, SeekAwarePort {
  VideoPlayerPort(this.controller);

  final VideoPlayerController controller;

  /// 安卓端现在真正用的速度（播放器刚建好时是 1×）。
  double _nativeSpeed = 1;

  @override
  bool startSeeked = false;

  /// 发过跳转、还没开始播：这期间 `isBuffering` 就是在解码这次跳转。
  bool _seeked = false;

  @override
  bool get seekBusy => _seeked && controller.value.isBuffering;

  @override
  Future<bool> untilSeekDone(Duration timeout) async {
    if (!seekBusy) return true;
    final done = Completer<bool>();
    void check() {
      if (!controller.value.isBuffering && !done.isCompleted) {
        done.complete(true);
      }
    }

    controller.addListener(check);
    final timer = Timer(timeout, () {
      if (!done.isCompleted) done.complete(false);
    });
    check();
    final ok = await done.future;
    timer.cancel();
    controller.removeListener(check);
    return ok;
  }

  @override
  Duration get duration => controller.value.duration;

  @override
  Future<Duration> position() async =>
      await controller.position ?? controller.value.position;

  @override
  Future<void> play() async {
    final want = controller.value.playbackSpeed;
    startSeeked = false;
    if (!controller.value.isPlaying && want != _nativeSpeed) {
      // 兜底：照理停着改速度时已经生效了，到这里还不对才跳。
      startSeeked = true;
      // 跳回原位（applySpeedNow 会先跳到旁边再跳回来：跳到同一毫秒播放器不清缓冲）。
      final here = await controller.position ?? controller.value.position;
      await applySpeedNow(controller, want, seekTo: here);
    }
    _seeked = false;
    await controller.play();
    _nativeSpeed = want;
  }

  @override
  Future<void> pause() => controller.pause();

  @override
  Future<void> seekTo(Duration position) async {
    final before = await controller.position ?? controller.value.position;
    await controller.seekTo(position);
    // 播放中跳转也记下：暂停 → 跳转 → 开始（退 / 进）时要等它（播放中 play() 不会清掉）。
    // 跳到同一毫秒播放器什么都不做（isBuffering 只闪一下），不算跳过。
    if (before.inMilliseconds != position.inMilliseconds) _seeked = true;
  }

  @override
  Future<void> setSpeed(double speed) async {
    if (!controller.value.isPlaying && speed != _nativeSpeed) {
      // 停着改的：当时就生效（跳回原位清掉旧缓冲），开始播时不用再跳（BUG-07 2.6）。
      final here = await controller.position ?? controller.value.position;
      await applySpeedNow(controller, speed, seekTo: here);
      _nativeSpeed = speed;
      _seeked = true; // 也是跳转：马上开始的话要等它跳好（BUG-08 2.1）
      return;
    }
    await controller.setPlaybackSpeed(speed);
    // 正在播时插件马上就发到安卓端了（声音还要过约 0.5 秒才变，那是系统缓冲，见需求 2.4）。
    if (controller.value.isPlaying) _nativeSpeed = speed;
  }
}
