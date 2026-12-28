import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:path_provider/path_provider.dart';

/// 倒计时的滴答声。声音在启动时用正弦波合成，不需要音频素材文件。
class TickSound {
  /// positionUpdater 要去掉，而且要在第一次 play 之前（BUG-06 2.12）：播放器默认每一帧都去问
  /// 一次播到哪了，每 play 一次多挂一条，要等播完或 stop 才停。低延迟方式不报播完，这里也不
  /// 调 stop，倒计时每响一声主线程就更忙一点，停下来也不降。滴答声用不到播放位置。
  /// 用到时才建（BUG-04 测试里的子类不碰 audioplayers）；建的时候就去掉，仍在第一次 play 之前。
  late final AudioPlayer _low = AudioPlayer()..positionUpdater = null;
  late final AudioPlayer _high = AudioPlayer()..positionUpdater = null;
  String? _lowPath;
  String? _highPath;
  bool _ready = false;

  Future<void> init() async {
    try {
      final dir = await getTemporaryDirectory();
      _lowPath = '${dir.path}/tick_low.wav';
      _highPath = '${dir.path}/tick_high.wav';
      await File(_lowPath!).writeAsBytes(beepWav(frequency: 880));
      await File(_highPath!).writeAsBytes(beepWav(frequency: 1320));

      // 不抢音频焦点，否则会把视频的声音挤掉。
      final context = AudioContext(
        android: const AudioContextAndroid(audioFocus: AndroidAudioFocus.none),
      );
      for (final p in [_low, _high]) {
        await p.setAudioContext(context);
        await p.setPlayerMode(PlayerMode.lowLatency);
        await p.setReleaseMode(ReleaseMode.stop);
      }
      _ready = true;
    } catch (_) {
      // 声音不可用时静默降级，倒计时的画面仍然正常。
      _ready = false;
    }
  }

  /// [last] 为 true 时用高音，提示下一拍就开始。
  void tick({required bool last}) {
    if (!_ready) return;
    final player = last ? _high : _low;
    final path = last ? _highPath! : _lowPath!;
    player.play(DeviceFileSource(path)).catchError((Object _) {});
  }

  Future<void> dispose() async {
    await _low.dispose();
    await _high.dispose();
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
