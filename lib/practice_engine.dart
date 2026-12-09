import 'package:flutter/foundation.dart';

import 'models.dart';

/// 引擎对播放器的全部要求。界面里由 video_player 实现，测试里由假播放器实现。
abstract class PlayerPort {
  Duration get duration;
  Future<Duration> position();
  Future<void> play();
  Future<void> pause();
  Future<void> seekTo(Duration position);
  Future<void> setSpeed(double speed);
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

  PracticePhase _phase = PracticePhase.idle;
  PracticePhase get phase => _phase;

  /// 当前是第几遍，从 1 开始；自由播放时为 0。
  int _loopIndex = 0;
  int get loopIndex => _loopIndex;

  int _countdownRemaining = 0;
  int get countdownRemaining => _countdownRemaining;

  int _restRemaining = 0;
  int get restRemaining => _restRemaining;

  double _currentSpeed = 1.0;
  double get currentSpeed => _currentSpeed;

  /// 设了 A 或 B 且开着循环时，按"练习"方式播放；否则就是普通播放。
  bool get practiceMode => _loopEnabled && (_a != null || _b != null);

  Duration _lastTick = Duration.zero;
  Duration get _now => clock?.call() ?? _lastTick;

  // 播放位置：平台通道查询有开销，平时按速度推算，每隔一会儿或接近终点时再精确查。
  Duration _syncPos = Duration.zero;
  Duration _syncAt = Duration.zero;
  bool _needSync = true;
  static const Duration _syncEvery = Duration(milliseconds: 250);
  static const Duration _nearEnd = Duration(seconds: 1);

  Duration _deadline = Duration.zero;
  Duration _countInterval = const Duration(seconds: 1);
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
  Duration get startPoint {
    final lead = Duration(milliseconds: (_config.leadInSeconds * 1000).round());
    final s = effectiveA - lead;
    return s < Duration.zero ? Duration.zero : s;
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
    if (!_needSync && _now - _syncAt < _syncEvery) {
      final guess = _estimate;
      if (guess < end - _nearEnd) return (guess, false);
    }
    final pos = await player.position();
    _syncPos = pos;
    _syncAt = _now;
    _needSync = false;
    return (pos, true);
  }

  void _markSeek(Duration pos) {
    position.value = pos;
    _needSync = true;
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
    final end = free ? player.duration - _endGuard : effectiveB;
    final (pos, exact) = await _playingPosition(end);
    if (_phase != PracticePhase.playing) return;
    position.value = pos > player.duration ? player.duration : pos;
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
    // 查询期间用户可能改了 B 点，用最新的。
    if (pos >= effectiveB) {
      // 刚跳回起点的一小段时间里，播放器可能还报着旧位置，不能算又到了一次 B 点。
      if (_now < _ignoreEndUntil) return;
      await _onLoopEnd();
    }
  }

  Future<void> _tickCountdown() async {
    if (_now < _deadline) return;
    _countdownRemaining--;
    if (_countdownRemaining <= 0) {
      _countdownRemaining = 0;
      await _play();
      return;
    }
    _deadline += _countInterval;
    onCountTick?.call(_countdownRemaining);
    _notify();
  }

  Future<void> _tickRest() async {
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

  void _beginCountdown() {
    // 按拍倒计时需要 BPM；没有就退回按秒。
    final byBeats =
        _config.countdownType == CountdownType.beats && (_bpm ?? 0) > 0;
    if (byBeats) {
      // 慢放时节拍也同比例变慢。
      final beatMs = 60000 / (_bpm! * _currentSpeed);
      _countInterval = Duration(microseconds: (beatMs * 1000).round());
      _countdownRemaining = _config.countdownBeats;
    } else {
      _countInterval = const Duration(seconds: 1);
      _countdownRemaining = _config.countdownSeconds;
    }
    if (_countdownRemaining <= 0) _countdownRemaining = 1;
    _phase = PracticePhase.countdown;
    _deadline = _now + _countInterval;
    onCountTick?.call(_countdownRemaining);
    _notify();
  }

  Future<void> _play() async {
    _phase = PracticePhase.playing;
    _needSync = true;
    await player.play();
    _notify();
  }

  Future<void> _applySpeed(double s) async {
    final snapped = snapSpeed(s);
    _currentSpeed = snapped;
    _needSync = true;
    await player.setSpeed(snapped);
  }

  Future<void> _applyLoopSpeed() => _applySpeed(
    _config.trainerEnabled
        ? _config.trainerSpeedFor(_loopIndex)
        : _config.speed,
  );

  Future<void> _startPractice() async {
    _freeRun = false;
    _loopIndex = 1;
    await player.pause();
    await _applyLoopSpeed();
    final start = startPoint;
    await player.seekTo(start);
    _markSeek(start);
    _ignoreEndUntil = Duration.zero;
    if (_countdownActiveFor(1)) {
      _beginCountdown();
    } else {
      await _play();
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
    await _play();
  }

  Future<void> _onLoopEnd() async {
    final repeat = _config.repeatCount;
    if (repeat != 0 && _loopIndex >= repeat) {
      await _finish();
      return;
    }
    _loopIndex++;
    final start = startPoint;
    final needCountdown = _countdownActiveFor(_loopIndex);

    if (_config.restSeconds > 0 || needCountdown) {
      await player.pause();
      await _applyLoopSpeed();
      await player.seekTo(start);
      _markSeek(start);
      if (_config.restSeconds > 0) {
        _phase = PracticePhase.resting;
        _restRemaining = _config.restSeconds;
        _deadline = _now + Duration(seconds: _config.restSeconds);
        _notify();
      } else {
        _beginCountdown();
      }
      return;
    }

    // 不休息也不倒计时：直接跳回起点，不暂停。
    await player.seekTo(start);
    _markSeek(start);
    _ignoreEndUntil = _now + const Duration(milliseconds: 250);
    await _applyLoopSpeed();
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
    _notify();
  }

  Future<void> _cancelToIdle() async {
    await player.pause();
    _phase = PracticePhase.idle;
    _countdownRemaining = 0;
    _restRemaining = 0;
  }

  // ---------------------------------------------------------------- 用户动作

  /// 主播放键：未开始时开始，播放中暂停，暂停时继续，倒计时或休息中取消。
  Future<void> togglePlay() => _serial(() async {
    switch (_phase) {
      case PracticePhase.playing:
        await player.pause();
        _phase = PracticePhase.paused;
      case PracticePhase.paused:
        await _play();
      case PracticePhase.countdown:
      case PracticePhase.resting:
        await _cancelToIdle();
      case PracticePhase.idle:
      case PracticePhase.finished:
        if (practiceMode) {
          await _startPractice();
        } else {
          await _startFree();
        }
    }
    _notify();
  });

  /// 从头再来：练习模式回到第 1 遍（含倒计时），否则回到视频开头。
  Future<void> restart() => _serial(() async {
    if (practiceMode) {
      await _startPractice();
    } else {
      await player.pause();
      await player.seekTo(Duration.zero);
      _markSeek(Duration.zero);
      await _startFree();
    }
    _notify();
  });

  /// 从当前位置直接播放，不倒计时、不循环（跟拍设置节拍时用）。
  Future<void> playFree() => _serial(() async {
    if (_phase == PracticePhase.playing && _freeRun) return;
    if (_phase == PracticePhase.countdown || _phase == PracticePhase.resting) {
      await _cancelToIdle();
    }
    await _startFree();
    _notify();
  });

  /// 此刻的视频位置：播放中按上次精确位置和速度推算（比逐帧更新的 [position] 更及时）。
  Duration get positionNow {
    if (_phase != PracticePhase.playing || _needSync) return position.value;
    final p = _estimate;
    if (p < Duration.zero) return Duration.zero;
    return p > player.duration ? player.duration : p;
  }

  Future<void> stop() => _serial(() async {
    await _cancelToIdle();
    _notify();
  });

  Future<void> seek(Duration target) => _serial(() async {
    final t = _clamp(target);
    if (_phase == PracticePhase.countdown || _phase == PracticePhase.resting) {
      await _cancelToIdle();
    }
    if (_phase == PracticePhase.finished) _phase = PracticePhase.idle;
    await player.seekTo(t);
    _markSeek(t);
    _ignoreEndUntil = Duration.zero;
    _notify();
  });

  /// 逐帧前进（+1）或后退（-1）；会先暂停。
  Future<void> stepFrame(int direction) => _serial(() async {
    if (_phase == PracticePhase.playing) {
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
    _config = _config.copyWith(speed: snapSpeed(speed));
    await _applySpeed(_config.speed);
    _notify();
  });

  /// 更新练习设置。速度变化立即生效；渐进加速在下一遍开始时接管速度。
  Future<void> updateConfig(PracticeConfig next) => _serial(() async {
    final speedChanged = next.speed != _config.speed;
    _config = next;
    if (speedChanged) await _applySpeed(next.speed);
    _notify();
  });

  void setLoopEnabled(bool value) {
    _loopEnabled = value;
    _notify();
  }

  void setA(Duration value) {
    _a = _clamp(value);
    _normalizeAB();
    _notify();
  }

  void setB(Duration value) {
    _b = _clamp(value);
    _normalizeAB();
    _notify();
  }

  void nudgeA(Duration delta) {
    if (_a != null) setA(_a! + delta);
  }

  void nudgeB(Duration delta) {
    if (_b != null) setB(_b! + delta);
  }

  void clearAB() {
    _a = null;
    _b = null;
    _notify();
  }

  /// 恢复上次离开这个视频时的状态（刚打开视频、还没播放时调用）。
  Future<void> restore({
    Duration? a,
    Duration? b,
    PracticeConfig? config,
    bool loopEnabled = true,
    double? bpm,
  }) => _serial(() async {
    _a = a == null ? null : _clamp(a);
    _b = b == null ? null : _clamp(b);
    _normalizeAB();
    if (config != null) _config = config;
    _loopEnabled = loopEnabled;
    _bpm = (bpm != null && bpm > 0) ? bpm : null;
    await _applySpeed(_config.speed);
    if (_a != null) {
      final start = startPoint;
      await player.seekTo(start);
      _markSeek(start);
    }
    _notify();
  });

  /// 载入一个保存的段落并停在它的起点。
  Future<void> loadSegment(Segment s) => _serial(() async {
    await _cancelToIdle();
    _a = _clamp(s.a);
    _b = _clamp(s.b);
    _normalizeAB();
    _config = s.config;
    _loopEnabled = true;
    _loopIndex = 0;
    await _applySpeed(_config.speed);
    final start = startPoint;
    await player.seekTo(start);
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
    _chain.whenComplete(position.dispose);
    super.dispose();
  }
}
