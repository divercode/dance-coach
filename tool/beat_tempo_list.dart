// OPT-06 U1：用带标注速度的真实曲目验自动识别的速度（docs/testset-FEAT04.md 第 5 节）。
//
// 用法：
//   dart run tool/beat_tempo_list.dart [清单] [wav 目录]
// 默认清单 docs/testset-FEAT04-incompetech.tsv，目录 D:/Dance/testset/incompetech/wav。
// 音频不在仓库里，下载和转 wav 的命令见第 5.4 节；文件名是链接的最后一段（%20 不还原）。
//
// 这些曲目只有速度的标注，没有拍点和"1"，所以只比速度。逐首打印识别结果，
// 和清单里记录的不一样的在行尾标出来，最后按组汇总。
import 'dart:io';
import 'dart:typed_data';

import 'package:dance_coach/beat/beat_detect.dart';

import 'beat_testset.dart' show readWav;

void main(List<String> args) {
  final listPath = args.isNotEmpty
      ? args[0]
      : 'docs/testset-FEAT04-incompetech.tsv';
  final dir = args.length > 1 ? args[1] : 'D:/Dance/testset/incompetech/wav';
  final lines = File(listPath).readAsLinesSync();
  final head = lines.first.split('\t');
  final sums = <String, Map<String, int>>{};
  var missing = 0;
  var changed = 0;
  for (final line in lines.skip(1)) {
    final cells = line.split('\t');
    String at(String column) => cells[head.indexOf(column)];
    final file = at('链接').split('/').last.replaceAll('.mp3', '');
    final wav = File('$dir/$file.wav');
    if (!wav.existsSync()) {
      missing++;
      continue;
    }
    // 只取和记录时一样长的开头。
    final all = readWav(wav.readAsBytesSync());
    final n = (double.parse(at('取用秒数')) * kDetectRate).round();
    final r = detectBeats(
      n < all.length ? Float32List.sublistView(all, 0, n) : all,
    );
    final bpm = r.grid?.bpm;
    final level = switch (r.confidence) {
      DetectConfidence.high => '高',
      DetectConfidence.medium => '中',
      DetectConfidence.low => '低',
    };
    String show(String bpm, String level) =>
        bpm.isEmpty ? '没识别出' : '$bpm $level';
    final now = show(bpm?.toStringAsFixed(1) ?? '', level);
    final before = show(at('修复后识别 BPM'), at('修复后可信度'));
    if (now != before) changed++;
    final result = compareTempo(bpm, double.parse(at('标注 BPM')));
    stdout.writeln(
      '${at('组')} | ${at('曲名')} | 标注 ${at('标注 BPM')} | $now | $result'
      '${now == before ? '' : ' | ← 记录的是 $before'}',
    );
    final key = '${at('组')}，${at('速度有歧义') == '是' ? '有歧义' : '没有歧义'}';
    final sum = sums.putIfAbsent(key, () => {});
    for (final k in ['首', result, if (level == '高') '$result（高）']) {
      sum[k] = (sum[k] ?? 0) + 1;
    }
  }
  stdout.writeln('\n汇总：');
  for (final e in sums.entries) {
    int count(String k) => e.value[k] ?? 0;
    final parts = [
      for (final k in ['一样', '一倍 / 一半', '其他', '没识别出'])
        '$k ${count(k)}${count('$k（高）') > 0 ? '（高 ${count('$k（高）')}）' : ''}',
    ];
    stdout.writeln('${e.key}：${count('首')} 首，${parts.join('，')}');
  }
  stdout.writeln('和记录不一样的 $changed 首');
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
