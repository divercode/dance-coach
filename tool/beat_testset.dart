// OPT-06 G8：在电脑上跑自动识别节拍的测试集，按 FEAT-04 第 3 节统计。
//
// 用法：
//   dart run tool/beat_testset.dart [清单] [音频目录]
// 默认清单 docs/testset-FEAT04.md，音频目录 D:/Dance/testset/wav。
//
// 视频先转成 wav（16 位 PCM，声道、采样率不限）：
//   ffmpeg -i K01.mp4 -vn -ac 1 -ar 22050 -c:a pcm_s16le K01.wav
// ffmpeg 和播放器一样会按 edit list、encoder delay 去掉开头的填充，时间轴和 App 里一致。
// 这个脚本只验算法（AC-2）；App 里原生解码的时间轴（AC-9）要在手机上用已知节拍的 mp4 验。
import 'dart:io';
import 'dart:typed_data';

import 'package:dance_coach/beat/beat_detect.dart';
import 'package:dance_coach/beat/beat_eval.dart';

Future<void> main(List<String> args) async {
  final listPath = args.isNotEmpty ? args[0] : 'docs/testset-FEAT04.md';
  final dir = args.length > 1 ? args[1] : 'D:/Dance/testset/wav';
  final entries = parseTestset(await File(listPath).readAsString());
  if (entries.isEmpty) {
    stderr.writeln('$listPath 里没有找到测试集表格（表头要有"编号""文件"）');
    exit(1);
  }
  final results = <EvalResult>[];
  stdout.writeln(
    '| 编号 | 类别 | 标准 BPM | 识别 BPM | 拍点中位偏差 ms | 最后 30 秒 ms | "1" | 可信度 | 用时 |',
  );
  stdout.writeln('|---|---|---|---|---|---|---|---|---|');
  for (final e in entries) {
    final name = e.file.replaceAll(RegExp(r'\.[^.]+$'), '');
    final wav = File('$dir/$name.wav');
    if (!wav.existsSync()) {
      stdout.writeln('| ${e.id} | ${e.category} | 找不到 ${wav.path}，跳过 |||||||');
      continue;
    }
    final pcm = readWav(wav.readAsBytesSync());
    final sw = Stopwatch()..start();
    final r = detectBeats(pcm);
    sw.stop();
    final len = Duration(
      microseconds:
          (pcm.length.clamp(0, kDetectRate * kDetectMaxSeconds) /
                  kDetectRate *
                  1e6)
              .round(),
    );
    final ev = evaluate(r, e.answer, len);
    results.add(ev);
    stdout.writeln(formatRow(e, ev, sw.elapsedMilliseconds));
  }
  stdout.writeln('\n汇总（FEAT-04 第 3 节）：');
  final s = EvalSummary(results);
  stdout.writeln(s);
  if (results.isEmpty) {
    stdout.writeln('\n没有可统计的视频（清单里还没填标准答案，或者 wav 不在 $dir）');
  } else {
    stdout.writeln(s.passed ? '\n全部达标' : '\n有未达标的项（✗）');
  }
}

/// 读 16 位 PCM 的 wav，混成单声道、降到识别用的采样率。
Float32List readWav(Uint8List bytes) {
  final d = ByteData.sublistView(bytes);
  var p = 12;
  var channels = 1;
  var rate = 44100;
  var bits = 16;
  while (p + 8 <= bytes.length) {
    final id = String.fromCharCodes(bytes.sublist(p, p + 4));
    final size = d.getUint32(p + 4, Endian.little);
    if (id == 'fmt ') {
      channels = d.getUint16(p + 10, Endian.little);
      rate = d.getUint32(p + 12, Endian.little);
      bits = d.getUint16(p + 22, Endian.little);
    } else if (id == 'data') {
      if (bits != 16) throw FormatException('只支持 16 位 PCM，这个是 $bits 位');
      final end = (p + 8 + size).clamp(0, bytes.length);
      final n = (end - p - 8) ~/ 2;
      final samples = List<int>.generate(
        n,
        (i) => d.getInt16(p + 8 + i * 2, Endian.little),
      );
      return Float32List.fromList(toDetectRate(samples, channels, rate));
    }
    p += 8 + size + (size.isOdd ? 1 : 0);
  }
  throw const FormatException('wav 里没有 data 段');
}
