// OPT-06 G8：自动识别节拍的测试集评估（FEAT-04 第 3 节的指标）。纯计算，`tool/beat_testset.dart` 用它。
import 'dart:math' as math;

import 'beat_detect.dart';
import 'beat_grid.dart';

/// 一个测试视频的标准答案（人工跟拍 + 校准"1"得到）。[grid] 为 null 表示没有音乐（应判为低 / 失败）。
class TestAnswer {
  const TestAnswer(this.grid);
  final BeatGrid? grid;
}

class EvalResult {
  const EvalResult({
    required this.detection,
    required this.answer,
    this.bpmError,
    this.octaveError = false,
    this.medianMs,
    this.last30Ms,
    this.oneRight,
  });

  final BeatDetection detection;
  final TestAnswer answer;

  /// 识别 BPM − 标准 BPM。
  final double? bpmError;

  /// 识别成了 2 倍 / 一半。
  final bool octaveError;

  /// 拍点偏差（绝对值）的中位数：全曲、最后 30 秒（毫秒）。
  final double? medianMs;
  final double? last30Ms;

  /// "1"猜对了。
  final bool? oneRight;

  bool get hasMusic => answer.grid != null;

  /// 拍点合格：全曲中位数 ≤ 30ms，且最后 30 秒 ≤ 40ms（FEAT-04 修订 V1）。
  bool get beatsOk =>
      medianMs != null &&
      last30Ms != null &&
      medianMs! <= 30 &&
      last30Ms! <= 40;

  /// BPM 和拍点都对。
  bool get allOk => !octaveError && beatsOk;
}

/// 比较识别结果和标准答案。[length] 是分析过的音频长度（最多前 5 分钟）。
EvalResult evaluate(BeatDetection r, TestAnswer answer, Duration length) {
  final ref = answer.grid;
  final det = r.grid;
  if (ref == null || det == null) {
    return EvalResult(detection: r, answer: answer);
  }
  final ratio = det.bpm / ref.bpm;
  bool near(double target) => (ratio / target - 1).abs() <= 0.03;
  final octave = near(2) || near(0.5);

  // 每个标准拍点，离它最近的识别拍点差多少。
  final all = <double>[];
  final last = <double>[];
  final lastFrom = length - const Duration(seconds: 30);
  var k = ref.beatIndexAt(Duration.zero).ceil();
  while (true) {
    final t = ref.beatTime(k++);
    if (t > length) break;
    if (t.isNegative) continue;
    final near = det.beatTime(det.beatIndexAt(t).round());
    final d = (near - t).inMicroseconds.abs() / 1000;
    all.add(d);
    if (t >= lastFrom) last.add(d);
  }

  // "1"：识别的"1"落在标准答案的第几拍上（取最近的一拍）。
  final idx = ref.beatIndexAt(det.downbeat).round();
  final oneRight = idx % ref.beatsPerBar == 0;

  return EvalResult(
    detection: r,
    answer: answer,
    bpmError: det.bpm - ref.bpm,
    octaveError: octave,
    medianMs: all.isEmpty ? null : _median(all),
    last30Ms: last.isEmpty ? null : _median(last),
    oneRight: oneRight,
  );
}

double _median(List<double> v) {
  final s = [...v]..sort();
  final n = s.length;
  return n.isOdd ? s[n ~/ 2] : (s[n ~/ 2 - 1] + s[n ~/ 2]) / 2;
}

/// FEAT-04 第 3 节的汇总：每项是（达到的比例，目标，样本数）。
class EvalSummary {
  EvalSummary(List<EvalResult> results) {
    final music = results.where((e) => e.hasMusic).toList();
    final noMusic = results.where((e) => !e.hasMusic).toList();
    double pct(Iterable<EvalResult> s, bool Function(EvalResult) ok) =>
        s.isEmpty ? double.nan : s.where(ok).length / s.length;
    final detected = music.where((e) => e.detection.ok);
    final high = music.where(
      (e) => e.detection.confidence == DetectConfidence.high,
    );
    items = [
      (
        '拍点偏差：全曲中位数 ≤ 30ms 且最后 30 秒 ≤ 40ms',
        pct(music, (e) => e.beatsOk),
        0.85,
        music.length,
      ),
      (
        'BPM 没有 2 倍 / 一半的错误（识别出来的视频里）',
        pct(detected, (e) => !e.octaveError),
        0.95,
        detected.length,
      ),
      ('"1"猜对', pct(music, (e) => e.oneRight == true), 0.60, music.length),
      ('可信度"高"的视频里 BPM 和拍点都对', pct(high, (e) => e.allOk), 0.95, high.length),
      (
        '没有音乐的视频判为低 / 失败',
        pct(noMusic, (e) => !e.detection.ok),
        1.0,
        noMusic.length,
      ),
    ];
  }

  late final List<(String, double, double, int)> items;

  bool get passed =>
      items.every((i) => i.$4 == 0 || i.$2.isNaN || i.$2 >= i.$3 - 1e-9);

  @override
  String toString() => [
    for (final (name, got, target, n) in items)
      '${got.isNaN ? '  —  ' : '${(got * 100).toStringAsFixed(0).padLeft(4)}%'}'
          '（目标 ≥ ${(target * 100).toStringAsFixed(0)}%，$n 个）'
          '${!got.isNaN && got < target - 1e-9 ? ' ✗' : ''}  $name',
  ].join('\n');
}

/// 把任意采样率、声道的 16 位 PCM 混成单声道并降到 [kDetectRate]（和原生端一样取区间平均）。
List<double> toDetectRate(List<int> interleaved, int channels, int rate) {
  final frames = interleaved.length ~/ channels;
  final ratio = rate / kDetectRate;
  final out = <double>[];
  var acc = 0.0;
  var n = 0;
  var cur = 0;
  for (var f = 0; f < frames; f++) {
    final o = (f / ratio).floor();
    if (o != cur && n > 0) {
      out.add(acc / n);
      acc = 0;
      n = 0;
      cur = o;
    }
    var s = 0;
    for (var c = 0; c < channels; c++) {
      s += interleaved[f * channels + c];
    }
    acc += s / channels / 32768;
    n++;
  }
  if (n > 0) out.add(acc / n);
  return out;
}

/// 测试集清单（`docs/testset-FEAT04.md`）里的一行。
class TestsetEntry {
  const TestsetEntry({
    required this.id,
    required this.category,
    required this.file,
    required this.answer,
  });
  final String id;
  final String category;
  final String file;
  final TestAnswer answer;
}

/// 读测试集清单：找表头含"编号"和"文件"的 Markdown 表格，按列名取值。
/// 标准 BPM 写"—"表示没有音乐，空着表示还没填（跳过）；起拍点是某个"1"的时刻（毫秒）。
List<TestsetEntry> parseTestset(String markdown) {
  final lines = markdown.split(RegExp(r'\r?\n'));
  List<String> cells(String l) {
    final t = l.trim();
    final inner = t.substring(1, t.endsWith('|') ? t.length - 1 : t.length);
    return inner.split('|').map((c) => c.trim()).toList();
  }

  final out = <TestsetEntry>[];
  for (var i = 0; i < lines.length; i++) {
    final l = lines[i].trim();
    if (!l.startsWith('|') || !l.contains('编号') || !l.contains('文件')) {
      continue;
    }
    final head = cells(l);
    int col(String name) => head.indexWhere((h) => h.contains(name));
    final cId = col('编号');
    final cCat = col('类别');
    final cFile = col('文件');
    final cBpm = col('标准 BPM');
    final cDown = col('起拍点');
    final cPer = col('每组');
    for (var j = i + 2; j < lines.length; j++) {
      final row = lines[j].trim();
      if (!row.startsWith('|')) break;
      final c = cells(row);
      String at(int k) => k >= 0 && k < c.length ? c[k] : '';
      final file = at(cFile).replaceAll('`', '');
      if (at(cId).isEmpty || file.isEmpty) continue;
      final bpm = double.tryParse(at(cBpm));
      // 还没填标准答案的行跳过；"—"表示没有音乐。
      final noMusic = RegExp(r'^[—–-]+$').hasMatch(at(cBpm));
      if (bpm == null && !noMusic) continue;
      final down = double.tryParse(at(cDown));
      final per = int.tryParse(at(cPer)) == 4 ? 4 : 8;
      out.add(
        TestsetEntry(
          id: at(cId),
          category: at(cCat),
          file: file,
          answer: TestAnswer(
            bpm == null
                ? null
                : BeatGrid(
                    bpm: bpm,
                    downbeat: Duration(
                      microseconds: ((down ?? 0) * 1000).round(),
                    ),
                    beatsPerBar: per,
                  ),
          ),
        ),
      );
    }
    break;
  }
  return out;
}

/// 结果表里的一行。
String formatRow(TestsetEntry e, EvalResult r, int ms) {
  String f(double? v, [int d = 1]) => v == null ? '—' : v.toStringAsFixed(d);
  final g = r.detection.grid;
  return '| ${e.id} | ${e.category} | ${f(e.answer.grid?.bpm, 2)} '
      '| ${f(g?.bpm, 2)}${r.octaveError ? '（倍速错）' : ''} '
      '| ${f(r.medianMs)} | ${f(r.last30Ms)} '
      '| ${r.oneRight == null ? '—' : (r.oneRight! ? '对' : '错')} '
      '| ${r.detection.confidence.name}${r.detection.problem == null ? '' : '（${r.detection.problem!.name}）'} '
      '| ${math.max(0, ms)}ms |';
}
