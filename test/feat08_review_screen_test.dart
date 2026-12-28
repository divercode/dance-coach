// FEAT-08 接到播放页以后审查出来的问题：分解练习到头、快要藏控件时按停、上一下还没做完又按、
// 倒计时里按“进”、第一次的提示刚出来就被换掉。跑真正的 PlayerScreen。

import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:dance_coach/remote/remote_keys.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/feat07_play.dart';
import 'support/feat08_remote.dart';
import 'support/player_harness.dart';

const _enter = LogicalKeyboardKey.enter;
const _next = LogicalKeyboardKey.pageDown;
const _previous = LogicalKeyboardKey.pageUp;
const _again = LogicalKeyboardKey.f5;

void main() {
  /// 马上按一下，不像 [Remote.press] 那样先等 1 秒。
  Future<void> pressNow(Remote r, LogicalKeyboardKey key) async {
    await r.tester.sendKeyEvent(key);
    await r.tester.pump();
  }

  group('分解练习到头', () {
    // 逐个练两个八拍，一共 3 步：8～12、12～16、连起来 8～16。
    const each = DrillMode.each;
    final drill = noCountdown.copyWith(drillMode: each, repeatCount: 2);
    final drillCountdown = countdown3.copyWith(
      drillMode: each,
      countdownTrigger: CountdownTrigger.everyLoop,
    );
    const first = '已经是第一步了';
    const last = '已经是最后一步了';

    Future<Remote> openDrill(WidgetTester tester, PracticeConfig config) async {
      final r = await openRemote(tester, a: 8, b: 16, config: config);
      expect(r.p.engine.drillPlan, hasLength(3));
      return r;
    }

    /// 停着换到最后一步。
    Future<void> parkAtLast(Remote r) async {
      await r.press(_next);
      await r.press(_next);
      await r.p.advance(ms(300));
      expect(r.p.engine.drillStepIndex, 2);
      expect(r.p.engine.phase, PracticePhase.idle);
    }

    /// 按了（点了）以后只出 [notice]，别的都没动。
    Future<void> expectOnlyNotice(
      Remote r,
      Future<void> Function() act,
      String notice,
    ) async {
      final p = r.p;
      final e = p.engine;
      final (phase, step, loop) = (e.phase, e.drillStepIndex, e.loopIndex);
      final (seeks, playing) = (p.player.seeks.length, p.player.playing);
      await act();
      expect(noticeOf(r.tester), notice);
      await p.advance(ms(300));
      expect(noticeOf(r.tester), notice);
      expect((e.phase, e.drillStepIndex, e.loopIndex), (phase, step, loop));
      expect((p.player.seeks.length, p.player.playing), (seeks, playing));
    }

    testWidgets('练完停住后按下一个、停在最后一步按下一个：说已经是最后一步', (tester) async {
      final r = await openDrill(tester, drill);
      await r.press(_enter);
      await r.p.advanceUntil(
        () => r.p.engine.phase == PracticePhase.finished,
        timeout: const Duration(minutes: 1),
      );
      expect(r.p.engine.drillStepIndex, 2);
      await expectOnlyNotice(r, () => r.press(_next), last);
      expect(r.flash, '下一步', reason: '按键收到了，和换段到头一样');

      await tester.pumpWidget(const SizedBox());
      final r2 = await openDrill(tester, drill);
      await parkAtLast(r2);
      await expectOnlyNotice(r2, () => r2.press(_next), last);
    });

    testWidgets('停在第一步、正在练第一步时按上一个：说已经是第一步，练着的不断', (tester) async {
      final r = await openDrill(tester, drill);
      await expectOnlyNotice(r, () => r.press(_previous), first);
      await playTo(r.p, 8.5);
      await expectOnlyNotice(r, () => r.press(_previous), first);
      expect(r.p.engine.phase, PracticePhase.playing);
      expect(r.p.position, greaterThan(sec(9.5)));
    });

    testWidgets('全屏顶栏的两个按钮也一样', (tester) async {
      final r = await openDrill(tester, drill);
      await r.p.enterFullscreen();
      await expectOnlyNotice(r, () => r.p.tapTooltip('上一步'), first);
      await parkAtLast(r);
      await expectOnlyNotice(r, () => r.p.tapTooltip('下一步'), last);
    });

    for (final fullscreen in [false, true]) {
      testWidgets('最后一步的倒计时、休息里按下一个：不结束，接着等'
          '${fullscreen ? '（全屏）' : ''}', (tester) async {
        final r = await openDrill(
          tester,
          drillCountdown.copyWith(restSeconds: 5),
        );
        final p = r.p;
        if (fullscreen) await p.enterFullscreen();
        // 播过 3 秒控件就藏了，休息里没有按钮可点，只能按遥控器。
        Future<void> next() => fullscreen && p.chromeVisible
            ? p.tapTooltip('下一步')
            : r.press(_next);

        await parkAtLast(r);
        await r.press(_enter);
        await p.advance(ms(300));
        expect(p.engine.phase, PracticePhase.countdown);
        if (!fullscreen) {
          final button = tester.widget<IconButton>(
            find.ancestor(
              of: find.byIcon(Icons.chevron_right),
              matching: find.byType(IconButton),
            ),
          );
          expect(button.onPressed, isNull, reason: '竖屏的下一步是灰的');
        }
        await expectOnlyNotice(r, next, last);
        await p.advanceUntil(() => p.engine.phase == PracticePhase.playing);
        expectAt(p, 8);
        expect(p.engine.loopIndex, 1);

        await p.advanceUntil(() => p.engine.phase == PracticePhase.resting);
        await p.advance(ms(500));
        await expectOnlyNotice(r, next, last);
        await p.advanceUntil(() => p.engine.phase == PracticePhase.playing);
        expect(p.engine.loopIndex, 2);
      });
    }

    testWidgets('最后一步正在播、练够了在等时按下一个：照旧算练完', (tester) async {
      final r = await openDrill(tester, noCountdown.copyWith(drillMode: each));
      final p = r.p;
      await parkAtLast(r);
      await playTo(p, 9);
      await r.press(_next);
      await p.advance(ms(300));
      expect(p.engine.phase, PracticePhase.finished);
      expect(noticeOf(tester), '这段练完了');

      await tester.pumpWidget(const SizedBox());
      final r2 = await openDrill(tester, noCountdown.copyWith(drillMode: each));
      await parkAtLast(r2);
      await r2.press(_enter);
      await r2.p.advanceUntil(() => r2.p.engine.waitingNextStep);
      await r2.press(_next);
      await r2.p.advance(ms(300));
      expect(r2.p.engine.phase, PracticePhase.finished);
      expect(noticeOf(tester), '这段练完了');
    });

    testWidgets('连着按三下下一个，换到最后一步还没换完：停在最后一步的倒计时', (tester) async {
      for (final gap in [20, 60, 100, 200]) {
        final r = await openDrill(tester, drillCountdown);
        final p = r.p;
        await r.press(_enter);
        await p.advanceUntil(() => p.engine.phase == PracticePhase.playing);
        for (var i = 0; i < 3; i++) {
          await pressNow(r, _next);
          await p.advance(ms(gap), step: ms(10));
        }
        expect(noticeOf(tester), last, reason: '隔 $gap 毫秒');
        await p.advance(ms(600));
        expect(p.engine.drillStepIndex, 2, reason: '隔 $gap 毫秒');
        expect(p.engine.phase, PracticePhase.countdown, reason: '隔 $gap 毫秒');
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('停在最后一步，从头再来还没做完就按下一个：换到第 2 步', (tester) async {
      final r = await openDrill(tester, drillCountdown);
      final p = r.p;
      await parkAtLast(r);
      await r.press(_enter);
      await p.advanceUntil(() => p.engine.phase == PracticePhase.playing);
      await p.advance(ms(500));
      await pressNow(r, _enter); // 暂停还没做完，从头再来排在后面
      await p.advance(ms(20), step: ms(10));
      await pressNow(r, _again);
      await p.advance(ms(10), step: ms(10));
      await pressNow(r, _next);
      expect(noticeOf(tester), isNull);
      await p.advance(ms(600));
      expect(p.engine.drillStepIndex, 1);
      expect(p.engine.phase, PracticePhase.countdown);
    });

    for (final config in [drill, drillCountdown]) {
      testWidgets('练完了按播放，还没做完就按下一个：从第 1 步换到第 2 步'
          '${config == drill ? '' : '（有倒计时）'}', (tester) async {
        for (final gap in [20, 60]) {
          final r = await openDrill(tester, config.copyWith(repeatCount: 1));
          final p = r.p;
          await parkAtLast(r);
          await r.press(_enter);
          await p.advanceUntil(
            () => p.engine.phase == PracticePhase.finished,
            timeout: const Duration(minutes: 1),
          );
          await r.press(_enter);
          await p.advance(ms(gap), step: ms(10));
          await pressNow(r, _next);
          expect(noticeOf(tester), isNot(last), reason: '隔 $gap 毫秒');
          await p.advance(ms(20), step: ms(10));
          await pressNow(r, _previous);
          expect(noticeOf(tester), isNot(first), reason: '隔 $gap 毫秒');
          await p.advance(ms(600));
          expect(p.engine.drillStepIndex, 0, reason: '隔 $gap 毫秒');
          expect(
            p.engine.phase,
            config == drill ? PracticePhase.playing : PracticePhase.countdown,
            reason: '隔 $gap 毫秒',
          );
          await tester.pumpWidget(const SizedBox());
        }
      });
    }
  });

  group('全屏播到快 3 秒，控件正要藏', () {
    testWidgets('这时按停：停下来控件一直在', (tester) async {
      final r = await openRemote(tester, a: 8, b: 40);
      final p = r.p;
      await p.enterFullscreen();
      for (var gap = 2900; gap <= 3100; gap += 10) {
        await p.advance(ms(1000));
        await pressNow(r, _enter);
        await p.advance(ms(gap), step: ms(10));
        await pressNow(r, _enter);
        await p.advance(ms(1500));
        expect(p.engine.phase, PracticePhase.paused, reason: '隔 $gap 毫秒');
        expect(p.chromeVisible, isTrue, reason: '隔 $gap 毫秒');
      }
    });

    testWidgets('这时按从头再来要倒计时：控件原来显示着就还在', (tester) async {
      for (final gap in [2980, 3000, 3020]) {
        final r = await openRemote(tester, a: 8, b: 40, config: countdown3);
        final p = r.p;
        await p.enterFullscreen();
        await r.press(_enter);
        await p.advanceUntil(
          () => p.engine.phase == PracticePhase.playing,
          step: ms(10),
        );
        await p.advance(ms(gap - 40), step: ms(10));
        expect(p.chromeVisible, isTrue);
        await pressNow(r, _again);
        await p.advance(ms(1500));
        expect(p.engine.phase, PracticePhase.countdown);
        expect(p.chromeVisible, isTrue, reason: '隔 $gap 毫秒');
        await tester.pumpWidget(const SizedBox());
      }
    });
  });

  group('上一下还没做完又按别的，动作名写的是真正做的', () {
    for (final (name, before) in [
      ('正在练', (PlayerHarness p) => playTo(p, 9)),
      ('停着', (PlayerHarness p) async {}),
      (
        '暂停着',
        (PlayerHarness p) async {
          await playTo(p, 9);
          await pressPlay(p);
          await p.advance(ms(500));
        },
      ),
    ]) {
      testWidgets('$name，从头再来以后马上按播放键：取消', (tester) async {
        for (final gap in [20, 50, 100, 150, 300]) {
          final r = await openRemote(tester, a: 8, b: 12, config: countdown3);
          final p = r.p;
          await before(p);
          await r.press(_again);
          await p.advance(ms(gap), step: ms(10));
          await pressNow(r, _enter);
          expect(r.flash, '取消', reason: '隔 $gap 毫秒');
          await p.advance(ms(500));
          expect(p.engine.phase, PracticePhase.idle, reason: '隔 $gap 毫秒');
          await expectParked(p, 8);
          await tester.pumpWidget(const SizedBox());
        }
      });
    }

    testWidgets('刚点了屏幕上的播放、暂停，马上按遥控器', (tester) async {
      final r = await openRemote(tester, a: 8, b: 12);
      final p = r.p;
      await pressPlay(p);
      await p.advance(ms(20), step: ms(10));
      await pressNow(r, _enter);
      expect(r.flash, '暂停');
      await p.advance(ms(500));
      expect(p.engine.phase, PracticePhase.paused);

      await pressPlay(p);
      await p.advance(ms(1000));
      await pressPlay(p);
      await p.advance(ms(20), step: ms(10));
      await pressNow(r, _enter);
      expect(r.flash, '播放');
      await p.advance(ms(500));
      expect(p.engine.phase, PracticePhase.playing);
    });

    testWidgets('按了播放马上按下一个：换到下一段接着练', (tester) async {
      for (final gap in [10, 50, 100]) {
        final r = await openRemote(tester, a: 8, b: 12);
        await r.press(_enter);
        await r.p.advance(ms(gap), step: ms(10));
        await pressNow(r, _next);
        await r.p.advance(ms(400));
        expectFromStart(r.p, 12, 16, within: 400);
        await tester.pumpWidget(const SizedBox());
      }
    });
  });

  testWidgets('没设齐 A、B，倒计时、休息里按上一个、下一个：不说成退、进了一个八拍', (tester) async {
    final r = await openRemote(
      tester,
      a: 52,
      config: countdown3.copyWith(restSeconds: 5),
    );
    final p = r.p;
    final e = p.engine;
    for (final phase in [PracticePhase.countdown, PracticePhase.resting]) {
      if (e.phase == PracticePhase.idle) {
        await r.press(_enter);
        // 倒计时还没开始就按，也一样。
        await p.advance(ms(20), step: ms(10));
        await pressNow(r, _next);
        expect(r.flash, '还没开始');
      }
      await p.advanceUntil(() => e.phase == phase);

      await r.press(_next);
      expect(r.flash, '还没开始', reason: '$phase');
      final (left, rest) = (e.countdownRemaining, e.restRemaining);
      await p.advance(ms(100));
      expect(e.phase, phase, reason: '照常往下等');
      expect(p.position, sec(52));
      expect((e.countdownRemaining, e.restRemaining), (left, rest));

      await r.press(_previous);
      expect(r.flash, '重新等一次', reason: '$phase');
      await p.advance(ms(200));
      expect(e.phase, phase);
      expect(
        phase == PracticePhase.countdown
            ? e.countdownRemaining
            : e.restRemaining,
        phase == PracticePhase.countdown ? 3 : 5,
      );
    }
    await p.advanceUntil(() => e.phase == PracticePhase.playing);
    await r.press(_next);
    expect(r.flash, '进一个八拍');
    await p.advance(ms(300));
  });

  group('第一次的提示没显示完就没了', () {
    testWidgets('又按了一下下一个，被换段的提示换掉：等它消失再说一次', (tester) async {
      final r = await openRemote(tester, a: 8, b: 12, hintShown: false);
      final p = r.p;
      await r.press(_next);
      expect(noticeOf(tester), '第 4 个八拍');
      await p.advanceUntil(() => noticeOf(tester) == remoteFirstHint);
      await r.press(_next); // 只显示了 1 秒
      expect(noticeOf(tester), '第 5 个八拍');
      await p.advanceUntil(
        () => noticeOf(tester) == remoteFirstHint,
        timeout: ms(4200),
      );
      await p.advance(ms(3900));
      expect(noticeOf(tester), remoteFirstHint);
      await p.advance(ms(200));
      expect(noticeOf(tester), isNull);
      for (var i = 0; i < 2; i++) {
        await r.press(_next);
        await p.advance(ms(5000));
        expect(noticeOf(tester), isNull, reason: '说完整了就不再说');
      }
    });

    testWidgets('要倒计时，提示收起来了：开始练了再说', (tester) async {
      final r = await openRemote(
        tester,
        a: 8,
        b: 12,
        config: countdown3,
        hintShown: false,
      );
      final p = r.p;
      await r.press(_next);
      await p.advanceUntil(() => noticeOf(tester) == remoteFirstHint);
      await r.press(_enter);
      expect(noticeOf(tester), isNull);
      await p.advanceUntil(() {
        if (p.engine.phase == PracticePhase.playing) return true;
        expect(noticeOf(tester), isNull);
        return false;
      });
      await p.advance(ms(40));
      expect(noticeOf(tester), remoteFirstHint);
    });

    testWidgets('显示了 3 秒多才被换掉：看过了，不再说', (tester) async {
      final r = await openRemote(tester, a: 8, b: 12, hintShown: false);
      final p = r.p;
      await r.press(_next);
      await p.advanceUntil(() => noticeOf(tester) == remoteFirstHint);
      await p.advance(ms(2300));
      await r.press(_next); // 再过 1 秒
      expect(noticeOf(tester), '第 5 个八拍');
      await p.advance(ms(6000));
      expect(noticeOf(tester), isNull);
    });
  });
}
