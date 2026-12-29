import 'dart:async';

import 'package:flutter/foundation.dart';

import 'beat/beat_grid.dart';
import 'beat/eights.dart';
import 'beat/start_latency.dart';
import 'models.dart';

/// 练完了，停下来时说的。
const String kPracticeDoneText = '这段练完了';

/// 分解练习里节拍改了，回到第一步时说的。
const String kGridChangedText = '节拍改了，从头开始';

/// 引擎对播放器的全部要求。界面里由 video_player 实现，测试里由假播放器实现。
abstract class PlayerPort {
  Duration get duration;
  Future<Duration> position();
  Future<void> play();
  Future<void> pause();
  Future<void> seekTo(Duration position);
  Future<void> setSpeed(double speed);
}

/// 播放器在这次起播时额外跳转过（BUG-07：停着改的速度没来得及生效，开始播时才让它生效）。
/// 这次量到的起播延迟包含了跳转和解码，不记进估计值。
abstract interface class StartSeekHint {
  bool get startSeeked;
}

/// 播放器能告诉引擎"跳转跳好没有"（BUG-08）：跳转后要从前一个关键帧解码到目标，没跳好时发
/// 播放命令，视频要等解码完才走，第一拍就对不上。
abstract interface class SeekAwarePort {
  /// 上一次跳转以后还没跳好（还在解码）。
  bool get seekBusy;

  /// 等上一次跳转跳好，最多 [timeout]；返回有没有跳好（没在跳时马上返回 true）。
  Future<bool> untilSeekDone(Duration timeout);
}

enum PracticePhase { idle, countdown, playing, paused, resting, finished }

/// 练习状态机：AB 循环、重复次数、休息、倒计时、渐进加速。
///
/// 由外部每帧调用 [tick] 驱动，传入单调递增的时间。所有会操作播放器的动作
/// 都排队串行执行，避免"用户按暂停"和"到达 B 点跳回"互相打架。
class PracticeEngine extends ChangeNotifier {
  PracticeEngine(
    this.player, {
    PracticeConfig? config,
    this.onCountTick,
    this.clock,
    this.frameStep = kFrameStep,
  }) : _config = config ?? const PracticeConfig() {
    _currentSpeed = _config.speed;
  }

  final PlayerPort player;

  /// 单调时钟。界面在空闲时会停掉逐帧驱动，用户操作时 [tick] 传进来的时间可能已经
  /// 过时，所以由时钟直接给出“现在”。不传时用最近一次 [tick] 的时间（测试里这样用）。
  final Duration Function()? clock;

  /// 逐帧步进的步长，按视频真实帧率算。
  final Duration frameStep;

  /// 倒计时每显示一个数字时回调一次，参数是当前显示的数字。
  void Function(int remaining)? onCountTick;

  /// 按拍倒计时的字要比各自的时刻提前多少发声（声音提前量 + 字的听感起点，取最大的，FEAT-05 3.1）。
  /// 倒计时先整体等这么久再开始，第一下也来得及提前念；屏幕上的数字、视频起播时刻跟着往后挪。
  /// 不设、或倒计时不由节拍器念时为 0（和原来一样）。
  Duration Function()? countdownLead;

  /// 按秒倒计时也先等 [countdownLead]（OPT-10 2.1 第 3 条：录制页的滴答声也要按声音提前量提前发，
  /// 人在三米外全靠听）。练习页按秒倒计时的滴答声不提前，不设。
  bool countdownLeadForSeconds = false;

  /// 刚发出播放命令（倒计时、休息结束前提前起播，或者点播放）。录制页从这一刻起量原视频真正
  /// 走起来的时刻（OPT-10，BUG-04 的对齐要用）。
  void Function()? onPlayCommand;

  /// 倒计时开始前最多等这么久。
  static const Duration _maxCountdownWait = Duration(seconds: 1);

  /// 当前播放位置。单独用 ValueNotifier，避免每帧重建整个界面。
  final ValueNotifier<Duration> position = ValueNotifier(Duration.zero);

  PracticeConfig _config;
  PracticeConfig get config => _config;

  Duration? _a;
  Duration? _b;
  Duration? get a => _a;
  Duration? get b => _b;

  bool _loopEnabled = true;
  bool get loopEnabled => _loopEnabled;

  double? _bpm;
  double? get bpm => _bpm;

  /// 节拍网格（FEAT-03）：分解练习按它切八拍，按拍倒计时按它对齐 A 点那一拍。
  BeatGrid? _grid;
  BeatGrid? get grid => _grid;

  /// 需要告诉用户的事（[kPracticeDoneText]、[kGridChangedText]……），界面弹提示。
  void Function(String message)? onNotice;

  /// 分解练习当前是第几步（从 0 开始）。
  int _stepIndex = 0;
  int get drillStepIndex => _stepIndex;

  /// 重复次数是"无限"时每步练完默认遍数后停下，等用户点"下一步"。
  bool _waitingNext = false;
  bool get waitingNextStep => _waitingNext;

  /// 重复次数为"无限"时，分解练习每步练几遍后停下。
  static const int manualDrillRepeat = 3;

  /// 段落按八拍切成的组；没有网格、没在练习模式时为空。
  List<EightRange> get eights {
    final g = _grid;
    if (g == null || !practiceMode) return const [];
    return splitEights(g, effectiveA, effectiveB);
  }

  /// 分解练习的步骤；分解练习关着或用不了（没网格、段落太短）时为空。
  List<DrillStep> get drillPlan => _config.drillMode == DrillMode.off
      ? const []
      : drillSteps(eights.length, _config.drillMode);

  bool get drilling => drillPlan.isNotEmpty;

  /// 分解练习每步练几遍。
  int get drillRepeat =>
      _config.repeatCount == 0 ? manualDrillRepeat : _config.repeatCount;

  /// 当前这一步的范围；不在分解练习时为 null。
  EightRange? get drillRange {
    final plan = drillPlan;
    if (plan.isEmpty) return null;
    final e = eights;
    final s = plan[_stepIndex.clamp(0, plan.length - 1)];
    return EightRange(e[s.first].start, e[s.last].end);
  }

  /// 这一遍循环的起点、终点：分解练习时是当前这一步，否则是 A、B 点。
  Duration get loopA => drillRange?.start ?? effectiveA;
  Duration get loopB => drillRange?.end ?? effectiveB;

  PracticePhase _phase = PracticePhase.idle;
  PracticePhase get phase => _phase;

  /// 当前是第几遍，从 1 开始；自由播放时为 0。
  int _loopIndex = 0;
  int get loopIndex => _loopIndex;

  /// 播放中点了暂停以后动过 A、B，或者换了练法（改分解方式、打开渐进加速）：再点播放回到这一遍的
  /// 起点先倒计时（OPT-11 2.1 表里的②）。用户自己拖进度条、逐帧、退、进时清掉。
  bool _reframed = false;

  /// 停着离终点不到这么多也算停在终点（OPT-11 2.1 ②）：播放器停在整毫秒，对齐到拍子的 B 带微秒。
  static const Duration _nearLoopEnd = Duration(milliseconds: 100);

  int _countdownRemaining = 0;
  int get countdownRemaining => _countdownRemaining;

  int _restRemaining = 0;
  int get restRemaining => _restRemaining;

  double _currentSpeed = 1.0;
  double get currentSpeed => _currentSpeed;

  /// 设了 A 或 B 且开着循环时，按"练习"方式播放；否则就是普通播放。
  bool get practiceMode => _loopEnabled && (_a != null || _b != null);

  /// 到了 B 点真的会折返或停下（FEAT-07）。练完设成"继续往后播"、已经过了 B 以后，A、B 和循环开关
  /// 都还在，但已经是自由播放，这时是 false。
  bool get looping => practiceMode && !_freeRun;

  /// 暂停着、再点播放要回到这一遍的起点先倒计时（OPT-11 2.1 表里的②），不是接着放。
  /// [togglePlay] 和页面用同一个判断。
  bool get resumeFromStart =>
      _phase == PracticePhase.paused &&
      looping &&
      (_reframed || position.value >= loopB - _nearLoopEnd);

  /// 停着、再点播放接着这一遍练（OPT-11 2.1 表里的③）：遍数、步数、速度都留着，从这一遍的起点
  /// 开始，倒计时没关就先数。
  bool get resumesProgress =>
      _phase == PracticePhase.idle &&
      looping &&
      _loopIndex >= 1 &&
      !_waitingNext;

  /// 再点播放要从这一遍的起点开始（从头练、接着练、②都算）。
  bool get playStartsAtLoopStart =>
      resumeFromStart ||
      ((_phase == PracticePhase.idle || _phase == PracticePhase.finished) &&
          practiceMode);

  Duration _lastTick = Duration.zero;
  Duration get _now => clock?.call() ?? _lastTick;

  // 播放位置：平台通道查询有开销，平时按速度推算，每隔一会儿或接近终点时再精确查。
  Duration _syncPos = Duration.zero;
  Duration _syncAt = Duration.zero;
  // 上次精确查询的时刻（[_syncAt] 是推算的起点，BUG-09 2.2 以后不一定是查询的时刻）。
  Duration _queryAt = Duration.zero;
  bool _needSync = true;
  static const Duration _syncEvery = Duration(milliseconds: 250);

  // OPT-04 3.5：起播、跳转后，播放器头几次报的位置可能还是旧的，或者还没真正走起来。
  // 在它报出"从目标位置往前走了、走得合理"的位置之前，不按推算位置打拍子。
  bool _settling = false;
  Duration _settleTarget = Duration.zero;
  Duration _settleSince = Duration.zero;
  // 跳回延迟最长按 [StartLatencyModel.maxMs]（2 秒）量，原来 1 秒，跳回超过 1 秒就量不到（BUG-03 2.1）。
  static const Duration _settleTimeout = Duration(milliseconds: 2500);

  // OPT-05：这次确认是哪种起播（null：用户拖动等，不量起播延迟）。
  StartKind? _settleKind;

  /// [at]：发出播放 / 跳转命令的时刻，不传就是现在。
  void _beginSettle(Duration target, {StartKind? kind, Duration? at}) {
    _commitMeasure(); // 上一次还在看（BUG-09 2.1）：被这一次打断了
    _anchored = false;
    _settling = true;
    _settleTarget = target;
    _settleSince = at ?? _now;
    _settleKind = kind;
    _sampleOk = true;
    // 这次用的估计（BUG-09，产品经理复查第 1 条）：跳回按要跳去的这一段取。之后再查，分解练习
    // 每步最后一遍时 [nextStartPoint] 已经是下一步了。
    _settleEst = kind == null
        ? Duration.zero
        : kind == StartKind.seek
        ? _latencyAt(kind, target)
        : _latency(kind);
  }

  Duration _settleEst = Duration.zero;

  /// 临时把 [nextStartPoint] 换成 [_latencyPoint]，按那一段取估计。
  Duration? _latencyPoint;
  Duration _latencyAt(StartKind kind, Duration a) {
    final old = _latencyPoint;
    _latencyPoint = a;
    try {
      return _latency(kind);
    } finally {
      _latencyPoint = old;
    }
  }

  // BUG-09 2.1：确认走起来以后先不记，接着看到 [_measureFor]：离确认 [_measureAfter] 以后每次精确
  // 查位置都重算一次"用了多久"，记最后一次的。播放器刚走起来的头一会儿报的位置偏前，确认那一刻
  // 量出来偏小（模拟器上 180～200ms，站稳以后是 230～265ms）。
  static const Duration _measureAfter = Duration(milliseconds: 200);
  static const Duration _measureFor = Duration(seconds: 1);
  StartKind? _measKind;
  Duration _measCmd = Duration.zero;
  Duration _measTarget = Duration.zero;
  Duration _measAt = Duration.zero;
  Duration _measPoint = Duration.zero;
  double _measSpeed = 1;
  Duration? _measLast;
  Duration _measEst = Duration.zero; // 发命令时用的估计
  final List<(Duration, Duration)> _measHist = []; // （时刻，量到的）
  static const Duration _measureGap = Duration(milliseconds: 100);
  static const Duration _measureEvery = Duration(milliseconds: 100);
  static const Duration _maxOverEstimate = Duration(milliseconds: 90);
  Duration? _measNow; // 最近一次量到的（含确认那一刻的）
  bool _replanOnce = false; // 刚交出样本：排好的跳回再重算一次

  /// 刚交给 [onStartLatency] 的那一次是哪一段的起点（量完时可能已经换了段，BUG-09 2.1）。
  Duration get measuredStart => _measPoint;

  /// 量完（看满 1 秒，或被跳转、暂停后的下一次起播、改速度打断）：有 0.2 秒以后的值就记最后一次的。
  void _commitMeasure() {
    final kind = _measKind;
    var m = _measLast;
    final now = _measNow;
    _measKind = null;
    _measLast = null;
    _measNow = null;
    // 跳回没站稳就被打断，但这次用的估计比"确认那一刻量到的 + 90ms"（[_measCap]）还大：量到的只会
    // 偏小、偏不了这么多，估计肯定大了，记下来让它改过来。不然段短、估计又大很多时，每圈刚走起来
    // 就又跳回，一直量不到站稳的，估计永远改不过来（复查 M7、第三版 2.7 第 3 条）。起播不这样做：
    // 没有样本时一走起来就点暂停，会把起播记成 0。
    if (m == null &&
        now != null &&
        kind == StartKind.seek &&
        _measEst > _measCap + const Duration(milliseconds: 2)) {
      m = now;
    }
    _anchored = false;
    if (kind != null && m != null) onStartLatency?.call(kind, m);
  }

  /// 推算位置、判断估计肯定大了用的上限：确认那一刻量到的 + 90ms（慢放按速度放大）。
  Duration get _measCap =>
      _measHist.first.$2 +
      (_measSpeed < 1 ? _maxOverEstimate * (1 / _measSpeed) : _maxOverEstimate);

  /// 马上要用估计值了：已经有 0.2 秒以后的值就先记下；还没有就接着看（不算打断）。
  void _commitIfMeasured() {
    if (_measLast != null) _commitMeasure();
  }

  /// 这次起播量到的延迟能不能记（BUG-07 2.6：播放器开始播时兜底跳转过就不记）。
  bool _sampleOk = true;

  /// 发完播放命令以后调用。
  void _afterPlayCommand() {
    final p = player;
    if (p is StartSeekHint && (p as StartSeekHint).startSeeked) {
      _sampleOk = false;
    }
  }

  // ---------------------------------------------------------------- 起播延迟（OPT-05）

  /// 本机起播延迟的估计：发出播放 / 跳转命令后，视频过多久才真正走起来。不设时当作 0（不补偿）。
  /// 从停着开始播时提前这么久发播放命令；AB 直接跳回时第一拍往后挪这么久（E2）。
  Duration Function(StartKind kind)? startLatency;

  /// 这种起播（跳回按 [nextStartPoint] 那一段）的估计已经有 3 个以上样本（BUG-09）。不设时当作没有。
  bool Function(StartKind kind)? latencySettled;

  /// 每次起播、AB 直接跳回后量到的起播延迟：确认时刻 − 已走距离 ÷ 速度 − 发命令时刻（E5）。
  void Function(StartKind kind, Duration measured)? onStartLatency;

  /// 停着跳到这一段起点（[a]）、到跳好用了多久（BUG-08 2.4：这一段第一次跳回的估计）。
  /// 刚打开视频时那一跳不算（播放器还在起步）。
  void Function(Duration took, Duration a)? onSeekProbe;

  /// 这一段（起点 [a]）还没有跳回的估计（没有真正的跳回样本、也没停着量过）。
  bool Function(Duration a)? needSeekProbe;

  /// 开始前最多等跳转跳好这么久，还没好就照常开始、这次不记起播延迟（BUG-08 2.1）。
  static const Duration maxSeekWait = Duration(seconds: 2);

  Duration _latency(StartKind kind) {
    var d = startLatency?.call(kind) ?? Duration.zero;
    // 这一次还在看（BUG-09 2.1）：量到的只会偏小，估计比它还小就肯定小了，先用量到的。
    final m = _measNow;
    // 这一段已经有 3 个以上样本时只信估计（复查第 7 条，和 [StartLatencyModel] 记样本的离群规则
    // 一致）：短段里偶尔一次跳回特别慢，不能马上拿它提前下一次跳回。样本不够时（还是默认值、
    // 别的段的）取大的。
    if (m != null &&
        _measKind == kind &&
        (kind != StartKind.seek || nextStartPoint == _measPoint) &&
        m > d &&
        !(latencySettled?.call(kind) ?? false)) {
      d = m;
    }
    if (d < Duration.zero && kind != StartKind.cont) return Duration.zero;
    const max = Duration(milliseconds: StartLatencyModel.maxMs);
    return d > max ? max : d;
  }

  /// 倒计时、休息还没结束，视频已经提前起播了（OPT-05 方案 1）。
  bool _launched = false;

  /// 视频提前起播：倒计时、休息结束前"本机起播延迟"那么久就发播放命令，
  /// 让视频正好在预定时刻真正走起来。倒计时、休息照常走完，到时刻再进入播放。
  Future<void> _maybeLaunch(Duration playAt) async {
    if (_launched) return;
    _commitIfMeasured();
    final lat = _latency(StartKind.resume);
    if (lat <= Duration.zero || _now < playAt - lat) return;
    _launched = true;
    final p = player;
    // 倒计时、休息结束时播放器还没跳好：这次量到的里面有解码时间，不记（BUG-08 2.3）。
    final busy = p is SeekAwarePort && (p as SeekAwarePort).seekBusy;
    _beginSettle(
      _settling ? _settleTarget : position.value,
      kind: StartKind.resume,
    );
    await player.play();
    _afterPlayCommand();
    onPlayCommand?.call();
    if (busy) _sampleOk = false;
  }

  // 离 B 点这么近时每帧精确查位置。至少比跳回延迟长一点，跳回延迟接近 1 秒时也来得及按时刻
  // 安排跳转命令（BUG-03 2.1）。
  Duration get _nearEnd {
    final d = jumpLead + const Duration(milliseconds: 300);
    return d > const Duration(seconds: 1) ? d : const Duration(seconds: 1);
  }

  Duration _deadline = Duration.zero;
  Duration _countInterval = const Duration(seconds: 1);

  /// 按拍倒计时：起点不在拍子上时，最后一下到开始播放要少等这么久，让第一拍正好隔一拍（FEAT-03 2.4）。
  Duration _countLastGap = Duration.zero;
  Duration _countStart = Duration.zero;

  /// 倒计时开始前还在等（FEAT-05 3.1），还没显示第一个数。
  bool _countWaiting = false;
  int _countdownTotal = 0;
  bool _countByBeats = false;
  List<int> _countNumbers = const [];
  Duration _ignoreEndUntil = Duration.zero;
  bool _freeRun = false;
  bool _disposed = false;

  Future<void> _chain = Future<void>.value();
  int _pending = 0;
  final List<Duration> _taps = [];

  // 视频自然播完时播放器会自己停住，所以把终点提前一点判定。
  static const Duration _endGuard = Duration(milliseconds: 120);

  Duration get effectiveA => _a ?? Duration.zero;

  Duration get effectiveB {
    final guard = player.duration - _endGuard;
    final raw = _b ?? player.duration;
    if (raw <= guard) return raw;
    return guard > Duration.zero ? guard : player.duration;
  }

  /// 每遍实际开始播放的位置（A 点减去提前量）。
  Duration get startPoint => _startPointFor(_stepIndex);

  /// 到 B 点以后要跳去的起点：分解练习换到下一步时是下一步的起点，否则是这一步的。
  /// 跳回延迟按这一段取（BUG-03 2.2）：提前发跳转命令、排第一拍用的都是要跳去的那一段的延迟。
  Duration get nextStartPoint {
    final at = _latencyPoint;
    if (at != null) return at;
    final n = _peekLoopEnd();
    return n != null && n.restart ? n.from : startPoint;
  }

  /// 分解练习第 [step] 步（不在分解练习时就是 A 点）每遍开始播放的位置。
  Duration _startPointFor(int step) {
    var a = effectiveA;
    final plan = drillPlan;
    if (plan.isNotEmpty) {
      a = eights[plan[step.clamp(0, plan.length - 1)].first].start;
    }
    final lead = Duration(milliseconds: (_config.leadInSeconds * 1000).round());
    final s = a - lead;
    return s < Duration.zero ? Duration.zero : s;
  }

  /// 倒计时、休息完从哪里开始播。这时去掉了 A、B 的话（[_leaveLoop]），视频还停在原来的起点，
  /// 不能按"没有 A 就是片头"算。
  Duration get _waitPoint => _freeRun ? position.value : startPoint;

  // ---------------------------------------------------------------- 给节拍器的"开始计划"（OPT-03）

  /// 每次开始播放（点播放、倒计时 / 休息结束、AB 直接跳回）加一。
  int _startSerial = 0;
  int get startSerial => _startSerial;

  /// 点播放前先等一会儿再开始播视频，让第一拍的字来得及提前念（OPT-03 3.1）。
  /// 参数：从哪里开始播、速度、这次开始的编号、起播延迟的估计（OPT-05）；返回要等多久。
  /// 视频真正走起来的时刻 = 现在 + 返回值 + 起播延迟。界面在里面顺便安排好第一拍。
  Duration Function(Duration from, double speed, int serial, Duration latency)?
  preRoll;

  /// 第 [serial] 次开始的第一拍（节拍器提前安排的）还没响（OPT-08 2.1）。这时不排下一次跳回、
  /// 不给下一次的 [plannedStart]：段长不到 1 秒时，刚跳回就会为下一次排，节拍器会把这一遍开头的
  /// "一"当成下一遍的（OPT-07 的回归 Q1）。不设时当作已经响了。
  bool Function(int serial)? firstBeatPending;

  bool get _firstBeatPending => firstBeatPending?.call(_startSerial) ?? false;

  /// 这一遍到 B 点能不能提前发跳转命令：这一段（真实时间）要比跳回延迟长一点（OPT-08 2.1、J3），
  /// 否则提前的时刻落在 A 点之前。不能时到 B 点再跳，A 点第一拍往后挪跳回延迟（OPT-05 的做法）。
  bool get _canJumpEarly {
    if (_currentSpeed <= 0) return false;
    final seg = Duration(
      microseconds: ((loopB - startPoint).inMicroseconds / _currentSpeed)
          .round(),
    );
    if (seg < jumpLead + jumpSlack) return false;
    // A 点不在拍子上时，这一遍的第一拍在 A 点之后才响；它还没响时不排跳回（OPT-08 2.1），
    // 所以发跳转命令的时刻要在第一拍之后，否则跳转晚发、"一"每隔一遍晚几十毫秒（OPT-08 Y1）。
    final g = _grid;
    if (g != null) {
      final first = g.beatTime((g.beatIndexAt(startPoint) - 1e-4).ceil());
      final offset = Duration(
        microseconds: ((first - startPoint).inMicroseconds / _currentSpeed)
            .round(),
      );
      if (offset > Duration.zero && seg - jumpLead < offset + jumpSlack) {
        return false;
      }
    }
    return true;
  }

  /// 直接循环时，节拍器的声音提前量（含字的起点）最多能用多少（OPT-08 Y2）；不直接循环时为 null。
  ///
  /// 下一遍的"一"要在视频到 A 点之前"提前量"那么久念出来，而下一遍的计划要等这一遍跳回 A 点、
  /// 确认走起来、这一遍的"一"响过以后才排（OPT-08 2.1）。所以提前量要比一遍的真实时长短
  /// [loopLeadMargin]；更长时按这个上限念（每遍的"一"一样晚、不会念两次），界面上提示对不上。
  Duration? get loopLeadLimit {
    final n = _peekLoopEnd();
    if (n == null || !n.restart || !n.direct || _currentSpeed <= 0) return null;
    final seg = Duration(
      microseconds: ((loopB - startPoint).inMicroseconds / _currentSpeed)
          .round(),
    );
    final period = _canJumpEarly ? seg : seg + jumpLead;
    final limit = period - loopLeadMargin;
    return limit.isNegative ? Duration.zero : limit;
  }

  /// 见 [loopLeadLimit]：跳回后确认走起来、排下一遍的计划要一两帧。模拟里提前量 + 字的起点比段长
  /// 短 25ms 以内都对得上，再短就开始漂（OPT-08 Y2），取 30ms。
  static const Duration loopLeadMargin = Duration(milliseconds: 30);

  /// 这一遍到 B 点以后会怎样：null 表示不在循环练习里（自由播放、播完继续播）。
  ({bool restart, bool direct, Duration from, double speed})? _peekLoopEnd() {
    if (!practiceMode || _freeRun) return null;
    const stop = (
      restart: false,
      direct: false,
      from: Duration.zero,
      speed: 1.0,
    );
    var nextLoop = _loopIndex + 1;
    var nextStep = _stepIndex;
    if (drilling) {
      if (_loopIndex >= drillRepeat) {
        // 无限：停下等"下一步"；最后一步：练完。
        if (_config.repeatCount == 0) return stop;
        if (_stepIndex >= drillPlan.length - 1) return stop;
        nextStep++;
        nextLoop = 1;
      }
    } else {
      final repeat = _config.repeatCount;
      if (repeat != 0 && _loopIndex >= repeat) {
        return _config.endAction == EndAction.continuePlaying ? null : stop;
      }
    }
    return (
      restart: true,
      direct: _config.restSeconds == 0 && !_countdownActiveFor(nextLoop),
      from: _startPointFor(nextStep),
      speed: snapSpeed(
        _config.trainerEnabled
            ? _config.trainerSpeedFor(nextLoop)
            : _config.speed,
      ),
    );
  }

  /// 马上要从 B 点跳回去时是 B 点：B 点那一拍不念，由跳回后的第一拍代替（OPT-03 3.3）。
  /// 不跳回（自由播放、最后一遍、无限分解练习停下）时为 null，B 点那拍照常念。
  Duration? get cutAt {
    if (_phase != PracticePhase.playing) return null;
    final n = _peekLoopEnd();
    return n != null && n.restart ? loopB : null;
  }

  /// 已经确定的下一次开始：从哪里、在什么时刻（[clock] 的时间）、什么速度、第几次开始（OPT-03 3.1）。
  /// 倒计时中、休息中（后面不倒计时）、快到 B 点要直接跳回时有值。
  PlannedStart? get plannedStart {
    if (_relocating) return null;
    switch (_phase) {
      case PracticePhase.countdown:
        return PlannedStart(
          from: _waitPoint,
          at: countdownPlayAt,
          speed: _currentSpeed,
          serial: _startSerial + 1,
        );
      case PracticePhase.resting:
        if (_countdownActiveFor(_loopIndex)) return null;
        return PlannedStart(
          from: _waitPoint,
          at: _deadline,
          speed: _currentSpeed,
          serial: _startSerial + 1,
        );
      case PracticePhase.playing:
        final n = _peekLoopEnd();
        if (n == null || !n.restart || !n.direct) return null;
        final left = Duration(
          microseconds: ((loopB - beatPosition).inMicroseconds / _currentSpeed)
              .round(),
        );
        // 跳转命令提前"跳回延迟"发出，A 点正好在视频本该到 B 点的时刻走起来（OPT-07 3.1），
        // 第一拍按原拍子时刻念，不再往后挪（OPT-05 的方案 2 去掉了）。
        final arrive = _jumpArrive;
        if (arrive != null) {
          return PlannedStart(
            from: n.from,
            at: arrive,
            speed: n.speed,
            serial: _startSerial + 1,
          );
        }
        if (left > _planAhead) return null;
        // 这一遍开头的"一"还没响：先不给下一次的计划（OPT-08 2.1）。
        if (_firstBeatPending) return null;
        // 段太短、不提前跳（J3）：到 B 点再跳，视频过"跳回延迟"才从 A 点走起来。
        final wait = _canJumpEarly ? left : left + jumpLead;
        return PlannedStart(
          from: n.from,
          at: _now + (wait.isNegative ? Duration.zero : wait),
          speed: n.speed,
          serial: _startSerial + 1,
        );
      case PracticePhase.idle:
      case PracticePhase.paused:
      case PracticePhase.finished:
        return null;
    }
  }

  /// 离 B 点还有这么久（真实时间）时开始告诉节拍器"要跳回了"。比报数最长的听感起点加提前量大
  /// （蓝牙提前量可到 500ms，OPT-07 3.2，所以从 0.4 秒放宽到 1 秒）。
  static const Duration _planAhead = Duration(milliseconds: 1000);

  /// 段长（真实时间）不到"跳回延迟 + 这么一点"时不提前跳（OPT-08 2.1、J3）：到 B 点再跳。
  static const Duration jumpSlack = Duration(milliseconds: 20);

  /// 正在跳到新的起点（跳回 A、重来、换步），命令还没做完：位置、开始时刻都还是旧的。
  /// 这时不给计划，也不算位置已经确认，不然节拍器会照旧的再念一声"一"（FEAT-07 4.6）。
  bool _relocating = false;

  Future<void> _relocate(Future<void> Function() body) async {
    _relocating = true;
    try {
      await body();
    } finally {
      _relocating = false;
    }
  }

  // ---------------------------------------------------------------- 哪些命令能让正在等的开始作废（BUG-08）

  /// 会决定"放不放、从哪里放"的命令（播放键、⟲、换段、上一步 / 下一步、退 / 进、停止、
  /// 逐帧、载入段落）一点下去就加一。正在等跳好的开始发现编号变了，就作废、不出声。
  /// 改速度、改设置、拖时间轴、开关循环、改 A/B 不算：照常开始，再做它们。
  int _startEpoch = 0;

  /// 正在执行的这个命令点下去时的编号。
  int _runEpoch = 0;

  /// 正在等跳好：来了会作废它的命令就马上不等了。
  Completer<void>? _waitCancel;

  /// 有一次开始因为后来点的命令作废了（还停在"播放中"、视频没放）。
  bool _abortedStart = false;

  Future<void> _serialStart(Future<void> Function() fn) {
    final mine = ++_startEpoch;
    final cancel = _waitCancel;
    _waitCancel = null;
    if (cancel != null && !cancel.isCompleted) cancel.complete();
    return _serial(() async {
      _runEpoch = mine;
      await fn();
      // 让前面那次开始作废的命令自己却什么都没做就返回了（例如已经在自由播放时又叫
      // playFree、已经是第一步还点上一步）：不能停在"播放中"却不放，重新开始那一次
      // （第一次验收第 10 条）。
      if (_abortedStart &&
          !_disposed &&
          mine == _startEpoch &&
          _phase == PracticePhase.playing) {
        await _play(fresh: true);
        _notify();
      }
    });
  }

  Future<void> _serialMoveStart(Future<void> Function() fn) =>
      _serialStart(() => _relocate(fn));

  // ---------------------------------------------------------------- 提前跳回（OPT-07 3.1）

  Timer? _jumpTimer;

  /// 已经安排了提前跳回：A 点预计在这个时刻走起来（= 视频本该播到 B 点的时刻）。
  Duration? _jumpArrive;
  Duration _jumpB = Duration.zero;

  /// 跳回延迟（真实时间）：要直接跳回时，跳转命令比视频到 B 点早这么久发。
  Duration get jumpLead => _latency(StartKind.seek);

  void _cancelJump() {
    _jumpTimer?.cancel();
    _jumpTimer = null;
    _jumpArrive = null;
  }

  /// [pos] 是刚查到的精确位置。离"该发跳转命令"的时刻不到 [_planAhead] 时，用计时器按时刻发，
  /// 不等下一帧查位置（去掉最多一帧的发现延迟）。
  void _maybeScheduleJump(Duration pos) {
    _replanJump(pos);
    if (_jumpArrive != null || _settling || _currentSpeed <= 0) return;
    // 这一遍开头的"一"还没响时不排（OPT-08 2.1）；段太短时不提前跳（J3）。
    if (_firstBeatPending || !_canJumpEarly) return;
    final n = _peekLoopEnd();
    if (n == null || !n.restart || !n.direct) return;
    final untilB = Duration(
      microseconds: ((loopB - pos).inMicroseconds / _currentSpeed).round(),
    );
    if (untilB - jumpLead > _planAhead) return;
    _jumpArrive = _now + untilB;
    _jumpB = loopB;
    _armJump(_jumpArrive! - jumpLead);
  }

  /// 按时刻发跳转命令的计时器，在 [at] 发。
  Duration _jumpFireAt = Duration.zero;
  void _armJump(Duration at) {
    _jumpTimer?.cancel();
    _jumpFireAt = at;
    final fireIn = at - _now;
    _jumpTimer = Timer(fireIn.isNegative ? Duration.zero : fireIn, () {
      _jumpTimer = null;
      _serial(_earlyJump);
    });
  }

  /// 段短时刚走起来就排好了下一次跳回，那时这一次还在量（BUG-09 2.1）：
  /// - 位置还是按估计推算的，估计偏大（第一次起播用默认 100ms）时算出的到 B 点时刻偏晚；
  /// - 量到的偏小，之后变大（估计不小于它），跳转命令要早发。
  /// 跳转命令还没发时，按 [pos]（刚查到的精确位置）重算到 B 点的时刻和发命令的时刻。到 B 点的时刻
  /// 变了，节拍器提前排的第一拍跟着改（[plannedStart]）。
  void _replanJump(Duration pos) {
    final arrive = _jumpArrive;
    final once = _replanOnce;
    _replanOnce = false;
    if (arrive == null || _jumpTimer == null || (_measKind == null && !once)) {
      return;
    }
    if (_jumpFireAt <= _now || _currentSpeed <= 0 || loopB != _jumpB) return;
    // 正在量的是起播：第一次跳回的估计里要加起播的（BUG-09 2.3），有 0.2 秒以后的就先记下。
    if (_measKind == StartKind.resume) _commitIfMeasured();
    final untilB = Duration(
      microseconds: ((loopB - pos).inMicroseconds / _currentSpeed).round(),
    );
    final next = _now + untilB;
    const tol = Duration(milliseconds: 2);
    if ((next - arrive).abs() > tol) _jumpArrive = next;
    final at = _jumpArrive! - jumpLead;
    if ((at - _jumpFireAt).abs() > tol) _armJump(at);
  }

  Future<void> _earlyJump() async {
    final arrive = _jumpArrive;
    _jumpArrive = null;
    if (arrive == null ||
        _phase != PracticePhase.playing ||
        _freeRun ||
        _settling ||
        loopB != _jumpB) {
      return;
    }
    final n = _peekLoopEnd();
    if (n == null || !n.restart || !n.direct) return;
    // 这期间用户拖动、改速度了：按现在的位置推算到 B 点的时刻对不上，就不提前跳了（到 B 点照常跳）。
    final expectB =
        beatPosition +
        Duration(
          microseconds: ((arrive - _now).inMicroseconds * _currentSpeed)
              .round(),
        );
    if ((expectB - loopB).abs() > const Duration(milliseconds: 150)) return;
    await _onLoopEnd();
  }

  Future<void> _serial(Future<void> Function() fn) {
    _pending++;
    final next = _chain
        .then((_) async {
          if (_disposed) return;
          await fn();
        })
        .whenComplete(() => _pending--);
    _chain = next.catchError((Object _) {});
    return next;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  // ---------------------------------------------------------------- 驱动

  /// 每帧调用。有其他动作在执行时直接跳过这一帧。
  Future<void> tick(Duration now) {
    _lastTick = now;
    if (_disposed || _pending > 0) return Future<void>.value();
    return _serial(_tickBody);
  }

  /// 正在倒计时、休息或播放，需要逐帧驱动。
  bool get needsTicks =>
      _phase == PracticePhase.countdown ||
      _phase == PracticePhase.resting ||
      _phase == PracticePhase.playing;

  /// 按上次精确位置和速度推算现在的位置。
  Duration get _estimate =>
      _syncPos +
      Duration(
        microseconds: ((_now - _syncAt).inMicroseconds * _currentSpeed).round(),
      );

  /// 播放中的位置：离终点远时用推算值，定期或接近终点时向播放器精确查询。
  /// 返回 (位置, 是否精确)。
  Future<(Duration, bool)> _playingPosition(Duration end) async {
    // 走起来的头 1 秒里每 0.1 秒查一次（BUG-09 2.1：要分得出量到的还在不在变大）。
    final every = _measKind != null ? _measureEvery : _syncEvery;
    if (!_needSync && _now - _queryAt < every) {
      final guess = _estimate;
      if (guess < end - _nearEnd) return (guess, false);
    }
    var pos = await player.position();
    _syncPos = pos;
    _syncAt = _now;
    _queryAt = _now;
    _needSync = false;
    if (_settling) {
      final since = _now - _settleSince;
      final moved = pos - _settleTarget;
      final plausible =
          Duration(
            microseconds: (since.inMicroseconds * _currentSpeed).round(),
          ) +
          const Duration(milliseconds: 150);
      final ok = moved > Duration.zero && moved <= plausible;
      if (ok || since > _settleTimeout) {
        _settling = false;
        final kind = _settleKind;
        _settleKind = null;
        if (ok && kind != null && _currentSpeed > 0 && _sampleOk) {
          // 先不记，接着看（BUG-09 2.1）。
          _measKind = kind;
          _measCmd = _settleSince;
          _measTarget = _settleTarget;
          _measAt = _now;
          _measPoint = startPoint;
          _measSpeed = _currentSpeed;
          _measEst = _settleEst;
          _measLast = null;
          _measHist.clear();
        }
      } else {
        _needSync = true; // 还没走起来：下一帧接着查
      }
    }
    if (_measKind != null) pos = _measureAt(pos);
    return (pos, true);
  }

  /// 走起来的头 1 秒里每次精确查询：重算"用了多久"（0.2 秒以后的才留着），并且不用播放器报的
  /// 偏前的位置，按"发命令的时刻 + 估计"推算（BUG-09 2.2，不早于起点）。返回这一帧用的位置。
  Duration _measureAt(Duration pos) {
    final since = _now - _measAt;
    if (_currentSpeed != _measSpeed ||
        since > _measureFor + const Duration(milliseconds: 250)) {
      _commitMeasure();
      return pos;
    }
    final m =
        (_now - _measCmd) -
        Duration(
          microseconds: ((pos - _measTarget).inMicroseconds / _measSpeed)
              .round(),
        );
    // 报的位置只会偏前不会偏后，量到的只会偏小。量到的还在变大（报的还在往回改）时不算准：
    // 和至少 [_measureGap] 以前的那次比（离 B 点近时每帧都查，隔一帧差不出来；慢慢改对的
    // 0.1 秒也要改 9ms）。头 0.2 秒都算还在改（产品经理复查 0676569 的问题 2）。
    _measHist.add((_now, m));
    ({Duration at, Duration m})? ref;
    for (final (at, v) in _measHist) {
      if (_now - at >= _measureGap) ref = (at: at, m: v);
    }
    final settling =
        since < _measureAfter || ref == null || m > ref.m + _measureTol;
    // 只记站稳了的（BUG-09 2.1）：被打断时还在变大的不记，估计照旧（段短、报的位置一直没改对
    // 时，记了只会越记越小）。满 1 秒时有站稳的交站稳的，一个都没有才用这一次（第三版 2.7 第 4 条：
    // 60 帧时下一次查询已经过了 1 秒，以前直接丢掉；也不能用它盖掉站稳的，中间卡一下会被记进去）。
    // 交出去以后直接返回，不再按估计推算（2.7 第 8 条），排好的跳回按新样本再重算一次。
    if (since >= _measureAfter && !settling) _measLast = m;
    _measNow = m;
    if (since >= _measureFor) {
      _measLast ??= m;
      _commitMeasure();
      _replanOnce = true;
      return pos;
    }
    _anchored = false;
    if (!settling) return pos;
    // 用发命令时的估计，最多比确认那一刻量到的大 [_maxOverEstimate]（估计比真的大很多时，例如
    // 播着设新的 A、B，用的是别的段的，"二""三"跟着晚、甚至漏念；产品经理复查第 3 条）。
    var est = _measEst;
    // 偏前的是视频里的一段，慢放时折成的时间更长：封顶也跟着放大。
    final cap = _measCap;
    if (est > cap) est = cap;
    if (est <= m) return pos;
    _syncPos = _measTarget;
    _syncAt = _measCmd + est;
    _anchored = true;
    return _estimate;
  }

  /// 正在按"发命令的时刻 + 估计"推算位置（BUG-09 2.2）。
  bool _anchored = false;

  /// 两次量到的差这么多以内算"没变"（位置只报到毫秒，一帧的时刻也有误差）。慢慢改对的
  /// 0.1 秒改 9ms，比它大。
  static const Duration _measureTol = Duration(milliseconds: 4);

  /// 按估计推算、估计的走起来时刻还没到时，推算的位置在起点之前。算时刻（排跳转、排拍子）要用
  /// 这个不截的位置，不然少算了"还要等多久"（产品经理复查 0676569：短段每圈变短、"二"早）；
  /// 显示的位置不早于起点。
  Duration _shown(Duration p) => _anchored && p < _syncPos ? _syncPos : p;

  void _markSeek(Duration pos, {StartKind? kind, Duration? at}) {
    position.value = pos;
    _needSync = true;
    _beginSettle(pos, kind: kind, at: at);
  }

  Future<void> _tickBody() async {
    switch (_phase) {
      case PracticePhase.countdown:
        await _tickCountdown();
      case PracticePhase.resting:
        await _tickRest();
      case PracticePhase.playing:
        await _tickPlaying();
      case PracticePhase.idle:
      case PracticePhase.paused:
      case PracticePhase.finished:
        break;
    }
  }

  Future<void> _tickPlaying() async {
    final free = _freeRun || !practiceMode;
    final end = free ? player.duration - _endGuard : loopB;
    final (pos, exact) = await _playingPosition(end);
    if (_phase != PracticePhase.playing) return;
    final shown = _shown(pos);
    position.value = shown > player.duration ? player.duration : shown;
    // 循环练习中关掉循环、已经播过 B 点：这次练习到此为止，算自由播放。
    // 之后再打开循环或另选一段，遍数从头算（BUG-06 2.1）。
    if (!_freeRun && !practiceMode && _b != null && pos >= _b!) _freeRun = true;
    // 终点判定只用精确位置。
    if (!exact) return;

    if (free) {
      if (pos >= end) {
        await player.pause();
        _phase = PracticePhase.finished;
        _notify();
      }
      return;
    }
    // 快到 B 点、要直接跳回：按计时器提前"跳回延迟"发跳转命令（OPT-07 3.1）。
    _maybeScheduleJump(pos);
    // 查询期间用户可能改了 B 点，用最新的。计时器没赶上时（或跳回延迟为 0）还是到 B 点再跳。
    if (pos >= loopB) {
      // 刚跳回起点的一小段时间里，播放器可能还报着旧位置，不能算又到了一次 B 点。
      // 还没确认走起来时也一样（跳回延迟可能比 250ms 长，OPT-05）。
      if (_now < _ignoreEndUntil || _settling) return;
      await _onLoopEnd();
    }
  }

  Future<void> _tickCountdown() async {
    await _maybeLaunch(countdownPlayAt);
    if (_countWaiting && _now >= _countStart) {
      _countWaiting = false;
      _notify(); // 等完了，显示第一个数
    }
    if (_now < _deadline) return;
    _countdownRemaining--;
    if (_countdownRemaining <= 0) {
      _countdownRemaining = 0;
      await _play();
      return;
    }
    _deadline += _countInterval;
    if (_countdownRemaining == 1) _deadline -= _countLastGap;
    onCountTick?.call(_countdownRemaining);
    _notify();
  }

  Future<void> _tickRest() async {
    // 休息后直接播（不倒计时）时，视频提前起播（OPT-05）。
    if (!_countdownActiveFor(_loopIndex)) await _maybeLaunch(_deadline);
    if (_now >= _deadline) {
      _restRemaining = 0;
      if (_countdownActiveFor(_loopIndex)) {
        _beginCountdown();
      } else {
        await _play();
      }
      return;
    }
    final left = ((_deadline - _now).inMilliseconds / 1000).ceil();
    if (left != _restRemaining) {
      _restRemaining = left;
      _notify();
    }
  }

  // ---------------------------------------------------------------- 流程

  bool _countdownActiveFor(int loopIndex) {
    if (_config.countdownType == CountdownType.off) return false;
    return _config.countdownTrigger == CountdownTrigger.everyLoop ||
        loopIndex == 1;
  }

  /// 要提前发声时，整体等的时间再多留这么多：正好等于提前量的话，主线程稍微一忙第一声就来不及
  /// 提前（OPT-10 第二批验收第 6 条：36 次里 9 次晚 40～70ms）。只是开始数之前多等一下，
  /// 每一声和最后一声到第一拍的间隔不变。
  static const Duration countdownMargin = Duration(milliseconds: 50);

  Duration _countdownWait() {
    final lead = countdownLead?.call() ?? Duration.zero;
    if (lead <= Duration.zero) return Duration.zero;
    final d = lead + countdownMargin;
    return d > _maxCountdownWait ? _maxCountdownWait : d;
  }

  void _beginCountdown() {
    // 按拍倒计时需要 BPM；没有就退回按秒。
    final byBeats =
        _config.countdownType == CountdownType.beats && (_bpm ?? 0) > 0;
    if (byBeats) {
      // 慢放时节拍也同比例变慢。
      final beatMs = 60000 / (_bpm! * _currentSpeed);
      _countInterval = Duration(microseconds: (beatMs * 1000).round());
      _countdownRemaining = _config.countdownBeats;
      // 有网格时，最后一下之后正好一拍就是起点之后的第一拍（FEAT-03 2.4）。
      final g = _grid;
      _countLastGap = g == null
          ? Duration.zero
          : Duration(
              microseconds:
                  (gapToFirstBeat(g, _waitPoint).inMicroseconds / _currentSpeed)
                      .round(),
            );
      if (_countLastGap >= _countInterval) _countLastGap = Duration.zero;
    } else {
      _countInterval = const Duration(seconds: 1);
      _countdownRemaining = _config.countdownSeconds;
      _countLastGap = Duration.zero;
    }
    if (_countdownRemaining <= 0) _countdownRemaining = 1;
    _countByBeats = byBeats;
    _countdownTotal = _countdownRemaining;
    // 念的数接上起播后听到的第一拍（OPT-04 3.3）；没有网格时按老规则。
    final grid = _grid;
    _countNumbers = !byBeats
        ? const []
        : grid != null
        ? countdownNumbersBefore(grid, _waitPoint, _countdownTotal)
        : countdownNumbers(_countdownTotal);
    _phase = PracticePhase.countdown;
    _launched = false;
    // 字要提前念：先整体等一下，第一下也来得及（FEAT-05 3.1）。按秒倒计时用的滴答声不提前，不用等（录制页要提前，见 [countdownLeadForSeconds]）。
    final wait = byBeats || countdownLeadForSeconds
        ? _countdownWait()
        : Duration.zero;
    _countWaiting = wait > Duration.zero;
    _countStart = _now + wait;
    _deadline = _countStart + _countInterval;
    if (_countdownRemaining == 1) _deadline -= _countLastGap;
    onCountTick?.call(_countdownRemaining);
    _notify();
  }

  /// 播放中点的暂停，之后没跳过、没改速度：再播是接着放（第三版 2.6）。暂停以后拖动、退 / 进、
  /// ⟲、换段、逐帧都会跳转，再播时还没确认走起来（[_settling]），就不算；改速度在 [_applySpeed]
  /// 里清掉。
  bool _warm = false;

  /// [fresh]：用户点播放（不是倒计时、休息结束）。这时界面来不及提前安排第一拍，
  /// 先问 [preRoll] 要等多久再开始播（OPT-03 3.1）；视频要过"起播延迟"才真正走起来（OPT-05）。
  Future<void> _play({bool fresh = false}) async {
    // 先跳好再开始（BUG-08 2.1）：刚跳过（⟲、换段、退 / 进、自由播放从头、停着改了速度……）
    // 就等播放器解码到目标，再排第一拍、发播放命令。没跳过的不等。
    var ready = true;
    _abortedStart = false;
    final p = player;
    if (fresh && p is SeekAwarePort && (p as SeekAwarePort).seekBusy) {
      final mine = _runEpoch;
      if (mine != _startEpoch) return; // 还没开始等就已经被后来点的取代了
      // 点了开始就当场算"播放中"：按钮马上变成暂停，这时再点播放键就是停下。等的时候位置还
      // 没确认（[positionSettled] 是 false），节拍器不按位置念，第一拍只由 [preRoll] 排一次
      // （第一次验收第 9 条：暂停改速度马上继续，第一拍的字念了两遍）。
      _beginSettle(_settling ? _settleTarget : position.value);
      if (_phase != PracticePhase.playing) {
        _phase = PracticePhase.playing;
        _notify();
      }
      final cancel = Completer<void>();
      _waitCancel = cancel;
      ready = await Future.any<bool>([
        (p as SeekAwarePort).untilSeekDone(maxSeekWait),
        cancel.future.then((_) => false),
      ]);
      if (identical(_waitCancel, cancel)) _waitCancel = null;
      if (_disposed) return;
      // 等的时候又点了会决定"放不放、从哪放"的（2.1 第 4 条）：这次作废，不发播放命令、
      // 不出声；后面那个命令按它的意思处理（停下、再跳……）。
      if (mine != _startEpoch) {
        _abortedStart = true;
        return;
      }
    }
    final kind = _warm && !_settling ? StartKind.cont : StartKind.resume;
    _warm = false;
    final serial = ++_startSerial;
    final pre = preRoll;
    Duration? queried;
    if (fresh && pre != null) {
      // 刚跳转过时播放器可能还报旧位置（OPT-04 3.5），用跳转的目标。
      final from = _settling
          ? _settleTarget
          : (queried = await player.position());
      final d = pre(from, _currentSpeed, serial, _latency(kind));
      if (d > Duration.zero) await Future<void>.delayed(d);
      if (_disposed) return;
    }
    _phase = PracticePhase.playing;
    _needSync = true;
    if (_launched) {
      // 倒计时、休息结束前已经提前发了播放命令（OPT-05），确认从发命令那一刻算。
      _launched = false;
    } else {
      // 每次起播都从发命令这一刻重新确认、量起播延迟（OPT-05）。
      // 倒计时、休息结束时播放器还没跳好（起播估计是 0 时不会提前起播），量到的不记（2.3）。
      final busy = p is SeekAwarePort && (p as SeekAwarePort).seekBusy;
      // 从真正停下的位置算（复查第 2 条）：暂停命令要几十毫秒才做完，最后一帧的 [position]
      // 比真正停下的早，量到的起播会偏小这么多。
      var from = _settleTarget;
      if (!_settling) {
        from = queried ?? await player.position();
        position.value = from;
      }
      _beginSettle(from, kind: kind);
      await player.play();
      _afterPlayCommand();
      onPlayCommand?.call();
      if (busy) _sampleOk = false;
      // 等了 [maxSeekWait] 还没跳好：照常开始，这次量到的不记（2.1 第 3 条）。
      if (!ready) _sampleOk = false;
    }
    _notify();
  }

  /// 停着跳到这一段的起点，顺便量从发命令到跳好用了多久（BUG-08 2.4）。
  ///
  /// 本来就停在这一毫秒：播放器其实没跳（真插件的 isBuffering 会闪一下 1～3ms），不量，
  /// 不然会记成"跳好只要 3ms"（第一次验收）。返回是不是真的跳了；没跳又要倒计时 / 休息时，
  /// 由 [_probeWhileWaiting] 趁倒计时跳到旁边再跳回来量一次。
  Future<bool> _seekToStart(Duration start) async {
    final before = await player.position();
    await player.seekTo(start);
    final cmd = _now;
    final still = before.inMilliseconds == start.inMilliseconds;
    if (!still) _watchProbe(cmd, start, forProbe: false);
    return !still;
  }

  /// 倒计时 / 休息已经开始了、刚才其实没跳（本来就停在起点），这一段又还没有跳回的估计：
  /// 趁倒计时跳到旁边再跳回来，真的量一次（第一次验收第 8 条）。要在提前发播放命令之前量完。
  /// 不倒计时的不为了量去跳（会拖慢开始）。
  Future<void> _probeWhileWaiting(Duration start, bool moved) async {
    if (moved || onSeekProbe == null || player is! SeekAwarePort) return;
    if (!(needSeekProbe?.call(start) ?? false)) return;
    final aside = start + const Duration(milliseconds: 50) > player.duration
        ? start - const Duration(milliseconds: 50)
        : start + const Duration(milliseconds: 50);
    await player.seekTo(aside < Duration.zero ? Duration.zero : aside);
    await player.seekTo(start);
    final cmd = _now;
    _watchProbe(cmd, start, forProbe: true);
  }

  void _watchProbe(Duration cmd, Duration start, {required bool forProbe}) {
    final probe = onSeekProbe;
    final p = player;
    if (probe == null || p is! SeekAwarePort) return;
    final port = p as SeekAwarePort;
    if (!port.seekBusy) return;
    final epoch = _startEpoch;
    port.untilSeekDone(maxSeekWait).then((ok) {
      if (!ok || _disposed) return;
      // 专门为量而跳的：已经提前起播了、或者用户又点了别的，就不算。
      if (forProbe && (_launched || epoch != _startEpoch)) return;
      probe(_now - cmd, start);
    });
  }

  Future<void> _applySpeed(double s) async {
    final snapped = snapSpeed(s);
    // 走起来的头 1 秒里改速度：之后量的不算，有 0.2 秒以后的就记打断前那次（BUG-09 2.1）。
    if (snapped != _currentSpeed) {
      _commitMeasure();
      // 发了跳回 / 播放命令、还没走起来时改速度：量到的按新速度算不对，不记（复查第 4 条）。
      if (_settling) _sampleOk = false;
      if (_phase != PracticePhase.playing) _warm = false;
    }
    _currentSpeed = snapped;
    _needSync = true;
    await player.setSpeed(snapped);
  }

  Future<void> _applyLoopSpeed() => _applySpeed(
    _config.trainerEnabled
        ? _config.trainerSpeedFor(_loopIndex)
        : _config.speed,
  );

  /// 开始练：从这一遍的起点开始。[keep] 为 true 时是接着练（OPT-11 2.1），遍数、步数不动；
  /// 遍数还是 0（头半遍、重新设了点）的从第 1 遍开始。接着练只要倒计时没关就数，哪怕设的是
  /// "只在第 1 遍"：人要走回去。
  Future<void> _startPractice({bool keep = false}) async {
    _freeRun = false;
    _reframed = false;
    _warm = false;
    _cancelJump();
    if (!keep || _loopIndex < 1) _loopIndex = 1;
    _waitingNext = false;
    if (_stepIndex >= drillPlan.length) _stepIndex = 0;
    await player.pause();
    await _applyLoopSpeed();
    final start = startPoint;
    final moved = await _seekToStart(start);
    _markSeek(start);
    _ignoreEndUntil = Duration.zero;
    final countdown = keep
        ? _config.countdownType != CountdownType.off
        : _countdownActiveFor(1);
    if (countdown) {
      _beginCountdown();
      await _probeWhileWaiting(start, moved);
    } else {
      await _play(fresh: true);
    }
  }

  Future<void> _startFree() async {
    _freeRun = true;
    _loopIndex = 0;
    await _applySpeed(_config.speed);
    final pos = await player.position();
    if (pos >= player.duration - _endGuard) {
      await player.seekTo(Duration.zero);
      _markSeek(Duration.zero);
    }
    await _play(fresh: true);
  }

  Future<void> _onLoopEnd() async {
    _cancelJump();
    _commitIfMeasured(); // 段短时还没看满 1 秒：先记下，这一次跳回就用上（BUG-09 2.1）
    if (drilling) {
      await _onDrillLoopEnd();
      return;
    }
    final repeat = _config.repeatCount;
    if (repeat != 0 && _loopIndex >= repeat) {
      await _finish();
      return;
    }
    _loopIndex++;
    await _beginLoop();
  }

  /// 分解练习一遍结束：这一步还没练够就再来一遍，练够了进下一步，最后一步练完就结束。
  Future<void> _onDrillLoopEnd() async {
    final plan = drillPlan;
    if (_loopIndex < drillRepeat) {
      _loopIndex++;
      await _beginLoop();
      return;
    }
    if (_config.repeatCount == 0) {
      // 重复次数"无限"：每步练 3 遍后停在这一步开头，等用户点"下一步"。
      await player.pause();
      _phase = PracticePhase.idle;
      _waitingNext = true;
      final start = startPoint;
      await player.seekTo(start);
      _markSeek(start);
      onNotice?.call(
        _stepIndex >= plan.length - 1
            ? '最后一步练了 $manualDrillRepeat 遍，点"下一步"结束，或按播放再练'
            : '这一步练了 $manualDrillRepeat 遍，点"下一步"继续，或按播放再练',
      );
      _notify();
      return;
    }
    if (_stepIndex >= plan.length - 1) {
      await _finishDrill();
      return;
    }
    _stepIndex++;
    _loopIndex = 1;
    await _beginLoop();
  }

  Future<void> _finishDrill() async {
    await player.pause();
    _phase = PracticePhase.finished;
    _waitingNext = false;
    onNotice?.call(kPracticeDoneText);
    _notify();
  }

  /// 开始新的一遍（[_loopIndex] 已经更新）：按设置休息、倒计时，或直接跳回起点接着播。
  Future<void> _beginLoop() async {
    final start = startPoint;
    final needCountdown = _countdownActiveFor(_loopIndex);

    if (_config.restSeconds > 0 || needCountdown) {
      var moved = false;
      await _relocate(() async {
        await player.pause();
        await _applyLoopSpeed();
        moved = await _seekToStart(start);
        _markSeek(start);
      });
      if (_config.restSeconds > 0) {
        _phase = PracticePhase.resting;
        _launched = false;
        _restRemaining = _config.restSeconds;
        _deadline = _now + Duration(seconds: _config.restSeconds);
        _notify();
      } else {
        _beginCountdown();
      }
      await _probeWhileWaiting(start, moved);
      return;
    }

    // 不休息也不倒计时：直接跳回起点，不暂停。跳回延迟从发跳转命令算（OPT-05）。
    // 渐快练习：先设好这一遍的速度再跳（OPT-08 2.2、J2），A 点一走起来就是新速度，
    // 和节拍器按新速度排的第一拍对得上。
    // 编号先加：排好的第一拍就是这一次的，命令没做完时别把它取消。
    _startSerial++;
    await _relocate(() async {
      await _applyLoopSpeed();
      final cmd = _now;
      await player.seekTo(start);
      _markSeek(start, kind: StartKind.seek, at: cmd);
    });
    _ignoreEndUntil = _now + const Duration(milliseconds: 250);
    _notify();
  }

  Future<void> _finish() async {
    switch (_config.endAction) {
      case EndAction.stopAtB:
        await player.pause();
        final end = effectiveB;
        await player.seekTo(end);
        _markSeek(end);
        _phase = PracticePhase.finished;
      case EndAction.backToA:
        await player.pause();
        final start = effectiveA;
        await player.seekTo(start);
        _markSeek(start);
        _phase = PracticePhase.finished;
      case EndAction.continuePlaying:
        _freeRun = true;
    }
    if (_phase == PracticePhase.finished) onNotice?.call(kPracticeDoneText);
    _notify();
  }

  Future<void> _cancelToIdle() async {
    if (_phase == PracticePhase.finished) _leaveFinished();
    // 倒计时、休息最后已经提前发了播放命令（OPT-05），视频走了一点：暂停后回到起点（OPT-07 3.3）。
    final launched = _launched;
    _launched = false;
    _cancelJump();
    await player.pause();
    if (launched) {
      final start = _waitPoint;
      await player.seekTo(start);
      _markSeek(start);
    }
    _phase = PracticePhase.idle;
    _countdownRemaining = 0;
    _restRemaining = 0;
  }

  // ---------------------------------------------------------------- 用户动作

  /// 主播放键：未开始时开始，播放中暂停，暂停时继续，倒计时或休息中取消。
  Future<void> togglePlay() => _serialStart(() async {
    switch (_phase) {
      case PracticePhase.playing:
        _cancelJump();
        _commitMeasure(); // 走起来的头 1 秒里暂停（BUG-09 2.1）
        final moving = !_settling;
        await player.pause();
        _warm = moving;
        // 真正停在哪：暂停命令做完以后再查一次（第三版 2.6 第 3 条：暂停 → 改速度 → 马上继续时
        // 用的还是暂停前最后一帧的位置）。播着点的暂停，再播算"接着播"（[StartKind.cont]）。
        if (moving) position.value = await player.position();
        _phase = PracticePhase.paused;
        _reframed = false;
      case PracticePhase.paused:
        if (resumeFromStart) {
          await _startPractice(keep: true); // OPT-11 2.1 ②：这一遍不算练完，遍数不加
        } else {
          await _play(fresh: true);
        }
      case PracticePhase.countdown:
      case PracticePhase.resting:
        await _cancelToIdle();
      case PracticePhase.idle:
      case PracticePhase.finished:
        // 练完以后再按播放，分解练习从第一步开始；切后台停下的从当前这一步开头继续。
        if (_phase == PracticePhase.finished) _resetDrill();
        if (resumesProgress) {
          await _startPractice(keep: true); // OPT-11 2.1 ③
        } else if (practiceMode) {
          await _startPractice();
        } else {
          await _startFree();
        }
    }
    _notify();
  });

  int _restarts = 0;

  /// 从头再来：练习模式回到第 1 遍（含倒计时），否则回到视频开头。
  /// 连着点时，排着队的只做最后一次（FEAT-07 4.6）。
  Future<void> restart() {
    final mine = ++_restarts;
    return _serialMoveStart(() async {
      if (mine != _restarts) return;
      _dropPlanned();
      _resetDrill();
      if (practiceMode) {
        await _startPractice();
      } else {
        _freeRun = true; // 先记下：下面还没做完就打开循环，也要转成循环练习（BUG-06 2.1）
        await player.pause();
        await player.seekTo(Duration.zero);
        _markSeek(Duration.zero);
        await _startFree();
      }
      _notify();
    });
  }

  /// 要换到别处重新开始：排好的跳回不要了；视频可能已经提前起播（OPT-05），当作没有，
  /// 不然轮到开始时不会再发播放命令，画面停着不走。
  void _dropPlanned() {
    _cancelJump();
    _launched = false;
  }

  /// 倒计时、休息中重新等当前这一遍（FEAT-07 2.1 的"退"）：回到这一遍的起点，从头倒计时（从头休息）。
  /// 第几遍、分解练习第几步都不变。别的状态什么都不做。
  Future<void> rewait() => _serialStart(() async {
    final waiting = _phase;
    if (waiting != PracticePhase.countdown &&
        waiting != PracticePhase.resting) {
      return;
    }
    final start = _waitPoint;
    _phase = PracticePhase.paused; // 停好之前不给节拍器旧的开始时刻（[plannedStart]）
    _launched = false; // 视频可能已经提前起播了（OPT-05）
    await player.pause();
    await player.seekTo(start);
    _markSeek(start);
    // 第一拍的字可能已经提前念了。换个编号，节拍器才会给重新等完的这一次再排一遍。
    _startSerial++;
    if (waiting == PracticePhase.resting && _config.restSeconds > 0) {
      _phase = PracticePhase.resting;
      _restRemaining = _config.restSeconds;
      _deadline = _now + Duration(seconds: _config.restSeconds);
      _notify();
    } else if (waiting == PracticePhase.countdown ||
        _countdownActiveFor(_loopIndex)) {
      _beginCountdown();
    } else {
      await _play(fresh: true); // 休息中把休息改成了 0 秒
    }
  });

  /// 从当前位置直接播放，不倒计时、不循环（跟拍设置节拍时用）。
  Future<void> playFree() => _serialStart(() async {
    if (_phase == PracticePhase.playing && _freeRun) return;
    if (_phase == PracticePhase.countdown || _phase == PracticePhase.resting) {
      await _cancelToIdle();
    }
    await _startFree();
    _notify();
  });

  /// 起播、跳转后播放器已经报出真正在走的位置（OPT-04 3.5）。之前节拍器不按位置打拍子，
  /// 只响 OPT-03 提前安排好的第一拍。
  bool get positionSettled => !_settling && !_relocating;

  /// 此刻的视频位置：播放中按上次精确位置和速度推算（比逐帧更新的 [position] 更及时）。
  Duration get positionNow {
    final p = _shown(beatPosition);
    if (p < Duration.zero) return Duration.zero;
    return p > player.duration ? player.duration : p;
  }

  /// 算时刻用的位置（节拍器、排跳回）：刚走起来按估计推算时可能在起点之前，不截（BUG-09 2.2）。
  /// 这时起点之前的拍子不念，见 [beatFloor]。
  Duration get beatPosition {
    if (_phase != PracticePhase.playing) return position.value;
    if (_settling) return _settleTarget;
    if (_needSync) return position.value;
    return _estimate;
  }

  /// [beatPosition] 在起点之前时，起点（之前的拍子视频不会放到，不念）；平时 null。
  Duration? get beatFloor =>
      _phase == PracticePhase.playing && _anchored ? _syncPos : null;

  Future<void> stop() => _serialStart(() async {
    await _cancelToIdle();
    _notify();
  });

  /// 播放中退 / 进一个八拍（BUG-08 2.2）：先停、跳好、排好第一拍，再接着放；页面一直是
  /// "播放中"。没在播放时和 [seek] 一样。遍数、分解练习第几步、渐进加速的速度都不变。
  Future<void> moveTo(Duration target) {
    if (_phase != PracticePhase.playing) return seek(target);
    return _serialMoveStart(() async {
      // 连着点：后面又点了会决定"放不放、从哪放"的（下一下退 / 进是从这一下的目标接着算的），
      // 这一下就不做了，只有最后一下出声（FEAT-07 4.6）。改速度、点暂停以外的设置不算。
      if (_runEpoch != _startEpoch) return;
      _cancelJump();
      final t = _clamp(target);
      // 等命令的时候这一遍刚好播完，开始倒计时、休息了：这一遍已经算完，和倒计时里点"进"一样
      // 不动，照常从起点开始下一遍（不然下一遍从中间开始，BUG-09 2.7 第 10 条）。
      if (_phase == PracticePhase.countdown ||
          _phase == PracticePhase.resting) {
        return;
      }
      if (_phase != PracticePhase.playing) {
        await player.seekTo(t);
        _markSeek(t);
        _notify();
        return;
      }
      await player.pause();
      await player.seekTo(t);
      _markSeek(t);
      _ignoreEndUntil = Duration.zero;
      await _play(fresh: true);
      _notify();
    });
  }

  ///
  /// [byUser] 为 false：页面在微调、设点以后自己跳到新的点，不算用户拖（OPT-11 2.1 ②）。
  Future<void> seek(Duration target, {bool byUser = true}) => _serial(() async {
    _cancelJump();
    if (byUser) _reframed = false;
    var t = _clamp(target);
    // 循环练习播放中拖到这一遍的终点或以后（包括视频最末尾）：直接回到这一遍的起点接着放，
    // 不休息、不倒计时，遍数、步数都不变（OPT-11 2.5）。在发给播放器之前就换目标：先跳过去、
    // 走到终点再跳回的话，节拍器一过终点就念"一"；拖到最末尾时插件的"放完了"有时比跳回的
    // 命令晚到，会把跳回盖掉，画面停住不走。头半遍里的（还没开始算遍数）从这时起算第 1 遍。
    if (_phase == PracticePhase.playing && looping && t >= loopB) {
      if (_loopIndex == 0) {
        _loopIndex = 1;
        await _applyLoopSpeed();
      }
      t = startPoint;
    }
    if (_phase == PracticePhase.countdown || _phase == PracticePhase.resting) {
      await _cancelToIdle();
    }
    if (_phase == PracticePhase.finished) {
      _leaveFinished();
      _phase = PracticePhase.idle;
    }
    await player.seekTo(t);
    _markSeek(t);
    _ignoreEndUntil = Duration.zero;
    _notify();
  });

  /// 逐帧前进（+1）或后退（-1）；会先暂停。
  Future<void> stepFrame(int direction) => _serialStart(() async {
    _reframed = false;
    if (_phase == PracticePhase.playing) {
      _commitMeasure();
      await player.pause();
      _phase = PracticePhase.paused;
    } else if (_phase == PracticePhase.countdown ||
        _phase == PracticePhase.resting) {
      await _cancelToIdle();
    }
    final current = await player.position();
    final t = _clamp(current + frameStep * direction);
    await player.seekTo(t);
    _markSeek(t);
    _notify();
  });

  Future<void> setSpeed(double speed) => _serial(() async {
    _cancelJump();
    _config = _config.copyWith(speed: snapSpeed(speed));
    await _applySpeed(_config.speed);
    _notify();
  });

  /// 更新练习设置。速度变化立即生效；渐进加速在下一遍开始时接管速度，关掉就马上回到设置的速度。
  Future<void> updateConfig(PracticeConfig next) => _serial(() async {
    _cancelJump();
    final speedChanged =
        next.speed != _config.speed ||
        (_config.trainerEnabled && !next.trainerEnabled);
    final reframe =
        next.drillMode != _config.drillMode ||
        (!_config.trainerEnabled && next.trainerEnabled);
    if (next.drillMode != _config.drillMode) _resetDrill();
    if (reframe) _reframe(reset: true);
    _config = next;
    if (speedChanged) await _applySpeed(next.speed);
    _notify();
  });

  void setLoopEnabled(bool value) {
    _loopEnabled = value;
    if (value) _loopIfReady();
    _notify();
  }

  /// 自由播放中用户设好了 A、B（循环开着）：转成循环练习，画面不停（BUG-06 2.1）。
  /// 只由用户动 A、B 和循环开关的方法调用，所以跟拍、"播完继续播"不会自己变成循环。
  ///
  /// 遍数记成 0：到 B 点（或已经过了 B 点）时走和平时一样的段尾流程，回到 A 正好是第 1 遍，
  /// 休息、倒计时、渐进加速的档位、节拍器的跳转计划都不用另外处理。
  void _loopIfReady() {
    bool ready() => _freeRun && _loopEnabled && _a != null && _b != null;
    if (!ready()) return;
    // 排队：点播放、暂停可能还没执行完，等它做完再看是在播还是停着。
    _serial(() async {
      if (!ready()) return;
      _freeRun = false;
      _loopIndex = 0;
      _resetDrill();
      // 停着：留在原处，再点播放就从 A 点开始练。
      if (_phase == PracticePhase.paused) _phase = PracticePhase.idle;
      _notify();
    });
  }

  /// 去掉了点、凑不成一段了，或者关着循环时改了点：这次练习到此为止，改成自由播放
  /// （倒计时、休息照样数完）。不然只剩一个 A 点时播到视频末尾还会跳回来，
  /// 重新框好一段时遍数接着旧的算（BUG-06 2.1）。
  void _leaveLoop() {
    if (_loopEnabled && _a != null && _b != null) return;
    if (_phase == PracticePhase.idle || _phase == PracticePhase.finished) {
      return;
    }
    _freeRun = true;
    _loopIndex = 0;
  }

  /// 点"设 A"。离原来的点 4 拍以上（没有网格时 2 秒以上，原来没有 A 的也算）是换了一段，
  /// 从第 1 遍算；近的当微调（OPT-11 2.1 第 3、4 条）。
  void setA(Duration value) => _movePoint(true, value, nudge: false);

  /// 点"设 B"，规则同 [setA]。
  void setB(Duration value) => _movePoint(false, value, nudge: false);

  void _movePoint(bool isA, Duration value, {required bool nudge}) {
    _cancelJump();
    final t = _clamp(value);
    final old = isA ? _a : _b;
    final spot = _drillSpot();
    if (isA) {
      _a = t;
    } else {
      _b = t;
    }
    _normalizeAB();
    if (!nudge && _farMove(old, t)) {
      _resetDrill();
      _reframe(reset: true);
    } else {
      _reframe(reset: false);
      _remapDrill(spot);
    }
    if (!_loopEnabled) _leaveLoop();
    _loopIfReady();
    _notify();
  }

  /// 新的点离旧的够远，算重新设点（OPT-11 2.1 第 3 条）。比 3 拍半：对齐以后两个点总是差整拍，
  /// 取整、存盘会差出几毫秒，拿正好 4 拍比有时算到有时算不到。
  bool _farMove(Duration? old, Duration now) {
    if (old == null) return true;
    final g = _grid;
    if (g == null) return (now - old).abs() >= const Duration(seconds: 2);
    return (g.beatIndexAt(now) - g.beatIndexAt(old)).abs() >= 3.5;
  }

  /// 动过 A、B 或换了练法：暂停着的再点播放回起点（2.1 ②）。[reset] 为 true 时进度从第 1 遍算
  /// （2.1 第 3 条），当场记：正在倒计时、休息的记成 1，别的记成 0（播放中的到下一次回起点算第 1 遍，
  /// 第 5 条）。
  void _reframe({required bool reset}) {
    _reframed = true;
    if (!reset) return;
    _loopIndex =
        _phase == PracticePhase.countdown || _phase == PracticePhase.resting
        ? 1
        : 0;
  }

  /// 练完以后去了别处（停下、拖进度条）：进度没了，再点播放从第 1 遍、第 1 步算（2.1 第 3 条）。
  void _leaveFinished() {
    _loopIndex = 0;
    _resetDrill();
  }

  /// 分解练习现在练的这几个八拍（按时间），给微调以后重新认用（2.1 第 6 条）。
  ({Duration start, Duration end, bool whole})? _drillSpot() {
    final plan = drillPlan;
    if (plan.isEmpty) return null;
    final e = eights;
    final s = plan[_stepIndex.clamp(0, plan.length - 1)];
    return (
      start: e[s.first].start,
      end: e[s.last].end,
      whole: e.length > 1 && s.first == 0 && s.last == e.length - 1,
    );
  }

  /// 微调以后按新的 A、B 重新切八拍，接着练刚才那几个（OPT-11 2.1 第 6 条）：整段的还练整段；
  /// 其余的按时间认，和刚才重合最多的那一步（一样多的取短的）。都不重合了才回到第 1 步第 1 遍，
  /// 也不再等"下一步"。
  ///
  /// "重合最多"按重合的部分占两段合起来的比例比，不按重合的长度：整段（累加的后几步也是）总是把
  /// 刚才那个八拍整个包住，按长度比，A 挪 0.1 秒就会认成整段。
  void _remapDrill(({Duration start, Duration end, bool whole})? spot) {
    if (spot == null) return;
    final plan = drillPlan;
    final e = eights;
    int? pick;
    if (spot.whole && e.length > 1) {
      for (var i = plan.length - 1; i >= 0; i--) {
        if (plan[i].first == 0 && plan[i].last == e.length - 1) {
          pick = i;
          break;
        }
      }
    }
    if (pick == null) {
      var best = 0.0;
      var bestLen = Duration.zero;
      const tie = Duration(milliseconds: 1);
      for (var i = 0; i < plan.length; i++) {
        final s = e[plan[i].first].start;
        final t = e[plan[i].last].end;
        final from = s > spot.start ? s : spot.start;
        final to = t < spot.end ? t : spot.end;
        final ov = to - from;
        if (ov <= tie) continue;
        final union =
            (t > spot.end ? t : spot.end) - (s < spot.start ? s : spot.start);
        final r = ov.inMicroseconds / union.inMicroseconds;
        final len = t - s;
        if (pick == null ||
            r > best + 1e-6 ||
            ((r - best).abs() <= 1e-6 && len < bestLen)) {
          pick = i;
          best = r;
          bestLen = len;
        }
      }
    }
    if (pick == null) {
      _resetDrill();
      _reframe(reset: true);
      return;
    }
    _stepIndex = pick;
  }

  /// 整段换掉：A、B 一次设好，不经过中间状态（分两次设会被 [_normalizeAB] 交换或压短，BUG-06 2.2）。
  /// 传 null 就是没有这个点。
  ///
  /// [byUser] 为 false：只是网格换了，A、B 跟着对过去，不是用户在选段。正在自由播放的不转成
  /// 循环练习（[_loopIfReady]），不然跟拍完、练完接着放时会突然跳回 A（FEAT-07 2.2 第 7 条）。
  void setRange(Duration? a, Duration? b, {bool byUser = true}) {
    _cancelJump();
    _resetDrill();
    if (byUser) _reframe(reset: true);
    _a = a == null ? null : _clamp(a);
    _b = b == null ? null : _clamp(b);
    _normalizeAB();
    _leaveLoop();
    if (byUser) _loopIfReady();
    _notify();
  }

  /// 微调那一排（OPT-11 2.1 第 4 条）：不算换段，"±1 个八拍"也不算，遍数不变；分解练习按新的
  /// A、B 接着练刚才那几个八拍（第 6 条）。
  void nudgeA(Duration delta) {
    if (_a != null) _movePoint(true, _a! + delta, nudge: true);
  }

  void nudgeB(Duration delta) {
    if (_b != null) _movePoint(false, _b! + delta, nudge: true);
  }

  void clearAB() {
    _resetDrill();
    _reframe(reset: true);
    _a = null;
    _b = null;
    _leaveLoop();
    _notify();
  }

  /// 恢复上次离开这个视频时的状态（刚打开视频、还没播放时调用）。
  Future<void> restore({
    Duration? a,
    Duration? b,
    PracticeConfig? config,
    bool loopEnabled = true,
    double? bpm,
    BeatGrid? grid,
  }) => _serial(() async {
    _a = a == null ? null : _clamp(a);
    _b = b == null ? null : _clamp(b);
    _normalizeAB();
    if (config != null) _config = config;
    _loopEnabled = loopEnabled;
    _bpm = (bpm != null && bpm > 0) ? bpm : null;
    _grid = grid;
    _resetDrill();
    await _applySpeed(_config.speed);
    if (_a != null) {
      final start = startPoint;
      await player.seekTo(start);
      _markSeek(start);
    }
    _notify();
  });

  /// 载入一个保存的段落并停在它的起点。
  Future<void> loadSegment(Segment s) => _serialStart(() async {
    await _cancelToIdle();
    _a = _clamp(s.a);
    _b = _clamp(s.b);
    _normalizeAB();
    _config = s.config;
    _loopEnabled = true;
    _loopIndex = 0;
    _resetDrill();
    await _applySpeed(_config.speed);
    final start = startPoint;
    await _seekToStart(start);
    _markSeek(start);
    _notify();
  });

  /// 敲击测速。[at] 是每次敲击的单调时间。间隔超过 2 秒视为重新开始。
  void tapTempo(Duration at) {
    if (_taps.isNotEmpty && at - _taps.last > const Duration(seconds: 2)) {
      _taps.clear();
    }
    _taps.add(at);
    if (_taps.length > 8) _taps.removeAt(0);
    if (_taps.length >= 2) {
      final spanMs = (_taps.last - _taps.first).inMicroseconds / 1000;
      final avg = spanMs / (_taps.length - 1);
      if (avg > 0) _bpm = 60000 / avg;
    }
    _notify();
  }

  /// 节拍网格变了（FEAT-03）。分解练习进行中时停下、回到第一步，并提示。
  void setGrid(BeatGrid? grid) {
    if (grid == _grid) return;
    final wasDrilling =
        drilling &&
        !_freeRun &&
        (_phase == PracticePhase.playing ||
            _phase == PracticePhase.paused ||
            _phase == PracticePhase.countdown ||
            _phase == PracticePhase.resting);
    _grid = grid;
    _bpm = grid?.bpm;
    _taps.clear();
    _resetDrill();
    // 选了分解练习时节拍变了，回到第 1 步第 1 遍（FEAT-03 第 4 节、OPT-11 2.1 第 3 条）；没选的
    // A、B 跟着对齐，进度不丢。
    if (_config.drillMode != DrillMode.off) _loopIndex = 0;
    if (wasDrilling) {
      _serial(() async {
        await _cancelToIdle();
        final start = startPoint;
        await player.seekTo(start);
        _markSeek(start);
        _notify();
      });
      onNotice?.call(kGridChangedText);
    }
    _notify();
  }

  /// 分解练习跳到上一步（−1）或下一步（+1）。正在练时直接开始那一步（按设置倒计时），
  /// 没在练时停在那一步的开头。在最后一步点"下一步"等于练完。
  Future<void> jumpStep(int delta) => _serialMoveStart(() async {
    final plan = drillPlan;
    if (plan.isEmpty) return;
    final running =
        _waitingNext ||
        _phase == PracticePhase.playing ||
        _phase == PracticePhase.countdown ||
        _phase == PracticePhase.resting;
    final target = _stepIndex + delta;
    if (target < 0) return;
    if (running) _dropPlanned();
    if (target >= plan.length) {
      if (running) await _finishDrill();
      return;
    }
    _stepIndex = target;
    _waitingNext = false;
    _loopIndex = running ? 1 : 0;
    _freeRun = false;
    await player.pause();
    if (running) {
      await _applyLoopSpeed();
      final start = startPoint;
      await player.seekTo(start);
      _markSeek(start);
      _ignoreEndUntil = Duration.zero;
      if (_countdownActiveFor(1)) {
        _beginCountdown();
      } else {
        await _play(fresh: true);
      }
    } else {
      _phase = PracticePhase.idle;
      final start = startPoint;
      await player.seekTo(start);
      _markSeek(start);
    }
    _notify();
  });

  void _resetDrill() {
    _stepIndex = 0;
    _waitingNext = false;
  }

  // ---------------------------------------------------------------- 倒计时（给界面用）

  /// 这次倒计时是按拍走的。
  bool get countdownByBeats => _countByBeats;

  /// 这次倒计时一共几下。
  int get countdownTotal => _countdownTotal;

  /// 倒计时每一下的时刻（和 [clock] 同一个时钟）。最后一下之后到开始播放可能少于一拍（起点不在拍子上时）。
  List<Duration> get countdownTimes => [
    for (var k = 0; k < _countdownTotal; k++) _countStart + _countInterval * k,
  ];

  /// 开始播放的时刻。
  Duration get countdownPlayAt =>
      _countStart + _countInterval * _countdownTotal - _countLastGap;

  /// 按拍倒计时每一下念的数：起播后第一拍之前那几拍的真实拍号（OPT-04 3.3）；不是按拍倒计时为空。
  List<int> get countdownNumberList => _countNumbers;

  /// 倒计时开始前还在等（字要提前念，FEAT-05 3.1）：这时还不显示数字。
  bool get countdownWaiting =>
      _phase == PracticePhase.countdown && _countWaiting && _now < _countStart;

  /// 按拍倒计时时，现在显示 / 念的数；不是按拍倒计时为 null。
  int? get countdownNumber {
    if (_phase != PracticePhase.countdown || !_countByBeats) return null;
    if (countdownWaiting) return null;
    final nums = _countNumbers;
    if (nums.isEmpty) return null;
    final i = (_countdownTotal - _countdownRemaining).clamp(0, nums.length - 1);
    return nums[i];
  }

  void setBpm(double? value) {
    _bpm = (value != null && value > 0) ? value : null;
    _taps.clear();
    _notify();
  }

  // ---------------------------------------------------------------- 工具

  Duration _clamp(Duration d) {
    if (d < Duration.zero) return Duration.zero;
    if (d > player.duration) return player.duration;
    return d;
  }

  /// 保证 A 在 B 之前，且两点至少相隔 [kMinSegment]。
  void _normalizeAB() {
    if (_a == null || _b == null) return;
    if (_b! < _a!) {
      final t = _a;
      _a = _b;
      _b = t;
    }
    if (_b! - _a! < kMinSegment) {
      _b = _a! + kMinSegment;
      if (_b! > player.duration) {
        _b = player.duration;
        final pulled = player.duration - kMinSegment;
        _a = pulled < Duration.zero ? Duration.zero : pulled;
      }
    }
  }

  @override
  void dispose() {
    // 排队中的动作可能还会写一次 position，等队列跑完再销毁它。
    _disposed = true;
    _cancelJump();
    _chain.whenComplete(position.dispose);
    super.dispose();
  }
}

/// 节拍器要提前知道的"下一次开始播放"（OPT-03 3.1）。
class PlannedStart {
  const PlannedStart({
    required this.from,
    required this.at,
    required this.speed,
    required this.serial,
  });

  /// 从视频的哪里开始播。
  final Duration from;

  /// 什么时候开始（和引擎的时钟同一个时间）。
  final Duration at;
  final double speed;

  /// 这是第几次开始，和 [PracticeEngine.startSerial] 对应。
  final int serial;

  @override
  String toString() => 'PlannedStart($from @ $at ×$speed #$serial)';
}
