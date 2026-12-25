// OPT-05 3.1：起播延迟补偿。
//
// 每次起播（倒计时结束、休息结束、点播放、分解练习换步）和 AB 直接跳回都量一次
// "从发命令到播放器真正走起来"用了多久，按声音输出方式（外放 / 有线 / 蓝牙）和种类
// （起播 / 跳回）分开记最近 8 次，取中位数作为"本机起播延迟"。

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'beat_grid.dart';

/// 起播的种类：从停着开始播（resume），还是播放中直接跳回（seek）。分开记、分开用（E2）。
enum StartKind { resume, seek }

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

  /// 估计值和单次实测的上限（毫秒）。单次超过它的不计入（E5，偶发的慢解码）。
  /// 原来是 400ms：跳转要 500ms 的慢手机，实测全被丢掉、估计值卡在 400，跳转命令晚发 100ms，
  /// 每遍的"一"比视频早 100ms（OPT-08 Y3）。放宽到 800ms（确认走起来的超时是 1 秒）。
  static const int maxMs = 800;

  final Map<String, List<int>> _samples;

  static String _key(String output, StartKind kind) => '$output:${kind.name}';

  /// 这种输出方式、这种起播已有的样本（旧的在前）。
  List<int> samples(String output, StartKind kind) =>
      List.unmodifiable(_samples[_key(output, kind)] ?? const <int>[]);

  int count(String output, StartKind kind) => samples(output, kind).length;

  /// 估计值（毫秒）：有实测值时按已有样本（不满 8 次也行）取中位数，没有时用默认值（E4）。
  ///
  /// 跳回还没有样本、同一输出方式的起播已有样本时，用起播的估计值作种子（FEAT-05 3.2）：
  /// 两者都是"发命令到走起来"，比固定的 100ms 接近。两者都没有才用默认值。
  int estimateMs(String output, StartKind kind) {
    final s = samples(output, kind);
    if (s.isEmpty) {
      if (kind == StartKind.seek && count(output, StartKind.resume) > 0) {
        return estimateMs(output, StartKind.resume);
      }
      return defaultMs;
    }
    final sorted = List.of(s)..sort();
    final n = sorted.length;
    final m = n.isOdd
        ? sorted[n ~/ 2].toDouble()
        : (sorted[n ~/ 2 - 1] + sorted[n ~/ 2]) / 2;
    return m.round().clamp(0, maxMs);
  }

  /// 记一次实测。超过 [maxMs] 的不计入，返回 false；负数（测量误差）当作 0。
  bool record(String output, StartKind kind, int ms) {
    if (ms > maxMs) return false;
    final list = _samples.putIfAbsent(_key(output, kind), () => []);
    list.add(ms < 0 ? 0 : ms);
    while (list.length > window) {
      list.removeAt(0);
    }
    return true;
  }

  Map<String, Object?> toJson() => {
    for (final e in _samples.entries) e.key: List.of(e.value),
  };

  factory StartLatencyModel.fromJson(Object? json) {
    final out = <String, List<int>>{};
    if (json is Map) {
      for (final e in json.entries) {
        final v = e.value;
        if (e.key is! String || v is! List) continue;
        final list = [
          for (final x in v)
            if (x is num && x >= 0 && x <= maxMs) x.toInt(),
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
      _output = o;
      notifyListeners();
    }
    if (AudioOutput.isBluetooth(o)) {
      int? v;
      try {
        final r = await _ch.invokeMethod<Object?>('outputLatency');
        v = pickSystemLatency(r);
        debugPrint('system output latency $r -> ${v ?? '默认'}');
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

  Duration estimate(StartKind kind) =>
      Duration(milliseconds: _model.estimateMs(_output, kind));

  int count(StartKind kind) => _model.count(_output, kind);

  /// 记一次实测，写一行日志：`start latency kind=… measured=…ms estimate=…ms`。
  /// estimate 是这次起播用的估计值，next 是记上这次之后的估计值。
  void record(StartKind kind, Duration measured) {
    final used = _model.estimateMs(_output, kind);
    final ms = measured.inMicroseconds / 1000;
    final ok = _model.record(_output, kind, ms.round());
    debugPrint(
      'start latency kind=${kind.name} measured=${ms.round()}ms '
      'estimate=${used}ms next=${_model.estimateMs(_output, kind)}ms '
      'output=$_output n=${_model.count(_output, kind)}'
      '${ok ? '' : ' (超过 ${StartLatencyModel.maxMs}ms，不计入)'}',
    );
    if (!ok) return;
    save?.call(_model);
    notifyListeners();
  }
}
