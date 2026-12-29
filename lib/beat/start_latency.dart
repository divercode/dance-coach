// OPT-05 3.1：起播延迟补偿。
//
// 每次起播（倒计时结束、休息结束、点播放、分解练习换步）和 AB 直接跳回都量一次
// "从发命令到播放器真正走起来"用了多久，按声音输出方式（外放 / 有线 / 蓝牙）和种类
// （起播 / 跳回）分开记最近 8 次，取中位数作为"本机起播延迟"。

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../test_log.dart';
import 'beat_grid.dart';

/// 起播的种类：从停着开始播（resume），还是播放中直接跳回（seek）。分开记、分开用（E2）。
/// [cont]：播着点暂停、没动过位置，接着播。
enum StartKind { resume, seek, cont }

/// 声音输出方式（E3）。
///
/// 输出方式在各处用一个字符串（"输出键"）表示：`speaker`、`wired`、`bluetooth`，蓝牙知道设备名时是
/// `bluetooth:设备名`（OPT-08 2.4，蓝牙的提前量、起播延迟按设备分开记）。
abstract final class AudioOutput {
  static const speaker = 'speaker';
  static const wired = 'wired';
  static const bluetooth = 'bluetooth';

  static const all = [speaker, wired, bluetooth];

  /// 输出键：蓝牙带上设备名（去掉冒号和首尾空白），别的只有种类。
  static String key(String kind, [String? device]) {
    final d = (device ?? '').replaceAll(':', ' ').trim();
    return kind == bluetooth && d.isNotEmpty ? '$bluetooth:$d' : kind;
  }

  /// 输出键里的种类（speaker / wired / bluetooth）。
  static String kindOf(String output) {
    final i = output.indexOf(':');
    return i < 0 ? output : output.substring(0, i);
  }

  /// 输出键里的蓝牙设备名，没有时为 null。
  static String? deviceOf(String output) {
    final i = output.indexOf(':');
    return i < 0 ? null : output.substring(i + 1);
  }

  static bool isBluetooth(String output) => kindOf(output) == bluetooth;

  /// 界面上显示的名字：蓝牙知道设备名时显示设备名，例如"AirPods"（OPT-08 2.4）。
  static String label(String output) => switch (kindOf(output)) {
    wired => '有线耳机',
    bluetooth => deviceOf(output) ?? '蓝牙',
    _ => '外放',
  };
}

/// 原生端报的一个声音设备（OPT-08 2.3）。[kind] 是 bluetooth（A2DP / BLE）、sco（通话蓝牙）、
/// wired（有线 / USB）、speaker 或 other。
class OutputDevice {
  const OutputDevice(this.kind, [this.name = '']);
  final String kind;
  final String name;

  @override
  String toString() => name.isEmpty ? kind : '$kind($name)';
}

/// 从设备列表判断声音从哪里出，返回输出键（OPT-08 2.3，纯函数，有单元测试）：
/// 有线 / USB 优先，其次蓝牙媒体设备（A2DP / BLE），都没有算外放。通话用的 SCO 不算蓝牙。
String classifyOutput(List<OutputDevice> devices) {
  if (devices.any((d) => d.kind == AudioOutput.wired)) return AudioOutput.wired;
  for (final d in devices) {
    if (d.kind == AudioOutput.bluetooth) {
      return AudioOutput.key(AudioOutput.bluetooth, d.name);
    }
  }
  return AudioOutput.speaker;
}

/// 原生端 audioOutput / audioOutputChanged 的结果转成输出键。旧版原生端直接给种类字符串。
String? parseOutput(Object? raw) {
  if (raw is String) return AudioOutput.all.contains(raw) ? raw : null;
  if (raw is! Map) return null;
  final list = raw['devices'];
  if (list is! List) return null;
  return classifyOutput([
    for (final d in list)
      if (d is Map && d['kind'] is String)
        OutputDevice(d['kind'] as String, (d['name'] as String?) ?? ''),
  ]);
}

/// 系统输出延迟按顺序取（OPT-08 2.5）：AudioTrack 时间戳推算的 → 隐藏接口反射的 → null
/// （调用方用 200ms）。旧版原生端直接给一个数（反射的）。
int? pickSystemLatency(Object? raw) {
  int? ok(Object? v) => v is num && v > 0 ? v.round() : null;
  if (raw is Map) return ok(raw['track']) ?? ok(raw['hidden']);
  return ok(raw);
}

/// 起播延迟的估计。纯逻辑，有单元测试。
///
/// 样本按键记最近 [window] 次，取中位数：
/// - 起播（resume）按输出方式记：`speaker:resume3`；
/// - 跳回（seek）按输出方式记一份全局的 `speaker:seek3`，另外按视频、按"视频 + A 点"各记一份
///   （BUG-03 2.2：跳回延迟取决于 A 点离前一个关键帧多远，每一段都不一样）：
///   `speaker:seek3@v:<视频>`、`speaker:seek3@s:<视频>#<A 点按 0.25 秒取整>`。
///
/// 键里的 `3` 是量法的编号（BUG-09 2.4）：之前的样本是在播放器刚走起来、报的位置还偏前时量的，
/// 都偏小，升级后不再用（[StartLatencyModel.fromJson] 读的时候丢掉）。
class StartLatencyModel {
  StartLatencyModel([Map<String, List<int>>? samples])
    : _samples = {
        for (final e in (samples ?? const <String, List<int>>{}).entries)
          e.key: List.of(e.value),
      };

  /// 取最近几次的中位数。
  static const int window = 8;

  /// 还没有实测值时用的默认值（毫秒）。
  static const int defaultMs = 100;

  /// 单次实测的绝对上限（毫秒）：再长就当播放器卡住了，不算跳回延迟（BUG-03 2.1）。
  /// 原来 400ms 一刀切，跳回总是超过 400ms 的视频、手机永远学不会。偶发的慢解码改用
  /// "和这一段已有的样本比差得太多"排除（[record]）。
  static const int maxMs = 2000;

  /// 和已有样本的中位数差多少算"差得太多"：至少 [outlierMinMs]，或中位数的一半。
  static const int outlierMinMs = 100;

  /// 按段、按视频记的键最多留多少个（旧的先删，BUG-03 2.2）。
  static const int maxSegments = 100;
  static const int maxVideos = 30;

  final Map<String, List<int>> _samples;

  /// 每个键上一次被当成离群、没记下的值。下一次又是差不多的值，说明情况真的变了（AC-4）。
  final Map<String, int> _suspect = {};

  /// 量法编号（BUG-09 2.4）。BUG-08 2.3 把起播的键换成过 `resume2`（以前的起播样本混着跳转、
  /// 解码的时间）；BUG-09 改成走起来 0.2～1 秒再量，起播、跳回的旧样本都偏小，再换一次。
  static const String version = '3';

  static String _key(String output, StartKind kind) =>
      '$output:${kind.name}$version';

  /// 停着跳到这一段起点时，从发跳转命令到跳好用了多久（BUG-08 2.4）。这一段还没有真正的
  /// 跳回样本时，拿它当第一次跳回的估计。
  static String _probeKey(String output, String segment) =>
      '$output:probe@s:$segment';
  static String _videoKey(String output, String video) =>
      '$output:seek$version@v:$video';
  static String _segmentKey(String output, String segment) =>
      '$output:seek$version@s:$segment';

  /// 现在这套量法的键（[fromJson] 只留这些）。
  static final RegExp _current = RegExp(
    ':(resume$version|cont$version|seek$version|seek$version@[vs]:.+|probe@s:.+)\$',
  );

  /// 一段的标识：视频 + A 点按 0.25 秒取整（A 点微调几十毫秒不算新的一段；跨过取整边界时，
  /// 估计值先找相邻一格的样本，见 [_segmentMedian]）。
  static String segmentOf(String video, Duration a) =>
      '$video#${(a.inMilliseconds / 250).round()}';

  /// 视频的短标识（路径的 FNV-1a 哈希），存进键里不会太长。
  static String videoId(String path) {
    var h = 0x811c9dc5;
    for (final c in path.codeUnits) {
      h ^= c;
      h = (h * 0x01000193) & 0xffffffff;
    }
    return h.toRadixString(16).padLeft(8, '0');
  }

  /// 这种输出方式、这种起播已有的样本（旧的在前）。跳回给了 [segment] / [video] 时是那一段 /
  /// 那个视频的。
  List<int> samples(
    String output,
    StartKind kind, {
    String? video,
    String? segment,
  }) {
    final key = kind == StartKind.seek && segment != null
        ? _segmentKey(output, segment)
        : kind == StartKind.seek && video != null
        ? _videoKey(output, video)
        : _key(output, kind);
    return List.unmodifiable(_samples[key] ?? const <int>[]);
  }

  int count(String output, StartKind kind, {String? video, String? segment}) =>
      samples(output, kind, video: video, segment: segment).length;

  static int? _median(List<int>? s) {
    if (s == null || s.isEmpty) return null;
    final sorted = List.of(s)..sort();
    final n = sorted.length;
    final m = n.isOdd
        ? sorted[n ~/ 2].toDouble()
        : (sorted[n ~/ 2 - 1] + sorted[n ~/ 2]) / 2;
    return m.round().clamp(-maxMs, maxMs);
  }

  /// 估计值（毫秒），有实测值时取中位数（不满 8 次也行，E4）。
  ///
  /// 跳回依次用：这一段的 → 这一段停着跳到起点量的 + 起播的估计（BUG-08 2.4、BUG-09 2.3：停着
  /// 量的只到"跳好"，跳好以后还要一会儿才出声）→ 这个视频其他段的 →
  /// 这种输出方式全部的（BUG-03 2.2）→ 默认值。不再借用起播的（BUG-08 改掉 FEAT-05 3.2：先跳好
  /// 再开始以后，起播只剩约 10ms，和跳回差得更远）。起播：这种输出方式的 → 默认值。
  int estimateMs(
    String output,
    StartKind kind, {
    String? video,
    String? segment,
  }) {
    if (kind == StartKind.seek) {
      return (segment != null ? _segmentMedian(output, segment) : null) ??
          (segment != null ? _probeEstimate(output, segment) : null) ??
          (video != null
              ? _median(_samples[_videoKey(output, video)])
              : null) ??
          _median(_samples[_key(output, StartKind.seek)]) ??
          defaultMs;
    }
    return _median(_samples[_key(output, kind)]) ??
        (kind == StartKind.cont ? 0 : defaultMs);
  }

  int? _probeEstimate(String output, String segment) {
    final probe = _median(_samples[_probeKey(output, segment)]);
    if (probe == null) return null;
    return (probe + estimateMs(output, StartKind.resume)).clamp(0, maxMs);
  }

  /// 这一段的中位数；这一段没有样本时用相邻一格（A 点差 0.25 秒左右，取整跨过边界的微调）的。
  int? _segmentMedian(String output, String segment) {
    final own = _median(_samples[_segmentKey(output, segment)]);
    if (own != null) return own;
    final i = segment.lastIndexOf('#');
    final bucket = i < 0 ? null : int.tryParse(segment.substring(i + 1));
    if (bucket == null) return null;
    final video = segment.substring(0, i);
    for (final b in [bucket - 1, bucket + 1]) {
      final m = _median(_samples[_segmentKey(output, '$video#$b')]);
      if (m != null) return m;
    }
    return null;
  }

  /// 记一次实测。负数（测量误差）当作 0；超过 [maxMs] 的不计入。跳回同时记进这一段、这个视频、
  /// 全局三份。返回这一段（没给段时是全局）有没有记下。
  ///
  /// 离群（BUG-03 2.1）：某一份已经有 3 个以上样本、这次和中位数差得太多（[outlierMinMs] 或
  /// 中位数的一半）时先不记；下一次又差不多是这个值（情况真的变了，例如切换清晰度），就把这
  /// 一份换成这两次（AC-4）。只有一两个样本时先相信新值。
  bool record(
    String output,
    StartKind kind,
    int ms, {
    String? video,
    String? segment,
  }) {
    if (ms > maxMs) return false;
    final v = ms < 0 && kind != StartKind.cont ? 0 : ms;
    var ok = _add(_key(output, kind), v);
    if (kind == StartKind.seek) {
      if (video != null) {
        _add(_videoKey(output, video), v);
        _trim('$output:seek$version@v:', maxVideos);
      }
      if (segment != null) {
        ok = _add(_segmentKey(output, segment), v);
        _trim('$output:seek$version@s:', maxSegments);
      }
    }
    return ok;
  }

  /// 记一次"停着跳到这一段起点、到跳好"用的时间（BUG-08 2.4）。
  bool recordProbe(String output, int ms, {required String segment}) {
    if (ms > maxMs) return false;
    final ok = _add(_probeKey(output, segment), ms < 0 ? 0 : ms);
    _trim('$output:probe@s:', maxSegments);
    return ok;
  }

  /// 这一段已经有跳回的估计：真正的跳回样本（含相邻一格），或者停着量过（BUG-08 2.4）。
  bool hasSegmentSeek(String output, String segment) =>
      _segmentMedian(output, segment) != null ||
      _median(_samples[_probeKey(output, segment)]) != null;

  /// 这一段停着跳到起点量过的（测试、日志用）。
  List<int> probes(String output, String segment) =>
      List.unmodifiable(_samples[_probeKey(output, segment)] ?? const <int>[]);

  bool _add(String key, int v) {
    final list = _samples.remove(key) ?? <int>[];
    _samples[key] = list; // 放到最后：最近用过的
    final med = list.length >= 3 ? _median(list)! : null;
    if (med != null) {
      final tol = (med ~/ 2) > outlierMinMs ? med ~/ 2 : outlierMinMs;
      if ((v - med).abs() > tol) {
        final s = _suspect[key];
        final sTol = s == null
            ? 0
            : ((s ~/ 4) > outlierMinMs ? s ~/ 4 : outlierMinMs);
        if (s != null && (v - s).abs() <= sTol) {
          _suspect.remove(key);
          list
            ..clear()
            ..addAll([s, v]);
          return true;
        }
        _suspect[key] = v;
        return false;
      }
    }
    _suspect.remove(key);
    list.add(v);
    while (list.length > window) {
      list.removeAt(0);
    }
    return true;
  }

  /// 前缀是 [prefix] 的键超过 [max] 个时删最旧的。
  void _trim(String prefix, int max) {
    final keys = [
      for (final k in _samples.keys)
        if (k.startsWith(prefix)) k,
    ];
    for (var i = 0; i < keys.length - max; i++) {
      _samples.remove(keys[i]);
      _suspect.remove(keys[i]);
    }
  }

  Map<String, Object?> toJson() => {
    for (final e in _samples.entries) e.key: List.of(e.value),
  };

  /// 旧版本存的照样能读，但只留现在这套量法的键（BUG-09 2.4）：旧的起播、跳回样本
  /// （`resume`、`resume2`、`seek`、`seek@v:`、`seek@s:`）都丢掉；停着量的 `probe@s:` 还用。
  factory StartLatencyModel.fromJson(Object? json) {
    final out = <String, List<int>>{};
    if (json is Map) {
      for (final e in json.entries) {
        final v = e.value;
        if (e.key is! String || v is! List) continue;
        if (!_current.hasMatch(e.key as String)) continue;
        final list = [
          for (final x in v)
            if (x is num &&
                (x >= 0 || (e.key as String).endsWith(':cont$version')) &&
                x <= maxMs)
              x.toInt(),
        ];
        if (list.length > window) list.removeRange(0, list.length - window);
        out[e.key as String] = list;
      }
    }
    return StartLatencyModel(out);
  }
}

/// 全 App 共用的起播延迟记录：当前输出方式、估计值、保存、日志。
class StartLatencyTracker extends ChangeNotifier {
  StartLatencyTracker({
    StartLatencyModel? model,
    this.save,
    MethodChannel? channel,
  }) : _model = model ?? StartLatencyModel(),
       _ch = channel ?? const MethodChannel('dance_coach/native');

  /// 界面用的那一个。
  static final StartLatencyTracker instance = StartLatencyTracker();

  StartLatencyModel _model;
  StartLatencyModel get model => _model;

  /// 记了新样本后保存（按设备全局）。
  void Function(StartLatencyModel model)? save;

  final MethodChannel _ch;

  String _output = AudioOutput.speaker;
  String get output => _output;

  void load(StartLatencyModel model) {
    _model = model;
    notifyListeners();
  }

  /// 系统报的蓝牙输出延迟（毫秒，OPT-07 3.2），蓝牙没校准过时作声音提前量的默认值。
  /// 不在蓝牙上、或系统报不出来时为 null（那时用 200ms）。
  int? _bluetoothDefaultMs;
  int? get bluetoothDefaultMs => _bluetoothDefaultMs;

  /// 问原生端现在声音从哪里出。查不到时保持原来的。
  Future<void> refreshOutput() async {
    try {
      await setOutput(await _ch.invokeMethod<Object?>('audioOutput'));
    } catch (_) {}
  }

  /// 测试记录里上次写的"系统报的蓝牙延迟"（OPT-13）。
  (int?,)? _loggedSystemLatency;

  /// 输出方式变了（原生端插拔耳机、连上蓝牙时也会推过来，OPT-07 3.2）。[raw] 是输出键，
  /// 或原生端给的设备列表（OPT-08 2.3，用 [parseOutput] 判断）。
  /// 在蓝牙上时顺便问一下系统报的输出延迟（OPT-08 2.5 的顺序）。
  Future<void> setOutput(Object? raw) async {
    final o = raw is String && AudioOutput.all.contains(AudioOutput.kindOf(raw))
        ? raw
        : parseOutput(raw);
    if (o == null) return;
    if (o != _output) {
      debugPrint('audio output $_output -> $o ($raw)');
      // 测试记录只写种类：输出键里带着蓝牙设备（OPT-13 2.3）。
      TestLog.instance.add(
        TestLog.sound,
        '输出 ${AudioOutput.kindOf(_output)} → ${AudioOutput.kindOf(o)}',
      );
      _output = o;
      notifyListeners();
    }
    if (AudioOutput.isBluetooth(o)) {
      int? v;
      try {
        final r = await _ch.invokeMethod<Object?>('outputLatency');
        v = pickSystemLatency(r);
        debugPrint('system output latency $r -> ${v ?? '默认'}');
        // 和上次写的差不到 20ms 就不写（每次开始、暂停都会问一次，兼容发声 + 蓝牙时每次差
        // 1 毫秒，产品经理验收 259ea48、2477ae9）。
        final last = _loggedSystemLatency;
        final same = last == null
            ? false
            : (last.$1 == null && v == null) ||
                  (last.$1 != null && v != null && (last.$1! - v).abs() < 20);
        if (!same) {
          _loggedSystemLatency = (v,);
          TestLog.instance.add(
            TestLog.sound,
            '系统报的蓝牙延迟 ${v == null ? '没有' : '${v}ms'}',
          );
        }
      } catch (_) {}
      if (v != _bluetoothDefaultMs) {
        _bluetoothDefaultMs = v;
        notifyListeners();
      }
    }
  }

  @visibleForTesting
  set output(String o) {
    _output = o;
    notifyListeners();
  }

  @visibleForTesting
  set bluetoothDefaultMs(int? ms) {
    _bluetoothDefaultMs = ms;
    notifyListeners();
  }

  /// 当前输出方式下 [engine] 的声音提前量（OPT-07 3.2）。
  int leadFor(MetronomeSettings s, String? engine) => s.leadMsFor(
    engine,
    output: _output,
    bluetoothDefaultMs: _bluetoothDefaultMs,
  );

  /// 正在播的视频（BUG-03 2.2：跳回延迟按"视频 + A 点"记）。界面打开视频时设。
  String? _video;
  set video(String? path) =>
      _video = path == null ? null : StartLatencyModel.videoId(path);

  String? _segment(Duration? a) => _video == null || a == null
      ? null
      : StartLatencyModel.segmentOf(_video!, a);

  /// 估计值。跳回给了 [a]（这一段的 A 点）时按这一段、这个视频、全局的顺序取（BUG-03 2.2）。
  Duration estimate(StartKind kind, {Duration? a}) => Duration(
    milliseconds: _model.estimateMs(
      _output,
      kind,
      video: _video,
      segment: _segment(a),
    ),
  );

  int count(StartKind kind) => _model.count(_output, kind);

  /// 估计已经有 3 个以上样本（跳回按这一段 [a] 的）：离群的单次不会改动它（BUG-09）。
  bool settled(StartKind kind, {Duration? a}) =>
      _model.count(
        _output,
        kind,
        video: kind == StartKind.seek ? _video : null,
        segment: kind == StartKind.seek ? _segment(a) : null,
      ) >=
      3;

  /// 这一段（起点 [a]）还没有跳回的估计，值得趁倒计时真的跳一次来量（BUG-08 2.4）。
  bool needsSeekProbe(Duration a) {
    final seg = _segment(a);
    return seg != null && !_model.hasSegmentSeek(_output, seg);
  }

  /// 记一次"停着跳到这一段起点、到跳好"用的时间（BUG-08 2.4），写一行日志。没有视频时不记。
  void recordProbe(Duration took, {required Duration a, double? speed}) {
    final seg = _segment(a);
    if (seg == null) return;
    final ms = (took.inMicroseconds / 1000).round();
    final ok = _model.recordProbe(_output, ms, segment: seg);
    debugPrint(
      'start latency probe seek-ready=${ms}ms segment=$seg'
      '${ok ? '' : ' (不计入)'}',
    );
    TestLog.instance.add(
      TestLog.latency,
      '练习 probe${speed == null ? '' : ' speed=${speed.toStringAsFixed(2)}'}'
      ' seek-ready=${ms}ms output=${AudioOutput.kindOf(_output)}'
      '${ok ? '' : ' (不计入)'}',
    );
    save?.call(_model);
    if (ok) notifyListeners();
  }

  /// 记一次实测，写一行日志：`start latency kind=… measured=…ms estimate=…ms`。
  /// estimate 是这次起播用的估计值，next 是记上这次之后的估计值；跳回还写上属于哪一段
  /// （BUG-03 AC-7，真机上收集分布用）。
  /// [speed]：当时的速度，只写进测试记录（OPT-13：跳回的延迟 1× 和 0.55× 差得多，要看真机的
  /// 数字再决定分不分开记，先只记）。
  void record(StartKind kind, Duration measured, {Duration? a, double? speed}) {
    final seg = kind == StartKind.seek ? _segment(a) : null;
    int est() => _model.estimateMs(_output, kind, video: _video, segment: seg);
    final used = est();
    final ms = (measured.inMicroseconds / 1000).round();
    final ok = _model.record(_output, kind, ms, video: _video, segment: seg);
    debugPrint(
      'start latency kind=${kind.name} measured=${ms}ms '
      'estimate=${used}ms next=${est()}ms '
      'output=$_output n=${_model.count(_output, kind, segment: seg)}'
      '${seg == null ? '' : ' segment=$seg'}'
      '${ok
          ? ''
          : ms > StartLatencyModel.maxMs
          ? ' (超过 ${StartLatencyModel.maxMs}ms，不计入)'
          : ' (和这一段差得太多，先不计入)'}',
    );
    TestLog.instance.add(
      TestLog.latency,
      '练习 kind=${kind.name}'
      '${speed == null ? '' : ' speed=${speed.toStringAsFixed(2)}'}'
      ' measured=${ms}ms estimate=${used}ms '
      'next=${est()}ms output=${AudioOutput.kindOf(_output)}'
      '${ok ? '' : ' (不计入)'}',
    );
    save?.call(_model);
    if (ok) notifyListeners();
  }
}
