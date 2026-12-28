import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'bili/bili_downloads.dart';

/// App 自己管理的视频：从相册导入的和从 B 站下载的，都放在 App 文档目录里。
///
/// 相册选择器给的是缓存目录里的一份拷贝，系统清缓存后就没了，而且每选一次多一份，
/// 所以导入时搬到文档目录，在下载页的“我的视频”里统一管理和删除。
class VideoLibrary {
  static Future<Directory> importDir() async {
    final docs = await getApplicationDocumentsDirectory();
    final d = Directory('${docs.path}${Platform.pathSeparator}imported');
    await d.create(recursive: true);
    return d;
  }

  /// 文件是否在缓存目录里（相册选择器的拷贝就在这里）。
  static Future<bool> isInCache(String path) async {
    final tmp = (await getTemporaryDirectory()).path;
    return path.startsWith(tmp);
  }

  /// 把相册选出来的视频搬进 App 文档目录，返回新路径。
  /// 同名同大小的视频已经导入过就直接用那一份。
  static Future<String> importPicked(String pickedPath, {String? name}) async {
    final src = File(pickedPath);
    final dir = await importDir();
    final size = await src.length();
    final base = _safeName(name ?? src.uri.pathSegments.last);
    final dot = base.lastIndexOf('.');
    final stem = dot > 0 ? base.substring(0, dot) : base;
    final ext = dot > 0 ? base.substring(dot) : '.mp4';

    var dst = File('${dir.path}${Platform.pathSeparator}$stem$ext');
    for (var i = 2; await dst.exists(); i++) {
      if (await dst.length() == size) {
        await _deleteIfCached(src);
        return dst.path;
      }
      dst = File('${dir.path}${Platform.pathSeparator}$stem ($i)$ext');
    }
    // 只搬走缓存里的拷贝；其他位置的文件是用户自己的，复制一份，不动原文件。
    if (await isInCache(src.path)) {
      try {
        await src.rename(dst.path);
        return dst.path;
      } on FileSystemException {
        // 跨分区不能改名，下面改用复制。
      }
    }
    await src.copy(dst.path);
    await _deleteIfCached(src);
    return dst.path;
  }

  static Future<void> _deleteIfCached(File f) async {
    try {
      if (await isInCache(f.path)) await f.delete();
    } catch (_) {}
  }

  static String _safeName(String name) {
    var n = name.replaceAll(RegExp(r'[\\/:*?"<>|\r\n\t]'), ' ').trim();
    n = n.replaceAll(RegExp(r'\s+'), ' ');
    return n.isEmpty ? 'video.mp4' : n;
  }

  /// 全部视频（导入的和下载的），新的在前。
  static Future<List<File>> list() async {
    final dirs = [await importDir(), await BiliDownloads.dir()];
    final stamped = <(File, DateTime)>[];
    for (final d in dirs) {
      await for (final e in d.list()) {
        if (e is File && _isVideo(e.path)) {
          stamped.add((e, (await e.stat()).modified));
        }
      }
    }
    stamped.sort((a, b) => b.$2.compareTo(a.$2));
    return [for (final s in stamped) s.$1];
  }

  /// 每个文件连同大小（字节）。读不到的（刚被删掉）跳过（BUG-05 1.3：原来画界面时才读，文件没了整页变灰）。
  static Future<List<(File, int)>> withSizes(List<File> files) async {
    final out = <(File, int)>[];
    for (final f in files) {
      try {
        out.add((f, await f.length()));
      } on FileSystemException {
        // 列出来以后又没了
      }
    }
    return out;
  }

  static bool _isVideo(String path) {
    final p = path.toLowerCase();
    return p.endsWith('.mp4') ||
        p.endsWith('.mov') ||
        p.endsWith('.mkv') ||
        p.endsWith('.webm') ||
        p.endsWith('.3gp') ||
        p.endsWith('.m4v');
  }
}
