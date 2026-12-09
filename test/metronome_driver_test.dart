import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('按帧驱动时每一拍都响', () {
    fakeAsync((async) {
      final clicks = <(Duration, ClickLevel)>[];
      late Duration now;
      final driver = MetronomeDriver((level, _, _) => clicks.add((now, level)));
      const grid = BeatGrid(bpm: 120, downbeat: Duration(seconds: 1));
      const settings = MetronomeSettings(enabled: true);
      // 60 帧/秒，播 5 秒。
      for (var f = 0; f < 300; f++) {
        now = Duration(microseconds: (f * 1e6 / 60).round());
        driver.onFrame(
          grid: grid,
          settings: settings,
          position: now,
          speed: 1.0,
          playing: true,
          wall: now,
        );
        async.elapse(const Duration(microseconds: 16667));
      }
      // 0 到 5 秒共 10 拍（0、0.5、…、4.5，第 0 秒那拍可能刚好错过）。
      expect(clicks.length, greaterThanOrEqualTo(9));
    });
  });

  test('FEAT-02：报的拍号和网格一致（8 拍、4 拍，起拍点前也对）', () {
    for (final perBar in [8, 4]) {
      fakeAsync((async) {
        final numbers = <int>[];
        final driver = MetronomeDriver((_, _, n) => numbers.add(n));
        // 起拍点在 2 秒，从 0 秒播，前 4 拍是倒推的拍号。
        final grid = BeatGrid(
          bpm: 120,
          downbeat: const Duration(seconds: 2),
          beatsPerBar: perBar,
        );
        const settings = MetronomeSettings(enabled: true);
        for (var f = 0; f < 600; f++) {
          final now = Duration(microseconds: (f * 1e6 / 60).round());
          driver.onFrame(
            grid: grid,
            settings: settings,
            position: now,
            speed: 1.0,
            playing: true,
            wall: now,
          );
          async.elapse(const Duration(microseconds: 16667));
        }
        expect(numbers.length, greaterThanOrEqualTo(18));
        // 每一声的拍号都等于网格在那一拍的拍号：连续、循环。
        for (var i = 1; i < numbers.length; i++) {
          expect(numbers[i], numbers[i - 1] % perBar + 1, reason: '$perBar 拍');
        }
        expect(numbers.toSet(), {for (var n = 1; n <= perBar; n++) n});
      });
    }
  });

  test('启动时网格还没载入，不会把打开的节拍器关掉', () {
    final c = BeatController();
    c.loadSettings(const MetronomeSettings(enabled: true));
    expect(c.settings.enabled, isTrue);
    expect(c.active, isFalse); // 没有网格不响
    c.load(const BeatGrid(bpm: 120));
    expect(c.active, isTrue);
    // 换到没有网格的视频：关掉。
    c.load(null);
    expect(c.settings.enabled, isFalse);
  });

  test('点击声够响够长：约 80ms，峰值接近满幅', () {
    final wav = ClickSound.clickWav(frequency: 1100);
    final data = ByteData.sublistView(wav);
    final samples = (wav.length - 44) ~/ 2;
    expect(samples, 44100 * 80 ~/ 1000);
    var peak = 0;
    for (var i = 0; i < samples; i++) {
      peak = math.max(peak, data.getInt16(44 + i * 2, Endian.little).abs());
    }
    expect(peak / 32767, greaterThan(0.7));
  });
}
