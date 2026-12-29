import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:path_provider/path_provider.dart';

/// 倒计时的滴答声。声音在启动时用正弦波合成，不需要音频素材文件。
///
/// 每一声都要先 `stop` 再 `resume`（BUG-10）：低延迟方式（安卓的 SoundPool）从来不报"放完了"，
/// 插件就一直当它还在放，之后的播放命令全被丢掉（audioplayers_android 5.3.0 `WrappedPlayer.play`
/// 开头的 `if (!playing && !released)`），直到 stop / pause / release。原来每次 `play` 不 stop，
/// 两个播放器各自一辈子只响一次：每次倒计时只有头一次的第一声和最后一声。
class TickSound {
  /// positionUpdater 要去掉，而且要在第一次播之前（BUG-06 2.12）：播放器默认每一帧都去问一次
  /// 播到哪了，每播一次多挂一条。滴答声用不到播放位置。
  /// 用到时才建（BUG-04 测试里的子类不碰 audioplayers）；建的时候就去掉，仍在第一次播之前。
  late final AudioPlayer _low = AudioPlayer()..positionUpdater = null;
  late final AudioPlayer _high = AudioPlayer()..positionUpdater = null;

  /// 录制页走位最后 3 秒的提示音（OPT-10 2.3）：比滴答声低、长一点，听得出还没开始数。
  late final AudioPlayer _cue = AudioPlayer()..positionUpdater = null;
  String? _lowPath;
  String? _highPath;
  String? _cuePath;
  bool _ready = false;

  /// 每个播放器上一声的"stop 再 resume"：下一声排在它后面，不交叉。
  final Map<AudioPlayer, Future<void>> _busy = {};

  Future<void> init() async {
    try {
      final dir = await getTemporaryDirectory();
      _lowPath = '${dir.path}/tick_low.wav';
      _highPath = '${dir.path}/tick_high.wav';
      _cuePath = '${dir.path}/tick_cue.wav';
      await File(_lowPath!).writeAsBytes(beepWav(frequency: 880));
      await File(_highPath!).writeAsBytes(beepWav(frequency: 1320));
      await File(_cuePath!)
          .writeAsBytes(beepWav(frequency: 520, decay: 12, milliseconds: 160));

      // 不抢音频焦点，否则会把视频的声音挤掉。
      final context = AudioContext(
        android: const AudioContextAndroid(audioFocus: AndroidAudioFocus.none),
      );
      for (final p in [_low, _high, _cue]) {
        await p.setAudioContext(context);
        await p.setPlayerMode(PlayerMode.lowLatency);
        await p.setReleaseMode(ReleaseMode.stop);
      }
      // 声音先装好：第一声也不会因为现装而晚（BUG-10）。装不上、一直不回"准备好了"的，
      // 最多等 3 秒，当作声音不可用（下面的 catch）。
      const limit = Duration(seconds: 3);
      await _low.setSourceDeviceFile(_lowPath!).timeout(limit);
      await _high.setSourceDeviceFile(_highPath!).timeout(limit);
      await _cue.setSourceDeviceFile(_cuePath!).timeout(limit);
      _ready = true;
    } catch (_) {
      // 声音不可用时静默降级，倒计时的画面仍然正常。
      _ready = false;
    }
  }

  /// [last] 为 true 时用高音，提示下一拍就开始。
  void tick({required bool last}) => _play(last ? _high : _low);

  /// 录制页走位最后 3 秒的提示音（OPT-10 2.3），和倒计时的两种"滴"不一样。
  void cue() => _play(_cue);

  void _play(AudioPlayer player) {
    if (!_ready) return;
    final before = _busy[player] ?? Future<void>.value();
    _busy[player] = before.then((_) async {
      try {
        // stop 一定要等它做完再 resume：AudioPlayer.stop() 等完创建以后会再看一次想要的状态，
        // 不等的话 resume 已经把它改成"在放"，这次 stop 就不会发到手机（BUG-10）。
        await player.stop();
        await player.resume();
      } catch (_) {}
    });
  }

  Future<void> dispose() async {
    await _low.dispose();
    await _high.dispose();
    await _cue.dispose();
  }

  /// 生成一段带衰减的单声道 16 位正弦波 WAV。
  static Uint8List beepWav({
    double decay = 35,
    required double frequency,
    int sampleRate = 44100,
    int milliseconds = 90,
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

    for (var i = 0; i < samples; i++) {
      final t = i / sampleRate;
      final envelope = math.exp(-t * decay);
      final v = math.sin(2 * math.pi * frequency * t) * envelope * 0.8;
      data.setInt16(44 + i * 2, (v * 32767).round(), Endian.little);
    }
    return data.buffer.asUint8List();
  }
}
