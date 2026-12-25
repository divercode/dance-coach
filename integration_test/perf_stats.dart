// OPT-06 性能测试工具：每次测量的帧统计和汇总表（纯 Dart，单元测试见 test/perf_stats_test.dart）。

/// 一次测量（一段"只播放"或"播放 + 识别"）。
class PerfRun {
  PerfRun({
    required this.kind,
    required this.index,
    required this.frameMs,
    this.buildMaxMs = 0,
    this.rasterMaxMs = 0,
    this.detectMs,
    this.decodeMs,
  });

  /// `base`（只播放）或 `detect`（播放 + 识别）。
  final String kind;
  final int index;

  /// 每帧总耗时（`FrameTiming.totalSpan`，毫秒）。
  final List<double> frameMs;
  final double buildMaxMs;
  final double rasterMaxMs;

  /// 点"识别"到出结果（毫秒）；只播放时为 null。
  final int? detectMs;

  /// 日志里的解码用时（毫秒）。
  final int? decodeMs;

  double get maxMs => frameMs.isEmpty ? 0 : frameMs.reduce((a, b) => a > b ? a : b);
  double get p99Ms => percentile(frameMs, 0.99);
  int get over50 => frameMs.where((t) => t > 50).length;
  int get over100 => frameMs.where((t) => t > 100).length;

  Map<String, Object?> toJson() => {
    'kind': kind,
    'index': index,
    'frames': frameMs.length,
    'maxMs': _r(maxMs),
    'p99Ms': _r(p99Ms),
    'over50': over50,
    'over100': over100,
    'buildMaxMs': _r(buildMaxMs),
    'rasterMaxMs': _r(rasterMaxMs),
    'detectMs': detectMs,
    'decodeMs': decodeMs,
  };

  String line() =>
      '$kind#$index frames=${frameMs.length} max=${_f(maxMs)} p99=${_f(p99Ms)} '
      '>50=$over50 >100=$over100 build=${_f(buildMaxMs)} raster=${_f(rasterMaxMs)}'
      '${detectMs == null ? '' : ' detect=${detectMs}ms decode=${decodeMs}ms'}';
}

/// 第 [q] 分位（0～1），最近秩法：p99 是排序后第 ceil(0.99·n) 个。
double percentile(List<double> xs, double q) {
  if (xs.isEmpty) return 0;
  final s = [...xs]..sort();
  final k = (q * s.length).ceil().clamp(1, s.length);
  return s[k - 1];
}

double median(List<num> xs) {
  if (xs.isEmpty) return 0;
  final s = xs.map((e) => e.toDouble()).toList()..sort();
  final m = s.length ~/ 2;
  return s.length.isOdd ? s[m] : (s[m - 1] + s[m]) / 2;
}

double _max(List<num> xs) =>
    xs.isEmpty ? 0 : xs.map((e) => e.toDouble()).reduce((a, b) => a > b ? a : b);

double _r(double v) => (v * 10).round() / 10;
String _f(double v) => v.toStringAsFixed(v == v.roundToDouble() ? 0 : 1);

/// 汇总表（Markdown）：每项给中位数和最大值，最后一列是"播放 + 识别"减"只播放"（中位数之差）。
String summaryTable(List<PerfRun> runs) {
  final base = runs.where((r) => r.kind == 'base').toList();
  final det = runs.where((r) => r.kind == 'detect').toList();
  final rows = <(String, List<num> Function(List<PerfRun>), String)>[
    ('最慢一帧', (rs) => [for (final r in rs) r.maxMs], 'ms'),
    ('p99 帧', (rs) => [for (final r in rs) r.p99Ms], 'ms'),
    ('超过 50ms 的帧', (rs) => [for (final r in rs) r.over50], '帧'),
    ('超过 100ms 的帧', (rs) => [for (final r in rs) r.over100], '帧'),
    ('统计的帧数', (rs) => [for (final r in rs) r.frameMs.length], '帧'),
  ];
  String cell(List<num> xs, String unit) =>
      xs.isEmpty ? '—' : '${_f(median(xs))} / ${_f(_max(xs))} $unit';
  final b = StringBuffer()
    ..writeln(
      '| 指标 | 只播放（${base.length} 次）中位数 / 最大 '
      '| 播放 + 识别（${det.length} 次）中位数 / 最大 | 差（中位数） |',
    )
    ..writeln('|---|---|---|---|');
  for (final (name, pick, unit) in rows) {
    final bx = pick(base), dx = pick(det);
    final diff = bx.isEmpty || dx.isEmpty ? '—' : _signed(median(dx) - median(bx), unit);
    b.writeln('| $name | ${cell(bx, unit)} | ${cell(dx, unit)} | $diff |');
  }
  final dm = [for (final r in det) if (r.detectMs != null) r.detectMs! / 1000];
  final cm = [for (final r in det) if (r.decodeMs != null) r.decodeMs! / 1000];
  b.writeln('| 点"识别"到出结果 | — | ${dm.isEmpty ? '—' : '${median(dm).toStringAsFixed(1)} / ${_max(dm).toStringAsFixed(1)} 秒'} | — |');
  b.writeln('| 其中解码 | — | ${cm.isEmpty ? '—' : '${median(cm).toStringAsFixed(1)} / ${_max(cm).toStringAsFixed(1)} 秒'} | — |');
  return b.toString();
}

String _signed(double v, String unit) => '${v >= 0 ? '+' : ''}${_f(v)} $unit';
