// OPT-06 U1：用带标注速度的真实曲目验自动识别的速度（docs/testset-FEAT04.md 第 5 节）。
//
// 用法：
//   dart run tool/beat_tempo_list.dart [清单] [wav 目录]
// 默认清单 docs/testset-FEAT04.md，目录 D:/Dance/testset/incompetech/wav。
// 音频不在仓库里，下载和转 wav 的命令见清单第 5.4 节；文件名是链接的最后一段（%20 不还原）。
//
// 这些曲目只有速度的标注，没有拍点和"1"，所以只比速度。
import 'dart:io';

import 'package:dance_coach/beat/beat_detect.dart';

import 'beat_testset.dart' show readWav;

void main(List<String> args) {
  final listPath = args.isNotEmpty ? args[0] : 'docs/testset-FEAT04.md';
  final dir = args.length > 1 ? args[1] : 'D:/Dance/testset/incompetech/wav';
  // 表格的一行：| 组 | [曲名](….mp3) | 标注 BPM | …
  final row = RegExp(
    r'^\|\s*([^|]+?)\s*\|\s*\[([^\]]+)\]\(\S+/(\S+)\.mp3\)\s*\|\s*([\d.]+)\s*\|',
  );
  final sums = <String, Map<String, int>>{};
  var missing = 0;
  stdout.writeln('| 组 | 曲目 | 标注 BPM | 识别 | 和标注比 |');
  stdout.writeln('|---|---|---|---|---|');
  for (final line in File(listPath).readAsLinesSync()) {
    final m = row.firstMatch(line.trim());
    if (m == null) continue;
    final group = m[1]!, name = m[2]!, label = double.parse(m[4]!);
    final wav = File('$dir/${m[3]}.wav');
    if (!wav.existsSync()) {
      missing++;
      continue;
    }
    final r = detectBeats(readWav(wav.readAsBytesSync()));
    final bpm = r.grid?.bpm;
    final high = r.confidence == DetectConfidence.high;
    final result = compareTempo(bpm, label);
    stdout.writeln(
      '| $group | $name | ${m[4]} | '
      '${bpm == null ? r.problem!.name : '${bpm.toStringAsFixed(1)} ${high ? '高' : '中'}'} | '
      '$result |',
    );
    final key = '${tempoAmbiguous(name, label) ? '有歧义' : '没有歧义'} · $group';
    final sum = sums.putIfAbsent(key, () => {});
    for (final k in ['首', result, if (high) '$result（高）']) {
      sum[k] = (sum[k] ?? 0) + 1;
    }
  }
  stdout.writeln('\n汇总：');
  for (final key in sums.keys.toList()..sort()) {
    final s = sums[key]!;
    stdout.writeln(
      '$key：${s['首']} 首，${[for (final k in ['一样', '一倍 / 一半', '其他', '没识别出']) '$k ${s[k] ?? 0}（高 ${s['$k（高）'] ?? 0}）'].join('，')}',
    );
  }
  if (missing > 0) stdout.writeln('有 $missing 首在 $dir 里没有 wav，跳过了');
  if (sums.isEmpty) exit(1);
}

/// 识别的速度和标注比：差 1.5% 以内算一样。
String compareTempo(double? bpm, double label) {
  if (bpm == null) return '没识别出';
  bool near(double k) => (bpm / (label * k) - 1).abs() < 0.015;
  if (near(1)) return '一样';
  return near(2) || near(0.5) ? '一倍 / 一半' : '其他';
}

/// 标注的速度本身有歧义：两倍或一半也在 70～160 BPM 里（数成哪个都说得通），
/// 或者是三拍子的华尔兹。只看标注，不看识别结果。
bool tempoAmbiguous(String name, double label) =>
    label * 2 <= 160 || label / 2 >= 70 || name.toLowerCase().contains('waltz');
