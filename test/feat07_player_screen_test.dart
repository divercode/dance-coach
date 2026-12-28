// FEAT-07 播放页接线：跑真正的 PlayerScreen（测试文档 UT-06、UT-08、UT-10～UT-12，AC-1～AC-8）。
//
// 目标位置、平移、对齐自己的规则在 practice_moves_test.dart 里测，按钮的样子在
// segment_nav_row_test.dart，引擎和节拍器在 feat07_engine_test.dart，跳转后念拍子在
// feat07_metronome_screen_test.dart，排版在 feat07_layout_test.dart；这里看接到播放页上以后，点了按钮对不对。

import 'dart:io';
import 'dart:typed_data';

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/beat_widgets.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:dance_coach/ui/segment_nav_row.dart';
import 'package:dance_coach/ui/settings_sheet.dart';
import 'package:dance_coach/ui/timeline_bar.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'beat_synth.dart';
import 'support/feat07_play.dart';
import 'support/player_harness.dart';

/// 画面上写的“第几遍”。
final _loopText = find.textContaining(RegExp(r'第 \d+( ?/ ?\d+)? 遍'));

/// 按钮 [tooltip] 的图标。
IconData iconOf(WidgetTester tester, String tooltip) => tester
    .widget<Icon>(
      find.descendant(of: find.byTooltip(tooltip), matching: find.byType(Icon)),
    )
    .icon!;

void main() {
  group('AC-1 退、进一个八拍', () {
    for (final latency in [Duration.zero, slow]) {
      testWidgets('播放中点两下退到上一个八拍，接着播（命令要 ${latency.inMilliseconds}ms）', (
        tester,
      ) async {
        final p = await open(tester, latency: latency);
        await playTo(p, 10);
        await p.tapTooltip('退一个八拍');
        expect(p.engine.phase, PracticePhase.playing);
        await p.advance(ms(120));
        expectAt(p, 8);
        await p.tapTooltip('退一个八拍');
        await p.advance(ms(120));
        expectAt(p, 4);
        await p.tapTooltip('进一个八拍');
        await p.advance(ms(120));
        expectAt(p, 8);
        // 一口气点两下，第二下时第一下的跳转还没做完。
        await p.tapTooltip('进一个八拍');
        await p.tapTooltip('进一个八拍');
        await p.advance(ms(150));
        expectAt(p, 16);
        await p.advance(ms(1000));
        expect(p.engine.phase, PracticePhase.playing);
        // BUG-08 2.2：播放中退 / 进是先停、跳好、再像点播放一样开始，比以前直接跳多了暂停和
        // 起播的时间（这里命令各 45ms、起播 100ms），1 秒后在 16.7～17.2 秒。
        expectAt(p, 16.7, within: 500);
      });
    }

    testWidgets('没有网格：退 3 秒、进 3 秒，按钮上也这么写', (tester) async {
      final p = await open(tester, grid: null);
      await playTo(p, 10);
      final from = p.position;
      await p.tapTooltip('退 3 秒');
      expect(p.player.seeks.last, from - sec(3));
      await p.advance(ms(100));
      await p.tapTooltip('进 3 秒');
      expect(p.player.seeks.last, from);
      expect(find.byTooltip('退一个八拍'), findsNothing);
      expect(find.byTooltip('进一个八拍'), findsNothing);
    });

    testWidgets('退到头停在头上；快到尾进不动时不跳，说一声', (tester) async {
      final p = await open(tester, duration: sec(14));
      await playTo(p, 1.5);
      await p.tapTooltip('退一个八拍');
      await p.advance(ms(100));
      expectAt(p, 0);
      await playTo(p, 12.5);
      final seeks = p.player.seeks.length;
      await p.tapTooltip('进一个八拍');
      await p.advance(ms(100));
      expect(p.player.seeks.length, seeks);
      expect(noticeOf(tester), '这一段到头了');
      expect(p.engine.phase, PracticePhase.playing);
    });

    testWidgets('拖了时间轴、重来以后，不接着上一次的目标算', (tester) async {
      final p = await open(tester);
      await playTo(p, 10);
      await p.tapTooltip('退一个八拍');
      await dragTo(p, 30.5);
      await p.tapTooltip('退一个八拍'); // 28～32 是第 8 个八拍
      await p.advance(ms(100));
      expectAt(p, 28);
      await p.tapTooltip('从头播放');
      await p.advance(ms(100));
      expectAt(p, 0);
      await p.tapTooltip('进一个八拍');
      await p.advance(ms(100));
      expectAt(p, 4);
    });

    testWidgets('循环自己回到 A 以后，不接着上一次的目标算', (tester) async {
      final p = await open(tester, a: 8, b: 12.5);
      await playTo(p, 11.8);
      await p.tapTooltip('进一个八拍');
      final pressed = p.now;
      await p.advance(ms(100));
      expectAt(p, 12);
      await p.advanceUntil(() => p.engine.loopIndex == 2);
      await p.advance(ms(40));
      // 还在“连着点”的时间里：接着 12 秒算的话，会说到头了。
      expect(p.now - pressed, lessThan(ms(800)));
      await p.tapTooltip('进一个八拍');
      await p.advance(ms(100));
      expectAt(p, 12);
    });
  });

  group('AC-2 循环练习中不越过 A、B', () {
    testWidgets('连着退只到 A，进不过 B，遍数不变，之后照常循环', (tester) async {
      final p = await open(tester, a: 8, b: 16);
      await playTo(p, 14.5, loop: 2);
      for (final at in [12, 8, 8, 8]) {
        await p.tapTooltip('退一个八拍');
        await p.advance(ms(100));
        expectAt(p, at);
        expect(p.engine.loopIndex, 2);
      }
      await p.tapTooltip('进一个八拍');
      await p.advance(ms(100));
      expectAt(p, 12);
      final seeks = p.player.seeks.length;
      await p.tapTooltip('进一个八拍');
      expect(p.player.seeks.length, seeks);
      expect(noticeOf(tester), '这一段到头了');
      expect(p.engine.loopIndex, 2);

      final from = p.now;
      await p.advanceUntil(() => p.engine.loopIndex == 3);
      expect((p.now - from).inMilliseconds, inInclusiveRange(3700, 4300));
      await p.advance(ms(100));
      expectAt(p, 8, within: 200);
      expectRange(p, 8, 16);
    });

    testWidgets('重复 2 遍，第 2 遍里退：还是练满第 2 遍才停', (tester) async {
      final p = await open(
        tester,
        a: 8,
        b: 12,
        config: noCountdown.copyWith(repeatCount: 2),
        latency: slow,
      );
      await playTo(p, 11, loop: 2);
      await p.tapTooltip('退一个八拍');
      await p.advance(ms(3000));
      expect(p.engine.phase, PracticePhase.playing);
      expect(p.engine.loopIndex, 2);
      expect(await practiseToEnd(p), [2]);
      expect(p.position, greaterThanOrEqualTo(sec(11.9)));
    });

    testWidgets('分解练习时不越过当前这一步', (tester) async {
      final p = await open(
        tester,
        a: 8,
        b: 16,
        config: noCountdown.copyWith(drillMode: DrillMode.each),
      );
      await pressPlay(p);
      await p.advance(ms(300));
      await p.tapTooltip('下一步'); // 第 2 步是 12～16 秒
      await p.advance(ms(1500));
      expect(p.engine.drillStepIndex, 1);
      for (var i = 0; i < 2; i++) {
        await p.tapTooltip('退一个八拍');
        await p.advance(ms(100));
        expectAt(p, 12);
      }
      expect(p.engine.drillStepIndex, 1);
      expect(p.engine.loopIndex, 1);
    });
  });

  group('AC-3、UT-10 播放键两边的按钮', () {
    void expectFrame(WidgetTester tester) {
      expect(iconOf(tester, '上一帧'), Icons.skip_previous);
      expect(iconOf(tester, '下一帧'), Icons.skip_next);
      expect(find.byTooltip('退一个八拍'), findsNothing);
      expect(find.byTooltip('进一个八拍'), findsNothing);
    }

    void expectEight(WidgetTester tester) {
      expect(iconOf(tester, '退一个八拍'), Icons.fast_rewind);
      expect(iconOf(tester, '进一个八拍'), Icons.fast_forward);
      expect(find.byTooltip('上一帧'), findsNothing);
      expect(find.byTooltip('下一帧'), findsNothing);
    }

    testWidgets('停下、暂停、练完是逐帧，和以前一样；播放中是八拍', (tester) async {
      final p = await open(
        tester,
        a: 8,
        b: 12,
        config: noCountdown.copyWith(repeatCount: 1),
      );
      const frame = Duration(microseconds: 33333); // 每秒 30 帧
      expectFrame(tester);
      await dragTo(p, 9);
      await p.tapTooltip('下一帧');
      await p.advance(ms(50));
      expect(p.position, sec(9) + frame);

      await playTo(p, 9.5);
      expectEight(tester);

      await pressPlay(p); // 暂停
      await p.advance(ms(100));
      expect(p.engine.phase, PracticePhase.paused);
      expectFrame(tester);
      final at = p.position;
      await p.tapTooltip('上一帧');
      await p.advance(ms(50));
      expect((p.position - (at - frame)).abs(), lessThan(ms(2)));
      expect(p.engine.phase, PracticePhase.paused);
      expect(p.player.playing, isFalse);

      await pressPlay(p);
      await p.advanceUntil(() => p.engine.phase == PracticePhase.finished);
      expectFrame(tester);
    });

    testWidgets('倒计时中：退是从头数，进不管用', (tester) async {
      final p = await open(tester, a: 8, b: 12, config: countdown3);
      await pressPlay(p);
      await p.advance(ms(2200));
      expect(p.engine.phase, PracticePhase.countdown);
      expect(p.engine.countdownRemaining, 1);
      expectEight(tester);

      await p.tapTooltip('进一个八拍');
      await p.advance(ms(100));
      expect(p.engine.phase, PracticePhase.countdown);
      expect(p.engine.countdownRemaining, 1);
      expect(p.position, sec(8));
      expect(noticeOf(tester), isNull);

      await p.tapTooltip('退一个八拍');
      await p.advance(ms(100));
      expect(p.engine.phase, PracticePhase.countdown);
      expect(p.engine.countdownRemaining, 3);
      await p.advance(ms(2700));
      expect(p.engine.phase, PracticePhase.countdown);
      await p.advance(ms(500));
      expectFromStart(p, 8, 12, within: 400);
    });

    testWidgets('休息中：退是重新歇，还是第 2 遍；进不管用', (tester) async {
      final p = await open(
        tester,
        a: 8,
        b: 12,
        config: noCountdown.copyWith(repeatCount: 2, restSeconds: 3),
      );
      await pressPlay(p);
      await p.advanceUntil(() => p.engine.phase == PracticePhase.resting);
      await p.advance(ms(2200));
      expect(p.engine.restRemaining, 1);
      expectEight(tester);
      final loop = p.engine.loopIndex;

      await p.tapTooltip('进一个八拍');
      await p.advance(ms(100));
      expect(p.engine.phase, PracticePhase.resting);
      expect(p.engine.restRemaining, 1);

      await p.tapTooltip('退一个八拍');
      await p.advance(ms(100));
      expect(p.engine.phase, PracticePhase.resting);
      expect(p.engine.restRemaining, 3);
      expect(p.engine.loopIndex, loop);
      await p.advance(ms(2700));
      expect(p.engine.phase, PracticePhase.resting);
      expect(await practiseToEnd(p), [2]);
    });

    testWidgets('4 拍一组写“四拍”', (tester) async {
      final p = await open(
        tester,
        grid: const BeatGrid(bpm: 120, beatsPerBar: 4),
      );
      await playTo(p, 5);
      expect(find.byTooltip('退一个四拍'), findsOneWidget);
      expect(find.byTooltip('进一个四拍'), findsOneWidget);
    });

    testWidgets('全屏一直是退、进：停着、暂停时点只移动位置，不播放', (tester) async {
      final p = await open(tester);
      await p.enterFullscreen();
      expectEight(tester);
      await p.tapTooltip('进一个八拍');
      await p.advance(ms(100));
      await p.tapTooltip('进一个八拍');
      await expectParked(p, 8);
      expectEight(tester);

      await p.tapTooltip('播放');
      await p.advance(ms(1500));
      expect(p.engine.phase, PracticePhase.playing);
      expectEight(tester);
      await p.tapTooltip('暂停');
      await p.advance(ms(100));
      expect(p.engine.phase, PracticePhase.paused);
      expectEight(tester);
      await p.tapTooltip('退一个八拍'); // 约 9.4 秒，离开头超过 2 拍，先退到开头
      await p.tapTooltip('退一个八拍');
      await expectParked(p, 4);
      expect(p.engine.phase, PracticePhase.paused);
    });

    testWidgets('全屏播放中退、进，接着播', (tester) async {
      final p = await open(tester, a: 8, b: 24);
      await p.enterFullscreen();
      await p.tapTooltip('播放');
      await p.advance(ms(1500));
      await p.tapTooltip('进一个八拍');
      await p.advance(ms(100));
      expectAt(p, 12);
      await p.tapTooltip('退一个八拍');
      await p.advance(ms(100));
      expectAt(p, 8);
      expect(p.engine.phase, PracticePhase.playing);
      expect(p.engine.loopIndex, 1);
    });
  });

  group('AC-4 练着换段', () {
    testWidgets('播放中点“下一个八拍”：马上从下一个八拍开头开始练', (tester) async {
      final p = await open(tester, a: 8, b: 12);
      await playTo(p, 9.5);
      await p.tapText('下一个八拍');
      expect(noticeOf(tester), '第 4 个八拍');
      await p.advance(ms(100));
      expectFromStart(p, 12, 16);
      await p.advanceUntil(() => p.engine.loopIndex == 2);
      await p.advance(ms(100));
      expectAt(p, 12, within: 200);
    });

    testWidgets('设了倒计时：先停在新的 A，数完再练', (tester) async {
      final p = await open(tester, a: 8, b: 12, config: countdown3);
      await playTo(p, 9.5);
      await p.tapText('下一个八拍');
      await p.advance(ms(100));
      expectRange(p, 12, 16);
      expect(p.engine.phase, PracticePhase.countdown);
      expect(p.engine.countdownRemaining, 3);
      expect(p.player.playing, isFalse);
      expect(p.position, sec(12));
      await p.advance(ms(3200));
      expectFromStart(p, 12, 16, within: 400);
    });

    // “从新的 A 开始练，遍数从 1 算”：重复 2 遍、已经练到第 2 遍时换段，新的一段照样练满 2 遍。
    final twice = noCountdown.copyWith(repeatCount: 2);
    for (final latency in [Duration.zero, slow]) {
      for (final (name, config, phase, direction) in [
        ('第 2 遍里往前换段', twice, PracticePhase.playing, -1),
        ('第 2 遍里往后换段', twice, PracticePhase.playing, 1),
        (
          '第 2 遍的倒计时中换段',
          countdown3.copyWith(repeatCount: 2),
          PracticePhase.countdown,
          1,
        ),
        (
          '第 1 遍练完、休息中换段',
          twice.copyWith(restSeconds: 3),
          PracticePhase.resting,
          1,
        ),
      ]) {
        testWidgets('重复 2 遍，$name：从新的 A 开始，练满 2 遍才停'
            '（命令要 ${latency.inMilliseconds}ms）', (tester) async {
          final p = await open(
            tester,
            a: 8,
            b: 12,
            config: config,
            latency: latency,
          );
          await playTo(p, 11); // 第 1 遍快练完了
          if (phase == PracticePhase.playing) {
            await playTo(p, 9.5, loop: 2);
          } else {
            await p.advanceUntil(() => p.engine.phase == phase);
            await p.advance(ms(1300));
          }
          expect(p.engine.phase, phase);

          await p.tapText(direction < 0 ? '上一个八拍' : '下一个八拍');
          final a = direction < 0 ? 4 : 12;
          expectRange(p, a, a + 4);
          await p.advance(ms(250));
          if (config.countdownType == CountdownType.off) {
            expectFromStart(p, a, a + 4, within: 250);
          } else {
            expect(p.engine.phase, PracticePhase.countdown);
            expect(p.engine.countdownRemaining, 3);
            expect(p.position, sec(a));
          }
          final begin = p.now;
          expect(await practiseToEnd(p), [1, 2]);
          expect(p.now - begin, greaterThan(ms(7500)));
          expect((p.position - sec(a + 4)).abs(), lessThan(ms(150)));
        });
      }
    }

    testWidgets('倒计时最后一刻换段：视频已经提前起播了，也不会卡住', (tester) async {
      for (final before in [30, 60, 90, 150, 300]) {
        final p = await open(
          tester,
          a: 8,
          b: 12,
          config: countdown3,
          latency: slow,
        );
        await pressPlay(p);
        await p.advance(ms(3000 - before));
        await p.tapText('下一个八拍');
        await p.advance(ms(200));
        expect(p.engine.phase, PracticePhase.countdown, reason: '提前 $before');
        expect(p.position, sec(12), reason: '提前 $before');
        await p.advance(ms(5000));
        expect(p.engine.phase, PracticePhase.playing);
        expect(
          (p.position - sec(14.2)).abs(),
          lessThan(ms(300)),
          reason: '提前 $before，播到 ${p.position}',
        );
        await tester.pumpWidget(const SizedBox());
        await p.advance(ms(200));
      }
    });

    testWidgets('全屏顶栏“下一段”也一样', (tester) async {
      final p = await open(tester, a: 8, b: 16);
      await p.enterFullscreen();
      await p.tapTooltip('播放');
      await p.advance(ms(1500));
      await p.tapTooltip('下一段');
      await p.advance(ms(100));
      expectFromStart(p, 16, 24);
      expect(noticeOf(tester), '第 5～6 个八拍');
      await p.tapTooltip('上一段');
      await p.advance(ms(100));
      expectFromStart(p, 8, 16);
    });
  });

  group('AC-4 刚点的还没做完，马上又点', () {
    /// 连着蓝牙耳机，提前量 [leadMs]：起播前要多等，命令也要过一会儿才做完，
    /// 这期间引擎报的状态、位置都还不是刚点的那一下要的。
    Future<PlayerHarness> openSlow(
      WidgetTester tester, {
      num b = 12,
      PracticeConfig config = noCountdown,
      int leadMs = 300,
    }) async {
      final p = await open(
        tester,
        a: 8,
        b: b,
        config: config,
        duration: sec(120),
        metronome: bluetoothTicking(leadMs),
        latency: slow,
      );
      useBluetooth(p);
      await p.advance(ms(100));
      return p;
    }

    Future<void> close(PlayerHarness p) async {
      await p.tester.pumpWidget(const SizedBox());
      await p.advance(ms(500));
    }

    Future<void> next(PlayerHarness p) => p.tapText('下一个八拍');
    final rest = noCountdown.copyWith(restSeconds: 3);

    // 每一项：先到 [ready] 说的状态，点 [first]，隔一会儿再点一次“下一个八拍”。
    for (final (name, config, ready, first, a) in [
      ('停着点播放', noCountdown, null, pressPlay, 12),
      ('停着点播放，要倒计时', countdown3, null, pressPlay, 12),
      (
        '停着点“练这个八拍”',
        noCountdown,
        null,
        (PlayerHarness p) => p.tapText('练这个八拍'),
        12,
      ),
      (
        '播放中点重来',
        noCountdown,
        PracticePhase.playing,
        (PlayerHarness p) => p.tapTooltip('从 A 点重来'),
        12,
      ),
      ('播放中换段', noCountdown, PracticePhase.playing, next, 16),
      ('休息中换段', rest, PracticePhase.resting, next, 16),
      ('倒计时中换段', countdown3, PracticePhase.countdown, next, 16),
    ]) {
      testWidgets('$name，接着点“下一个八拍”：在新的一段里接着练', (tester) async {
        for (final gap in [0, 40, 100, 150, 250, 400]) {
          final p = await openSlow(tester, config: config);
          if (ready != null) {
            await pressPlay(p);
            await p.advanceUntil(() => p.engine.phase == ready);
            await p.advance(ms(1300));
            expect(p.engine.phase, ready);
          }
          await first(p);
          await p.advance(ms(gap));
          await next(p);
          expectRange(p, a, a + 4);
          await p.advanceUntil(
            () =>
                p.engine.phase == PracticePhase.playing &&
                p.position >= sec(a + 1),
            timeout: sec(8),
            reason: '隔 $gap 毫秒，没有在新的一段里练起来',
          );
          expect(p.position, lessThan(sec(a + 4)), reason: '隔 $gap 毫秒');
          expect(p.engine.loopIndex, 1);
          await close(p);
        }
      });
    }

    testWidgets('播放中点了暂停，接着点“下一个八拍”：停在新的 A', (tester) async {
      for (final gap in [0, 40, 100]) {
        final p = await openSlow(tester);
        await playTo(p, 9.5);
        await pressPlay(p);
        await p.advance(ms(gap));
        await next(p);
        expectRange(p, 12, 16);
        await p.advance(ms(500));
        await expectParked(p, 12);
        await close(p);
      }
    });

    for (final (name, config, phase) in [
      ('倒计时', countdown3, PracticePhase.countdown),
      ('休息', rest, PracticePhase.resting),
    ]) {
      testWidgets('$name中连点两下“退”：从头等一次，不会停下来', (tester) async {
        for (final gap in [0, 20, 60, 100, 200]) {
          final p = await openSlow(tester, config: config);
          await pressPlay(p);
          await p.advanceUntil(() => p.engine.phase == phase);
          await p.advance(ms(1300));
          await p.tapTooltip('退一个八拍');
          await p.advance(ms(gap));
          await p.tapTooltip('退一个八拍');
          await p.advance(ms(300));
          expect(p.engine.phase, phase, reason: '隔 $gap 毫秒');
          expect(p.position, sec(8));
          await p.advanceUntil(
            () => p.engine.phase == PracticePhase.playing,
            timeout: sec(5),
            reason: '隔 $gap 毫秒，没有练起来',
          );
          await close(p);
        }
      });
    }

    testWidgets('换段后要倒计时，马上点退、进：照样从新的 A 倒计时', (tester) async {
      for (final side in ['退一个八拍', '进一个八拍']) {
        for (final gap in [0, 40, 100, 200]) {
          final p = await openSlow(tester, config: countdown3);
          await playTo(p, 9.5);
          await next(p);
          await p.advance(ms(gap));
          await p.tapTooltip(side);
          await p.advance(ms(500));
          expect(
            p.engine.phase,
            PracticePhase.countdown,
            reason: '$side，隔 $gap 毫秒',
          );
          expect(p.position, sec(12));
          expect(noticeOf(tester), isNot('这一段到头了'));
          await close(p);
        }
      }
    });

    // 一段是 2 个八拍：8～16 秒换到 16～24 秒。
    for (final (what, press, at) in [
      ('退', (PlayerHarness p) => p.tapTooltip('退一个八拍'), 16),
      ('进', (PlayerHarness p) => p.tapTooltip('进一个八拍'), 20),
      ('练这个八拍', (PlayerHarness p) => p.tapText('练这个八拍'), 16),
    ]) {
      testWidgets('换段后马上点$what：按新的 A 算，不按旧位置', (tester) async {
        for (final gap in [0, 40, 100, 200]) {
          final p = await openSlow(tester, b: 16, leadMs: 450);
          await playTo(p, 13);
          await p.tapText('下一段');
          await p.advance(ms(gap));
          await press(p);
          expectRange(p, 16, what == '练这个八拍' ? 20 : 24);
          await p.advance(ms(700));
          await p.advanceUntil(
            () => p.engine.phase == PracticePhase.playing && p.player.playing,
            timeout: sec(3),
          );
          expectAt(p, at, within: 900);
          await close(p);
        }
      });
    }

    testWidgets('快速连点 3 下换段：马上在最后一段里练起来', (tester) async {
      for (final gap in [80, 200]) {
        final p = await openSlow(tester, leadMs: 450);
        await playTo(p, 9.5);
        for (var i = 0; i < 3; i++) {
          if (i > 0) await p.advance(ms(gap));
          await next(p);
        }
        expectRange(p, 20, 24);
        await p.advance(ms(1200));
        expect(p.engine.phase, PracticePhase.playing, reason: '隔 $gap 毫秒');
        expectAt(p, 20, within: 1100);
        await close(p);
      }
    });
  });

  group('AC-5 停着换段', () {
    /// 换段前显示着第几遍；换完停在新的 A，不显示旧的遍数，再点播放从新的 A 练第 1 遍。
    Future<void> check(PlayerHarness p, num a) async {
      await p.tapText('下一个八拍');
      expectRange(p, a, a + 4);
      await expectParked(p, a);
      expect(_loopText, findsNothing);
      await pressPlay(p);
      await p.advance(ms(200));
      expectFromStart(p, a, a + 4, within: 200);
      expect(_loopText, findsWidgets);
    }

    testWidgets('停下：点两次，停在第 5 个八拍的开头', (tester) async {
      final p = await open(tester, a: 8, b: 12);
      await p.tapText('下一个八拍');
      expect(noticeOf(tester), '第 4 个八拍');
      await check(p, 16);
      expect(noticeOf(tester), '第 5 个八拍');
    });

    testWidgets('暂停在第 2 遍', (tester) async {
      final p = await open(
        tester,
        a: 8,
        b: 12,
        config: noCountdown.copyWith(repeatCount: 3),
      );
      await playTo(p, 10, loop: 2);
      await pressPlay(p);
      await p.advance(ms(100));
      expect(p.engine.phase, PracticePhase.paused);
      expect(_loopText, findsWidgets);
      await check(p, 12);
    });

    testWidgets('练完了', (tester) async {
      final p = await open(
        tester,
        a: 8,
        b: 12,
        config: noCountdown.copyWith(repeatCount: 1),
      );
      await pressPlay(p);
      await practiseToEnd(p);
      await check(p, 12);
    });

    testWidgets('分解练习只有 1 步，练了 3 遍停下等着', (tester) async {
      final p = await open(
        tester,
        a: 8,
        b: 12,
        config: noCountdown.copyWith(drillMode: DrillMode.each),
      );
      await pressPlay(p);
      await p.advanceUntil(() => p.engine.waitingNextStep);
      await p.advance(ms(100));
      expect(noticeOf(tester), '练了 3 遍，按播放再练');
      expect(find.byType(SegmentNavRow), findsOneWidget);
      await check(p, 12);
    });

    testWidgets('暂停时在全屏顶栏换', (tester) async {
      final p = await open(tester, a: 8, b: 16);
      await p.enterFullscreen();
      await p.tapTooltip('上一段');
      expectRange(p, 0, 8);
      await expectParked(p, 0);
    });
  });

  group('AC-6 来回换、到头到尾', () {
    for (final (playing, latency) in [
      (false, Duration.zero),
      (true, Duration.zero),
      (true, slow),
    ]) {
      testWidgets('连点 20 次下一个、20 次上一个，A、B 完全一样'
          '（${playing ? '播放中' : '停着'}，命令要 ${latency.inMilliseconds}ms）', (
        tester,
      ) async {
        const grid = BeatGrid(bpm: 97.3, downbeat: Duration(milliseconds: 137));
        final p = await open(
          tester,
          grid: grid,
          duration: sec(120),
          latency: latency,
        );
        await playTo(p, 3);
        await p.tapText('练这个八拍');
        await p.advance(ms(300));
        final a = p.engine.a!;
        final b = p.engine.b!;
        expect(a, grid.beatTime(0));
        expect(b, grid.beatTime(8));
        if (!playing) {
          await pressPlay(p);
          await p.advance(ms(100));
        }
        for (var i = 1; i <= 20; i++) {
          await p.tapText('下一个八拍');
          await p.advance(ms(playing ? 80 : 0));
          expect(p.engine.a, grid.beatTime(8 * i), reason: '第 $i 次');
        }
        expect(noticeOf(tester), '第 21 个八拍');
        for (var i = 1; i <= 20; i++) {
          await p.tapText('上一个八拍');
          await p.advance(ms(playing ? 80 : 0));
        }
        expect(p.engine.a, a);
        expect(p.engine.b, b);
        await p.advance(ms(400));
        expect((p.position - a).inMilliseconds, inInclusiveRange(-1, 500));
        expect(
          p.engine.phase,
          playing ? PracticePhase.playing : isNot(PracticePhase.playing),
        );
        // 点得太快，还有重来的命令排着队，等它们做完再结束。
        await p.advance(ms(2000));
        await tester.pumpWidget(const SizedBox());
        await p.advance(ms(300));
      });
    }

    testWidgets('没有网格：按时间长度换，来回也一样', (tester) async {
      final p = await open(tester, a: 1.234, b: 4.567, grid: null);
      for (var i = 0; i < 16; i++) {
        await p.tapText('下一段');
      }
      expect(p.engine.a, sec(1.234 + 3.333 * 16));
      expect(noticeOf(tester), '0:54～0:57');
      for (var i = 0; i < 16; i++) {
        await p.tapText('上一段');
      }
      expectRange(p, 1.234, 4.567);
    });

    testWidgets('到头、到尾：说一声，A、B 不动，接着练', (tester) async {
      final p = await open(tester, a: 0, b: 4);
      await playTo(p, 1.5);
      await p.tapText('上一个八拍');
      expect(noticeOf(tester), '已经是第一段了');
      await p.advance(ms(200));
      expectRange(p, 0, 4);
      expect(p.engine.phase, PracticePhase.playing);
      expectAt(p, 1.7, within: 200);

      for (var i = 0; i < 14; i++) {
        await p.tapText('下一个八拍');
      }
      expectRange(p, 56, 60);
      await p.tapText('下一个八拍');
      expect(noticeOf(tester), '已经是最后一段了');
      expectRange(p, 56, 60);
    });

    testWidgets('循环关着，换段会打开', (tester) async {
      final p = await open(tester, a: 8, b: 12, loop: false);
      await p.tapText('下一个八拍');
      expect(p.engine.loopEnabled, isTrue);
      expectRange(p, 12, 16);
    });
  });

  group('这一行、全屏顶栏显示什么', () {
    testWidgets('分解成几步时是上一步、下一步，不能换段', (tester) async {
      final p = await open(
        tester,
        a: 8,
        b: 16,
        config: noCountdown.copyWith(drillMode: DrillMode.each),
      );
      expect(find.byType(SegmentNavRow), findsNothing);
      expect(find.byTooltip('上一步'), findsOneWidget);
      await p.enterFullscreen();
      expect(find.byTooltip('上一段'), findsNothing);
      await p.tapTooltip('播放');
      await p.advance(ms(300));
      await p.tapTooltip('下一步');
      await p.advance(ms(300));
      expect(p.engine.drillStepIndex, 1);
      expectRange(p, 8, 16);
    });

    testWidgets('分解只有 1 步时算不分解', (tester) async {
      final p = await open(
        tester,
        a: 8,
        b: 12,
        config: noCountdown.copyWith(drillMode: DrillMode.each),
      );
      expect(find.byType(SegmentNavRow), findsOneWidget);
      expect(find.byTooltip('上一步'), findsNothing);
      await p.enterFullscreen();
      expect(find.byTooltip('上一步'), findsNothing);
      await p.tapTooltip('下一段');
      expectRange(p, 12, 16);
    });

    testWidgets('没设齐 A、B：这一行还在，换段点不动；全屏顶栏没有这两个按钮', (tester) async {
      final p = await open(tester, a: 8);
      expect(find.byType(SegmentNavRow), findsOneWidget);
      expect(find.byTooltip('先设好 A、B 才能换'), findsNWidgets(2));
      await tester.tap(find.text('下一个八拍'), warnIfMissed: false);
      await tester.pump();
      expect(p.engine.a, sec(8));
      expect(p.engine.b, isNull);
      await p.enterFullscreen();
      expect(find.byTooltip('上一段'), findsNothing);
      expect(find.byTooltip('下一段'), findsNothing);
      expect(find.byTooltip('上一步'), findsNothing);
    });

    testWidgets('设好 B 以后上面的按钮不挪位置', (tester) async {
      final p = await open(tester, a: 8);
      final before = tester.getRect(find.text('设 B'));
      await dragTo(p, 12);
      await p.tapText('设 B');
      await p.advance(ms(100));
      expectRange(p, 8, 12);
      expect(
        tester.getRect(find.textContaining(RegExp('^B '))).center.dy,
        before.center.dy,
      );
    });
  });

  group('AC-7 练这个八拍', () {
    testWidgets('没设 A、B，播到 10 秒点：循环 8～12 秒', (tester) async {
      final p = await open(tester);
      await playTo(p, 10);
      await p.tapText('练这个八拍');
      expect(noticeOf(tester), '第 3 个八拍');
      expect(undoButton, findsNothing); // 本来就没有 A、B
      await p.advance(ms(100));
      expectFromStart(p, 8, 12);
      await p.advanceUntil(() => p.engine.loopIndex == 2);
      expectRange(p, 8, 12);
    });

    testWidgets('停着点：按设置倒计时，然后开始练', (tester) async {
      final p = await open(tester, config: countdown3);
      await dragTo(p, 10);
      await p.tapText('练这个八拍');
      await p.advance(ms(100));
      expectRange(p, 8, 12);
      expect(p.engine.phase, PracticePhase.countdown);
      expect(p.position, sec(8));
      await p.advance(ms(3100));
      expectFromStart(p, 8, 12, within: 300);
    });

    testWidgets('倒计时中（提前 2 秒进入）、练完停在 B，连着点 A、B 都不变', (tester) async {
      final p = await open(
        tester,
        config: countdown3.copyWith(leadInSeconds: 2, repeatCount: 1),
      );
      await dragTo(p, 10);
      for (var i = 0; i < 4; i++) {
        await p.tapText('练这个八拍');
        await p.advance(ms(300));
        expect(p.engine.phase, PracticePhase.countdown);
        expectRange(p, 8, 12);
      }
      expect(p.position, sec(6));
      await practiseToEnd(p);
      await p.advance(ms(100));
      await p.tapText('练这个八拍');
      expectRange(p, 8, 12);
    });

    testWidgets('没有网格时没有这个按钮', (tester) async {
      await open(tester, a: 8, b: 12, grid: null);
      expect(find.byType(SegmentNavRow), findsOneWidget);
      expect(find.text('练这个八拍'), findsNothing);
    });

    testWidgets('分解练习开着，点完这一行还在，能接着换', (tester) async {
      final p = await open(
        tester,
        config: noCountdown.copyWith(drillMode: DrillMode.each),
      );
      await playTo(p, 10);
      await p.tapText('练这个八拍');
      await p.advance(ms(200));
      expectFromStart(p, 8, 12, within: 200);
      await p.tapText('下一个八拍');
      await p.advance(ms(200));
      expectFromStart(p, 12, 16, within: 200);
    });
  });

  group('AC-8 撤销', () {
    /// 点“撤销”：回到原来的 A、B，停在 A，不自动开练，按钮没了。
    Future<void> undo(PlayerHarness p, num a, num b, {bool loop = true}) async {
      await p.tap(undoButton);
      expectRange(p, a, b);
      expect(p.engine.loopEnabled, loop);
      expect(noticeCard, findsNothing);
      await expectParked(p, a);
      expect(p.engine.phase, PracticePhase.idle);
      expect(_loopText, findsNothing);
    }

    Finder point(String letter) =>
        find.textContaining(RegExp('^(设 $letter\$|$letter [0-9])'));

    testWidgets('清除 A、B', (tester) async {
      final p = await open(tester, a: 8, b: 16);
      await playTo(p, 10);
      await p.tapTooltip('清除 A、B 点');
      expect(p.engine.a, isNull);
      expect(p.engine.b, isNull);
      expect(noticeOf(tester), '已清除 A、B');
      await undo(p, 8, 16);
      // 撤销完点播放，照常从 A 练第 1 遍。
      await pressPlay(p);
      await p.advance(ms(200));
      expectFromStart(p, 8, 16, within: 200);
    });

    testWidgets('重新设 A', (tester) async {
      final p = await open(tester, a: 8, b: 16);
      await playTo(p, 13);
      await p.tap(point('A'));
      expectRange(p, 12, 16);
      await undo(p, 8, 16);
    });

    testWidgets('重新设 B', (tester) async {
      final p = await open(tester, a: 8, b: 16);
      await playTo(p, 13);
      await p.tap(point('B'));
      expectRange(p, 8, 12);
      await undo(p, 8, 16);
    });

    testWidgets('在 B 后面重新设 A（B 会清掉），循环原来是关着的', (tester) async {
      final p = await open(tester, a: 8, b: 16, loop: false);
      await dragTo(p, 30.2);
      await p.tap(point('A'));
      expect(p.engine.a, isNot(sec(8)));
      expect(p.engine.b, isNull);
      await undo(p, 8, 16, loop: false);
    });

    testWidgets('没有网格时重新设 A：也有提示、能撤销', (tester) async {
      final p = await open(tester, a: 8, b: 16, grid: null);
      await dragTo(p, 13);
      await p.tap(point('A'));
      expectRange(p, 13, 16);
      expect(noticeOf(tester), 'A、B 改成了 0:13.0～0:16.0');
      await undo(p, 8, 16);
    });

    testWidgets('练这个八拍，循环原来是关着的', (tester) async {
      final p = await open(tester, a: 8, b: 16, loop: false);
      await playTo(p, 13);
      await p.tapText('练这个八拍');
      expectRange(p, 12, 16);
      expect(p.engine.loopEnabled, isTrue);
      expect(noticeOf(tester), '第 4 个八拍');
      await undo(p, 8, 16, loop: false);
    });

    for (final latency in [Duration.zero, slow]) {
      testWidgets('载入段落：练习设置也恢复（命令要 ${latency.inMilliseconds}ms）', (
        tester,
      ) async {
        final p = await open(tester, a: 8, b: 12, latency: latency);
        await p.tapTooltip('保存当前段落');
        await p.advance(ms(100));
        await p.tapText('保存');
        await p.advance(ms(300));
        final saved = p.engine.config;

        await p.tapTooltip('慢一点');
        await p.advance(ms(100));
        await p.tapText('下一个八拍');
        await p.advance(ms(200));
        expectRange(p, 12, 16);
        final mine = p.engine.config;
        expect(mine.speed, lessThan(saved.speed));

        await p.tapTooltip('段落');
        await p.advance(ms(500));
        await p.tapText('段落 1');
        await p.advance(ms(500));
        expectRange(p, 8, 12);
        expect(p.engine.config.speed, saved.speed);
        expect(noticeOf(tester), '已载入“段落 1”');
        await undo(p, 12, 16);
        expect(p.engine.config.speed, mine.speed);
        expect(p.engine.config.toJson(), mine.toJson());
      });
    }

    testWidgets('载入渐进加速的段落，练起来再撤销：速度也回到原来的', (tester) async {
      final p = await open(
        tester,
        a: 8,
        b: 12,
        config: noCountdown.copyWith(trainerEnabled: true),
      );
      await p.tapTooltip('保存当前段落');
      await p.advance(ms(100));
      await p.tapText('保存');
      await p.advance(ms(300));
      p.engine.updateConfig(noCountdown);
      await p.advance(ms(100));
      expect(find.text('1.00×'), findsOneWidget);

      await p.tapTooltip('段落');
      await p.advance(ms(500));
      await p.tapText('段落 1');
      await p.advance(ms(500));
      await pressPlay(p);
      await p.advance(ms(300));
      expect(find.text('0.60×'), findsOneWidget);
      await undo(p, 8, 12);
      expect(find.text('1.00×'), findsOneWidget);
      await p.tapTooltip('慢一点');
      await p.advance(ms(100));
      expect(p.engine.config.speed, 0.95);
      await pressPlay(p);
      await p.advance(ms(300));
      expect(find.text('0.95×'), findsOneWidget);
    });

    testWidgets('8 秒后按钮就没了', (tester) async {
      final p = await open(tester, a: 8, b: 16);
      await p.tapTooltip('清除 A、B 点');
      await p.advance(ms(7900));
      expect(undoButton, findsOneWidget);
      await p.advance(ms(200));
      expect(undoButton, findsNothing);
      expect(p.engine.a, isNull);
    });

    testWidgets('被别的提示换掉就不能撤销了', (tester) async {
      final p = await open(tester, a: 8, b: 16);
      await p.tapTooltip('清除 A、B 点');
      p.engine.onNotice!('别的提示');
      await tester.pump();
      expect(noticeOf(tester), '别的提示');
      expect(undoButton, findsNothing);
      await p.advance(ms(5000));
      expect(undoButton, findsNothing);
      expect(p.engine.a, isNull);
    });

    testWidgets('连着做两次，只撤销后一次', (tester) async {
      final p = await open(tester, a: 8, b: 16);
      await playTo(p, 13);
      await p.tapText('练这个八拍');
      await p.advance(ms(200));
      expectRange(p, 12, 16);
      await p.tapTooltip('清除 A、B 点');
      await undo(p, 12, 16);
    });

    testWidgets('“练这个八拍”连点两下，撤销回到用户原来的 A、B', (tester) async {
      final p = await open(tester, a: 8, b: 16);
      await playTo(p, 13);
      await p.tapText('练这个八拍');
      await p.advance(ms(300));
      await p.tapText('练这个八拍');
      await p.advance(ms(300));
      expectRange(p, 12, 16);
      await undo(p, 8, 16);
    });

    testWidgets('还能撤销时又做了不用撤销的事，“撤销”留着', (tester) async {
      final p = await open(tester, a: 8, b: 16);
      await p.tapTooltip('清除 A、B 点');
      await dragTo(p, 30);
      await p.tapText('设 A');
      expect(p.engine.a, isNotNull);
      expect(noticeOf(tester), '已清除 A、B');
      await undo(p, 8, 16);
    });

    testWidgets('换段、微调不提供撤销', (tester) async {
      final p = await open(tester, a: 8, b: 16);
      await p.tapText('下一段');
      expect(noticeOf(tester), '第 5～6 个八拍');
      expect(undoButton, findsNothing);
    });

    testWidgets('换视频以后作废', (tester) async {
      final p = await open(tester, a: 8, b: 16);
      // 相册里选了另一个视频（长一点，算不同的视频）。
      final other = '${p.videoPath}.mp4';
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/image_picker'),
        (call) async => other,
      );
      File(p.videoPath).copySync(other);
      p.video.duration = sec(50);

      final first = p.engine;
      await p.tapTooltip('清除 A、B 点');
      expect(undoButton, findsOneWidget);
      await p.tapTooltip('换一个视频');
      await p.settleUntil(
        () => p.engineOrNull != null && p.engine != first,
        '没有换成另一个视频，提示：${noticeOf(tester)}',
      );
      expect(p.engine.player.duration, sec(50));
      expect(undoButton, findsNothing);
      expect(p.engine.a, isNull);
      expect(p.engine.b, isNull);
      await p.advance(ms(2000)); // 新视频自动识别节拍
      await p.settle();
      expect(undoButton, findsNothing);
      expect(p.engine.a, isNull);
    });

    testWidgets('360×640、字体 1.3：点得到“撤销”', (tester) async {
      final p = await open(
        tester,
        a: 8,
        b: 16,
        size: PhoneSize.small,
        textScale: 1.3,
      );
      await playTo(p, 13); // 拍号显示着，提示条要让开它
      await p.tapText('练这个八拍');
      await p.advance(ms(300));
      await undo(p, 8, 16);
    });
  });

  group('UT-12 改了网格以后 A、B 对过去', () {
    Future<void> openSettings(PlayerHarness p) async {
      await p.tapTooltip('练习设置');
      await p.tester.pump(ms(500));
      expect(find.byType(SettingsSheet), findsOneWidget);
    }

    Future<void> tapInSheet(PlayerHarness p, Finder finder) async {
      await Scrollable.ensureVisible(finder.evaluate().single, alignment: 0.5);
      await p.tester.pump(ms(300));
      await p.tester.tap(finder);
      await p.tester.pump(ms(300));
    }

    Future<void> closeSheet(PlayerHarness p) async {
      await p.tester.tapAt(const Offset(20, 20));
      await p.advance(ms(500));
      expect(find.byType(SettingsSheet), findsNothing);
    }

    testWidgets('停着挪拍子位置：设置关掉才对过去，之后照样是“下一个八拍”', (tester) async {
      final p = await open(tester, a: 8, b: 12);
      await openSettings(p);
      await tapInSheet(p, find.text('+50ms'));
      await tapInSheet(p, find.text('+50ms'));
      expectRange(p, 8, 12);
      final seeks = p.player.seeks.length;
      await closeSheet(p);
      expectRange(p, 8.1, 12.1);
      expect(p.player.seeks.length, seeks);
      expect(p.engine.phase, PracticePhase.idle);
      await p.tapText('下一个八拍');
      expectRange(p, 12.1, 16.1);
      expect(noticeOf(tester), '第 4 个八拍');
    });

    testWidgets('播放中改 BPM：换了 A、B，不重新开练', (tester) async {
      final p = await open(tester, a: 8, b: 16);
      await playTo(p, 9);
      await openSettings(p);
      await tapInSheet(p, find.text('+1'));
      expectRange(p, 8, 16);
      final seeks = p.player.seeks.length;
      await closeSheet(p);
      const grid = BeatGrid(bpm: 121);
      expect(p.engine.a, grid.beatTime(16));
      expect(p.engine.b, grid.beatTime(32));
      expect(p.engine.phase, PracticePhase.playing);
      expect(p.engine.loopIndex, 1);
      expect(p.player.seeks.length, seeks);
    });

    for (final loop in [true, false]) {
      testWidgets('跟拍得到新网格：对过去，接着放，不会自己变成循环'
          '（循环${loop ? '开' : '关'}着）', (tester) async {
        final p = await open(tester, a: 8, b: 12, loop: loop);
        await openSettings(p);
        await tapInSheet(p, find.text('重新跟拍'));
        await p.advance(ms(500));
        expect(find.byType(TapAlongPanel), findsOneWidget);
        // 从第 4 个八拍的“1”开始每拍敲一下，都比原来的网格晚 0.1 秒。
        for (var i = 0; i < 9; i++) {
          final at = sec(12.1 + i * 0.5);
          await p.advanceUntil(() => p.position >= at, step: ms(5));
          await p.tap(find.text(i == 0 ? '敲这里' : '$i'));
        }
        final seeks = p.player.seeks.length;
        await p.tapText('完成');
        expect(find.byType(TapAlongPanel), findsNothing);
        final grid = gridOf(tester)!;
        expect(grid, isNot(grid120));
        expect(grid.bpm, closeTo(120, 1));
        final k = (grid.beatIndexAt(sec(8)) / 8).round();
        expect(p.engine.a, grid.beatTime(8 * k));
        expect(p.engine.b, grid.beatTime(8 * k + 8));
        expect(p.engine.a, isNot(sec(8)));
        await p.advance(ms(1500));
        expect(p.engine.phase, PracticePhase.playing);
        expect(p.engine.looping, isFalse);
        expect(p.engine.loopEnabled, loop);
        expect(p.player.seeks.length, seeks);
      });
    }

    testWidgets('练完接着放的时候改网格：对过去，不会自己变成循环', (tester) async {
      final p = await open(
        tester,
        a: 8,
        b: 12,
        config: noCountdown.copyWith(
          repeatCount: 1,
          endAction: EndAction.continuePlaying,
        ),
      );
      await playTo(p, 13);
      expect(p.engine.looping, isFalse);
      await openSettings(p);
      await tapInSheet(p, find.text('+50ms'));
      await closeSheet(p);
      expectRange(p, 8.05, 12.05);
      await p.advance(ms(1000));
      expect(p.engine.looping, isFalse);
      expect(p.position, greaterThan(sec(14)));
    });

    testWidgets('设置里关掉渐进加速：速度马上回到设置里的', (tester) async {
      final p = await open(
        tester,
        a: 8,
        b: 12,
        config: noCountdown.copyWith(trainerEnabled: true),
      );
      await playTo(p, 9);
      await pressPlay(p);
      await p.advance(ms(100));
      expect(find.text('0.60×'), findsOneWidget);
      await openSettings(p);
      await tapInSheet(p, find.text('每练几遍自动加速'));
      await closeSheet(p);
      expect(find.text('1.00×'), findsOneWidget);
    });

    testWidgets('原来不在拍子上的，不动', (tester) async {
      final p = await open(tester, a: 8.2, b: 11.7);
      await openSettings(p);
      await tapInSheet(p, find.text('+50ms'));
      await closeSheet(p);
      expectRange(p, 8.2, 11.7);
    });

    testWidgets('只挪“1”，不动', (tester) async {
      final p = await open(tester, a: 8, b: 12);
      await openSettings(p);
      await tapInSheet(p, find.text('1 往后挪一拍'));
      await closeSheet(p);
      expectRange(p, 8, 12);
    });

    for (final sheetOpen in [false, true]) {
      testWidgets('重新自动识别完：对过去（设置${sheetOpen ? '还开着' : '已经关了'}）', (
        tester,
      ) async {
        final sound = synth(firstBeat: 0.25);
        final pcm = Int16List.fromList([
          for (final v in sound) (v.clamp(-1.0, 1.0) * 32767).round(),
        ]);
        final p = await open(
          tester,
          a: 8,
          b: 12,
          decodeAudio: () async => pcm.buffer.asUint8List(),
        );
        await openSettings(p);
        await tapInSheet(p, find.text('自动识别'));
        await p.tapText('识别');
        await p.advance(ms(100));
        if (!sheetOpen) await closeSheet(p);
        BeatGrid now() => gridOf(tester)!;
        await p.settleUntil(() => now() != grid120, '没有识别出节拍');
        await p.advance(ms(100));
        final grid = now();
        expect(grid.bpm, closeTo(120, 0.5));
        // 原来的第 3 个八拍对到新网格里离 8 秒最近的八拍开头。
        final k = (grid.beatIndexAt(sec(8)) / 8).round();
        expect(p.engine.a, grid.beatTime(8 * k));
        expect(p.engine.b, grid.beatTime(8 * k + 8));
        expect(p.engine.a, isNot(sec(8)));
        expect(p.engine.phase, PracticePhase.idle);
        if (sheetOpen) {
          final a = p.engine.a;
          await closeSheet(p);
          expect(p.engine.a, a);
        }
      });
    }
  });
}

/// 现在的网格，时间轴上画着的那个。
BeatGrid? gridOf(WidgetTester tester) => tester
    .widget<TimelineBar>(find.byType(TimelineBar, skipOffstage: false))
    .grid;
