import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'beat_grid.dart';

/// 节拍器声音的载入状态。
enum ClickStatus { loading, ready, failed }

/// 节拍器的三种声音：重音、次重音、轻音。
///
/// 由原生端 ClickPlayer 发声，有两种方式（BUG-02）：
/// - `pool`：系统 SoundPool，三种声音预先载入，每一拍只发一次播放命令；
/// - `track`：常驻 AudioTrack，自己混音。SoundPool 载不进或放不出声时兜底。
///
/// 都走媒体音量，不抢音频焦点。载入和每一拍的播放结果都会检查：
/// 载入失败会重试并换方式，仍然失败时 [status] 为 [ClickStatus.failed]，界面据此提示用户；
/// 播放连续失败时自动重新载入。
class ClickSound extends ChangeNotifier {
  ClickSound({MethodChannel? channel})
    : _ch = channel ?? const MethodChannel('dance_coach/native');

  final MethodChannel _ch;

  /// 给用户看的失败提示（需求 BUG-02 4.1）。
  static const failedMessage = '节拍器声音加载失败，请重启 App；仍不行请反馈手机型号';

  ClickStatus _status = ClickStatus.loading;
  ClickStatus get status => _status;

  /// 正在用的发声方式：`pool` 或 `track`。
  String? _engine;
  String? get engine => _engine;

  /// 最近一次失败的原因（写日志、给开发者看）。
  String? _error;
  String? get error => _error;

  bool _compat = false;
  bool _disposed = false;
  int _loadSeq = 0;
  int _failStreak = 0;
  Future<void>? _loading;

  /// 连续这么多拍播放失败就重新载入。
  static const _failLimit = 2;
  static const _loadTimeout = Duration(seconds: 4);

  /// 三档音高明显不同；声音带泛音、比倒计时滴答声更长更响，音乐很吵时也听得清。
  static const _spec = {
    ClickLevel.strong: 1760.0,
    ClickLevel.medium: 1320.0,
    ClickLevel.weak: 1100.0,
  };

  /// 同一个音量设置下三档的相对响度。轻音也不能太轻，否则被音乐盖住。
  static const _gain = {
    ClickLevel.strong: 1.0,
    ClickLevel.medium: 0.9,
    ClickLevel.weak: 0.8,
  };

  /// 载入声音。[compat] 为 true 时先用 AudioTrack（"兼容发声"开关）。
  /// 每种方式试两次，都不行再换另一种。
  Future<void> init({bool compat = false}) {
    _compat = compat;
    final order = compat ? ['track', 'pool'] : ['pool', 'track'];
    return _loading = _load(order, attempts: 2);
  }

  /// 换发声方式（"兼容发声"开关改了）。
  Future<void> setCompat(bool compat) async {
    if (compat == _compat && _status != ClickStatus.failed) return;
    await init(compat: compat);
  }

  Future<void> _load(List<String> order, {required int attempts}) async {
    final seq = ++_loadSeq;
    _set(ClickStatus.loading);
    final wavs = [
      for (final level in ClickLevel.values) clickWav(frequency: _spec[level]!),
    ];
    final problems = <String>[];
    for (final mode in order) {
      for (var i = 0; i < attempts; i++) {
        if (_disposed || seq != _loadSeq) return;
        try {
          final r = await _ch
              .invokeMapMethod<String, Object?>('clickLoad', {
                'wavs': wavs,
                'mode': mode,
              })
              .timeout(_loadTimeout);
          if (seq != _loadSeq) return;
          if (r?['ok'] == true) {
            _engine = r?['engine'] as String? ?? mode;
            _error = problems.isEmpty ? null : problems.join('；');
            _failStreak = 0;
            if (problems.isNotEmpty) {
              debugPrint('ClickSound: loaded with $_engine after: $_error');
            }
            _set(ClickStatus.ready);
            return;
          }
          problems.add('$mode: ${r?['detail'] ?? '未知原因'}');
        } on TimeoutException {
          problems.add('$mode: 超时');
        } catch (e) {
          problems.add('$mode: $e');
        }
      }
    }
    if (seq != _loadSeq) return;
    _engine = null;
    _error = problems.join('；');
    debugPrint('ClickSound: load failed: $_error');
    _set(ClickStatus.failed);
  }

  /// 节拍器每一拍调用。不等结果；失败会计数，连续失败就重新载入。
  void play(ClickLevel level, double volume) {
    if (volume <= 0) return;
    if (_status != ClickStatus.ready) {
      _onPlayFailed('声音没有载入（$_status）');
      return;
    }
    unawaited(_playNow(level, volume));
  }

  Future<bool> _playNow(ClickLevel level, double volume) async {
    final v = (volume * _gain[level]!).clamp(0.0, 1.0);
    bool ok;
    String? why;
    try {
      ok =
          await _ch.invokeMethod<bool>('clickPlay', {
            'level': ClickLevel.values.indexOf(level),
            'volume': v,
          }) ??
          false;
      if (!ok) why = '系统没有接受播放（$_engine）';
    } catch (e) {
      ok = false;
      why = '$e';
    }
    if (ok) {
      _failStreak = 0;
    } else {
      _onPlayFailed(why!);
    }
    return ok;
  }

  void _onPlayFailed(String why) {
    if (_disposed) return;
    _failStreak++;
    debugPrint('ClickSound: play failed ($_failStreak): $why');
    if (_failStreak < _failLimit || _status == ClickStatus.loading) return;
    _failStreak = 0;
    // 重新载入一次：原来用 SoundPool 的先再试 SoundPool，再换 AudioTrack。
    final first = _engine ?? (_compat ? 'track' : 'pool');
    final second = first == 'pool' ? 'track' : 'pool';
    _loading = _load([first, second], attempts: 1);
  }

  /// "试听"：不播视频，按 [volume] 依次响重音、次重音、轻音各一声。
  /// 返回三声是否都播放成功；没载入好时先重新载入一次。
  Future<bool> preview(
    double volume, {
    Duration gap = const Duration(milliseconds: 450),
  }) async {
    if (_status == ClickStatus.loading) await _loading;
    if (_status == ClickStatus.failed) await init(compat: _compat);
    if (_status != ClickStatus.ready) return false;
    var all = true;
    for (final level in ClickLevel.values) {
      final ok = await _playNow(level, volume <= 0 ? 0.0 : volume);
      all = all && ok;
      if (level != ClickLevel.values.last) await Future<void>.delayed(gap);
    }
    return all;
  }

  void _set(ClickStatus s) {
    if (_disposed) return;
    _status = s;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _loadSeq++;
    _ch.invokeMethod<void>('clickRelease').catchError((Object _) {});
    super.dispose();
  }

  /// 节拍器的一声：约 80 毫秒，起音很快、衰减较慢，基音加上二、三次泛音，
  /// 接近满幅（像敲木鱼/拍子器），比纯正弦"嘀"更容易从音乐里听出来。
  @visibleForTesting
  static Uint8List clickWav({
    required double frequency,
    int sampleRate = 44100,
    int milliseconds = 80,
  }) {
    final samples = sampleRate * milliseconds ~/ 1000;
    final dataBytes = samples * 2;
    final data = ByteData(44 + dataBytes);

    void ascii(int offset, String s) {
      for (var i = 0; i < s.length; i++) {
        data.setUint8(offset + i, s.codeUnitAt(i));
      }
    }

    ascii(0, 'RIFF');
    data.setUint32(4, 36 + dataBytes, Endian.little);
    ascii(8, 'WAVE');
    ascii(12, 'fmt ');
    data.setUint32(16, 16, Endian.little);
    data.setUint16(20, 1, Endian.little); // PCM
    data.setUint16(22, 1, Endian.little); // 单声道
    data.setUint32(24, sampleRate, Endian.little);
    data.setUint32(28, sampleRate * 2, Endian.little);
    data.setUint16(32, 2, Endian.little);
    data.setUint16(34, 16, Endian.little);
    ascii(36, 'data');
    data.setUint32(40, dataBytes, Endian.little);

    const attack = 0.002; // 2 毫秒起音，避免爆音
    for (var i = 0; i < samples; i++) {
      final t = i / sampleRate;
      final env = (t < attack ? t / attack : 1.0) * math.exp(-t * 28);
      final w = 2 * math.pi * frequency * t;
      final v = (0.65 * math.sin(w) + 0.25 * math.sin(2 * w) + 0.1 * math.sin(3 * w)) *
          env *
          0.98;
      data.setInt16(44 + i * 2, (v.clamp(-1.0, 1.0) * 32767).round(), Endian.little);
    }
    return data.buffer.asUint8List();
  }
}


/// 节拍网格和节拍器设置。网格按视频保存（存在练习状态里），设置是全局的。
class BeatController extends ChangeNotifier {
  BeatGrid? _grid;
  BeatGrid? get grid => _grid;

  /// 网格是从旧数据推出来的，起拍点可能不准。
  bool _legacy = false;
  bool get legacy => _legacy;

  MetronomeSettings _settings = const MetronomeSettings();
  MetronomeSettings get settings => _settings;

  /// 节拍器真正在响：开着并且有网格。
  bool get active => _settings.enabled && _grid != null;

  /// 换视频时调用。新视频没有网格时自动关掉节拍器。
  void load(BeatGrid? grid, {bool legacy = false}) {
    _grid = grid;
    _legacy = grid != null && legacy;
    if (grid == null && _settings.enabled) {
      _settings = _settings.copyWith(enabled: false);
    }
    notifyListeners();
  }

  void setGrid(BeatGrid? grid) {
    _grid = grid;
    _legacy = false;
    notifyListeners();
  }

  void loadSettings(MetronomeSettings s) {
    // 启动时视频可能还没载入（还没有网格），不能因此把用户打开的节拍器关掉；
    // 没有网格时 [active] 本来就是 false，不会响。
    _settings = s;
    notifyListeners();
  }

  void updateSettings(MetronomeSettings s) {
    _settings = s;
    notifyListeners();
  }
}

/// 按视频位置打拍子：视频播到每一拍的位置时响一声。
///
/// 不另外起计时器单独打拍子，而是每帧看视频位置：离下一拍不到一帧时，
/// 用短定时器精确到那一刻发声。慢放快放、拖动、AB 跳回、暂停继续都自动对齐。
class MetronomeDriver {
  MetronomeDriver(this.play);

  /// 发出一声（ClickSound.play），测试时可以换成记录。
  final void Function(ClickLevel level, double volume) play;

  int? _lastFired;
  Duration? _lastPos;
  Duration _lastWall = Duration.zero;
  Timer? _pending;
  int? _pendingIndex;

  /// 发声提前安排的窗口：比一帧稍长，保证每一拍都能在前一帧安排好。
  static const Duration _window = Duration(milliseconds: 40);

  /// 位置和预期差这么多就当作跳转了（拖动、AB 跳回）。
  static const Duration _jump = Duration(milliseconds: 150);

  /// 跳转后，刚刚过去这么一点的拍子仍然要响（例如 A 点正好在拍子上）。
  static const Duration _catchUp = Duration(milliseconds: 25);

  void reset() {
    _pending?.cancel();
    _pending = null;
    _pendingIndex = null;
    _lastFired = null;
    _lastPos = null;
  }

  /// 每帧调用。[playing] 为 false（暂停、倒计时、休息）时不响。
  void onFrame({
    required BeatGrid? grid,
    required MetronomeSettings settings,
    required Duration position,
    required double speed,
    required bool playing,
    required Duration wall,
  }) {
    if (!playing || grid == null || !settings.enabled || speed <= 0) {
      reset();
      return;
    }
    final last = _lastPos;
    if (last != null) {
      final expected =
          last +
          Duration(
            microseconds: ((wall - _lastWall).inMicroseconds * speed).round(),
          );
      if ((position - expected).abs() > _jump) reset();
    }
    _lastPos = position;
    _lastWall = wall;

    final lead = Duration(
      microseconds: (settings.soundLeadMs * 1000 * speed).round(),
    );
    final effective = position + lead;
    _lastFired ??=
        grid.beatIndexAt(effective - _catchUp * speed).ceil() - 1;

    final next = _lastFired! + 1;
    if (_pendingIndex == next) return;
    final gapVideo = grid.beatTime(next) - effective;
    final delay = Duration(
      microseconds: (gapVideo.inMicroseconds / speed).round(),
    );
    if (delay > _window) return;
    if (delay < -const Duration(milliseconds: 60)) {
      // 错过太久（卡顿），不补响，直接跳到下一拍。
      _lastFired = next;
      return;
    }
    final beat = grid.beat(next);
    final level = clickLevelFor(beat.number, settings.accent, grid.beatsPerBar);
    final volume = settings.volume;
    _pendingIndex = next;
    _pending?.cancel();
    _pending = Timer(delay.isNegative ? Duration.zero : delay, () {
      _pending = null;
      _pendingIndex = null;
      _lastFired = next;
      play(level, volume);
    });
  }

  void dispose() => reset();
}
