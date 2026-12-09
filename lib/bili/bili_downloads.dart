// 下载一个 B 站视频并存进 App 自己的目录。

import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path_provider/path_provider.dart';

import '../native_bridge.dart';
import 'bili_client.dart';

enum BiliStage { video, audio, merging }

class BiliDownloads {
  static Future<Directory> dir() async {
    final docs = await getApplicationDocumentsDirectory();
    final d = Directory('${docs.path}${Platform.pathSeparator}bilibili');
    await d.create(recursive: true);
    return d;
  }

  /// 已下载的视频，新的在前。
  static Future<List<File>> list() async {
    final d = await dir();
    final files = await d
        .list()
        .where((e) => e is File && e.path.toLowerCase().endsWith('.mp4'))
        .cast<File>()
        .toList();
    final stamped = [for (final f in files) (f, (await f.stat()).modified)]
      ..sort((a, b) => b.$2.compareTo(a.$2));
    return [for (final s in stamped) s.$1];
  }

  static String fileName({
    required BiliVideoInfo info,
    required BiliPage page,
    required String quality,
  }) {
    var name = info.title;
    if (info.pages.length > 1) {
      name += ' P${page.page}';
      if (page.part.isNotEmpty && page.part != info.title) {
        name += ' ${page.part}';
      }
    }
    name = name.replaceAll(RegExp(r'[\\/:*?"<>|\r\n\t]'), ' ').trim();
    name = name.replaceAll(RegExp(r'\s+'), ' ');
    if (name.length > 80) name = name.substring(0, 80).trim();
    if (name.isEmpty) name = info.bvid;
    return '$name [$quality] ${info.bvid}.mp4';
  }

  /// 下载并合并，返回最终 MP4。[onProgress] 的 fraction 是 0～1 的总进度。
  static Future<File> download({
    required BiliClient client,
    required BiliVideoInfo info,
    required BiliPage page,
    required BiliPlayInfo play,
    required BiliStream video,
    required void Function(
      BiliStage stage,
      double fraction,
      int received,
      int total,
    )
    onProgress,
    BiliCancelToken? cancel,
  }) async {
    final tag = '${info.bvid}_${page.cid}_${video.id}';
    // 同一个视频同时只能下一份，否则两次下载会写同一批临时文件。
    if (!_active.add(tag)) throw BiliException('这个视频正在下载');
    try {
      return await _download(
        client: client,
        info: info,
        page: page,
        play: play,
        video: video,
        tag: tag,
        onProgress: onProgress,
        cancel: cancel,
      );
    } finally {
      _active.remove(tag);
    }
  }

  static final Set<String> _active = {};

  static Future<File> _download({
    required BiliClient client,
    required BiliVideoInfo info,
    required BiliPage page,
    required BiliPlayInfo play,
    required BiliStream video,
    required String tag,
    required void Function(
      BiliStage stage,
      double fraction,
      int received,
      int total,
    )
    onProgress,
    BiliCancelToken? cancel,
  }) async {
    final audio = play.audios.first;
    final out = File(
      '${(await dir()).path}${Platform.pathSeparator}'
      '${fileName(info: info, page: page, quality: play.nameOf(video))}',
    );
    final tmpDir = await getTemporaryDirectory();
    final vFile = File('${tmpDir.path}${Platform.pathSeparator}$tag.video.m4s');
    final aFile = File('${tmpDir.path}${Platform.pathSeparator}$tag.audio.m4s');

    // 按码率分配进度条：视频约占九成。
    final vShare = (video.bandwidth + audio.bandwidth) == 0
        ? 0.9
        : video.bandwidth / (video.bandwidth + audio.bandwidth) * 0.95;
    final aShare = 0.95 - vShare;
    try {
      await client.download(
        video,
        vFile,
        cancel: cancel,
        onProgress: (r, t) {
          onProgress(BiliStage.video, t == 0 ? 0 : vShare * r / t, r, t);
        },
      );
      await client.download(
        audio,
        aFile,
        cancel: cancel,
        onProgress: (r, t) {
          onProgress(
            BiliStage.audio,
            vShare + (t == 0 ? 0 : aShare * r / t),
            r,
            t,
          );
        },
      );
      if (cancel?.isCancelled ?? false) throw BiliException('已取消');
      onProgress(BiliStage.merging, 0.95, 0, 0);
      debugPrint('[bili] merging $tag');
      await NativeBridge.mux(
        video: vFile.path,
        audio: aFile.path,
        out: out.path,
      );
      debugPrint('[bili] merged $tag');
      onProgress(BiliStage.merging, 1, 0, 0);
      return out;
    } finally {
      for (final f in [vFile, aFile]) {
        try {
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
    }
  }
}
