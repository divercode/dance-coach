import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../tick_sound.dart';
import 'beat_grid.dart';

/// 节拍器的三种声音：重音、次重音、轻音。和倒计时滴答声一样不抢音频焦点，
/// 视频原声不会变小或中断。
class ClickSound {
  final Map<ClickLevel, AudioPlayer> _players = {
    for (final l in ClickLevel.values) l: AudioPlayer(),
  };
  final Map<ClickLevel, String> _paths = {};
  bool _ready = false;

  Future<void> init() async {
    try {
      final dir = await getTemporaryDirectory();
      // 短促、高频，视频原声很响时也听得清；三档音高明显不同。
      const spec = {
        ClickLevel.strong: (1760.0, 1.0),
        ClickLevel.medium: (1320.0, 0.8),
        ClickLevel.weak: (990.0, 0.6),
      };
      for (final MapEntry(key: level, value: (freq, _)) in spec.entries) {
        final path = '${dir.path}/click_${level.name}.wav';
        await File(path).writeAsBytes(
          TickSound.beepWav(frequency: freq, milliseconds: 45, decay: 70),
        );
        _paths[level] = path;
      }
      final context = AudioContext(
        android: const AudioContextAndroid(audioFocus: AndroidAudioFocus.none),
      );
      for (final p in _players.values) {
        await p.setAudioContext(context);
        await p.setPlayerMode(PlayerMode.lowLatency);
        await p.setReleaseMode(ReleaseMode.stop);
      }
      _ready = true;
    } catch (_) {
      _ready = false;
    }
  }

  static const _gain = {
    ClickLevel.strong: 1.0,
    ClickLevel.medium: 0.8,
    ClickLevel.weak: 0.6,
  };

  void play(ClickLevel level, double volume) {
    if (!_ready || volume <= 0) return;
    final v = (volume * _gain[level]!).clamp(0.0, 1.0);
    _players[level]!
        .play(DeviceFileSource(_paths[level]!), volume: v)
        .catchError((Object _) {});
  }

  Future<void> dispose() async {
    for (final p in _players.values) {
      await p.dispose();
    }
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
    _settings = s.copyWith(enabled: s.enabled && _grid != null);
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
  MetronomeDriver(this.sound);

  final ClickSound sound;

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
      sound.play(level, volume);
    });
  }

  void dispose() => reset();
}
