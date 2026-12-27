// FEAT-07 UT-13：倒计时、休息的大数字不被提示条压住（需求 2.3）。跑真正的 PlayerScreen。

import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:dance_coach/skin/skin.dart';
import 'package:dance_coach/skin/skin_widgets.dart';
import 'package:dance_coach/store.dart';
import 'package:dance_coach/ui/notice_bar.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/feat07_play.dart';
import 'support/player_harness.dart';

final _overlay = find.byType(CountdownOverlay);
final _words = find.descendant(of: _overlay, matching: find.byType(Text));

/// 倒计时层上的字：说明字（没有时没有这一项）和大数字。
List<String> _shown(WidgetTester tester) => [
  for (final t in tester.widgetList<Text>(_words)) t.data!,
];

/// 大数字、说明字都看得全，提示条没有压在上面。
void _expectClear(PlayerHarness p, {required String reason}) {
  final tester = p.tester;
  expect(_overlay, findsOneWidget, reason: reason);
  final area = tester.getRect(_overlay).inflate(0.5);
  final card = noticeCard.evaluate().isEmpty
      ? null
      : tester.getRect(noticeCard);
  for (final e in _words.evaluate()) {
    final word = find.byElementPredicate((x) => x == e);
    final rect = tester.getRect(word);
    final what = '$reason：“${(e.widget as Text).data}”$rect';
    expect(area.expandToInclude(rect), area, reason: '$what 出了画面');
    if (card != null) {
      expect(rect.overlaps(card), isFalse, reason: '$what 被提示条 $card 压住');
    }
  }
  // 再缩也不能太小，人在两三米外看。
  expect(tester.getRect(_words.last).height, greaterThan(50), reason: reason);
}

void main() {
  Future<PlayerHarness> start(
    WidgetTester tester, {
    num b = 12,
    PracticeConfig config = countdown3,
    Size size = PhoneSize.narrow,
    EdgeInsets padding = EdgeInsets.zero,
    double textScale = 1,
    Skin skin = Skin.classic,
  }) => pumpPlayer(
    tester,
    size: size,
    padding: padding,
    textScale: textScale,
    skin: skin,
    duration: sec(120),
    metronome: quiet,
    state: PracticeState(
      a: sec(8),
      b: sec(b),
      config: config,
      beatGrid: grid120,
    ),
  );

  /// 每一帧都看一遍，直到倒计时、休息完。
  Future<void> watch(PlayerHarness p, PracticePhase phase, String name) async {
    await p.advanceUntil(() => p.engine.phase == phase);
    // 刚开始时提示条要滑上去，滑完再看。
    await p.advance(ms(250));
    var seen = 0;
    while (p.engine.phase == phase) {
      _expectClear(p, reason: name);
      seen++;
      await p.advance(ms(200));
    }
    expect(seen, greaterThan(5));
  }

  group('换段后要倒计时：写在大数字上面，不另弹提示', () {
    for (final fullscreen in [false, true]) {
      testWidgets(fullscreen ? '全屏' : '普通页', (tester) async {
        final p = await start(tester);
        await playTo(p, 9);
        if (fullscreen) {
          await p.enterFullscreen();
          await p.tapTooltip('下一段');
        } else {
          await p.tapText('下一个八拍');
        }
        await p.advance(ms(500));
        expectRange(p, 12, 16);
        expect(_shown(tester), ['第 4 个八拍', '3']);
        expect(noticeOf(tester), isNull);
        await watch(p, PracticePhase.countdown, '换段');
        expect(noticeOf(tester), isNull);
      });
    }

    testWidgets('倒计时中接着换：跟着变', (tester) async {
      final p = await start(tester);
      await pressPlay(p);
      await p.advance(ms(1500));
      expect(_shown(tester), ['2']);
      for (final n in [4, 5, 6]) {
        await p.tapText('下一个八拍');
        await p.advance(ms(300));
        expect(_shown(tester), ['第 $n 个八拍', '3']);
        expect(noticeOf(tester), isNull);
      }
    });

    testWidgets('原来就有的提示收起来，不留在倒计时上面', (tester) async {
      final p = await start(tester);
      await pressPlay(p);
      await p.advance(ms(1000));
      await p.tapTooltip('打开节拍器');
      await p.advance(ms(100));
      expect(noticeOf(tester), isNotNull);
      await p.tapText('下一个八拍');
      await p.advance(ms(300));
      expect(noticeOf(tester), isNull);
    });

    testWidgets('只写这一次：下一遍的倒计时照旧', (tester) async {
      final p = await start(
        tester,
        config: countdown3.copyWith(
          countdownTrigger: CountdownTrigger.everyLoop,
        ),
      );
      await playTo(p, 9);
      await p.tapText('下一个八拍');
      await p.advanceUntil(() => p.engine.phase == PracticePhase.countdown);
      await p.advanceUntil(() => p.engine.phase == PracticePhase.playing);
      await p.advanceUntil(() => p.engine.phase == PracticePhase.countdown);
      expect(p.engine.loopIndex, 2);
      await p.advance(ms(100));
      expect(_shown(tester), ['3']);
    });

    testWidgets('取消了再点播放：照旧', (tester) async {
      final p = await start(tester, skin: Skin.stage);
      await playTo(p, 9);
      await p.tapText('下一个八拍');
      await p.advance(ms(500));
      expect(_shown(tester), ['第 4 个八拍', '3']);
      await pressPlay(p);
      await p.advance(ms(200));
      await pressPlay(p);
      await p.advance(ms(200));
      expect(_shown(tester), [Skin.stage.countdownCaption, '3']);
    });

    testWidgets('“练这个八拍”没有换段：也写在大数字上面', (tester) async {
      final p = await start(tester);
      await playTo(p, 9);
      await p.tapText('练这个八拍');
      await p.advance(ms(500));
      expect(_shown(tester), ['第 3 个八拍', '3']);
      expect(noticeOf(tester), isNull);
    });
  });

  group('留着的提示让开大数字', () {
    const redmi = Size(394, 853);
    for (final (size, padding, fullscreen) in [
      (PhoneSize.small, const EdgeInsets.only(top: 24, bottom: 48), false),
      (redmi, const EdgeInsets.only(top: 40, bottom: 24), false),
      (const Size(640, 360), const EdgeInsets.only(top: 24), false),
      (const Size(800, 360), const EdgeInsets.only(top: 24), false),
      (PhoneSize.small, EdgeInsets.zero, true),
      (redmi, const EdgeInsets.only(top: 40, bottom: 24), true),
      (const Size(640, 360), EdgeInsets.zero, true),
      (const Size(800, 360), EdgeInsets.zero, true),
    ]) {
      final name =
          '${size.width.toInt()}×${size.height.toInt()}'
          '${padding == EdgeInsets.zero ? '' : '，有状态栏'}'
          '${fullscreen ? '，全屏' : ''}';
      testWidgets(name, (tester) async {
        for (final skin in Skin.all) {
          for (final (textScale, phase, config) in [
            (1.0, PracticePhase.countdown, countdown3),
            (1.3, PracticePhase.countdown, countdown3),
            (1.3, PracticePhase.resting, noCountdown.copyWith(restSeconds: 3)),
          ]) {
            final reason = '${skin.id.name}，字体 $textScale，${phase.name}';
            final p = await start(
              tester,
              b: 16,
              config: config,
              size: size,
              padding: padding,
              textScale: textScale,
              skin: skin,
            );
            await dragTo(p, 9);
            // 横屏、字体放大时这一行要往下滚才看得到。
            final here = find.text('练这个八拍');
            await Scrollable.ensureVisible(here.evaluate().single);
            await tester.pump();
            await p.tap(here);
            if (fullscreen) await p.enterFullscreen();
            expectRange(p, 8, 12);
            await p.advanceUntil(() => p.engine.phase == phase);
            await p.advance(ms(250));
            expect(noticeOf(tester), '第 3 个八拍');
            expect(p.canHit(undoButton), isTrue, reason: reason);
            for (var i = 0; i < 2; i++) {
              _expectClear(p, reason: reason);
              await p.advance(ms(500));
            }
            expect(p.engine.phase, phase);
            await tester.pumpWidget(const SizedBox());
            await p.advance(ms(300));
          }
        }
      });
    }

    testWidgets('没有按钮的说明也一样：点播放时说的“段落太短”', (tester) async {
      for (final size in [PhoneSize.small, PhoneSize.narrow]) {
        final p = await start(
          tester,
          b: 10,
          config: countdown3.copyWith(drillMode: DrillMode.each),
          size: size,
          textScale: 1.3,
        );
        await pressPlay(p);
        await p.advance(ms(500));
        expect(noticeOf(tester), contains('段落太短'));
        await watch(p, PracticePhase.countdown, '$size');
        await tester.pumpWidget(const SizedBox());
        await p.advance(ms(300));
      }
    });

    testWidgets('倒计时里点得到，点了恢复', (tester) async {
      final p = await start(tester, b: 16, size: const Size(640, 360));
      await playTo(p, 9);
      await p.tapText('练这个八拍');
      await p.advance(ms(700));
      expect(p.engine.phase, PracticePhase.countdown);
      await p.tap(undoButton);
      await p.advance(ms(300));
      expectRange(p, 8, 16);
      expect(p.engine.phase, PracticePhase.idle);
    });

    testWidgets('盖在画面顶上那排按钮上：点字不会点到底下的按钮', (tester) async {
      final p = await start(tester, b: 16);
      await playTo(p, 9);
      await p.tapText('练这个八拍');
      await p.advance(ms(700));
      final card = tester.getRect(noticeCard);
      // 短的提示两边的按钮露着。
      final change = find.byTooltip('换一个视频');
      expect(p.canHit(change), isTrue);
      tester
          .widget<NoticeBar>(find.byType(NoticeBar))
          .controller
          .show('已载入“副歌第二段，从转身开始到定点”', actionLabel: '撤销', onAction: () {});
      await p.advance(ms(300));
      expect(tester.getRect(noticeCard).top, card.top);
      final text = find.descendant(
        of: noticeCard,
        matching: find.textContaining('已载入'),
      );
      final at = tester.getRect(text).centerLeft + const Offset(8, 0);
      expect(tester.getRect(change).contains(at), isTrue);
      expect(p.canHit(change, at: at), isFalse);
      await tester.tapAt(at);
      await p.advance(ms(100));
      expect(p.engine.phase, PracticePhase.countdown);
      expect(noticeOf(tester), isNotNull);
    });

    testWidgets('没有按钮的提示不拦点击：盖住的按钮照样点得到', (tester) async {
      final p = await start(tester, b: 16);
      await pressPlay(p);
      await p.advance(ms(700));
      tester
          .widget<NoticeBar>(find.byType(NoticeBar))
          .controller
          .show('段落太短，这一遍按整段练，把 B 点往后挪一点就能分解了');
      await p.advance(ms(300));
      expect(p.engine.phase, PracticePhase.countdown);
      final change = find.byTooltip('换一个视频');
      final at = tester
          .getRect(noticeCard)
          .intersect(tester.getRect(change))
          .center;
      expect(tester.getRect(noticeCard).contains(at), isTrue);
      expect(p.canHit(change, at: at), isTrue);
    });

    testWidgets('字多的：最多两行，按钮还在', (tester) async {
      final p = await start(tester, b: 16, size: PhoneSize.small);
      await pressPlay(p);
      await p.advance(ms(1000));
      // 载入段落的话长，名字是用户起的。
      tester
          .widget<NoticeBar>(find.byType(NoticeBar))
          .controller
          .show(
            '已载入“副歌第二段，从转身开始到最后一个定点，比平时慢一点练”，练习设置也一起换了',
            actionLabel: '撤销',
            onAction: () {},
          );
      await p.advance(ms(300));
      _expectClear(p, reason: '长提示');
      expect(p.canHit(undoButton), isTrue);
      expect(tester.getSize(noticeCard).height, lessThanOrEqualTo(60));
    });
  });
}
