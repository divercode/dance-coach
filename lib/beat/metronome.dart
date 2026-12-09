import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'beat_grid.dart';

/// 节拍器的三种声音：重音、次重音、轻音。
///
/// 用系统 SoundPool 直接播放（原生端 ClickPlayer）：启动时把三种声音预先载入，
/// 之后每一拍只发一次播放命令。早先用 audioplayers 的低延迟模式，每一拍都重新设置声源，
/// 部分手机上会丢掉不少拍，听起来就是"没声音"。和视频声音一样走媒体音量，不抢音频焦点。
class ClickSound {
  static const _ch = MethodChannel('dance_coach/native');
  bool _ready = false;

  /// 三档音高明显不同；声音带泛音、比倒计时滴答声更长更响，音乐很吵时也听得清。
  static const _spec = {
    ClickLevel.strong: 1760.0,
    ClickLevel.medium: 1320.0,
    ClickLevel.weak: 1100.0,
  };

  Future<void> init() async {
    try {
      final dir = await getTemporaryDirectory();
      final paths = <String>[];
      for (final level in ClickLevel.values) {
        final path = '${dir.path}/metronome_${level.name}.wav';
        await File(path).writeAsBytes(clickWav(frequency: _spec[level]!));
        paths.add(path);
      }
      _ready = await _ch.invokeMethod<bool>('clickLoad', {'paths': paths}) ?? false;
    } catch (_) {
      _ready = false;
    }
  }

  /// 同一个音量设置下三档的相对响度。轻音也不能太轻，否则被音乐盖住。
  static const _gain = {
    ClickLevel.strong: 1.0,
    ClickLevel.medium: 0.9,
    ClickLevel.weak: 0.8,
  };

  void play(ClickLevel level, double volume) {
    if (!_ready || volume <= 0) return;
    final v = (volume * _gain[level]!).clamp(0.0, 1.0);
    _ch.invokeMethod<void>('clickPlay', {
      'level': ClickLevel.values.indexOf(level),
      'volume': v,
    }).catchError((Object _) {});
  }

  Future<void> dispose() async {
    _ready = false;
    try {
      await _ch.invokeMethod<void>('clickRelease');
    } catch (_) {}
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
