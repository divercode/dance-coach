import 'package:dance_coach/beat/beat_detect.dart';
import 'package:dance_coach/beat/beat_eval.dart';
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:flutter_test/flutter_test.dart';

/// OPT-06 G8：测试集评估和清单解析。
void main() {
  const ref = BeatGrid(bpm: 120, downbeat: Duration(milliseconds: 500));
  BeatDetection det(BeatGrid g, [DetectConfidence c = DetectConfidence.high]) =>
      BeatDetection(confidence: c, grid: g);
  const len = Duration(seconds: 120);

  test('完全一样：偏差 0，"1"对', () {
    final e = evaluate(det(ref), const TestAnswer(ref), len);
    expect(e.medianMs, closeTo(0, 0.01));
    expect(e.last30Ms, closeTo(0, 0.01));
    expect(e.oneRight, isTrue);
    expect(e.octaveError, isFalse);
    expect(e.allOk, isTrue);
  });

  test('BPM 差 0.05：越往后偏得越多，最后 30 秒的中位数比全曲大', () {
    final g = ref.copyWith(bpm: 120.05);
    final e = evaluate(det(g), const TestAnswer(ref), len);
    // 120 秒时偏 120 × 0.05 / 120 秒 = 50ms
    expect(e.last30Ms!, greaterThan(e.medianMs!));
    expect(e.last30Ms!, closeTo(45, 5));
  });

  test('整体偏 25ms：中位数 25', () {
    final g = ref.nudge(const Duration(milliseconds: 25));
    final e = evaluate(det(g), const TestAnswer(ref), len);
    expect(e.medianMs, closeTo(25, 0.01));
    expect(e.beatsOk, isTrue);
  });

  test('2 倍速：倍速错；拍点都落在识别的拍点上但仍算倍速错', () {
    final g = ref.copyWith(bpm: 240);
    final e = evaluate(det(g), const TestAnswer(ref), len);
    expect(e.octaveError, isTrue);
    expect(e.allOk, isFalse);
  });

  test('"1"错了一拍', () {
    final e = evaluate(det(ref.shiftOne(1)), const TestAnswer(ref), len);
    expect(e.oneRight, isFalse);
    expect(e.medianMs, closeTo(0, 0.01));
  });

  test('汇总：没有音乐的判成低才算对', () {
    final results = [
      evaluate(det(ref), const TestAnswer(ref), len),
      evaluate(
        const BeatDetection(confidence: DetectConfidence.low),
        const TestAnswer(null),
        len,
      ),
    ];
    final s = EvalSummary(results);
    expect(s.passed, isTrue, reason: '$s');
    final bad = EvalSummary([evaluate(det(ref), const TestAnswer(null), len)]);
    expect(bad.passed, isFalse);
  });

  test('解析清单表格', () {
    const md = '''
# 测试集
| 编号 | 类别 | 文件 | 来源 | 时长 | 标准 BPM | 起拍点 ms | 每组 | 备注 |
|---|---|---|---|---|---|---|---|---|
| K01 | K-pop | `K01.mp4` | B站 | 3:20 | 123.456 | 812.5 | 8 | |
| N01 | 无音乐 | N01.mp4 | | | — | | | 口令 |
| K02 | K-pop | K02.mp4 | | | | | 4 | 还没填 |

别的内容
''';
    final list = parseTestset(md);
    expect(list.map((e) => e.id), ['K01', 'N01'], reason: 'K02 还没填，跳过');
    expect(list[0].file, 'K01.mp4');
    expect(list[0].answer.grid!.bpm, 123.456);
    expect(list[0].answer.grid!.downbeat, const Duration(microseconds: 812500));
    expect(list[1].answer.grid, isNull);
  });

  test('降采样：44.1kHz 立体声 1 秒 → 11025 个样本', () {
    final s = List<int>.filled(44100 * 2, 16384);
    final out = toDetectRate(s, 2, 44100);
    expect(out.length, closeTo(kDetectRate, 1));
    expect(out.first, closeTo(0.5, 1e-9));
  });
}
