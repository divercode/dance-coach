// OPT-06 性能测试工具：每次测量的帧统计和汇总表（纯 Dart，单元测试见 test/perf_stats_test.dart）。

/// 一次测量（一段"只播放"或"播放 + 识别"）。
class PerfRun {
  PerfRun({
    required this.kind,
    required this.index,
    required this.frameMs,
    this.windowMs = 0,
    this.buildMaxMs = 0,
    this.rasterMaxMs = 0,
    this.detectMs,
    this.decodeMs,
  });

  /// `base`（只播放）或 `detect`（播放 + 识别）。
  final String kind;

  /// 第几轮（同一轮的两次可以配对比较）。
  final int index;

  /// 每帧总耗时（`FrameTiming.totalSpan`，毫秒）。
  final List<double> frameMs;

  /// 统计了多长时间（毫秒），用来算平均帧率。
  final double windowMs;
  final double buildMaxMs;
  final double rasterMaxMs;

  /// 点"识别"到出结果（毫秒）；只播放时为 null。
  final int? detectMs;

  /// 日志里的解码用时（毫秒）。
  final int? decodeMs;

  double get maxMs =>
      frameMs.isEmpty ? 0 : frameMs.reduce((a, b) => a > b ? a : b);
  double get p99Ms => percentile(frameMs, 0.99);
  int get over50 => frameMs.where((t) => t > 50).length;
  int get over100 => frameMs.where((t) => t > 100).length;

  /// 超过 50 / 100ms 的帧占总帧数的百分比。两种情况统计的时长不同，只能比占比。
  double get over50Pct => frameMs.isEmpty ? 0 : over50 * 100 / frameMs.length;
  double get over100Pct => frameMs.isEmpty ? 0 : over100 * 100 / frameMs.length;

  /// 平均帧率（帧/秒）。
  double get fps => windowMs <= 0 ? 0 : frameMs.length * 1000 / windowMs;

  Map<String, Object?> toJson() => {
    'kind': kind,
    'index': index,
    'frames': frameMs.length,
    'windowMs': windowMs.round(),
    'fps': _r(fps),
    'maxMs': _r(maxMs),
    'p99Ms': _r(p99Ms),
    'over50': over50,
    'over100': over100,
    'over50Pct': _r(over50Pct),
    'over100Pct': _r(over100Pct),
    'buildMaxMs': _r(buildMaxMs),
    'rasterMaxMs': _r(rasterMaxMs),
    'detectMs': detectMs,
    'decodeMs': decodeMs,
  };

  String line() =>
      '$kind#$index frames=${frameMs.length} fps=${_f(fps)} max=${_f(maxMs)} '
      'p99=${_f(p99Ms)} >50=$over50(${_f(over50Pct)}%) '
      '>100=$over100(${_f(over100Pct)}%) build=${_f(buildMaxMs)} '
      'raster=${_f(rasterMaxMs)}'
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

double _max(List<num> xs) => xs.isEmpty
    ? 0
    : xs.map((e) => e.toDouble()).reduce((a, b) => a > b ? a : b);
double _min(List<num> xs) => xs.isEmpty
    ? 0
    : xs.map((e) => e.toDouble()).reduce((a, b) => a < b ? a : b);

double _r(double v) => (v * 10).round() / 10;
String _f(double v) {
  final r = _r(v);
  return r.toStringAsFixed(r == r.roundToDouble() ? 0 : 1);
}

/// 带正负号，先按显示精度取整（不会出现"−0"）。
String _signed(double v) {
  final x = _r(v);
  final sign = x > 0
      ? '+'
      : x < 0
      ? '−'
      : '';
  return '$sign${_f(x.abs())}';
}

/// 每轮配对的差（同一轮"播放 + 识别"减"只播放"）。
/// 范围跨过或碰到 0（有的轮更好、有的轮更差或一样）时写明"看不出差别"；
/// [higherIsBetter]：帧率这种越大越好的指标，差为负才是更差。
String pairedDiff(
  List<PerfRun> runs,
  num Function(PerfRun) pick,
  String unit, {
  bool higherIsBetter = false,
}) {
  final base = {
    for (final r in runs)
      if (r.kind == 'base') r.index: r,
  };
  final diffs = [
    for (final r in runs)
      if (r.kind == 'detect' && base.containsKey(r.index))
        pick(r) - pick(base[r.index]!),
  ];
  if (diffs.isEmpty) return '—';
  final lo = _r(_min(diffs)), hi = _r(_max(diffs));
  final String verdict;
  if (lo > 0) {
    verdict = higherIsBetter ? '，每轮都更好' : '，每轮都更差';
  } else if (hi < 0) {
    verdict = higherIsBetter ? '，每轮都更差' : '，每轮都更好';
  } else if (lo == 0 && hi == 0) {
    verdict = '，每轮都一样';
  } else {
    verdict = '，看不出差别';
  }
  return '${_signed(median(diffs))} $unit（范围 ${_signed(lo)}～${_signed(hi)}，'
      '${diffs.length} 轮$verdict）';
}

/// 汇总表（Markdown）：每项给中位数和最大值（帧率给中位数和最小值），
/// "差（中位数）"是两种情况中位数之差，"每轮配对的差"是同一轮两次相减再取中位数和范围。
String summaryTable(List<PerfRun> runs) {
  final base = runs.where((r) => r.kind == 'base').toList();
  final det = runs.where((r) => r.kind == 'detect').toList();
  final rows = <(String, num Function(PerfRun), String, bool)>[
    // （名称、取值、单位、越小越好 → 给最大值；否则给最小值）
    ('最慢一帧', (r) => r.maxMs, 'ms', true),
    ('p99 帧', (r) => r.p99Ms, 'ms', true),
    ('超过 50ms 的帧占比', (r) => r.over50Pct, '%', true),
    ('超过 100ms 的帧占比', (r) => r.over100Pct, '%', true),
    ('平均帧率', (r) => r.fps, '帧/秒', false),
  ];
  String cell(List<num> xs, String unit, bool worstIsMax) => xs.isEmpty
      ? '—'
      : '${_f(median(xs))} / ${_f(worstIsMax ? _max(xs) : _min(xs))} $unit';
  final b = StringBuffer()
    ..writeln(
      '| 指标 | 只播放（${base.length} 次）中位数 / 最差 '
      '| 播放 + 识别（${det.length} 次）中位数 / 最差 | 差（中位数） '
      '| 每轮配对的差 |',
    )
    ..writeln('|---|---|---|---|---|');
  for (final (name, pick, unit, worstIsMax) in rows) {
    final bx = [for (final r in base) pick(r)];
    final dx = [for (final r in det) pick(r)];
    final diff = bx.isEmpty || dx.isEmpty
        ? '—'
        : '${_signed(median(dx) - median(bx))} $unit';
    b.writeln(
      '| $name | ${cell(bx, unit, worstIsMax)} | ${cell(dx, unit, worstIsMax)} '
      '| $diff | ${pairedDiff(runs, pick, unit, higherIsBetter: !worstIsMax)} |',
    );
  }
  b.writeln(
    '| 统计的帧数 | ${base.isEmpty ? '—' : _f(median([for (final r in base) r.frameMs.length]))} '
    '| ${det.isEmpty ? '—' : _f(median([for (final r in det) r.frameMs.length]))} | — | — |',
  );
  final dm = [
    for (final r in det)
      if (r.detectMs != null) r.detectMs! / 1000,
  ];
  final cm = [
    for (final r in det)
      if (r.decodeMs != null) r.decodeMs! / 1000,
  ];
  String secs(List<double> xs) => xs.isEmpty
      ? '—'
      : '${median(xs).toStringAsFixed(1)} / ${_max(xs).toStringAsFixed(1)} 秒';
  b.writeln('| 点"识别"到出结果 | — | ${secs(dm)} | — | — |');
  b.writeln('| 其中解码 | — | ${secs(cm)} | — | — |');
  b.writeln();
  b.writeln(
    '"最差"：帧率是最小值，其余是最大值。单数轮先"只播放"、双数轮先"播放 + 识别"，'
    '抵消设备越跑越慢带来的偏差。',
  );
  return b.toString();
}
