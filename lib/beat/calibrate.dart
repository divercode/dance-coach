// OPT-04 3.1：声音提前量校准改成"听两声对齐"。
//
// 参考声（600Hz 左右的木鱼声"笃"，OPT-05 3.2）由播放视频的同一种播放器放，代表"拍子真正在的地方"；
// 节拍器按滑块上的提前量在同样的拍子上发声（用当前选的声音）。
// 两声没对齐时听到"啪啦"双响，用户拖滑块调到只听到一声。
import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'beat_grid.dart';
import 'metronome.dart';
import 'mic_calibrate.dart';

/// 参考声的速度。
const double kCalibrateBpm = 100;

/// 参考声一段多少拍（循环播放）。一拍 0.6 秒，32 拍 19.2 秒。
const int kReferenceBeats = 32;

/// 第一拍在参考声里的位置。不放在 0：循环接缝处不正好是拍子，
/// 节拍器提前安排下一遍开头那一拍时不受接缝影响。
const Duration kReferenceFirstBeat = Duration(milliseconds: 300);

/// 参考声的采样率。
const int kReferenceRate = 22050;

/// 滑块范围和步长（毫秒）。上限是外放 / 有线的；蓝牙放宽到 [kCalibrateMaxBluetoothMs]（OPT-07 3.2）。
const int kCalibrateMinMs = -200;
const int kCalibrateMaxMs = 200;
const int kCalibrateMaxBluetoothMs = 500;
const int kCalibrateStepMs = 5;

/// 参考声的节拍网格。
const BeatGrid referenceGrid = BeatGrid(
  bpm: kCalibrateBpm,
  downbeat: kReferenceFirstBeat,
);

/// 自动校准时节拍器的网格（FEAT-05）：每拍之后 [kMicClickOffset] 响一下，和参考声错开，
/// 录音里两种声音分得开。
const BeatGrid micClickGrid = BeatGrid(
  bpm: kCalibrateBpm,
  // kReferenceFirstBeat（300ms）+ kMicClickOffsetMs。
  downbeat: Duration(milliseconds: 300 + kMicClickOffsetMs),
);

/// 一拍的长度。
const Duration kReferencePeriod = Duration(
  microseconds: 60000000 ~/ kCalibrateBpm,
);

/// 参考声一遍的长度。
const Duration kReferenceLength = Duration(
  microseconds: 60000000 ~/ kCalibrateBpm * kReferenceBeats,
);

/// 把滑块值对齐到步长、限制在范围内。
int snapCalibrateMs(num ms, {int max = kCalibrateMaxMs}) =>
    ((ms / kCalibrateStepMs).round() * kCalibrateStepMs).clamp(
      kCalibrateMinMs,
      max,
    );

/// 参考声的基音（OPT-05 3.2）：手机喇叭放得出来（500Hz～2kHz），
/// 又和节拍器嗒嗒声（1100～1760Hz）差半个八度以上，一听就分开。
const double kReferenceHz = 600;

/// 参考声的"木鱼"声单独一下，[rate] 采样率。
///
/// 600Hz 的基音加一点 1.5 倍（900Hz）的非整数泛音（木头敲击的"笃"），
/// 0.5ms 起音、指数衰减，约 60ms；主要能量都在 500Hz～2kHz。
/// （OPT-04 的"咚"是 150Hz 往下滑，手机外放放不出来，只剩很轻的"嗒"。）
Float64List referenceHit([int rate = kReferenceRate]) {
  const hitMs = 60;
  final hit = rate * hitMs ~/ 1000;
  final shape = Float64List(hit);
  for (var i = 0; i < hit; i++) {
    final t = i / rate;
    final w = 2 * math.pi * kReferenceHz * t;
    final body =
        math.sin(w) * math.exp(-t * 55) +
        0.35 * math.sin(1.5 * w) * math.exp(-t * 110);
    final attack = t < 0.0005 ? t / 0.0005 : 1.0;
    shape[i] = body * attack;
  }
  return shape;
}

/// 生成参考声：每拍一下"笃"（[referenceHit]，600Hz 左右的木鱼声，起音很尖，
/// 听得出"那一下"在哪）。比节拍器的"嗒"（1100Hz 以上）低、比报数短，都分得开。
Uint8List referenceWav() {
  const rate = kReferenceRate;
  final total = rate * kReferenceLength.inMicroseconds ~/ 1000000;
  final pcm = Float64List(total);
  final shape = referenceHit(rate);
  final hit = shape.length;
  final peak = shape.fold(0.0, (m, v) => math.max(m, v.abs()));
  for (var k = 0; k < kReferenceBeats; k++) {
    final start =
        rate *
        (kReferenceFirstBeat + kReferencePeriod * k).inMicroseconds ~/
        1000000;
    for (var i = 0; i < hit && start + i < total; i++) {
      pcm[start + i] = shape[i] / peak * 0.9;
    }
  }
  return _wav(pcm, rate);
}

Uint8List _wav(Float64List pcm, int rate) {
  final data = ByteData(44 + pcm.length * 2);
  void ascii(int o, String s) {
    for (var i = 0; i < s.length; i++) {
      data.setUint8(o + i, s.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  data.setUint32(4, 36 + pcm.length * 2, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, rate, Endian.little);
  data.setUint32(28, rate * 2, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  data.setUint32(40, pcm.length * 2, Endian.little);
  for (var i = 0; i < pcm.length; i++) {
    data.setInt16(
      44 + i * 2,
      (pcm[i].clamp(-1.0, 1.0) * 32767).round(),
      Endian.little,
    );
  }
  return data.buffer.asUint8List();
}

/// 放参考声的播放器。界面里是 video_player（和视频同一种播放器），测试里是假的。
abstract class ReferencePort {
  /// 载入参考声，从头开始按 1.0× 循环播放。
  Future<void> start();

  /// 播放器报告的位置（每遍结束后回到 0）。
  Future<Duration> position();

  /// 参考声的音量（0～1）。"只听节拍器"时调成 0（OPT-05 E6）。
  Future<void> setVolume(double volume);

  /// 停下并释放。
  Future<void> stop();
}

/// 一次校准：参考声在放，节拍器按 [leadMs] 跟着它的拍子发声。
///
/// 每帧调用 [frame]。位置每 [queryEvery] 向播放器查一次，中间按时钟推算；
/// 循环回到开头时把位置接上（不当作跳转），节拍器一直连着往下数。
class CalibrationSession {
  CalibrationSession({
    required this.reference,
    required this.driver,
    required this.settings,
    required this.clock,
    required int leadMs,
    this.queryEvery = const Duration(milliseconds: 100),
    this.maxMs = kCalibrateMaxMs,
  }) : _leadMs = leadMs.clamp(kCalibrateMinMs, maxMs);

  /// 滑块上限：外放 / 有线 200ms，蓝牙 500ms（OPT-07 3.2）。
  final int maxMs;

  final ReferencePort reference;
  final MetronomeDriver driver;

  /// 当前的节拍器设置（音量、重音、声音）。提前量用滑块的值，不用设置里的。
  final MetronomeSettings Function() settings;
  final Duration Function() clock;
  final Duration queryEvery;

  int _leadMs;
  CalibrateListen _listen = CalibrateListen.both;
  bool _running = false;

  /// 只听一路还是两路都听（OPT-05 E6）。用户能确认两路都在响，"听成一声"不是因为一路没响。
  CalibrateListen get listen => _listen;
  set listen(CalibrateListen v) {
    if (v == _listen) return;
    _listen = v;
    if (_running) {
      reference
          .setVolume(v == CalibrateListen.metronome ? 0 : 1)
          .catchError((Object _) {});
    }
  }

  bool _querying = false;
  Duration? _basePos; // 上次查到的位置（已接上循环）
  Duration _baseWall = Duration.zero;
  Duration _wrap = Duration.zero; // 已经循环了几遍的总长
  Duration _lastRaw = Duration.zero;

  /// 滑块上的提前量（毫秒）。改了马上生效：下一拍按新值安排。
  int get leadMs => _leadMs;
  set leadMs(int v) => _leadMs = snapCalibrateMs(v, max: maxMs);

  bool get running => _running;

  // ---------------------------------------------------------------- 自动校准（FEAT-05）

  _Auto? _auto;

  /// 正在自动校准：滑块、开关先不能动。
  bool get autoRunning => _auto != null;

  /// 自动校准：参考声照常放，节拍器按当前提前量在每拍之后 [kMicClickOffset] 放 16 下"嗒"，
  /// 同时用 [mic] 录音，分析出"嗒"晚了多少。先把节拍器静音、开始录音，再开始放"嗒"。
  ///
  /// 返回分析结果；中途停了（关掉对话框）返回 null。新的提前量 = [micLeadMs]（当前 [leadMs] + 偏差），
  /// 由调用方决定要不要放到滑块上。不改 [leadMs]。
  Future<MicResult?> runAuto(MicPort mic, {Duration? recordFor}) async {
    if (!_running || _auto != null) return null;
    final auto = _Auto(_leadMs);
    _auto = auto;
    driver.reset();
    driver.cancelPrime();
    var recording = false;
    try {
      await reference.setVolume(1);
      await mic.start();
      recording = true;
      if (!_running) return null;
      auto.clicking = true;
      driver.reset();
      await Future<void>.delayed(recordFor ?? kMicRecordFor);
      final rec = await mic.stop();
      recording = false;
      if (!_running) return null;
      // 量程保护：偏差差一个周期也说得通（两种结果都在提前量范围里）时判失败。
      return analyzeMicRecording(
        rec.pcm,
        rec.rate,
        leadRange: (auto.leadMs, kCalibrateMinMs, maxMs),
      );
    } finally {
      if (recording) await mic.stop().catchError((Object _) => _emptyRecording);
      _auto = null;
      driver.reset();
      driver.cancelPrime();
      if (_running && _listen == CalibrateListen.metronome) {
        await reference.setVolume(0).catchError((Object _) {});
      }
    }
  }

  Future<void> start() async {
    await reference.start();
    if (_listen == CalibrateListen.metronome) await reference.setVolume(0);
    _running = true;
    _basePos = null;
    _wrap = Duration.zero;
    _lastRaw = Duration.zero;
    await _query();
  }

  Future<void> stop() async {
    _running = false;
    driver.reset();
    driver.cancelPrime();
    await reference.stop();
  }

  /// 接上循环后的连续位置：播放器的位置往回跳了大半遍，就是又从头开始了。
  Duration _unwrap(Duration raw) {
    if (raw < _lastRaw - kReferenceLength ~/ 2) _wrap += kReferenceLength;
    _lastRaw = raw;
    return raw + _wrap;
  }

  Future<void> _query() async {
    if (_querying) return;
    _querying = true;
    try {
      final raw = await reference.position();
      _basePos = _unwrap(raw);
      _baseWall = clock();
    } finally {
      _querying = false;
    }
  }

  /// 现在的位置（推算）。
  Duration? get position {
    final base = _basePos;
    if (base == null) return null;
    return base + (clock() - _baseWall);
  }

  void frame() {
    if (!_running) return;
    final now = clock();
    if (now - _baseWall >= queryEvery) _query();
    final pos = position;
    if (pos == null) return;
    // "只听参考声"时节拍器照常数拍子，只是不出声（音量 0），切回来马上接上。
    final s = settings().copyWith(enabled: true);
    final auto = _auto;
    if (auto != null) {
      // 自动校准：用嗒嗒声（起音尖、没有字的听感起点），满音量，排在每拍之后；开始录音前静音。
      driver.onFrame(
        grid: micClickGrid,
        settings: s.copyWith(
          volume: auto.clicking ? 1.0 : 0.0,
          sound: MetronomeSound.click,
        ),
        position: pos,
        speed: 1.0,
        playing: true,
        wall: now,
        soundLeadMs: auto.leadMs,
      );
      return;
    }
    driver.onFrame(
      grid: referenceGrid,
      settings: _listen == CalibrateListen.reference
          ? s.copyWith(volume: 0)
          : s,
      position: pos,
      speed: 1.0,
      playing: true,
      wall: now,
      soundLeadMs: _leadMs,
    );
  }
}

/// 校准时听哪几路声音（OPT-05 E6）。
enum CalibrateListen {
  both('两个都听'),
  reference('只听参考声'),
  metronome('只听节拍器');

  const CalibrateListen(this.label);
  final String label;
}

/// 一次自动校准的状态。
class _Auto {
  _Auto(this.leadMs);

  /// 开始时的提前量，校准期间节拍器一直按它发声。
  final int leadMs;

  /// 开始录音后才放"嗒"（之前静音）。
  bool clicking = false;
}

final MicRecording _emptyRecording = (pcm: Float32List(0), rate: 44100);
