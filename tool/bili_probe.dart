// 在电脑上调试 B 站解析：dart run tool/bili_probe.dart <链接或BV号> [下载目录]
// ignore_for_file: avoid_print
import 'dart:io';

import 'package:dance_coach/bili/bili_client.dart';

Future<void> main(List<String> args) async {
  final client = BiliClient();
  try {
    final r = await client.resolve(args.isEmpty ? 'BV1GJ411x7h7' : args[0]);
    print('query=${r.query} part=${r.part}');
    final info = await client.view(r.query);
    print('title=${info.title} owner=${info.owner} bvid=${info.bvid}');
    for (final p in info.pages) {
      print('  P${p.page} cid=${p.cid} ${p.part} ${p.duration}');
    }
    final page = info.pages[(r.part ?? 1) - 1];
    final play = await client.playUrl(info.bvid, page.cid);
    print('duration=${play.duration} names=${play.qualityNames}');
    for (final v in play.videos) {
      print('  video ${play.nameOf(v)} id=${v.id} ${v.codecs} '
          '${v.width}x${v.height} ~${(play.estimateBytes(v) / 1e6).toStringAsFixed(1)}MB '
          'urls=${v.urls.length}');
    }
    for (final a in play.audios) {
      print('  audio id=${a.id} ${a.codecs} bw=${a.bandwidth}');
    }
    if (args.length > 1) {
      final dir = Directory(args[1])..createSync(recursive: true);
      final v = play.videos.first;
      var last = 0;
      await client.download(v, File('${dir.path}/v.m4s'), onProgress: (r, t) {
        if (r - last > 2000000 || r == t) {
          last = r;
          print('video $r / $t');
        }
      });
      await client.download(play.audios.first, File('${dir.path}/a.m4s'));
      print('done');
    }
  } catch (e) {
    print('ERROR: $e');
    exitCode = 1;
  } finally {
    client.close();
  }
}
