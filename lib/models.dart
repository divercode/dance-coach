// 练习配置与段落的数据模型。

/// 重复次数用完之后做什么。
enum EndAction { stopAtB, backToA, continuePlaying }

enum CountdownType { off, seconds, beats }

enum CountdownTrigger { firstLoopOnly, everyLoop }

/// 设 A/B 点时对齐到哪里（FEAT-03 2.2）：最近的"1"、最近的拍子、不对齐。
enum SnapMode { one, beat, off }

/// 分解练习（FEAT-03 2.5）：关、逐个八拍、累加。
enum DrillMode { off, each, build }

const double kMinSpeed = 0.25;
const double kMaxSpeed = 1.5;
const double kSpeedStep = 0.05;

/// AB 段最短长度。
const Duration kMinSegment = Duration(milliseconds: 500);

/// 逐帧步进的步长（video_player 不提供帧率，按 30 帧/秒估算）。
const Duration kFrameStep = Duration(milliseconds: 33);

/// 把速度限制在 0.25～1.5 并对齐到 0.05 的整数倍。
double snapSpeed(double v) {
  final clamped = v.clamp(kMinSpeed, kMaxSpeed).toDouble();
  // 用除法而不是乘以 0.05，避免得到 0.6000000000000001 这样的值。
  return (clamped * 20).round() / 20;
}

T _enumByName<T extends Enum>(List<T> values, Object? name, T fallback) {
  for (final v in values) {
    if (v.name == name) return v;
  }
  return fallback;
}

class PracticeConfig {
  const PracticeConfig({
    this.speed = 1.0,
    this.repeatCount = 0,
    this.restSeconds = 0,
    this.endAction = EndAction.stopAtB,
    this.leadInSeconds = 0,
    this.countdownType = CountdownType.seconds,
    this.countdownSeconds = 5,
    this.countdownBeats = 4,
    this.countdownTrigger = CountdownTrigger.everyLoop,
    this.countdownSound = true,
    this.trainerEnabled = false,
    this.trainerStart = 0.6,
    this.trainerTarget = 1.0,
    this.trainerStep = 0.1,
    this.trainerEveryLoops = 2,
    this.snapMode = SnapMode.one,
    this.drillMode = DrillMode.off,
  });

  /// 播放速率。
  final double speed;

  /// 重复次数，0 表示无限。
  final int repeatCount;

  /// 每遍之间的休息秒数。
  final int restSeconds;

  final EndAction endAction;

  /// 从 A 点之前多少秒开始播。
  final double leadInSeconds;

  final CountdownType countdownType;
  final int countdownSeconds;
  final int countdownBeats;
  final CountdownTrigger countdownTrigger;
  final bool countdownSound;

  /// 渐进加速：从 trainerStart 起，每 trainerEveryLoops 遍变化 trainerStep，直到 trainerTarget。
  final bool trainerEnabled;
  final double trainerStart;
  final double trainerTarget;
  final double trainerStep;
  final int trainerEveryLoops;

  /// 设 A/B 点时的对齐方式（FEAT-03），按视频保存。
  final SnapMode snapMode;

  /// 分解练习模式（FEAT-03），按视频保存。
  final DrillMode drillMode;

  /// 渐进加速开启时，第 [loopIndex] 遍（从 1 开始）应使用的速度。
  double trainerSpeedFor(int loopIndex) {
    final every = trainerEveryLoops < 1 ? 1 : trainerEveryLoops;
    final level = (loopIndex - 1) ~/ every;
    final up = trainerTarget >= trainerStart;
    final raw = trainerStart + (up ? 1 : -1) * trainerStep.abs() * level;
    final bounded = up
        ? (raw > trainerTarget ? trainerTarget : raw)
        : (raw < trainerTarget ? trainerTarget : raw);
    return snapSpeed(bounded);
  }

  PracticeConfig copyWith({
    double? speed,
    int? repeatCount,
    int? restSeconds,
    EndAction? endAction,
    double? leadInSeconds,
    CountdownType? countdownType,
    int? countdownSeconds,
    int? countdownBeats,
    CountdownTrigger? countdownTrigger,
    bool? countdownSound,
    bool? trainerEnabled,
    double? trainerStart,
    double? trainerTarget,
    double? trainerStep,
    int? trainerEveryLoops,
    SnapMode? snapMode,
    DrillMode? drillMode,
  }) {
    return PracticeConfig(
      speed: speed ?? this.speed,
      repeatCount: repeatCount ?? this.repeatCount,
      restSeconds: restSeconds ?? this.restSeconds,
      endAction: endAction ?? this.endAction,
      leadInSeconds: leadInSeconds ?? this.leadInSeconds,
      countdownType: countdownType ?? this.countdownType,
      countdownSeconds: countdownSeconds ?? this.countdownSeconds,
      countdownBeats: countdownBeats ?? this.countdownBeats,
      countdownTrigger: countdownTrigger ?? this.countdownTrigger,
      countdownSound: countdownSound ?? this.countdownSound,
      trainerEnabled: trainerEnabled ?? this.trainerEnabled,
      trainerStart: trainerStart ?? this.trainerStart,
      trainerTarget: trainerTarget ?? this.trainerTarget,
      trainerStep: trainerStep ?? this.trainerStep,
      trainerEveryLoops: trainerEveryLoops ?? this.trainerEveryLoops,
      snapMode: snapMode ?? this.snapMode,
      drillMode: drillMode ?? this.drillMode,
    );
  }

  Map<String, Object?> toJson() => {
    'speed': speed,
    'repeatCount': repeatCount,
    'restSeconds': restSeconds,
    'endAction': endAction.name,
    'leadInSeconds': leadInSeconds,
    'countdownType': countdownType.name,
    'countdownSeconds': countdownSeconds,
    'countdownBeats': countdownBeats,
    'countdownTrigger': countdownTrigger.name,
    'countdownSound': countdownSound,
    'trainerEnabled': trainerEnabled,
    'trainerStart': trainerStart,
    'trainerTarget': trainerTarget,
    'trainerStep': trainerStep,
    'trainerEveryLoops': trainerEveryLoops,
    'snapMode': snapMode.name,
    'drillMode': drillMode.name,
  };

  factory PracticeConfig.fromJson(Map<String, Object?> j) {
    const d = PracticeConfig();
    double num_(String k, double fallback) =>
        (j[k] as num?)?.toDouble() ?? fallback;
    int int_(String k, int fallback) => (j[k] as num?)?.toInt() ?? fallback;
    return PracticeConfig(
      speed: snapSpeed(num_('speed', d.speed)),
      repeatCount: int_('repeatCount', d.repeatCount).clamp(0, 99),
      restSeconds: int_('restSeconds', d.restSeconds).clamp(0, 30),
      endAction: _enumByName(EndAction.values, j['endAction'], d.endAction),
      leadInSeconds: num_(
        'leadInSeconds',
        d.leadInSeconds,
      ).clamp(0, 4).toDouble(),
      countdownType: _enumByName(
        CountdownType.values,
        j['countdownType'],
        d.countdownType,
      ),
      countdownSeconds: int_('countdownSeconds', d.countdownSeconds),
      countdownBeats: int_('countdownBeats', d.countdownBeats),
      countdownTrigger: _enumByName(
        CountdownTrigger.values,
        j['countdownTrigger'],
        d.countdownTrigger,
      ),
      countdownSound: j['countdownSound'] as bool? ?? d.countdownSound,
      trainerEnabled: j['trainerEnabled'] as bool? ?? d.trainerEnabled,
      trainerStart: snapSpeed(num_('trainerStart', d.trainerStart)),
      trainerTarget: snapSpeed(num_('trainerTarget', d.trainerTarget)),
      trainerStep: num_('trainerStep', d.trainerStep),
      trainerEveryLoops: int_('trainerEveryLoops', d.trainerEveryLoops),
      snapMode: _enumByName(SnapMode.values, j['snapMode'], d.snapMode),
      drillMode: _enumByName(DrillMode.values, j['drillMode'], d.drillMode),
    );
  }
}

/// 一个保存下来的练习段落：AB 点加上它自己的练习设置。
class Segment {
  const Segment({
    required this.id,
    required this.name,
    required this.a,
    required this.b,
    required this.config,
  });

  final String id;
  final String name;
  final Duration a;
  final Duration b;
  final PracticeConfig config;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'aMs': a.inMilliseconds,
    'bMs': b.inMilliseconds,
    'config': config.toJson(),
  };

  factory Segment.fromJson(Map<String, Object?> j) {
    final cfg = j['config'];
    return Segment(
      id: j['id'] as String? ?? '',
      name: j['name'] as String? ?? '',
      a: Duration(milliseconds: (j['aMs'] as num?)?.toInt() ?? 0),
      b: Duration(milliseconds: (j['bMs'] as num?)?.toInt() ?? 0),
      config: cfg is Map
          ? PracticeConfig.fromJson(cfg.cast<String, Object?>())
          : const PracticeConfig(),
    );
  }
}

/// 把时长格式化成 分:秒.十分秒，例如 1:05.3。
String formatTime(Duration d) {
  final ms = d.inMilliseconds < 0 ? 0 : d.inMilliseconds;
  final minutes = ms ~/ 60000;
  final seconds = (ms % 60000) ~/ 1000;
  final tenths = (ms % 1000) ~/ 100;
  return '$minutes:${seconds.toString().padLeft(2, '0')}.$tenths';
}

String formatSpeed(double s) => '${s.toStringAsFixed(2)}×';

/// 渐进加速的说明，例如 渐进加速中 0.6×→1.0×，每 2 遍加 0.1×（BUG-06 2.7）。
String trainerSummary(PracticeConfig c) {
  // 至少一位小数：0.6、1.0、0.75
  String n(double v) {
    final t = v.toStringAsFixed(2);
    return t.endsWith('0') ? t.substring(0, t.length - 1) : t;
  }

  final every = c.trainerEveryLoops < 1 ? 1 : c.trainerEveryLoops;
  final verb = c.trainerTarget >= c.trainerStart ? '加' : '减';
  return '渐进加速中 ${n(c.trainerStart)}×→${n(c.trainerTarget)}×，'
      '每 $every 遍$verb ${n(c.trainerStep.abs())}×';
}
