import 'package:flutter/foundation.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// 让播放速度马上在原生端生效，再跳到 [seekTo]，清掉按旧速度缓冲的声音
/// （BUG-04 验收第 1、2 条；练习页的同一个问题是 BUG-07，以后也用这里）。
///
/// `video_player` 的 Dart 层没在播时不下发速度（iOS 设速度会自己开始播），要等
/// `play()` 之后才发；那时原生端已经按旧速度缓冲了约 0.5 秒声音，这段照旧按旧速度放完，
/// 开头半秒就是错的。安卓端（ExoPlayer）停着时设速度不会开始播，所以直接调平台接口下发；
/// 其他平台退回"静音播一下再停"。跳转会清掉缓冲，之后放出来的都是新速度。
Future<void> applySpeedNow(
  VideoPlayerController controller,
  double speed, {
  required Duration seekTo,
}) async {
  await controller.setPlaybackSpeed(speed);
  if (!controller.value.isPlaying) {
    var sent = false;
    if (defaultTargetPlatform == TargetPlatform.android) {
      try {
        // playerId 标成"测试用"，但插件没有别的公开办法拿到它；拿不到或调用失败就退回下面的做法。
        // ignore: invalid_use_of_visible_for_testing_member
        final id = controller.playerId;
        await VideoPlayerPlatform.instance.setPlaybackSpeed(id, speed);
        sent = true;
      } catch (_) {}
    }
    if (!sent) {
      final volume = controller.value.volume;
      await controller.setVolume(0);
      await controller.play();
      await controller.pause();
      await controller.setVolume(volume);
    }
  }
  await controller.seekTo(seekTo);
}
