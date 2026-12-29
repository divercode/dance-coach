// BUG-10 第二步（2.2，UT-07）：练习页按拍倒计时、节拍器关着时，滴答声也按声音提前量提前发，
// 最后一声听起来到第一拍正好一拍。按秒数的不动。
//
// 真正的播放页 + 引擎 + 假播放器（假时钟）。"听到"= 滴答声发出的时刻 + 声音提前量；第一拍是
// 视频真正走到起播点之后的第一拍的时刻（假播放器真正走起来的时刻推算）。
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/feat07_play.dart';
import 'support/player_harness.dart';

/// 外放的声音提前量最多 200ms；300ms 用蓝牙（最多 500ms），见 [useBluetooth]。
MetronomeSettings metronome(int lead, {bool on = false}) => MetronomeSettings(
  enabled: on,
  promptedOutputs: const {'speaker', 'bluetooth'},
  soundLeadMs: lead > 200 ? 0 : lead,
  outputLeads: {if (lead > 200) 'pool:bluetooth': lead},
);

PracticeConfig byBeats({double speed = 1, double leadIn = 0}) => PracticeConfig(
  countdownType: CountdownType.beats,
  countdownBeats: 4,
  speed: speed,
  leadInSeconds: leadIn,
);

/// 起播点之后（含起播点）的第一拍。
Duration firstBeatFrom(BeatGrid g, Duration p) =>
    g.beatTime((g.beatIndexAt(p) - 1e-4).ceil());

/// 点播放，一直走到视频真正走起来以后 0.5 秒。返回视频真正走起来的时刻（从测试开始算）。
Future<Duration> playUntilMoving(PlayerHarness p) async {
  await pressPlay(p);
  Duration? started;
  for (var i = 0; i < 3000; i++) {
    await p.advance(ms(5), step: ms(5));
    final m = p.player.movedAt;
    if (started == null && m != null && p.player.playing) {
      final at = p.now - p.video.clock.now().difference(m);
      if (!at.isNegative && p.now >= at) started = at;
    }
    if (started != null && p.now > started + ms(500)) break;
  }
  return started!;
}

void main() {
  group('UT-07 按拍、节拍器关着：最后一声到第一拍正好一拍', () {
    for (final (lead, speed) in [
      (0, 1.0),
      (90, 1.0),
      (200, 1.0),
      (300, 1.0),
      (0, 0.5),
      (90, 0.5),
      (200, 0.5),
      (300, 0.5),
    ]) {
      testWidgets('提前量 ${lead}ms${lead > 200 ? '（蓝牙）' : ''}、$speed×', (
        tester,
      ) async {
        final p = await open(
          tester,
          a: 8,
          b: 16,
          config: byBeats(speed: speed),
          metronome: metronome(lead),
        );
        if (lead > 200) useBluetooth(p);
        final started = await playUntilMoving(p);
        expect(p.ticks, hasLength(4));
        expect(p.ticks.last.last, isTrue);
        final heard = p.ticks.last.at + ms(lead);
        final one = started; // A=8 秒在拍子上
        final gap = (one - heard).inMilliseconds;
        final beat = (500 / speed).round();
        // ignore: avoid_print
        print('提前量 $lead、$speed×：最后一声到第一拍 ${gap}ms（该 $beat）');
        expect((gap - beat).abs(), lessThanOrEqualTo(10));
        // 每一声都按提前量提前：间隔都是一拍（第一下也来得及）。
        for (var i = 1; i < p.ticks.length; i++) {
          final d = (p.ticks[i].at - p.ticks[i - 1].at).inMilliseconds;
          expect((d - beat).abs(), lessThanOrEqualTo(10));
        }
        await p.advance(sec(1));
      });
    }

    testWidgets('A 不在拍子上（8.2 秒）、提前量 200：最后一声到 A 之后的第一拍正好一拍', (tester) async {
      final p = await open(
        tester,
        a: 8.2,
        b: 16.2,
        config: byBeats(),
        metronome: metronome(200),
      );
      final started = await playUntilMoving(p);
      final heard = p.ticks.last.at + ms(200);
      final first = firstBeatFrom(grid120, sec(8.2));
      final one = started + (first - sec(8.2));
      final gap = (one - heard).inMilliseconds;
      // ignore: avoid_print
      print('A 不在拍子上：最后一声到第一拍 ${gap}ms');
      expect((gap - 500).abs(), lessThanOrEqualTo(10));
      await p.advance(sec(1));
    });

    testWidgets('提前进入 1 秒、提前量 90：最后一声到起播点之后的第一拍正好一拍', (tester) async {
      final p = await open(
        tester,
        a: 9,
        b: 17,
        config: byBeats(leadIn: 1),
        metronome: metronome(90),
      );
      final started = await playUntilMoving(p);
      final heard = p.ticks.last.at + ms(90);
      final gap = (started - heard).inMilliseconds; // 起播点 8 秒在拍子上
      // ignore: avoid_print
      print('提前进入 1 秒：最后一声到第一拍 ${gap}ms');
      expect((gap - 500).abs(), lessThanOrEqualTo(10));
      await p.advance(sec(1));
    });

    testWidgets('数到一半点暂停：后面的不响', (tester) async {
      final p = await open(
        tester,
        a: 8,
        b: 16,
        config: byBeats(),
        metronome: metronome(200),
      );
      await pressPlay(p);
      for (var i = 0; i < 400 && p.ticks.length < 2; i++) {
        await p.advance(ms(5), step: ms(5));
      }
      expect(p.ticks, hasLength(2));
      await pressPlay(p); // 倒计时里点播放键：取消
      await p.advance(sec(3));
      expect(p.ticks, hasLength(2), reason: '后面的不再响');
      expect(p.engine.phase, isNot(PracticePhase.countdown));
    });

    testWidgets('节拍器开着：报数，不再响一套滴答声', (tester) async {
      final p = await open(
        tester,
        a: 8,
        b: 16,
        config: byBeats(),
        metronome: metronome(90, on: true),
      );
      await playUntilMoving(p);
      expect(p.ticks, isEmpty);
      expect(p.clicks, isNotEmpty);
      await p.advance(sec(1));
    });

    testWidgets('按秒数的不动：到时刻才响', (tester) async {
      final p = await open(
        tester,
        a: 8,
        b: 16,
        config: const PracticeConfig(countdownSeconds: 3),
        metronome: metronome(200),
      );
      final started = await playUntilMoving(p);
      expect(p.ticks, hasLength(3));
      // 最后一声发出到走起来 1 秒（不提前，和改之前一样）。
      final gap = (started - p.ticks.last.at).inMilliseconds;
      expect((gap - 1000).abs(), lessThanOrEqualTo(20));
      await p.advance(sec(1));
    });
  });
}
