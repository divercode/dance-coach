// 下载一个 B 站视频并存进 App 自己的目录。

import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path_provider/path_provider.dart';

import '../compare/record_files.dart';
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
    // 下之前先看空间（BUG-11 2.6）：画面 + 声音的临时文件、合并出来的一份，再留 100 MB。
    final need = play.estimateBytes(video) * 2 + 100 * 1024 * 1024;
    final free = await NativeBridge.freeBytes();
    if (free != null && free < need) {
      int mb(int b) => (b / 1024 / 1024).ceil();
      throw BiliNoSpaceException(
        '手机空间不够，还剩 ${mb(free)} MB，下这个视频大约要 ${mb(need)} MB。先清出一些再下',
      );
    }
    final out = File(
      '${(await dir()).path}${Platform.pathSeparator}'
      '${fileName(info: info, page: page, quality: play.nameOf(video))}',
    );
    // 画面、声音的临时文件也不放缓存（BUG-11 2.1 第 4 条）：下的时候系统可能清缓存。
    final tmpDir = await RecordFiles.downloadTempDir();
    final vFile = File('${tmpDir.path}${Platform.pathSeparator}$tag.video.m4s');
    final aFile = File('${tmpDir.path}${Platform.pathSeparator}$tag.audio.m4s');

    // 视频和音频同时下；进度按两者合计的字节数算，合并占最后 5%。
    var vGot = 0, vTotal = 0, aGot = 0, aTotal = 0;
    void report() {
      final got = vGot + aGot;
      final total = vTotal + aTotal;
      final stage = vTotal > 0 && vGot >= vTotal
          ? BiliStage.audio
          : BiliStage.video;
      onProgress(stage, total == 0 ? 0 : 0.95 * got / total, got, total);
    }

    // 一路失败时把另一路也停掉，免得它继续往要删除的临时文件里写。
    final both = BiliCancelToken.linked(cancel);
    Object? firstError;
    StackTrace? firstStack;
    Future<void> guard(Future<void> f) =>
        f.catchError((Object e, StackTrace s) {
          firstError ??= e;
          firstStack ??= s;
          both.cancel();
        });
    try {
      await Future.wait([
        guard(
          client.download(
            video,
            vFile,
            cancel: both,
            onProgress: (r, t) {
              vGot = r;
              vTotal = t;
              report();
            },
          ),
        ),
        guard(
          client.download(
            audio,
            aFile,
            cancel: both,
            onProgress: (r, t) {
              aGot = r;
              aTotal = t;
              report();
            },
          ),
        ),
      ]);
      if (firstError case final e?) Error.throwWithStackTrace(e, firstStack!);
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
