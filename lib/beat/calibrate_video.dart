import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

import 'calibrate.dart';

/// 用 video_player 放参考声（OPT-04 3.1）：和视频走同一种播放器、同一条声音输出，
/// 所以它的延迟和视频一样，代表"拍子真正在的地方"。
///
/// 用的是新开的一个播放器，不动正在看的视频：视频只是暂停，位置、速度都不变，
/// 校准完回到原样。
class VideoReferencePort implements ReferencePort {
  VideoPlayerController? _c;

  @override
  Future<void> start() async {
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/calibrate_reference_v2.wav');
    if (!await file.exists()) await file.writeAsBytes(referenceWav());
    final c = VideoPlayerController.file(
      file,
      videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
    );
    _c = c;
    await c.initialize();
    await c.setLooping(true);
    await c.setPlaybackSpeed(1.0);
    await c.setVolume(1.0);
    await c.play();
  }

  @override
  Future<Duration> position() async => await _c?.position ?? Duration.zero;

  @override
  Future<void> setVolume(double volume) async => _c?.setVolume(volume);

  @override
  Future<void> stop() async {
    final c = _c;
    _c = null;
    if (c == null) return;
    await c.pause();
    await c.dispose();
  }
}
