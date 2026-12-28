import 'dart:math' as math;

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/store.dart';
import 'package:flutter_test/flutter_test.dart';

Duration ms(num v) => Duration(microseconds: (v * 1000).round());

/// 120 BPM、第 2 秒是"1"的理想敲击点（从 [startBeat] 拍开始敲 [count] 下）。
List<Duration> idealTaps({
  int count = 16,
  int startBeat = 0,
  double bpm = 120,
}) {
  final beat = 60000 / bpm;
  return [for (var i = 0; i < count; i++) ms(2000 + (startBeat + i) * beat)];
}

void main() {
  const grid = BeatGrid(bpm: 120, downbeat: Duration(seconds: 2));

  group('拍子位置', () {
    test('UT-01 0～10 秒内的拍子位置和拍号', () {
      final beats = grid.beatsBetween(
        Duration.zero,
        const Duration(seconds: 10),
      );
      // 每 0.5 秒一拍，0 秒到 9.5 秒共 20 拍。
      expect(beats.length, 20);
      expect(beats.first.time, Duration.zero);
      final at2 = beats.firstWhere((b) => b.time == const Duration(seconds: 2));
      expect(at2.number, 1);
      expect(at2.bar, 1);
      final at4 = beats.firstWhere((b) => b.time == const Duration(seconds: 4));
      expect(at4.number, 5);
      final at6 = beats.firstWhere((b) => b.time == const Duration(seconds: 6));
      expect(at6.number, 1);
      expect(at6.bar, 2);
    });

    test('UT-02 起拍点之前的拍子拍号倒推，不出现负数拍号', () {
      final b = grid.at(const Duration(milliseconds: 1600)); // 1.5 秒那一拍
      expect(b.index, -1);
      expect(b.number, 8);
      expect(b.bar, 0);
      for (var i = -20; i < 0; i++) {
        expect(grid.beat(i).number, inInclusiveRange(1, 8));
      }
      expect(grid.beat(-8).number, 1);
    });

    test('UT-03 任意位置的当前拍和第几个八拍', () {
      final b = grid.at(const Duration(milliseconds: 7300)); // 第 10 拍 = 7.0 秒
      expect(b.index, 10);
      expect(b.number, 3);
      expect(b.bar, 2);
      expect(grid.at(const Duration(seconds: 2)).number, 1);
    });

    test('BUG-06：显示的拍号放宽 1 毫秒，停在"1"前面不到 1 毫秒写"1"，算拍子的不变', () {
      expect(grid.shownAt(ms(5999.4)).number, 1);
      expect(grid.shownAt(ms(5999.4)).bar, 2);
      expect(grid.at(ms(5999.4)).number, 8);
      expect(grid.shownAt(ms(5998)).number, 8);
      expect(grid.shownAt(ms(6000)).number, 1);
      // 真机上的情形：A 存成整毫秒，比那一拍早一点。
      const g = BeatGrid(bpm: 128.3, downbeat: Duration(milliseconds: 1234));
      for (var bar = 1; bar < 60; bar++) {
        final saved = Duration(
          milliseconds: g.beatTime(bar * 8).inMilliseconds,
        );
        expect(g.shownAt(saved).number, 1, reason: '第 $bar 组');
      }
    });

    test('这里是 1、挪一拍、平移、改 BPM', () {
      final g = grid.downbeatAt(const Duration(milliseconds: 4100));
      expect(g.downbeat, const Duration(seconds: 4));
      expect(g.shiftOne(1).downbeat, ms(4500));
      expect(grid.shiftOne(1).at(ms(2500)).number, 1);
      expect(grid.nudge(ms(50)).downbeat, ms(2050));
      expect(grid.withBpm(128)!.bpm, 128);
      expect(grid.withBpm(300), isNull);
      expect(grid.withBpm(39.9), isNull);
    });
  });

  group('跟拍拟合', () {
    test('UT-04 理想敲击得出 120.0 和正确拍子位置', () {
      final fit = fitTaps(idealTaps()) as TapFitOk;
      expect(fit.grid.bpm, 120.0);
      expect(fit.grid.downbeat, const Duration(seconds: 2));
      expect(fit.dropped, 0);
    });

    test('UT-05 每下 ±30ms 随机误差仍在 ±1 BPM 内', () {
      final rnd = math.Random(7);
      for (var trial = 0; trial < 20; trial++) {
        final taps = [
          for (final t in idealTaps()) t + ms((rnd.nextDouble() * 2 - 1) * 30),
        ];
        final fit = fitTaps(taps) as TapFitOk;
        expect(fit.grid.bpm, closeTo(120, 1));
        expect(
          (fit.grid.downbeat - const Duration(seconds: 2)).abs(),
          lessThan(ms(40)),
        );
      }
    });

    test('UT-06 混入一次敲错（两拍中间）被丢弃', () {
      final taps = idealTaps()..add(ms(2000 + 5 * 500 + 250));
      final fit = fitTaps(taps) as TapFitOk;
      expect(fit.grid.bpm, 120.0);
      expect(fit.dropped, 1);
      expect(fit.used, 16);
    });

    test('UT-07 少于 8 下返回不足，乱敲返回不稳定', () {
      expect(fitTaps(idealTaps(count: 5)), isA<TapFitTooFew>());
      final rnd = math.Random(3);
      var t = 0.0;
      final messy = <Duration>[];
      for (var i = 0; i < 12; i++) {
        t += 0.15 + rnd.nextDouble() * 0.9;
        messy.add(ms(t * 1000));
      }
      expect(fitTaps(messy), isA<TapFitUnstable>());
    });

    test('慢放时敲的也是原速 BPM（记录的是视频位置）', () {
      // 0.5× 播放时用户每 1 秒敲一下，但视频位置每次前进 0.5 秒。
      final fit = fitTaps(idealTaps()) as TapFitOk;
      expect(fit.grid.bpm, 120.0);
    });

    test('只敲每两拍一下时得出半速，可以 ×2', () {
      final taps = [
        for (var i = 0; i < 10; i++) ms(1000 + i * 2 * 60000 / 170),
      ];
      final fit = fitTaps(taps) as TapFitOk;
      expect(fit.grid.bpm, closeTo(85, 0.2));
      expect(fit.grid.withBpm(fit.grid.bpm * 2)!.bpm, closeTo(170, 0.3));
    });
  });

  group('节拍器', () {
    test('UT-08 下一拍多久后发声，0.5× 时间隔加倍', () {
      final (b1, d1) = nextBeat(grid, ms(2100), 1.0);
      expect(b1.time, ms(2500));
      expect(d1, ms(400));
      final (b2, d2) = nextBeat(grid, ms(2100), 0.5);
      expect(b2.time, ms(2500));
      expect(d2, ms(800));
      // 提前 100ms 发声：真实时间早 100ms。
      final (_, d3) = nextBeat(grid, ms(2100), 0.5, soundLead: ms(100));
      expect(d3, ms(700));
      // 正好在拍子上时返回的是下一拍。
      final (b4, _) = nextBeat(grid, ms(2500), 1.0);
      expect(b4.time, ms(3000));
    });

    test('重音规则', () {
      expect(clickLevelFor(1, AccentMode.oneOnly, 8), ClickLevel.strong);
      expect(clickLevelFor(5, AccentMode.oneOnly, 8), ClickLevel.weak);
      expect(clickLevelFor(5, AccentMode.oneAndFive, 8), ClickLevel.medium);
      expect(clickLevelFor(3, AccentMode.oneAndFive, 8), ClickLevel.weak);
    });
  });

  group('数据存取', () {
    test('UT-09 节拍网格保存后读出一致；只有 BPM 的旧数据起拍点为 0', () {
      const g = BeatGrid(
        bpm: 128.5,
        downbeat: Duration(milliseconds: 1234),
        beatsPerBar: 4,
      );
      final state = PracticeState(beatGrid: g, bpm: g.bpm);
      final back = PracticeState.fromJson(state.toJson());
      expect(back.beatGrid, g);
      expect(back.beatGridLegacy, isFalse);

      final old = PracticeState.fromJson({'bpm': 100.0});
      expect(old.beatGrid, const BeatGrid(bpm: 100));
      expect(old.beatGridLegacy, isTrue);

      expect(PracticeState.fromJson({}).beatGrid, isNull);
    });

    test('节拍器设置存取', () {
      const s = MetronomeSettings(
        enabled: true,
        volume: 0.4,
        accent: AccentMode.oneOnly,
        soundLeadMs: -60,
        showBeat: false,
        musicVolume: 0.35,
        compatSound: true,
      );
      final back = MetronomeSettings.fromJson(s.toJson());
      expect(back.toJson(), s.toJson());
      expect(MetronomeSettings.fromJson({'soundLeadMs': 900}).soundLeadMs, 200);
    });

    test('FEAT-02：声音默认报数，旧版升级也是报数，选择能记住', () {
      expect(const MetronomeSettings().sound, MetronomeSound.voice);
      expect(
        MetronomeSettings.fromJson({'enabled': true, 'volume': 0.7}).sound,
        MetronomeSound.voice,
      );
      const s = MetronomeSettings(sound: MetronomeSound.click);
      expect(
        MetronomeSettings.fromJson(s.toJson()).sound,
        MetronomeSound.click,
      );
    });

    test('BUG-02：新增设置的默认值，旧数据兼容', () {
      const d = MetronomeSettings();
      expect(d.volume, 1.0);
      expect(d.musicVolume, 1.0);
      expect(d.compatSound, isFalse);
      // 旧版本保存的设置没有新字段，音量保持用户原来的值。
      final old = MetronomeSettings.fromJson({'enabled': true, 'volume': 0.7});
      expect(old.volume, 0.7);
      expect(old.musicVolume, 1.0);
      expect(old.compatSound, isFalse);
      expect(MetronomeSettings.fromJson({'musicVolume': 3}).musicVolume, 1.0);
      expect(MetronomeSettings.fromJson({'musicVolume': -1}).musicVolume, 0.0);
    });
  });
}
