// 节拍网格（FEAT-01）：BPM + 起拍点 + 每组拍数，定出视频里每一拍的位置。
// 这里只有纯计算，不依赖播放器和界面，方便测试。

import 'dart:math' as math;

const double kMinBpm = 40;
const double kMaxBpm = 240;

/// 视频里某一拍的信息。
class BeatInfo {
  const BeatInfo({
    required this.index,
    required this.number,
    required this.bar,
    required this.time,
  });

  /// 从起拍点开始数的第几拍，起拍点那一拍是 0，之前的是负数。
  final int index;

  /// 组内拍号，1 到每组拍数。
  final int number;

  /// 第几个八拍（或四拍），起拍点所在的一组是 1；起拍点之前是 0 或负数。
  final int bar;

  /// 这一拍在视频里的位置（原视频时间）。
  final Duration time;

  @override
  String toString() => 'BeatInfo(#$index, $bar-$number @ $time)';
}

class BeatGrid {
  const BeatGrid({
    required this.bpm,
    this.downbeat = Duration.zero,
    this.beatsPerBar = 8,
  });

  /// 每分钟拍数，按原速计算。
  final double bpm;

  /// 某一个"1"在视频里的位置。
  final Duration downbeat;

  /// 每组几拍：8（八拍）或 4。
  final int beatsPerBar;

  /// 一拍有多长（原视频时间，微秒）。
  double get beatMicros => 60e6 / bpm;

  Duration get beatLength => Duration(microseconds: beatMicros.round());

  /// [position] 处是第几拍（带小数），起拍点为 0。
  double beatIndexAt(Duration position) =>
      (position - downbeat).inMicroseconds / beatMicros;

  /// 第 [index] 拍的位置。
  Duration beatTime(int index) =>
      downbeat + Duration(microseconds: (index * beatMicros).round());

  BeatInfo beat(int index) {
    final n = beatsPerBar;
    return BeatInfo(
      index: index,
      number: ((index % n) + n) % n + 1,
      bar: (index / n).floor() + 1,
      time: beatTime(index),
    );
  }

  /// [position] 所在的那一拍（不晚于 position 的最后一拍）。
  /// 拍子位置换算成微秒有舍入，正好停在拍子上时算出来可能是 39.9999…，加一点余量（FEAT-03）。
  BeatInfo at(Duration position) =>
      beat((beatIndexAt(position) + 1e-4).floor());

  /// 只用来显示拍号：放宽 1 毫秒。A 存成整毫秒，停在"1"上时可能比它早不到 1 毫秒，
  /// 照 [at] 算会写成前一拍的"8"（BUG-06）。
  BeatInfo shownAt(Duration position) =>
      at(position + const Duration(milliseconds: 1));

  /// 离 [position] 最近的一拍。
  BeatInfo nearest(Duration position) => beat(beatIndexAt(position).round());

  /// [from]（含）到 [to]（不含）之间的所有拍子。
  List<BeatInfo> beatsBetween(Duration from, Duration to) {
    final first = beatIndexAt(from).ceil();
    final out = <BeatInfo>[];
    for (var i = first; beatTime(i) < to; i++) {
      final b = beat(i);
      if (b.time >= from) out.add(b);
    }
    return out;
  }

  /// "这里是 1"：离 [position] 最近的那一拍作为"1"，拍子位置不变。
  BeatGrid downbeatAt(Duration position) =>
      copyWith(downbeat: nearest(position).time);

  /// 整体把"1"往后（正数）或往前（负数）挪几拍，拍子位置不变。
  BeatGrid shiftOne(int beats) => copyWith(downbeat: beatTime(beats));

  /// 拍子位置整体平移。
  BeatGrid nudge(Duration delta) => copyWith(downbeat: downbeat + delta);

  /// 改 BPM，保持起拍点不动。超出 40～240 时返回 null。
  BeatGrid? withBpm(double value) {
    final v = (value * 10).round() / 10;
    if (v < kMinBpm || v > kMaxBpm) return null;
    return copyWith(bpm: v);
  }

  BeatGrid copyWith({double? bpm, Duration? downbeat, int? beatsPerBar}) =>
      BeatGrid(
        bpm: bpm ?? this.bpm,
        downbeat: downbeat ?? this.downbeat,
        beatsPerBar: beatsPerBar ?? this.beatsPerBar,
      );

  Map<String, Object?> toJson() => {
    'bpm': bpm,
    'downbeatUs': downbeat.inMicroseconds,
    'beatsPerBar': beatsPerBar,
  };

  static BeatGrid? fromJson(Object? j) {
    if (j is! Map) return null;
    final bpm = (j['bpm'] as num?)?.toDouble();
    if (bpm == null || bpm < kMinBpm || bpm > kMaxBpm) return null;
    final per = (j['beatsPerBar'] as num?)?.toInt();
    return BeatGrid(
      bpm: bpm,
      downbeat: Duration(microseconds: (j['downbeatUs'] as num?)?.toInt() ?? 0),
      beatsPerBar: per == 4 ? 4 : 8,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is BeatGrid &&
      other.bpm == bpm &&
      other.downbeat == downbeat &&
      other.beatsPerBar == beatsPerBar;

  @override
  int get hashCode => Object.hash(bpm, downbeat, beatsPerBar);

  @override
  String toString() => 'BeatGrid($bpm BPM, 1 @ $downbeat, /$beatsPerBar)';
}

// ---------------------------------------------------------------- 跟拍拟合

/// 至少敲几下才算。
const int kMinTaps = 8;

sealed class TapFit {
  const TapFit();
}

/// 敲得太少。
class TapFitTooFew extends TapFit {
  const TapFitTooFew(this.count);
  final int count;
}

/// 敲得太乱，算不出稳定的节奏。
class TapFitUnstable extends TapFit {
  const TapFitUnstable();
}

class TapFitOk extends TapFit {
  const TapFitOk({
    required this.grid,
    required this.used,
    required this.dropped,
  });

  /// 以第一下有效敲击那一拍作为"1"。BPM 可能超出 40～240（敲成了半拍/双拍），
  /// 由界面提示用 ×2、÷2 修正。
  final BeatGrid grid;
  final int used;
  final int dropped;

  bool get inRange => grid.bpm >= kMinBpm && grid.bpm <= kMaxBpm;
}

/// 用敲击时的视频位置拟合节拍网格。
///
/// 每下敲击记录的是视频位置，所以不管当时几倍速，得出的都是原速 BPM。
/// 先用相邻间隔的中位数估出一拍多长，按相位给每下敲击分配拍子编号，
/// 再做线性拟合（位置 = 起点 + 编号 × 一拍长）；偏差超过半拍的敲击丢掉后重新拟合。
TapFit fitTaps(List<Duration> taps, {int beatsPerBar = 8}) {
  if (taps.length < kMinTaps) return TapFitTooFew(taps.length);
  final t = [for (final d in taps) d.inMicroseconds / 1e6]..sort();

  final gaps = [
    for (var i = 1; i < t.length; i++)
      if (t[i] - t[i - 1] > 0.05) t[i] - t[i - 1],
  ]..sort();
  if (gaps.length < kMinTaps - 1) return const TapFitUnstable();
  var period = gaps[gaps.length ~/ 2];

  // 用所有敲击的平均相位定起点，不受某一下敲错的影响。
  double phaseOf(double p) {
    var sx = 0.0, sy = 0.0;
    for (final x in t) {
      final a = 2 * math.pi * x / p;
      sx += math.cos(a);
      sy += math.sin(a);
    }
    return math.atan2(sy, sx) / (2 * math.pi) * p;
  }

  var anchor = phaseOf(period);
  var used = <(int, double)>[];
  for (var round = 0; round < 4; round++) {
    // 分配编号；同一拍敲了两下时只留离得近的。
    final byIndex = <int, double>{};
    for (final x in t) {
      final k = ((x - anchor) / period).round();
      final err = (x - anchor - k * period).abs();
      final prev = byIndex[k];
      if (prev == null || err < (prev - anchor - k * period).abs()) {
        byIndex[k] = x;
      }
    }
    final pts = [for (final e in byIndex.entries) (e.key, e.value)];
    if (pts.length < 2) return const TapFitUnstable();

    // 最小二乘：x = a + b·k
    final n = pts.length;
    final mk = pts.fold(0.0, (s, p) => s + p.$1) / n;
    final mx = pts.fold(0.0, (s, p) => s + p.$2) / n;
    var sxy = 0.0, sxx = 0.0;
    for (final p in pts) {
      sxy += (p.$1 - mk) * (p.$2 - mx);
      sxx += (p.$1 - mk) * (p.$1 - mk);
    }
    if (sxx == 0) return const TapFitUnstable();
    final b = sxy / sxx;
    final a = mx - b * mk;
    if (b <= 0) return const TapFitUnstable();

    // 丢掉偏差超过半拍的。
    used = [
      for (final p in pts)
        if ((p.$2 - (a + b * p.$1)).abs() <= b / 2) p,
    ];
    period = b;
    anchor = a;
  }

  if (used.length < kMinTaps) {
    return used.length < taps.length / 2
        ? const TapFitUnstable()
        : TapFitTooFew(used.length);
  }

  // 残差太大，或者丢掉的太多，说明敲得不稳。
  var ss = 0.0;
  for (final p in used) {
    final r = p.$2 - (anchor + period * p.$1);
    ss += r * r;
  }
  final rms = math.sqrt(ss / used.length);
  final dropped = taps.length - used.length;
  if (rms > period * 0.12 || dropped > taps.length * 0.25) {
    return const TapFitUnstable();
  }

  // BPM 保留一位小数，然后按这个 BPM 重新求起点，让拍子位置和敲击对得最好。
  final bpm = (60 / period * 10).round() / 10;
  final p = 60 / bpm;
  final mean = used.fold(0.0, (s, e) => s + (e.$2 - e.$1 * p)) / used.length;
  final firstK = used.map((e) => e.$1).reduce(math.min);
  final downbeat = mean + firstK * p;

  return TapFitOk(
    grid: BeatGrid(
      bpm: bpm,
      downbeat: Duration(microseconds: (downbeat * 1e6).round()),
      beatsPerBar: beatsPerBar,
    ),
    used: used.length,
    dropped: dropped,
  );
}

// ---------------------------------------------------------------- 节拍器

/// 下一拍还有多久该发声（真实时间）。
///
/// [position] 是视频当前位置，[speed] 是播放速度，[soundLead] 是声音提前量
/// （正数表示提前发声，用来抵消手机的声音输出延迟）。
/// 返回下一拍的信息和距离现在的真实时间。
(BeatInfo, Duration) nextBeat(
  BeatGrid grid,
  Duration position,
  double speed, {
  Duration soundLead = Duration.zero,
}) {
  // 提前量是真实时间，换成视频时间要乘以速度。
  final leadVideo = Duration(
    microseconds: (soundLead.inMicroseconds * speed).round(),
  );
  final effective = position + leadVideo;
  final beat = grid.beat(grid.beatIndexAt(effective).floor() + 1);
  final videoGap = beat.time - effective;
  return (
    beat,
    Duration(microseconds: (videoGap.inMicroseconds / speed).round()),
  );
}

/// 重音：只有"1"，或"1"和"5"。
enum AccentMode { oneOnly, oneAndFive }

enum ClickLevel { strong, medium, weak }

/// 节拍器的声音（FEAT-02）：报数（人声念"一"～"八"）或嗒嗒声。
enum MetronomeSound { voice, click }

ClickLevel clickLevelFor(int number, AccentMode mode, int beatsPerBar) {
  if (number == 1) return ClickLevel.strong;
  if (mode == AccentMode.oneAndFive && beatsPerBar == 8 && number == 5) {
    return ClickLevel.medium;
  }
  return ClickLevel.weak;
}

/// 节拍器的全局设置（不按视频保存）。
class MetronomeSettings {
  const MetronomeSettings({
    this.enabled = false,
    this.volume = 1.0,
    this.accent = AccentMode.oneAndFive,
    this.soundLeadMs = 0,
    this.showBeat = true,
    this.musicVolume = 1.0,
    this.compatSound = false,
    this.sound = MetronomeSound.voice,
    this.soundLeadCompatMs,
    this.outputLeads = const {},
    this.promptedOutputs = const {},
    this.calibrated = const {},
  });

  /// 输出方式（OPT-07 3.2），和 `start_latency.dart` 的 `AudioOutput` 一致。
  static const speaker = 'speaker';
  static const wired = 'wired';
  static const bluetooth = 'bluetooth';

  /// 蓝牙没校准过、系统也报不出输出延迟时的默认提前量。
  static const int bluetoothFallbackMs = 200;

  /// 提前量下限；上限外放 / 有线 200ms，蓝牙放宽到 500ms（OPT-07 3.2）。
  static const int minLeadMs = -200;
  static int maxLeadMs(String output) =>
      kindOf(output) == bluetooth ? 500 : 200;

  /// 输出键里的种类：蓝牙按设备记时输出键是 `bluetooth:设备名`（OPT-08 2.4）。
  static String kindOf(String output) {
    final i = output.indexOf(':');
    return i < 0 ? output : output.substring(0, i);
  }

  static String _engineKey(String? engine) =>
      engine == 'track' ? 'track' : 'pool';

  final bool enabled;

  /// 节拍器音量，0～1。默认 1.0（BUG-02：0.7 时轻音容易被音乐盖住）。
  final double volume;
  final AccentMode accent;

  /// 声音提前量（标准方式 SoundPool），−200～200 毫秒，正数提前。
  final int soundLeadMs;

  /// 是否在画面上显示当前拍。
  final bool showBeat;

  /// 节拍器开着时视频（音乐）的音量，0～1。节拍器关着时视频总是原音量。
  final double musicVolume;

  /// 兼容发声：不用系统 SoundPool，改用常驻 AudioTrack 发声。
  final bool compatSound;

  /// 每拍的声音。默认报数，旧版升级的用户也是报数（FEAT-02 3.1）。
  final MetronomeSound sound;

  /// 兼容方式（AudioTrack）的声音提前量（OPT-02 3.4）。两种方式延迟不一样，分别记住；
  /// 没单独调过（null）时沿用 [soundLeadMs]。
  final int? soundLeadCompatMs;

  /// 有线耳机、蓝牙的声音提前量（OPT-07 3.2），键是"发声方式:输出方式"，
  /// 例如 `pool:wired`；蓝牙按设备记，例如 `pool:bluetooth:AirPods`（OPT-08 2.4，旧版不分设备的
  /// `pool:bluetooth` 只在不知道设备名时用，新连上的设备按没校准过算）。
  /// 外放的还在 [soundLeadMs]、[soundLeadCompatMs]（旧数据就是外放的）。
  final Map<String, int> outputLeads;

  /// 已经提示过"自动校准一次"的输出键（每种输出方式、每个蓝牙设备只提示一次，FEAT-05 2.4、
  /// OPT-08 2.4；OPT-07 时只有蓝牙）。蓝牙知道设备名时是 `bluetooth:设备名`。
  final Set<String> promptedOutputs;

  /// 已经提示过蓝牙校准（OPT-07 3.2）。
  bool get btPromptShown => promptedOutputs.contains(bluetooth);

  /// 校准过（自动、听两声对齐、设置里 ±10 调过）的"发声方式:输出方式"（FEAT-05 2.4）。
  final Set<String> calibrated;

  /// [engine] 在 [output] 下校准过。旧数据：外放的提前量不是默认 0、有线 / 蓝牙单独记过值，也算。
  bool isCalibrated(String? engine, String output) {
    final key = '${_engineKey(engine)}:$output';
    if (calibrated.contains(key)) return true;
    if (output == speaker) {
      return engine == 'track'
          ? (soundLeadCompatMs ?? soundLeadMs) != 0
          : soundLeadMs != 0;
    }
    return outputLeads.containsKey(key);
  }

  /// [engine]（`pool` 或 `track`）在 [output] 下的声音提前量。
  ///
  /// - 外放：原来的值；
  /// - 有线：单独校准过就用它，否则沿用外放；
  /// - 蓝牙：单独校准过就用它，否则用系统报的输出延迟 [bluetoothDefaultMs]，再没有就 200ms。
  int leadMsFor(
    String? engine, {
    String output = speaker,
    int? bluetoothDefaultMs,
  }) {
    final speakerLead = engine == 'track'
        ? (soundLeadCompatMs ?? soundLeadMs)
        : soundLeadMs;
    final kind = kindOf(output);
    if (kind == speaker) return speakerLead;
    final own = outputLeads['${_engineKey(engine)}:$output'];
    if (own != null) return own;
    if (kind == bluetooth) {
      return (bluetoothDefaultMs ?? bluetoothFallbackMs).clamp(
        minLeadMs,
        maxLeadMs(bluetooth),
      );
    }
    return speakerLead;
  }

  /// [engine] 在 [output] 下单独校准过。外放总是算有（旧数据、默认 0 都是外放的值）。
  bool hasLeadFor(String? engine, String output) =>
      kindOf(output) == speaker ||
      outputLeads.containsKey('${_engineKey(engine)}:$output');

  /// 改 [engine] 在 [output] 下的声音提前量，别的方式、别的输出的不动。
  MetronomeSettings withLeadFor(
    String? engine,
    int ms, {
    String output = speaker,
  }) {
    final v = ms.clamp(minLeadMs, maxLeadMs(output));
    final key = '${_engineKey(engine)}:$output';
    final done = {...calibrated, key};
    if (kindOf(output) != speaker) {
      return copyWith(outputLeads: {...outputLeads, key: v}, calibrated: done);
    }
    return engine == 'track'
        ? copyWith(soundLeadCompatMs: v, calibrated: done)
        : copyWith(
            soundLeadMs: v,
            soundLeadCompatMs: soundLeadCompatMs ?? soundLeadMs,
            calibrated: done,
          );
  }

  MetronomeSettings copyWith({
    bool? enabled,
    double? volume,
    AccentMode? accent,
    int? soundLeadMs,
    bool? showBeat,
    double? musicVolume,
    bool? compatSound,
    MetronomeSound? sound,
    int? soundLeadCompatMs,
    Map<String, int>? outputLeads,
    Set<String>? promptedOutputs,
    Set<String>? calibrated,
  }) => MetronomeSettings(
    outputLeads: outputLeads ?? this.outputLeads,
    promptedOutputs: promptedOutputs ?? this.promptedOutputs,
    calibrated: calibrated ?? this.calibrated,
    enabled: enabled ?? this.enabled,
    volume: volume ?? this.volume,
    accent: accent ?? this.accent,
    soundLeadMs: soundLeadMs ?? this.soundLeadMs,
    showBeat: showBeat ?? this.showBeat,
    musicVolume: musicVolume ?? this.musicVolume,
    compatSound: compatSound ?? this.compatSound,
    sound: sound ?? this.sound,
    soundLeadCompatMs: soundLeadCompatMs ?? this.soundLeadCompatMs,
  );

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'volume': volume,
    'accent': accent.name,
    'soundLeadMs': soundLeadMs,
    'showBeat': showBeat,
    'musicVolume': musicVolume,
    'compatSound': compatSound,
    'sound': sound.name,
    if (soundLeadCompatMs != null) 'soundLeadCompatMs': soundLeadCompatMs,
    if (outputLeads.isNotEmpty) 'outputLeads': outputLeads,
    if (promptedOutputs.isNotEmpty) 'promptedOutputs': promptedOutputs.toList(),
    if (calibrated.isNotEmpty) 'calibrated': calibrated.toList(),
  };

  static Set<String> _strings(Object? v) => v is List
      ? {
          for (final x in v)
            if (x is String) x,
        }
      : const {};

  static Map<String, int> _outputLeadsFromJson(Object? v) {
    if (v is! Map) return const {};
    return {
      for (final e in v.entries)
        if (e.key is String && e.value is num)
          e.key as String: (e.value as num).toInt().clamp(
            minLeadMs,
            // 键是"发声方式:输出键"，蓝牙的输出键里还有设备名（OPT-08 2.4）。
            maxLeadMs(
              (e.key as String).substring((e.key as String).indexOf(':') + 1),
            ),
          ),
    };
  }

  factory MetronomeSettings.fromJson(Map<String, Object?> j) {
    const d = MetronomeSettings();
    double unit(Object? v, double fallback) =>
        ((v as num?)?.toDouble() ?? fallback).clamp(0.0, 1.0).toDouble();
    return MetronomeSettings(
      enabled: j['enabled'] as bool? ?? d.enabled,
      volume: unit(j['volume'], d.volume),
      accent: j['accent'] == AccentMode.oneOnly.name
          ? AccentMode.oneOnly
          : AccentMode.oneAndFive,
      soundLeadMs: ((j['soundLeadMs'] as num?)?.toInt() ?? 0).clamp(-200, 200),
      showBeat: j['showBeat'] as bool? ?? d.showBeat,
      musicVolume: unit(j['musicVolume'], d.musicVolume),
      compatSound: j['compatSound'] as bool? ?? d.compatSound,
      sound: j['sound'] == MetronomeSound.click.name
          ? MetronomeSound.click
          : MetronomeSound.voice,
      soundLeadCompatMs: (j['soundLeadCompatMs'] as num?)?.toInt().clamp(
        -200,
        200,
      ),
      outputLeads: _outputLeadsFromJson(j['outputLeads']),
      promptedOutputs: {
        ..._strings(j['promptedOutputs']),
        // OPT-07 时只记了蓝牙提示过没有。
        if (j['btPromptShown'] == true) bluetooth,
      },
      calibrated: _strings(j['calibrated']),
    );
  }
}
