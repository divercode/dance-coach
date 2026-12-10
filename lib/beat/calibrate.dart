// OPT-04 3.1：声音提前量校准改成"听两声对齐"。
//
// 参考声（低沉的"咚"）由播放视频的同一种播放器放，代表"拍子真正在的地方"；
// 节拍器按滑块上的提前量在同样的拍子上发声（用当前选的声音）。
// 两声没对齐时听到"啪啦"双响，用户拖滑块调到只听到一声。
import 'dart:math' as math;
import 'dart:typed_data';

import 'beat_grid.dart';
import 'metronome.dart';

/// 参考声的速度。
const double kCalibrateBpm = 100;

/// 参考声一段多少拍（循环播放）。一拍 0.6 秒，32 拍 19.2 秒。
const int kReferenceBeats = 32;

/// 第一拍在参考声里的位置。不放在 0：循环接缝处不正好是拍子，
/// 节拍器提前安排下一遍开头那一拍时不受接缝影响。
const Duration kReferenceFirstBeat = Duration(milliseconds: 300);

/// 参考声的采样率。
const int kReferenceRate = 22050;

/// 滑块范围和步长（毫秒）。
const int kCalibrateMinMs = -200;
const int kCalibrateMaxMs = 200;
const int kCalibrateStepMs = 5;

/// 参考声的节拍网格。
const BeatGrid referenceGrid = BeatGrid(
  bpm: kCalibrateBpm,
  downbeat: kReferenceFirstBeat,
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
int snapCalibrateMs(num ms) =>
    ((ms / kCalibrateStepMs).round() * kCalibrateStepMs).clamp(
      kCalibrateMinMs,
      kCalibrateMaxMs,
    );

/// 生成参考声：每拍一下低沉的"咚"（150Hz 往下滑的基音，加 3ms 的噪声起音，
/// 起音很尖，听得出"那一下"在哪）。和节拍器的"嗒"（1100Hz 以上）、报数都分得开。
Uint8List referenceWav() {
  const rate = kReferenceRate;
  final total = rate * kReferenceLength.inMicroseconds ~/ 1000000;
  final pcm = Float64List(total);
  const hitMs = 90;
  const hit = rate * hitMs ~/ 1000;
  var seed = 12345;
  double noise() {
    seed = (seed * 1103515245 + 12345) & 0x7fffffff;
    return seed / 0x3fffffff - 1;
  }

  final shape = Float64List(hit);
  var phase = 0.0;
  for (var i = 0; i < hit; i++) {
    final t = i / rate;
    final f = 90 + 60 * math.exp(-t * 40); // 150Hz 往下滑到 90Hz
    phase += 2 * math.pi * f / rate;
    final body = math.sin(phase) * math.exp(-t * 30);
    final click = t < 0.003 ? noise() * (1 - t / 0.003) : 0.0;
    final attack = t < 0.0005 ? t / 0.0005 : 1.0;
    shape[i] = (0.85 * body + 0.5 * click) * attack;
  }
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
  }) : _leadMs = leadMs.clamp(kCalibrateMinMs, kCalibrateMaxMs);

  final ReferencePort reference;
  final MetronomeDriver driver;

  /// 当前的节拍器设置（音量、重音、声音）。提前量用滑块的值，不用设置里的。
  final MetronomeSettings Function() settings;
  final Duration Function() clock;
  final Duration queryEvery;

  int _leadMs;
  bool _running = false;
  bool _querying = false;
  Duration? _basePos; // 上次查到的位置（已接上循环）
  Duration _baseWall = Duration.zero;
  Duration _wrap = Duration.zero; // 已经循环了几遍的总长
  Duration _lastRaw = Duration.zero;

  /// 滑块上的提前量（毫秒）。改了马上生效：下一拍按新值安排。
  int get leadMs => _leadMs;
  set leadMs(int v) => _leadMs = snapCalibrateMs(v);

  bool get running => _running;

  Future<void> start() async {
    await reference.start();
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
    driver.onFrame(
      grid: referenceGrid,
      settings: settings().copyWith(enabled: true),
      position: pos,
      speed: 1.0,
      playing: true,
      wall: now,
      soundLeadMs: _leadMs,
    );
  }
}
