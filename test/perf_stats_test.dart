// OPT-06 性能测试工具的统计（integration_test/perf_stats.dart）。
import 'package:flutter_test/flutter_test.dart';

import '../integration_test/perf_stats.dart';

void main() {
  test('p99 用最近秩法，中位数偶数个取平均', () {
    final xs = [for (var i = 1; i <= 100; i++) i.toDouble()];
    expect(percentile(xs, 0.99), 99);
    expect(percentile([5, 1, 3], 0.99), 5);
    expect(percentile([], 0.99), 0);
    expect(median([3, 1, 2]), 2);
    expect(median([4, 1, 3, 2]), 2.5);
  });

  test('一次测量：最慢、超过 50 / 100ms 的帧', () {
    final r = PerfRun(kind: 'base', index: 1, frameMs: [16, 45, 51, 120, 30]);
    expect(r.maxMs, 120);
    expect(r.over50, 2);
    expect(r.over100, 1);
    expect(r.toJson()['frames'], 5);
  });

  test('汇总表：中位数 / 最大，差是识别减基线的中位数', () {
    final runs = [
      PerfRun(kind: 'base', index: 1, frameMs: [40, 50]),
      PerfRun(kind: 'base', index: 2, frameMs: [40, 52]),
      PerfRun(kind: 'base', index: 3, frameMs: [40, 48]),
      PerfRun(kind: 'detect', index: 1, frameMs: [40, 60], detectMs: 12000, decodeMs: 11000),
      PerfRun(kind: 'detect', index: 2, frameMs: [40, 70], detectMs: 14000, decodeMs: 13000),
      PerfRun(kind: 'detect', index: 3, frameMs: [40, 110], detectMs: 13000, decodeMs: 12500),
    ];
    final t = summaryTable(runs);
    expect(t, contains('| 最慢一帧 | 50 / 52 ms | 70 / 110 ms | +20 ms |'));
    expect(t, contains('| 超过 100ms 的帧 | 0 / 0 帧 | 0 / 1 帧 | +0 帧 |'));
    expect(t, contains('| 点"识别"到出结果 | — | 13.0 / 14.0 秒 | — |'));
    expect(t, contains('| 其中解码 | — | 12.5 / 13.0 秒 | — |'));
  });
}
