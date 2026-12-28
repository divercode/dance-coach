// BUG-06 模拟器走查后补的播放页用例：A、B 对齐到同一个"1"、进入倒计时收起提示、自由播放时的分解步数、
// 停在"1"上的拍号、微调行的字、练完后全屏控件出来（测试文档 UT-17～UT-22）。

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/beat_widgets.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:dance_coach/skin/skin_widgets.dart';
import 'package:dance_coach/ui/big_board.dart';
import 'package:dance_coach/ui/timeline_bar.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/feat07_play.dart';
import 'support/feat08_remote.dart';
import 'support/player_harness.dart';

/// 走查时的视频：120 BPM，"1"在 2.9966、6.9966、10.9966……秒，不是整毫秒。
const emuGrid = BeatGrid(bpm: 120, downbeat: Duration(microseconds: 2996600));

/// 一组 4 拍（四拍一组）：每组 2 秒，就是半个八拍。
const halfGrid = BeatGrid(bpm: 120, beatsPerBar: 4);

final snapBeat = noCountdown.copyWith(snapMode: SnapMode.beat);
final snapOff = noCountdown.copyWith(snapMode: SnapMode.off);

const reselectText = 'A 已设好，听到结尾再点设 B';

/// 点设 A、设 B 的按钮，不管上面写的是"设 A"还是时间。
Future<void> setPoint(PlayerHarness p, String letter) =>
    p.tap(find.textContaining(RegExp('^设 $letter\$|^$letter \\d')));

/// 停着时拖到 [seconds] 再点。
Future<void> setAt(PlayerHarness p, String letter, num seconds) async {
  await dragTo(p, seconds);
  await setPoint(p, letter);
  await p.advance(ms(100));
}

/// 播到 [seconds] 时点，不停下来。
Future<void> setWhenAt(PlayerHarness p, String letter, num seconds) async {
  await playTo(p, seconds);
  await setPoint(p, letter);
}

void expectSeconds(Duration? t, num seconds, String reason) => expect(
  t!.inMicroseconds / 1e6,
  closeTo(seconds, 0.002),
  reason: '$reason：$t',
);

void expectAB(PlayerHarness p, num a, num b) {
  expectSeconds(p.engine.a, a, 'A');
  expectSeconds(p.engine.b, b, 'B');
}

void main() {
  group('UT-17 A、B 对齐到同一个"1"', () {
    testWidgets('边播边设：B 改到 A 后面的下一个"1"，提示写清楚是哪一段，不会变成半秒一遍', (tester) async {
      final p = await open(tester, grid: emuGrid);
      await setWhenAt(p, 'A', 5.5);
      expectSeconds(p.engine.a, 6.9966, 'A');
      await setWhenAt(p, 'B', 8.9);
      expectAB(p, 6.9966, 10.9966);
      expect(noticeOf(tester), 'B 离 A 太近，改到了后面：第 2 个八拍');
      expect(p.engine.phase, PracticePhase.playing);
      expect(p.engine.looping, isTrue);
      // 接着播到新的 B 才回头，之后 4 秒一遍。
      await p.advanceUntil(() => p.position >= sec(10.7));
      expect(p.engine.loopIndex, 0);
      await p.advance(ms(14000));
      expect(p.engine.loopIndex, inInclusiveRange(3, 4));
    });

    testWidgets('停着设：B 改到下一个"1"，画面跳到新的 B', (tester) async {
      final p = await open(tester);
      await setAt(p, 'A', 5.5);
      await setAt(p, 'B', 5.7);
      expectRange(p, 4, 8);
      expect(p.position, sec(8));
      expect(noticeOf(tester), 'B 离 A 太近，改到了后面：第 2 个八拍');
    });

    testWidgets('暂停时设也一样', (tester) async {
      final p = await open(tester);
      await setWhenAt(p, 'A', 5.5);
      await pressPlay(p);
      expect(p.engine.phase, PracticePhase.paused);
      await setPoint(p, 'B');
      await p.advance(ms(100));
      expectRange(p, 4, 8);
      expect(p.position, sec(8));
    });

    testWidgets('点设 B 时在 A 前面一点点，对齐到了同一个"1"', (tester) async {
      final p = await open(tester);
      await setAt(p, 'A', 8.5);
      await setAt(p, 'B', 7.5);
      expectRange(p, 8, 12);
      expect(noticeOf(tester), 'B 离 A 太近，改到了后面：第 3 个八拍');
    });

    testWidgets('A 微调过、不在"1"上：B 对齐后跑到 A 前面，也用后面那个', (tester) async {
      final p = await open(tester, a: 4.4);
      await setAt(p, 'B', 5.5);
      expect((p.engine.a, p.engine.b), (sec(4.4), sec(8)));
    });

    testWidgets('明确点在 A 前面另一个"1"上：照旧交换', (tester) async {
      final p = await open(tester, a: 8);
      await setAt(p, 'B', 4.2);
      expectRange(p, 4, 8);
      expect(noticeOf(tester), '已对齐到第 2 个八拍');
    });

    testWidgets('隔得够远：照旧对齐到最近的"1"', (tester) async {
      final p = await open(tester);
      await setAt(p, 'A', 4.3);
      await setAt(p, 'B', 11.6);
      expectRange(p, 4, 12);
      expect(noticeOf(tester), '已对齐到第 4 个八拍');
    });

    testWidgets('四拍一组：用下一个四拍，就是半个八拍', (tester) async {
      final p = await open(tester, grid: halfGrid);
      await setAt(p, 'A', 6.3);
      await setAt(p, 'B', 6.8);
      expectRange(p, 6, 8);
      expect(noticeOf(tester), 'B 离 A 太近，改到了后面：第 4 个四拍');
    });

    testWidgets('按拍对齐：用下一拍', (tester) async {
      final p = await open(tester, config: snapBeat);
      await setAt(p, 'A', 5.1);
      await setAt(p, 'B', 5.2);
      expectRange(p, 5, 5.5);
      expect(noticeOf(tester), 'B 离 A 太近，改到了后面：第 2 个八拍的第 3 拍');
    });

    testWidgets('按拍对齐、一拍不到半秒：挪到够半秒的那一拍，B 不离开拍子', (tester) async {
      const grid = BeatGrid(bpm: 150); // 一拍 0.4 秒
      final p = await open(tester, grid: grid, config: snapBeat);
      await setAt(p, 'A', 4);
      await setAt(p, 'B', 4.4);
      expectRange(p, 4, 4.8);
    });

    testWidgets('重新设 B（A、B 本来都有）：一样挪，能撤销', (tester) async {
      final p = await open(tester, a: 8, b: 16);
      await setAt(p, 'B', 9);
      expectRange(p, 8, 12);
      expect(noticeOf(tester), 'B 离 A 太近，改到了后面：第 3 个八拍');
      expect(undoButton, findsOneWidget);
    });

    testWidgets('上一次的"撤销"还在：说明照样写出来，还能撤销到原来的 A、B', (tester) async {
      final p = await open(tester, a: 4, b: 8);
      await setAt(p, 'A', 9); // 对齐到旧的 B，重新选一段
      expect((p.engine.a, p.engine.b), (sec(8), null));
      expect(undoButton, findsOneWidget);
      await setAt(p, 'B', 9.5);
      expectRange(p, 8, 12);
      expect(noticeOf(tester), 'B 离 A 太近，改到了后面：第 3 个八拍');
      await p.tap(undoButton);
      await p.advance(ms(100));
      expectRange(p, 4, 8);
    });

    testWidgets('视频末尾没有下一个"1"了：用实际位置，提示说清楚', (tester) async {
      final p = await open(tester, duration: sec(14.5));
      await setAt(p, 'A', 12.2);
      await setAt(p, 'B', 13.5);
      expectRange(p, 12, 13.5);
      expect(p.position, sec(13.5), reason: '没有对齐，画面不动');
      expect(noticeOf(tester), '后面没有"1"了，B 没有对齐：第 4 个八拍的 1～3 拍');
    });

    testWidgets('视频末尾边播边设，按拍对齐', (tester) async {
      // A 离片尾不到半秒，现在只有它一个点时设不上了（2.2 第 5 条），这里是以前存下的。
      final p = await open(
        tester,
        a: 14,
        config: snapBeat,
        duration: sec(14.45),
      );
      await setAt(p, 'B', 14.2);
      // 离得不到半秒、后面又放不下：按原来的规则把 A 往前挪。
      expectSeconds(p.engine.b, 14.45, 'B');
      expectSeconds(p.engine.a, 13.95, 'A');
      expect(noticeOf(tester), startsWith('后面没有拍子了，B 没有对齐：'));
    });

    testWidgets('先设 B 后设 A，A 对齐到了 B 上：重新选一段', (tester) async {
      for (final playing in [false, true]) {
        final p = await open(tester);
        if (playing) {
          await setWhenAt(p, 'B', 6.5);
          expect((p.engine.a, p.engine.b), (null, sec(8)));
          await setWhenAt(p, 'A', 7);
          expect(p.engine.phase, PracticePhase.playing);
        } else {
          await setAt(p, 'B', 7);
          await setAt(p, 'A', 6.5);
          expect(p.position, sec(8));
        }
        expect((p.engine.a, p.engine.b), (sec(8), null));
        expect(noticeOf(tester), reselectText);
        // 听到结尾再点设 B，就是完整的一段。
        await setWhenAt(p, 'B', 12.1);
        expectRange(p, 8, 12);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('先设 B 后设 A，A 对齐到 B 后面：也是重新选一段', (tester) async {
      final p = await open(tester, b: 8);
      await setAt(p, 'A', 12.2);
      expect((p.engine.a, p.engine.b), (sec(12), null));
      expect(noticeOf(tester), reselectText);
    });

    testWidgets('先设 B 后设 A，A 在前面的"1"上：和原来一样', (tester) async {
      final p = await open(tester, b: 8);
      await setAt(p, 'A', 4.3);
      expectRange(p, 4, 8);
      expect(noticeOf(tester), '已对齐到第 2 个八拍');
    });

    testWidgets('关着对齐：不到半秒还是拉到半秒，在 A 前面还是交换', (tester) async {
      for (final (config, grid) in [
        (snapOff, grid120),
        (noCountdown, null), // 没有网格
      ]) {
        final p = await open(tester, config: config, grid: grid);
        await setAt(p, 'A', 5.5);
        await setAt(p, 'B', 5.7);
        expectRange(p, 5.5, 6);
        expect(noticeOf(tester), isNull);
        await setAt(p, 'B', 3);
        expectRange(p, 3, 5.5);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('关着对齐：只有 B 时在 B 后面设 A，还是交换', (tester) async {
      for (final (config, grid) in [(snapOff, grid120), (noCountdown, null)]) {
        final p = await open(tester, b: 8, config: config, grid: grid);
        await setAt(p, 'A', 9);
        expectRange(p, 8, 9);
        await tester.pumpWidget(const SizedBox());
      }
    });
  });

  group('UT-18 进入倒计时先收起普通提示', () {
    testWidgets('边播边设好 A、B，自动回到 A 倒计时', (tester) async {
      final p = await open(tester, config: countdown3);
      await setWhenAt(p, 'A', 4.1);
      await setWhenAt(p, 'B', 7.5);
      expect(noticeOf(tester), '已对齐到第 3 个八拍');
      await p.advanceUntil(() => p.engine.phase == PracticePhase.countdown);
      await tester.pump();
      expect(find.byType(CountdownOverlay), findsOneWidget);
      expect(noticeOf(tester), isNull);
    });

    testWidgets('休息完开始倒计时', (tester) async {
      final p = await open(
        tester,
        a: 4,
        b: 8,
        config: const PracticeConfig(countdownSeconds: 3, restSeconds: 3),
      );
      await pressPlay(p);
      await p.advanceUntil(() => p.engine.phase == PracticePhase.resting);
      await p.advance(ms(1000));
      await p.tapTooltip('打开节拍器');
      expect(noticeOf(tester), isNotNull);
      await p.advanceUntil(() => p.engine.phase == PracticePhase.countdown);
      await tester.pump();
      expect(noticeOf(tester), isNull);
    });

    testWidgets('重来、换段', (tester) async {
      for (final tip in ['从 A 点重来', '换到下一个八拍']) {
        final p = await open(tester, a: 4, b: 8, config: countdown3);
        await pressPlay(p);
        await p.advanceUntil(() => p.engine.phase == PracticePhase.playing);
        await p.tapTooltip('打开节拍器');
        expect(noticeOf(tester), isNotNull);
        await p.tapTooltip(tip);
        await p.advance(ms(200));
        expect(p.engine.phase, PracticePhase.countdown);
        expect(noticeOf(tester), isNull, reason: tip);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('带按钮的留着', (tester) async {
      final p = await open(tester, a: 4, b: 16, config: countdown3);
      await playTo(p, 7);
      await setPoint(p, 'B');
      expect(undoButton, findsOneWidget);
      await p.advanceUntil(() => p.engine.phase == PracticePhase.countdown);
      await tester.pump();
      expect(undoButton, findsOneWidget);
    });
  });

  group('UT-19 自由播放时不写"第 1/19 步"', () {
    const drill = PracticeConfig(
      countdownType: CountdownType.off,
      drillMode: DrillMode.each,
    );
    final step = find.textContaining(RegExp(r'第 \d+/\d+ 步'));

    TimelineBar timeline(WidgetTester tester) =>
        tester.widget(find.byType(TimelineBar));

    testWidgets('边播边设了 A，还没设 B：不写；设好 B 才写', (tester) async {
      final p = await open(tester, config: drill);
      await setWhenAt(p, 'A', 4.1);
      await p.advance(ms(200));
      expect(p.engine.looping, isFalse);
      expect(step, findsNothing);
      expect(find.byTooltip('下一步'), findsNothing);
      expect(timeline(tester).highlight, isNull);

      await p.enterFullscreen();
      expect(step, findsNothing);
      expect(find.byTooltip('下一步'), findsNothing);
      expect(timeline(tester).highlight, isNull);
      await p.exitFullscreen();

      // 暂停了也还是自由播放。
      await pressPlay(p);
      expect(p.engine.phase, PracticePhase.paused);
      expect(step, findsNothing);
      await pressPlay(p);

      await setWhenAt(p, 'B', 11.9);
      await p.advance(ms(200));
      expectRange(p, 4, 12);
      expect(step, findsWidgets);
      expect(find.byTooltip('下一步'), findsOneWidget);
      expect(timeline(tester).highlight, isNotNull);
    });

    testWidgets('只设了 B 也一样', (tester) async {
      final p = await open(tester, config: drill);
      await setWhenAt(p, 'B', 12);
      await p.advance(ms(200));
      expect(step, findsNothing);
    });

    testWidgets('遥控器的下一个这时是进一个八拍', (tester) async {
      final r = await openRemote(tester, config: drill);
      final p = r.p;
      await setWhenAt(p, 'A', 4.1);
      await r.press(LogicalKeyboardKey.arrowRight);
      await p.advance(ms(300));
      expect(p.position, greaterThan(sec(8)));
      expect(step, findsNothing);
      expect(find.textContaining('下一步'), findsNothing);
    });

    testWidgets('只有 A、从 A 开始按步练：照旧写', (tester) async {
      final p = await open(tester, a: 4, config: drill);
      expect(step, findsWidgets);
      await pressPlay(p);
      await p.advance(ms(500));
      expect(p.engine.looping, isTrue);
      expect(step, findsWidgets);
    });
  });

  group('UT-20 停在"1"上，拍号是 1', () {
    testWidgets('A 存成整毫秒，重开视频停在 A 点、倒计时期间都写 1', (tester) async {
      // 6.996 秒，比"1"早 0.6 毫秒。
      final p = await open(
        tester,
        a: 6.996,
        b: 10.996,
        grid: emuGrid,
        config: countdown3,
      );
      int shown() => int.parse(
        tester
            .widget<Text>(
              find
                  .descendant(
                    of: find.byType(BeatBadge),
                    matching: find.byType(Text),
                  )
                  .first,
            )
            .data!,
      );
      await dragTo(p, 6.996);
      expect(p.engine.position.value, sec(6.996));
      expect(shown(), 1);
      await pressPlay(p);
      await p.advance(ms(500));
      expect(p.engine.phase, PracticePhase.countdown);
      expect(shown(), 1);
    });

    testWidgets('全屏大字板也一样', (tester) async {
      final p = await open(
        tester,
        a: 6.996,
        b: 10.996,
        grid: emuGrid,
        config: countdown3,
      );
      await dragTo(p, 6.996);
      await p.enterFullscreen();
      await p.advance(ms(300));
      expect(
        find.descendant(of: find.byType(BigBoard), matching: find.text('1')),
        findsOneWidget,
      );
    });
  });

  group('UT-21 微调行的字', () {
    for (final (size, scale) in [
      (PhoneSize.small, 1.0),
      (PhoneSize.small, 1.3),
      (PhoneSize.narrow, 1.3),
      (PhoneSize.normal, 1.0),
      (PhoneSize.normal, 1.3),
    ]) {
      testWidgets('看得全：${size.width.round()} 宽，字体 $scale', (tester) async {
        await open(tester, a: 4, b: 8, size: size, textScale: scale);
        for (final label in ['−0.5', '−0.1', '−帧', '+帧', '+0.1', '+0.5']) {
          final text = find.text(label);
          final button = find.ancestor(
            of: text,
            matching: find.byType(TextButton),
          );
          final box = tester.renderObject<RenderParagraph>(
            find.descendant(of: text, matching: find.byType(RichText)),
          );
          // 排版的宽度够放下整个字，画出来的又没超出按钮。
          expect(
            box.size.width,
            greaterThanOrEqualTo(box.getMaxIntrinsicWidth(double.infinity)),
            reason: '$label 被截断了',
          );
          final drawn = tester.getRect(text);
          final room = tester.getRect(button);
          expect(drawn.left, greaterThanOrEqualTo(room.left - 0.01));
          expect(drawn.right, lessThanOrEqualTo(room.right + 0.01));
          // 缩小以后还看得清：画出来的字号，没缩时是 14 乘字体倍数。
          final shrink = drawn.height / box.size.height;
          final font = box.text.style!.fontSize! * scale * shrink;
          expect(font, greaterThanOrEqualTo(12), reason: '$label 太小了');
        }
      });
    }
  });

  group('UT-22 全屏练完，控件自己出来', () {
    Future<void> expectShownAfterFinish(PlayerHarness p) async {
      await p.advanceUntil(
        () => p.engine.phase == PracticePhase.playing && !p.chromeVisible,
      );
      await p.advanceUntil(() => p.engine.phase == PracticePhase.finished);
      await p.tester.pump();
      expect(p.chromeVisible, isTrue);
      expect(find.byTooltip('从 A 点重来'), findsOneWidget);
      await p.advance(ms(5000));
      expect(p.chromeVisible, isTrue, reason: '停着时一直在');
    }

    for (final end in [EndAction.stopAtB, EndAction.backToA]) {
      testWidgets('练完${end == EndAction.stopAtB ? '停在 B' : '回到 A'}', (
        tester,
      ) async {
        final p = await open(
          tester,
          a: 4,
          b: 8,
          config: noCountdown.copyWith(repeatCount: 2, endAction: end),
        );
        await p.enterFullscreen();
        await p.tapVideo();
        await expectShownAfterFinish(p);

        // 下一次开始播放后照常 3 秒隐藏。
        await p.tapTooltip('播放');
        await p.advance(ms(2500));
        expect(p.chromeVisible, isTrue);
        await p.advance(ms(1000));
        expect(p.engine.phase, PracticePhase.playing);
        expect(p.chromeVisible, isFalse);
      });
    }

    testWidgets('分解练习练完', (tester) async {
      final p = await open(
        tester,
        a: 4,
        b: 12,
        config: noCountdown.copyWith(repeatCount: 1, drillMode: DrillMode.each),
      );
      await p.enterFullscreen();
      await p.tapVideo();
      await expectShownAfterFinish(p);
      expect(noticeOf(tester), isNull);
    });

    /// 重复次数“无限”的分解练习：每步练够 3 遍停下，不算练完，也要点得到该点的按钮。
    Future<void> expectShownAtWait(PlayerHarness p) async {
      await p.advanceUntil(
        () => p.engine.phase == PracticePhase.playing && !p.chromeVisible,
      );
      await p.advanceUntil(() => p.engine.waitingNextStep);
      await p.advance(ms(100)); // 回到这一步开头的命令做完
      expect(p.chromeVisible, isTrue);
      await p.advance(ms(5000));
      expect(p.engine.waitingNextStep, isTrue);
      expect(p.chromeVisible, isTrue, reason: '停着时一直在');
      expect(noticeOf(p.tester), isNull, reason: '提示已经收了，全靠按钮');
    }

    testWidgets('分解练习“逐个”，每步停下等下一步', (tester) async {
      final p = await open(
        tester,
        a: 8,
        b: 16,
        config: noCountdown.copyWith(drillMode: DrillMode.each),
      );
      await p.enterFullscreen();
      await p.tapVideo();
      await expectShownAtWait(p);

      // 直接点得到“下一步”，接着练，照常 3 秒隐藏，练够了又出来：第 2 个八拍、整段。
      for (final step in [1, 2]) {
        await p.tapTooltip('下一步');
        expect(p.engine.phase, PracticePhase.playing);
        expect(p.engine.drillStepIndex, step);
        await p.advance(ms(2500));
        expect(p.chromeVisible, isTrue);
        await expectShownAtWait(p);
      }

      // 最后一步再点“下一步”是练完了，控件还在。
      await p.tapTooltip('下一步');
      expect(p.engine.phase, PracticePhase.finished);
      expect(p.chromeVisible, isTrue);
    });

    testWidgets('分解练习只有 1 步，练够 3 遍停下', (tester) async {
      final p = await open(
        tester,
        a: 8,
        b: 12,
        config: noCountdown.copyWith(drillMode: DrillMode.each),
      );
      expect(p.engine.drillPlan, hasLength(1));
      await p.enterFullscreen();
      await p.tapVideo();
      await expectShownAtWait(p);
      expect(find.byTooltip('从 A 点重来'), findsOneWidget);

      await p.tapTooltip('播放');
      expect(p.engine.phase, PracticePhase.playing);
      await p.advance(ms(3500));
      expect(p.chromeVisible, isFalse);
    });

    testWidgets('分解练习停下等下一步，用遥控器按下一步，3 秒后又藏起来', (tester) async {
      final r = await openRemote(
        tester,
        a: 8,
        b: 16,
        config: noCountdown.copyWith(drillMode: DrillMode.each),
      );
      final p = r.p;
      await p.enterFullscreen();
      await r.press(LogicalKeyboardKey.space);
      await expectShownAtWait(p);

      await r.press(LogicalKeyboardKey.arrowRight);
      await p.advance(ms(500));
      expect(p.engine.phase, PracticePhase.playing);
      expect(p.engine.drillStepIndex, 1);
      await p.advance(ms(3000));
      expect(p.chromeVisible, isFalse);
    });

    testWidgets('遥控器开始的也一样，再按一下重来，3 秒后又藏起来', (tester) async {
      final r = await openRemote(
        tester,
        a: 4,
        b: 12,
        config: noCountdown.copyWith(repeatCount: 1),
      );
      final p = r.p;
      await p.enterFullscreen();
      await r.press(LogicalKeyboardKey.space);
      // 中途用遥控器停过一次：控件是遥控器带出来的。
      await p.advance(ms(500));
      await r.press(LogicalKeyboardKey.space);
      await r.press(LogicalKeyboardKey.space);
      expect(p.engine.phase, PracticePhase.playing);
      await p.advanceUntil(() => !p.chromeVisible);
      expect(p.engine.phase, PracticePhase.playing);
      await p.advanceUntil(() => p.engine.phase == PracticePhase.finished);
      await tester.pump();
      expect(p.chromeVisible, isTrue);

      await r.press(LogicalKeyboardKey.home);
      await p.advance(ms(500));
      expect(p.engine.phase, PracticePhase.playing);
      expect(p.chromeVisible, isTrue, reason: '控件是练完时出来的，不跟着遥控器收');
      await p.advance(ms(3000));
      expect(p.chromeVisible, isFalse);
    });

    testWidgets('结束动作是继续往后播：没有停下，控件不出来', (tester) async {
      final p = await open(
        tester,
        a: 4,
        b: 8,
        config: noCountdown.copyWith(
          repeatCount: 1,
          endAction: EndAction.continuePlaying,
        ),
      );
      await p.enterFullscreen();
      await p.tapVideo();
      await p.advanceUntil(() => p.position > sec(9));
      expect(p.engine.phase, PracticePhase.playing);
      expect(p.chromeVisible, isFalse);
    });
  });
}
