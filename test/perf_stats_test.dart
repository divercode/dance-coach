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

  test('一次测量：最慢、超过 50 / 100ms 的帧和占比、平均帧率', () {
    final r = PerfRun(
      kind: 'base',
      index: 1,
      frameMs: [16, 45, 51, 120, 30],
      windowMs: 100,
    );
    expect(r.maxMs, 120);
    expect(r.over50, 2);
    expect(r.over100, 1);
    expect(r.over50Pct, 40);
    expect(r.over100Pct, 20);
    expect(r.fps, 50);
    expect(r.toJson()['frames'], 5);
  });

  test('每轮配对的差：范围跨过 0 写"看不出差别"', () {
    final runs = [
      PerfRun(kind: 'base', index: 1, frameMs: [50]),
      PerfRun(kind: 'detect', index: 1, frameMs: [60]),
      PerfRun(kind: 'detect', index: 2, frameMs: [40]),
      PerfRun(kind: 'base', index: 2, frameMs: [55]),
      PerfRun(kind: 'base', index: 3, frameMs: [50]),
      PerfRun(kind: 'detect', index: 3, frameMs: [52]),
    ];
    expect(
      pairedDiff(runs, (r) => r.maxMs, 'ms'),
      '+2 ms（范围 −15～+10，3 轮，看不出差别）',
    );
    final worse = [
      PerfRun(kind: 'base', index: 1, frameMs: [50]),
      PerfRun(kind: 'detect', index: 1, frameMs: [60]),
      PerfRun(kind: 'base', index: 2, frameMs: [50]),
      PerfRun(kind: 'detect', index: 2, frameMs: [70]),
    ];
    expect(
      pairedDiff(worse, (r) => r.maxMs, 'ms'),
      '+15 ms（范围 +10～+20，2 轮，每轮都更差）',
    );
    expect(pairedDiff([worse.first], (r) => r.maxMs, 'ms'), '—');
    // 帧率越大越好：每轮都降了是"更差"；有一轮持平（碰到 0）算看不出差别。
    final fps = [
      PerfRun(
        kind: 'base',
        index: 1,
        frameMs: List.filled(60, 16),
        windowMs: 1000,
      ),
      PerfRun(
        kind: 'detect',
        index: 1,
        frameMs: List.filled(50, 16),
        windowMs: 1000,
      ),
      PerfRun(
        kind: 'base',
        index: 2,
        frameMs: List.filled(60, 16),
        windowMs: 1000,
      ),
      PerfRun(
        kind: 'detect',
        index: 2,
        frameMs: List.filled(55, 16),
        windowMs: 1000,
      ),
    ];
    expect(
      pairedDiff(fps, (r) => r.fps, '帧/秒', higherIsBetter: true),
      '−7.5 帧/秒（范围 −10～−5，2 轮，每轮都更差）',
    );
    final touch = [
      PerfRun(kind: 'base', index: 1, frameMs: [50]),
      PerfRun(kind: 'detect', index: 1, frameMs: [50]),
      PerfRun(kind: 'base', index: 2, frameMs: [50]),
      PerfRun(kind: 'detect', index: 2, frameMs: [60]),
    ];
    expect(
      pairedDiff(touch, (r) => r.maxMs, 'ms'),
      '+5 ms（范围 0～+10，2 轮，看不出差别）',
    );
  });

  test('汇总表：中位数 / 最差、中位数之差、配对的差、占比和帧率', () {
    final runs = [
      PerfRun(kind: 'base', index: 1, frameMs: [40, 50], windowMs: 40),
      PerfRun(kind: 'base', index: 2, frameMs: [40, 52], windowMs: 40),
      PerfRun(kind: 'base', index: 3, frameMs: [40, 48], windowMs: 40),
      PerfRun(
        kind: 'detect',
        index: 1,
        frameMs: [40, 60],
        windowMs: 50,
        detectMs: 12000,
        decodeMs: 11000,
      ),
      PerfRun(
        kind: 'detect',
        index: 2,
        frameMs: [40, 70],
        windowMs: 50,
        detectMs: 14000,
        decodeMs: 13000,
      ),
      PerfRun(
        kind: 'detect',
        index: 3,
        frameMs: [40, 110],
        windowMs: 50,
        detectMs: 13000,
        decodeMs: 12500,
      ),
    ];
    final t = summaryTable(runs);
    expect(
      t,
      contains(
        '| 最慢一帧 | 50 / 52 ms | 70 / 110 ms | +20 ms '
        '| +18 ms（范围 +10～+62，3 轮，每轮都更差） |',
      ),
    );
    expect(t, contains('| 超过 50ms 的帧占比 | 0 / 50 % | 50 / 50 % | +50 % |'));
    expect(t, contains('| 平均帧率 | 50 / 50 帧/秒 | 40 / 40 帧/秒 | −10 帧/秒 |'));
    expect(t, contains('| 点"识别"到出结果 | — | 13.0 / 14.0 秒 | — | — |'));
    expect(t, contains('| 其中解码 | — | 12.5 / 13.0 秒 | — | — |'));
  });
}
