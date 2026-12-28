// FEAT-06 播放页接线：跑真正的 PlayerScreen（测试文档 UT-08～UT-10，AC-1～AC-8）。
//
// 大字板、取景换算自己的规则在 big_board_test.dart、view_framing_test.dart 里测，
// 这里只看接到播放页上以后对不对。

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/beat_widgets.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:dance_coach/skin/skin.dart';
import 'package:dance_coach/skin/skin_widgets.dart';
import 'package:dance_coach/store.dart';
import 'package:dance_coach/ui/big_board.dart';
import 'package:dance_coach/ui/notice_bar.dart';
import 'package:dance_coach/ui/player_screen.dart';
import 'package:dance_coach/ui/settings_sheet.dart';
import 'package:dance_coach/ui/timeline_bar.dart';
import 'package:dance_coach/ui/view_framing.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import 'support/player_harness.dart';

// ------------------------------------------------------------ 放大的位置

/// 画面区域（手指能缩放的那一块）在屏幕上的位置。
Rect _viewport(WidgetTester tester) =>
    tester.getRect(find.byType(InteractiveViewer));

/// 屏幕中心现在看着视频的哪里、放大了几倍。直接问画出来的视频，不经过 view_framing.dart：
/// 位置按视频自己的坐标算，镜像时也是没镜像的左右。
({double x, double y, double scale}) _looking(WidgetTester tester) {
  final video = tester.renderObject<RenderBox>(find.byType(VideoPlayer));
  final at = video.globalToLocal(_viewport(tester).center);
  final a = video.localToGlobal(Offset.zero);
  final b = video.localToGlobal(Offset(0, video.size.height));
  return (
    x: at.dx / video.size.width,
    y: at.dy / video.size.height,
    scale: (b - a).distance / video.size.height,
  );
}

/// 两根手指按在 [at] 两边，张开（[to] 比 [from] 大）放大，默认约 2 倍。
Future<void> _pinch(
  WidgetTester tester,
  Offset at, {
  double from = 25,
  double to = 85,
}) async {
  final one = await tester.startGesture(at - Offset(from, 0));
  final two = await tester.startGesture(at + Offset(from, 0));
  for (var i = 1; i <= 10; i++) {
    final d = from + (to - from) * i / 10;
    await one.moveTo(at - Offset(d, 0));
    await two.moveTo(at + Offset(d, 0));
    await tester.pump(const Duration(milliseconds: 20));
  }
  // 停一会儿再抬手，不留惯性。
  await tester.pump(const Duration(milliseconds: 200));
  await one.up();
  await two.up();
  await tester.pump();
}

/// 放大看左上部分：竖视频在普通页、全屏、横过来都看得到这一处，不会被边界夹住。
Future<void> _zoomTopLeft(WidgetTester tester) async {
  final v = _viewport(tester);
  final video = videoRectIn(v.size, 1080 / 1920).shift(v.topLeft);
  await _pinch(
    tester,
    video.topLeft + Offset(video.width * 0.2, video.height * 0.25),
  );
}

void _expectSamePlace(
  WidgetTester tester,
  ({double x, double y, double scale}) before,
  String reason,
) {
  final now = _looking(tester);
  expect(now.x, closeTo(before.x, 0.002), reason: '$reason：左右');
  expect(now.y, closeTo(before.y, 0.002), reason: '$reason：上下');
  expect(now.scale, closeTo(before.scale, 0.001), reason: '$reason：倍数');
}

void main() {
  group('AC-6 放大的位置不丢', () {
    testWidgets('进全屏、转屏、切镜像、退全屏、重开视频，看的是同一处', (tester) async {
      var p = await pumpPlayer(tester);
      expect(_looking(tester).scale, closeTo(1, 1e-6));
      await _zoomTopLeft(tester);
      final before = _looking(tester);
      expect(before.scale, greaterThan(1.8));
      expect(before.x, isNot(closeTo(0.5, 0.05)));
      expect(before.y, lessThan(0.45));

      await p.enterFullscreen();
      _expectSamePlace(tester, before, '进全屏');
      p.resize(PhoneSize.normal.flipped);
      await tester.pump();
      _expectSamePlace(tester, before, '横过来');
      await p.tapTooltip('取消镜像');
      await tester.pump();
      _expectSamePlace(tester, before, '切镜像');
      p.resize(PhoneSize.normal);
      await tester.pump();
      _expectSamePlace(tester, before, '竖回来');
      await p.exitFullscreen();
      _expectSamePlace(tester, before, '退全屏');
      await p.tapTooltip('镜像');
      await tester.pump();
      _expectSamePlace(tester, before, '普通页切回镜像');

      await p.advance(const Duration(milliseconds: 1100));
      final saved = await p.savedState();
      expect(saved!.framing, isNotNull);
      await tester.pumpWidget(const SizedBox());
      p = await pumpPlayer(tester, state: saved);
      _expectSamePlace(tester, before, '重开视频');
    });

    testWidgets('横视频放大看右下，切镜像、换大小都看同一处', (tester) async {
      final p = await pumpPlayer(
        tester,
        size: PhoneSize.normal.flipped,
        videoSize: const Size(1920, 1080),
      );
      await p.enterFullscreen();
      final v = _viewport(tester);
      final video = videoRectIn(v.size, 16 / 9);
      await _pinch(
        tester,
        Offset(video.right - video.width * 0.35, video.height * 0.6),
      );
      final before = _looking(tester);
      expect(before.scale, greaterThan(1.5));
      for (var i = 0; i < 3; i++) {
        await p.tapTooltip(i.isEven ? '取消镜像' : '镜像');
        await tester.pump();
        _expectSamePlace(tester, before, '第 $i 次切镜像');
        p.resize(Size(914, 411.0 - i * 20));
        await tester.pump();
        _expectSamePlace(tester, before, '第 $i 次换大小');
      }
    });

    testWidgets('甩一下还在滑就切镜像、点恢复：看的是同一处，恢复后不会又放大', (tester) async {
      final p = await pumpPlayer(tester);
      await _zoomTopLeft(tester);

      Future<void> fling() async {
        final finger = await tester.startGesture(_viewport(tester).center);
        for (var i = 1; i <= 5; i++) {
          await finger.moveBy(
            const Offset(12, -12),
            timeStamp: Duration(milliseconds: 10 * i),
          );
          await tester.pump(const Duration(milliseconds: 10));
        }
        await finger.up(timeStamp: const Duration(milliseconds: 55));
        await tester.pump(const Duration(milliseconds: 20));
        final a = _looking(tester);
        await tester.pump(const Duration(milliseconds: 20));
        expect(_looking(tester).y, isNot(closeTo(a.y, 1e-4)), reason: '还在滑');
      }

      await fling();
      final before = _looking(tester);
      await tester.tap(find.byTooltip('取消镜像'));
      await tester.pump();
      _expectSamePlace(tester, before, '切镜像');
      await p.advance(const Duration(seconds: 1));
      _expectSamePlace(tester, before, '切镜像一秒后');

      await fling();
      await tester.tap(find.byTooltip('恢复原始大小'));
      await tester.pump();
      expect(_looking(tester).scale, closeTo(1, 1e-6));
      await p.advance(const Duration(seconds: 1));
      expect(_looking(tester).scale, closeTo(1, 1e-6), reason: '惯性又写回去了');
      expect((await p.savedState())!.framing, isNull);
    });

    testWidgets('视频组件一直是同一个，没有重建', (tester) async {
      final p = await pumpPlayer(tester);
      final video = find.byType(VideoPlayer);
      final state = tester.state(video);
      final box = tester.renderObject(video);
      var viewer = tester.element(find.byType(InteractiveViewer));

      // InteractiveViewer 确实换了新的，视频是挪过去的。
      void expectSameVideo(String step) {
        final now = tester.element(find.byType(InteractiveViewer));
        expect(now, isNot(same(viewer)), reason: step);
        viewer = now;
        expect(tester.state(video), same(state), reason: '$step：State 换了');
        expect(tester.renderObject(video), same(box), reason: '$step：画面换了');
      }

      await p.tapTooltip('取消镜像');
      expectSameVideo('切镜像');
      await _zoomTopLeft(tester);
      await p.tapTooltip('恢复原始大小');
      expectSameVideo('恢复原始大小');
      await p.enterFullscreen();
      expectSameVideo('进全屏');
      p.resize(PhoneSize.normal.flipped);
      await tester.pump();
      expectSameVideo('转屏');
      await p.tapTooltip('镜像');
      expectSameVideo('全屏切镜像');
      await p.exitFullscreen();
      expectSameVideo('退全屏');
      expect(tester.takeException(), isNull);
    });
  });

  group('AC-7 恢复原始大小', () {
    testWidgets('点了马上存，重开视频不再放大', (tester) async {
      var p = await pumpPlayer(tester);
      await _zoomTopLeft(tester);
      await p.advance(const Duration(milliseconds: 1100));
      expect((await p.savedState())!.framing, isNotNull);

      await p.tapTooltip('恢复原始大小');
      expect(_looking(tester).scale, closeTo(1, 1e-6));
      await p.settle(); // 不走时间：不是等 1 秒后的自动保存
      final saved = await p.savedState();
      expect(saved!.framing, isNull);

      await tester.pumpWidget(const SizedBox());
      p = await pumpPlayer(tester, state: saved);
      expect(_looking(tester).scale, closeTo(1, 1e-6));
    });

    testWidgets('删除视频后记录清掉', (tester) async {
      final p = await pumpPlayer(
        tester,
        state: const PracticeState(
          beatDetected: 'silent',
          framing: Framing(cx: 0.4, cy: 0.4, scale: 2),
        ),
      );
      expect(_looking(tester).scale, closeTo(2, 1e-6));
      await Store.forgetVideo(p.videoPath);
      expect(await p.savedState(), isNull);
    });
  });

  group('AC-1 大小', () {
    for (final (name, size, padding, video) in _screens) {
      for (final large in [false, true]) {
        testWidgets('$name${large ? '，全屏大字' : ''}', (tester) async {
          final p = await _practice(
            tester,
            size: size,
            padding: padding,
            video: video,
            large: large,
          );
          await p.enterFullscreen();
          await p.tapTooltip('播放');
          await p.advance(ms(3200));
          expect(p.chromeVisible, isFalse);

          // 量画出来的高度（行高是 1 倍字号），外面再缩小过也算在里面。
          final ratio = _numberRect(tester).height / size.shortestSide;
          if (large) {
            expect(ratio, inInclusiveRange(0.27, 0.32 + 1e-3));
          } else {
            expect(ratio, closeTo(0.2, 1e-3));
          }
          expect(_onBoard('第 1 / 3 遍'), findsOneWidget);
        });
      }
    }

    // 没有节拍网格时大数字写第几遍，练到第 10 遍就是两位数了。
    for (final (name, size, padding) in [
      ('真机 853×394，挖孔在左', _phone, _notchLeft),
      ('914×411', PhoneSize.normal.flipped, EdgeInsets.zero),
      ('800×360', PhoneSize.narrow.flipped, EdgeInsets.zero),
    ]) {
      for (final large in [false, true]) {
        for (final skin in [Skin.classic, Skin.stage]) {
          testWidgets('大数字写遍数，到第 10 遍也不突然变小：$name，${skin.name}'
              '${large ? '，全屏大字' : ''}', (tester) async {
            final p = await _practice(
              tester,
              size: size,
              padding: padding,
              video: _wide,
              skin: skin,
              b: const Duration(seconds: 6),
              config: const PracticeConfig(
                countdownType: CountdownType.off,
                repeatCount: 0,
              ),
              grid: null,
              large: large,
            );
            await p.enterFullscreen();
            await p.tapTooltip('播放');
            await p.advanceUntil(() => p.engine.loopIndex == 9);
            await p.advance(ms(500));
            expect(p.chromeVisible, isFalse);
            expect(_number(tester), 9);
            // 文字的高度会取整，留半个像素。
            final full = size.shortestSide * (large ? 0.32 : 0.2);
            expect(
              _numberRect(tester).height,
              inInclusiveRange(full * (large ? 0.85 : 1) - 0.5, full + 0.5),
            );

            // 第 10 遍换好位置以后，第 11 遍不再动。
            final boards = <Rect>{};
            for (final i in [10, 11]) {
              await p.advanceUntil(() => p.engine.loopIndex == i);
              await p.advance(ms(500));
              expect(_number(tester), i);
              expect(
                _numberRect(tester).height,
                inInclusiveRange(full * 0.85 - 0.5, full + 0.5),
                reason: '第 $i 遍',
              );
              boards.add(_boardRect(tester));
            }
            expect(boards, hasLength(1));

            final board = boards.single;
            if (board.overlaps(videoRectIn(size, 16 / 9).deflate(0.01))) {
              final corner = board.topLeft - padding.topLeft;
              expect(corner.dx, closeTo(12, 0.1), reason: '画面左上角');
              expect(corner.dy, closeTo(12, 0.1), reason: '画面左上角');
            }
          });
        }
      }
    }
  });

  group('AC-2 位置', () {
    for (final (name, size, padding, left) in [
      ('真机，挖孔在左', _phone, _notchLeft, false),
      ('真机，挖孔在右', _phone, _notchRight, true),
      ('914×411', PhoneSize.normal.flipped, EdgeInsets.zero, true),
    ]) {
      for (final large in [false, true]) {
        testWidgets('横屏播 16:9 在${left ? '左' : '右'}侧黑边里，控件显示、隐藏都在同一侧：'
            '$name${large ? '，全屏大字' : ''}', (tester) async {
          final p = await _practice(
            tester,
            size: size,
            padding: padding,
            video: _wide,
            large: large,
          );
          await p.enterFullscreen();
          final video = videoRectIn(size, 16 / 9);

          void expectInBlack(String when) {
            final board = p.boardRect!;
            expect(
              left
                  ? board.right <= video.left && board.left >= padding.left
                  : board.left >= video.right &&
                        board.right <= size.width - padding.right,
              isTrue,
              reason: '$when：大字板 $board，画面 $video',
            );
          }

          expectInBlack('停着，控件显示');
          await p.tapTooltip('播放');
          // 每一帧都看，藏起来、点出来的路上也不能换边。
          for (var i = 0; i < 175; i++) {
            await p.advance(ms(20));
            expectInBlack('播放第 $i 帧');
          }
          expect(p.chromeVisible, isFalse);
          await p.tapVideo();
          for (var i = 0; i < 20; i++) {
            await p.advance(ms(20));
            expectInBlack('点出控件第 $i 帧');
          }
          expect(p.chromeVisible, isTrue);
        });
      }
    }

    testWidgets('竖屏播 9:16：上方黑边放得下就放黑边里，放不下在左上角', (tester) async {
      Future<Rect> boardIn(Size size, EdgeInsets padding) async {
        final p = await _practice(tester, size: size, padding: padding);
        await p.enterFullscreen();
        await p.tapTooltip('播放');
        await p.advance(ms(3500));
        expect(p.chromeVisible, isFalse);
        final board = p.boardRect!;
        await tester.pumpWidget(const SizedBox());
        return board;
      }

      final tall = await boardIn(PhoneSize.normal, EdgeInsets.zero);
      expect(
        tall.bottom,
        lessThanOrEqualTo(videoRectIn(PhoneSize.normal, 9 / 16).top),
      );
      expect(
        (await boardIn(PhoneSize.small, EdgeInsets.zero)).topLeft,
        const Offset(12, 12),
      );
      // 真机竖着拿：挖孔占掉上方黑边的大半。
      expect(
        (await boardIn(_phone.flipped, const EdgeInsets.only(top: 47))).topLeft,
        const Offset(12, 47 + 12),
      );
    });
  });

  group('AC-3 写什么', () {
    testWidgets('有网格：拍号跟着播放位置，遍数只有一份，没有原来的徽章', (tester) async {
      final p = await _practice(tester);
      expect(find.byType(BeatBadge), findsOneWidget, reason: '普通页还是原来的徽章');
      await p.enterFullscreen();
      expect(find.byType(BeatBadge), findsNothing);
      expect(_number(tester), 1, reason: '停在 A 点（第二个八拍的第 1 拍）');
      expect(find.textContaining('遍'), findsNothing, reason: '还没开始循环');

      await p.tapTooltip('播放');
      final seen = <int>{};
      for (var i = 0; i < 190; i++) {
        await p.advance(ms(20));
        seen.add(_number(tester));
        final at = _grid.at(p.engine.position.value).number;
        expect(_number(tester), at);
        expect(find.textContaining('遍'), findsOneWidget);
      }
      expect(seen, {1, 2, 3, 4, 5, 6, 7, 8});
      expect(_onBoard('第 1 / 3 遍'), findsOneWidget);
      await p.advanceUntil(() => p.engine.loopIndex == 2);
      await tester.pump();
      expect(_onBoard('第 2 / 3 遍'), findsOneWidget);
    });

    testWidgets('倒计时、休息：只有居中的大数字，没有大字板', (tester) async {
      final p = await _practice(
        tester,
        config: const PracticeConfig(repeatCount: 3, restSeconds: 5),
      );
      await p.enterFullscreen();
      expect(p.boardRect, isNotNull);
      await p.tapTooltip('播放');
      expect(p.engine.phase, PracticePhase.countdown);
      expect(p.boardRect, isNull);
      expect(find.byType(CountdownOverlay), findsOneWidget);
      await p.advanceUntil(() => p.engine.phase == PracticePhase.playing);
      await tester.pump();
      expect(p.boardRect, isNotNull);
      await p.advanceUntil(() => p.engine.phase == PracticePhase.resting);
      await tester.pump();
      expect(p.boardRect, isNull);
      expect(find.byType(CountdownOverlay), findsOneWidget);
    });

    testWidgets('没有网格：循环时大数字是第几遍，不重复写；没在循环不显示', (tester) async {
      final p = await _practice(tester, grid: null);
      await p.enterFullscreen();
      expect(p.boardRect, isNull, reason: '还没开始循环');
      await p.tapTooltip('播放');
      await p.advance(ms(200));
      expect(_number(tester), 1);
      expect(find.textContaining('遍'), findsNothing);
      await p.advanceUntil(() => p.engine.loopIndex == 2);
      await tester.pump();
      expect(_number(tester), 2);
      await p.tapVideo(); // 藏着的控件要先出来
      await p.tapTooltip('关闭循环');
      expect(p.boardRect, isNull);
    });

    testWidgets('不是原速时写上速度', (tester) async {
      final p = await _practice(tester);
      await p.enterFullscreen();
      expect(_onBoard('0.75×'), findsNothing);
      await p.engine.setSpeed(0.75);
      await tester.pump();
      expect(_onBoard('0.75×'), findsOneWidget);
    });

    testWidgets('分解练习：第几步、第几遍都在大字板里，顶栏不再写', (tester) async {
      final p = await _practice(tester, config: _drill);
      await p.enterFullscreen();
      final steps = p.engine.drillPlan.length;
      expect(find.textContaining('步'), findsOneWidget);
      expect(_onBoard('第 1/$steps 步'), findsOneWidget);
      await p.tapTooltip('播放');
      await p.advance(ms(200));
      expect(find.textContaining('步'), findsOneWidget);
      expect(_onBoard('第 1/$steps 步 · 第 1/3 遍'), findsOneWidget);
    });

    testWidgets('分解练习、关了“画面上显示当前拍”：没开始时第几步写在顶栏，开始后在大字板里', (tester) async {
      final p = await _practice(
        tester,
        config: _drill,
        metronome: _metronome.copyWith(showBeat: false),
      );
      await p.enterFullscreen();
      final steps = p.engine.drillPlan.length;
      expect(p.boardRect, isNull);
      expect(find.widgetWithText(SkinBadge, '第 1/$steps 步'), findsOneWidget);
      await p.tapTooltip('下一步');
      expect(find.widgetWithText(SkinBadge, '第 2/$steps 步'), findsOneWidget);

      await p.tapTooltip('播放');
      await p.advance(ms(200));
      expect(_number(tester), 1, reason: '大数字是第几遍');
      expect(find.textContaining('步'), findsOneWidget);
      expect(_onBoard('第 2/$steps 步'), findsOneWidget);
      expect(find.byType(SkinBadge), findsNothing);
    });

    testWidgets('分解练习倒计时：大字板不显示，第几步还看得到', (tester) async {
      final p = await _practice(
        tester,
        config: const PracticeConfig(drillMode: DrillMode.each),
      );
      await p.enterFullscreen();
      await p.tapTooltip('播放');
      expect(p.engine.phase, PracticePhase.countdown);
      expect(p.boardRect, isNull);
      expect(find.textContaining('步'), findsOneWidget);
    });
  });

  group('AC-4 不挡控件、提示条', () {
    for (final (name, size, padding, video) in [
      ..._screens,
      ('360×640 横视频', PhoneSize.small, EdgeInsets.zero, _wide),
      ('真机横着播竖视频', _phone, _notchLeft, _tall),
      ('真机竖着拿', _phone.flipped, const EdgeInsets.only(top: 47), _tall),
    ]) {
      for (final skin in Skin.all) {
        testWidgets('$name，${skin.name}', (tester) async {
          final p = await _practice(
            tester,
            size: size,
            padding: padding,
            video: video,
            skin: skin,
            config: _drill, // 小字最多，顶栏按钮也最多
            review: true,
          );
          final safe = padding.deflateRect(Offset.zero & size);

          void check(String when) {
            final board = p.boardRect!;
            expect(safe.expandToInclude(board), safe, reason: '$when：出了屏幕');
            final controls = _controls();
            expect(controls, hasLength(greaterThanOrEqualTo(12)), reason: when);
            for (final f in [...controls, ?_notice()]) {
              final r = tester.getRect(find.byElementPredicate((e) => e == f));
              expect(
                board.overlaps(r),
                isFalse,
                reason: '$when：大字板 $board 盖住了 ${f.widget} $r',
              );
            }
          }

          // 进全屏第一眼就在对的地方。
          await p.tapTooltip('全屏');
          await p.advanceUntil(() => p.boardRect != null);
          check('刚进全屏');
          await p.advance(ms(300));
          check('进全屏后');

          // 最长的那条提示，带按钮。
          await p.tapTooltip('打开节拍器');
          await p.advance(ms(300));
          expect(_notice(), isNotNull);
          check('提示条显示着');
          await p.tapTooltip('播放');
          await p.advance(ms(500));
          check('播放中');

          // 控件藏起来、再点出来，路上也不和提示条撞上。
          var wasHidden = false;
          for (var i = 0; i < 200; i++) {
            await p.advance(ms(20));
            if (i == 160) await p.tapVideo();
            wasHidden |= !p.chromeVisible;
            if (_notice() case final notice?) {
              final card = tester.getRect(
                find.byElementPredicate((e) => e == notice),
              );
              expect(p.boardRect!.overlaps(card), isFalse, reason: '第 $i 帧');
            }
          }
          expect(wasHidden, isTrue);
          expect(p.chromeVisible, isTrue);
          await p.advance(ms(300));
          check('点出控件后');

          await p.advance(const Duration(seconds: 8));
          expect(_notice(), isNull);
          check('提示条收掉后');
          expect(tester.takeException(), isNull);
        });
      }
    }

    for (final (name, size, padding, video) in _screens) {
      testWidgets('提示条弹出、消失，控件藏起来：大字板只挪一次，不来回抖（$name）', (tester) async {
        final p = await _practice(
          tester,
          size: size,
          padding: padding,
          video: video,
          review: true,
        );
        await p.enterFullscreen();
        await p.advance(ms(100));

        /// [act] 之后大字板走过的路：只朝一个方向，0.3 秒内停住。返回停住的地方。
        Future<double> move(String name, Future<void> Function() act) async {
          final path = [p.boardRect!.top];
          await act();
          for (var i = 0; i < 25; i++) {
            path.add(p.boardRect!.top);
            await p.advance(ms(20));
          }
          final steps = [
            for (var i = 1; i < path.length; i++) path[i] - path[i - 1],
          ];
          expect(
            steps.any((d) => d > 0.01) && steps.any((d) => d < -0.01),
            isFalse,
            reason: '$name，来回抖：$path',
          );
          expect(path.sublist(15).toSet(), hasLength(1), reason: '$name，停不下来');
          return path.last;
        }

        // 先播起来：停着时少一行遍数，大字板矮一些，位置没法比。
        await p.tapTooltip('播放');
        await p.advance(ms(500));
        final rest = p.boardRect!.top;
        final under = await move('提示弹出', () => p.tapTooltip('打开节拍器'));
        expect(under, greaterThanOrEqualTo(rest));
        await p.advance(ms(2400));
        expect(p.chromeVisible, isTrue);
        await move('控件藏起来', () => p.advance(ms(120)));
        expect(p.chromeVisible, isFalse);
        expect(_notice(), isNotNull);
        await move('控件点出来', p.tapVideo);
        expect(p.chromeVisible, isTrue);
        expect(p.boardRect!.top, under);
        final back = await move(
          '提示消失',
          () => p.advanceUntil(() => _notice() == null),
        );
        expect(back, rest, reason: '回到原来的地方');
      });
    }

    testWidgets('转屏以后顶栏、底栏换了排法，大字板照样让开', (tester) async {
      final p = await _practice(tester, video: _wide);
      await p.enterFullscreen();
      p.resize(PhoneSize.normal.flipped);
      await p.advance(ms(300));
      final board = p.boardRect!;
      for (final e in _controls()) {
        final r = tester.getRect(find.byElementPredicate((x) => x == e));
        expect(board.overlaps(r), isFalse, reason: '${e.widget} $r');
      }
    });
  });

  group('AC-5 点画面', () {
    testWidgets('播放中点一下暂停、控件出来不再藏；再点一下继续，3 秒后藏', (tester) async {
      final p = await _practice(tester);
      await p.enterFullscreen();
      await p.tapTooltip('播放');
      await p.advance(ms(3200));
      expect(p.chromeVisible, isFalse);

      await p.tapVideo();
      expect(p.engine.phase, PracticePhase.paused);
      expect(p.chromeVisible, isTrue);
      await p.advance(const Duration(seconds: 10));
      expect(p.chromeVisible, isTrue);

      await p.tapVideo();
      expect(p.engine.phase, PracticePhase.playing);
      await p.advance(ms(2800));
      expect(p.chromeVisible, isTrue);
      await p.advance(ms(300));
      expect(p.chromeVisible, isFalse);
    });

    testWidgets('控件还显示着时点画面，也是暂停', (tester) async {
      final p = await _practice(tester);
      await p.enterFullscreen();
      await p.tapTooltip('播放');
      await p.advance(ms(500));
      expect(p.chromeVisible, isTrue);
      await p.tapVideo();
      expect(p.engine.phase, PracticePhase.paused);
      expect(p.chromeVisible, isTrue);
    });

    testWidgets('停下时点一下开始，倒计时中再点一下取消', (tester) async {
      final p = await _practice(tester, config: const PracticeConfig());
      await p.enterFullscreen();
      await p.tapVideo();
      expect(p.engine.phase, PracticePhase.countdown);
      await p.advance(ms(1500));
      await p.tapVideo();
      expect(p.engine.phase, PracticePhase.idle);
      await p.advance(const Duration(seconds: 10));
      expect(p.engine.phase, PracticePhase.idle, reason: '没有自己又开始');
      expect(p.chromeVisible, isTrue);
    });

    testWidgets('休息中点一下取消，控件出来', (tester) async {
      final p = await _practice(
        tester,
        config: _config.copyWith(restSeconds: 10),
      );
      await p.enterFullscreen();
      await p.tapVideo();
      await p.advanceUntil(() => p.engine.phase == PracticePhase.resting);
      expect(p.chromeVisible, isFalse);
      await p.tapVideo();
      expect(p.engine.phase, PracticePhase.idle);
      expect(p.chromeVisible, isTrue);
    });

    testWidgets('练完、等下一步时点一下，和点播放键一样再练', (tester) async {
      var p = await _practice(tester, config: _config.copyWith(repeatCount: 1));
      await p.enterFullscreen();
      await p.tapVideo();
      await p.advanceUntil(() => p.engine.phase == PracticePhase.finished);
      await p.tapVideo();
      expect(p.engine.phase, PracticePhase.playing);
      expect(p.engine.loopIndex, 1);
      await tester.pumpWidget(const SizedBox());

      p = await _practice(tester, config: _drill.copyWith(repeatCount: 0));
      await p.enterFullscreen();
      await p.tapVideo();
      await p.advanceUntil(() => p.engine.waitingNextStep);
      await p.tapVideo();
      expect(p.engine.phase, PracticePhase.playing);
      expect(p.engine.drillStepIndex, 0, reason: '还是这一步');
    });

    testWidgets('双指缩放、双指点一下、单指拖动都不算点画面', (tester) async {
      final p = await _practice(tester);
      await p.enterFullscreen();
      await p.tapTooltip('播放');
      await p.advance(ms(3200));
      final center = _viewport(tester).center;

      Future<void> expectStillPlaying(String after) async {
        await p.advance(ms(100));
        expect(p.engine.phase, PracticePhase.playing, reason: after);
        expect(p.chromeVisible, isFalse, reason: after);
      }

      // 没放大时单指拖。
      await tester.dragFrom(center, const Offset(60, 40));
      await expectStillPlaying('没放大时拖动');

      // 两根手指按下去没怎么动就抬起来，先后隔一点。
      final one = await tester.startGesture(center - const Offset(40, 0));
      final two = await tester.startGesture(center + const Offset(40, 0));
      await tester.pump(ms(60));
      await one.up();
      await tester.pump(ms(20));
      await two.up();
      await expectStillPlaying('双指点一下');

      await _pinch(tester, center);
      expect(_looking(tester).scale, greaterThan(1.5));
      await expectStillPlaying('双指放大');

      final before = _looking(tester);
      await tester.dragFrom(center, const Offset(60, 40));
      await expectStillPlaying('放大时拖动');
      expect(_looking(tester).x, isNot(closeTo(before.x, 0.01)));

      // 一根手指点一下还是有用的。
      await p.tapVideo();
      expect(p.engine.phase, PracticePhase.paused);
    });

    testWidgets('双指缩放松手以后，读屏、语音控制点画面也有反应', (tester) async {
      final p = await _practice(tester);
      final semantics = tester.ensureSemantics();
      await p.enterFullscreen();
      final center = _viewport(tester).center;
      await _pinch(tester, center);
      expect(_looking(tester).scale, greaterThan(1.5));
      expect(p.engine.phase, PracticePhase.idle);

      // 读屏软件的点击不带手指按下的事件，直接执行节点上的动作。
      Future<void> semanticTap() async {
        bool canTap(SemanticsNode? n) =>
            n != null && n.getSemanticsData().hasAction(SemanticsAction.tap);
        RenderObject r = tester.renderObject(find.byType(VideoPlayer));
        while (!canTap(r.debugSemantics)) {
          r = r.parent!;
        }
        tester.semantics.performAction(
          find.semantics.byPredicate((n) => n == r.debugSemantics),
          SemanticsAction.tap,
        );
        await p.advance(ms(100));
      }

      await semanticTap();
      expect(p.engine.phase, PracticePhase.playing);
      await semanticTap();
      expect(p.engine.phase, PracticePhase.paused);
      semantics.dispose();
    });

    testWidgets('点控件上的按钮只做按钮的事，灰掉的也不算点画面', (tester) async {
      final p = await _practice(tester);
      await p.enterFullscreen();
      await p.tapTooltip('播放');
      for (final tip in ['慢一点', '快一点', '取消镜像', '打开节拍器', '关闭节拍器']) {
        await p.tapTooltip(tip);
        await p.advance(ms(100));
        expect(p.engine.phase, PracticePhase.playing, reason: tip);
      }
      await p.engine.setSpeed(kMaxSpeed);
      await tester.pump();
      await tester.tapAt(tester.getCenter(find.byTooltip('快一点')));
      await tester.pump();
      expect(p.engine.phase, PracticePhase.playing, reason: '灰掉的按钮');
    });

    for (final (name, size, padding, video) in _screens) {
      testWidgets('底栏按钮之间的缝不算点画面，上面的渐变算（$name）', (tester) async {
        final p = await _practice(
          tester,
          size: size,
          padding: padding,
          video: video,
        );
        await p.enterFullscreen();
        final view = tester.renderObject(find.byType(InteractiveViewer));

        /// 点在 [at] 会不会落到画面上。
        bool hitsVideo(Offset at) =>
            tester.hitTestOnBinding(at).path.any((e) => e.target == view);

        // 从进度条往下到屏幕底，整片都点一遍。
        final from = tester.getRect(find.byType(TimelineBar)).top;
        final leaks = [
          for (var y = from + 1; y < size.height - 8; y += 4)
            for (var x = padding.left + 2; x < size.width; x += 4)
              if (hitsVideo(Offset(x, y))) Offset(x, y),
        ];
        expect(leaks, isEmpty);
        expect(hitsVideo((Offset.zero & size).center), isTrue);
        // 按钮上面那一条渐变还是画面。
        expect(hitsVideo(Offset(size.width / 2, from - 14)), isTrue);
      });
    }

    testWidgets('顶栏两个按钮中间空着的地方、大字板上，点了也算点画面', (tester) async {
      final p = await _practice(
        tester,
        size: _phone,
        padding: _notchLeft,
        video: _wide,
      );
      await p.enterFullscreen();
      final y = tester.getCenter(find.byTooltip('退出全屏')).dy;
      await tester.tapAt(Offset(_phone.width / 2, y));
      await tester.pump();
      expect(p.engine.phase, PracticePhase.playing);
      await tester.tapAt(p.boardRect!.center);
      await tester.pump();
      expect(p.engine.phase, PracticePhase.paused);
    });

    testWidgets('点提示条上的按钮不算点画面，点提示的文字算', (tester) async {
      final p = await _practice(tester, review: true);
      await p.enterFullscreen();
      await p.tapTooltip('播放');
      await p.tapTooltip('打开节拍器');
      await p.advance(ms(300));
      await tester.tapAt(tester.getCenter(find.textContaining('节拍是自动识别的')));
      await tester.pump();
      expect(p.engine.phase, PracticePhase.paused);
      await p.tapVideo();
      expect(p.engine.phase, PracticePhase.playing);
      await p.tapText('去设置');
      await tester.pump(ms(500));
      expect(find.byType(SettingsSheet), findsOneWidget);
      expect(p.engine.phase, PracticePhase.playing);
    });
  });

  group('2.4 全屏大字开关', () {
    final tile = find.widgetWithText(SwitchListTile, '全屏大字');

    testWidgets('默认关；打开马上变大，重开 App 还在', (tester) async {
      final p = await _practice(tester, review: true);
      await p.enterFullscreen();
      final small = _numberRect(tester).height;
      expect(small, closeTo(411 * 0.2, 0.5));

      // 全屏里从提示条进设置，改了底下的大字板马上变。
      await p.tapTooltip('打开节拍器');
      await p.tapText('去设置');
      await tester.pump(ms(500));
      await Scrollable.ensureVisible(tile.evaluate().single, alignment: 0.5);
      await tester.pump();
      expect(find.text('站得更远时打开，数字会挡住更多画面'), findsOneWidget);
      expect(tester.widget<SwitchListTile>(tile).value, isFalse);
      await tester.tap(tile);
      await tester.pump();
      expect(tester.widget<SwitchListTile>(tile).value, isTrue);
      expect(_numberRect(tester).height, closeTo(411 * 0.32, 0.5));
      expect(await Store.loadBigBoard(), isTrue);

      // 关掉 App 再打开。
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        SkinScope(
          controller: SkinController(),
          child: MaterialApp(
            home: PlayerScreen(stopwatch: tester.binding.clock.stopwatch),
          ),
        ),
      );
      await p.settleUntil(() => p.engineOrNull != null, '视频没有载入');
      await p.enterFullscreen();
      expect(_numberRect(tester).height, closeTo(411 * 0.32, 0.5));
    });
  });

  group('AC-8 不整页重建', () {
    for (final hidden in [false, true]) {
      testWidgets('播放 1 秒，拍号变了，播放页没有重建：控件${hidden ? '藏着' : '显示'}', (
        tester,
      ) async {
        final p = await _practice(tester);
        await p.enterFullscreen();
        await p.tapTooltip('播放');
        await p.advance(ms(hidden ? 3500 : 600));
        expect(p.chromeVisible, !hidden);

        final builds = <Type, int>{};
        final numbers = <int>{_number(tester)};
        debugOnRebuildDirtyWidget = (e, _) {
          builds.update(e.widget.runtimeType, (n) => n + 1, ifAbsent: () => 1);
        };
        addTearDown(() => debugOnRebuildDirtyWidget = null);
        for (var i = 0; i < 50; i++) {
          await p.advance(ms(20));
          numbers.add(_number(tester));
        }
        debugOnRebuildDirtyWidget = null;

        expect(numbers.length, inInclusiveRange(3, 4), reason: '120 BPM 一秒两拍');
        for (final t in [
          PlayerScreen,
          InteractiveViewer,
          VideoPlayer,
          SkinOverlayButton,
          IconButton,
          NoticeBar,
        ]) {
          expect(builds[t], isNull, reason: '$t 重建了：$builds');
        }
        expect(builds[BigBoard], numbers.length - 1, reason: '一拍重建一次');
      });
    }
  });
}

// ------------------------------------------------------------ 大字板

Duration ms(int v) => Duration(milliseconds: v);

const _grid = BeatGrid(bpm: 120); // 一拍 0.5 秒，一个八拍 4 秒
const _config = PracticeConfig(
  countdownType: CountdownType.off,
  repeatCount: 3,
);
const _drill = PracticeConfig(
  countdownType: CountdownType.off,
  repeatCount: 3,
  drillMode: DrillMode.each,
);

/// 每种输出方式都提示过校准了，免得和要测的提示混在一起。
const _metronome = MetronomeSettings(promptedOutputs: {'speaker'});

/// 测试用的手机横着拿，挖孔占 47。
const _phone = Size(853, 394);
const _notchLeft = EdgeInsets.only(left: 47);
const _notchRight = EdgeInsets.only(right: 47);
const _tall = Size(1080, 1920);
const _wide = Size(1920, 1080);

const _screens = [
  ('360×640', PhoneSize.small, EdgeInsets.zero, _tall),
  ('411×914', PhoneSize.normal, EdgeInsets.zero, _tall),
  ('914×411', Size(914, 411), EdgeInsets.zero, _wide),
  ('真机 853×394，挖孔在左', _phone, _notchLeft, _wide),
];

/// 设好 A、B（两个八拍）的视频。[review] 时打开节拍器会出最长的那条提示。
Future<PlayerHarness> _practice(
  WidgetTester tester, {
  Size size = PhoneSize.normal,
  EdgeInsets padding = EdgeInsets.zero,
  Size video = _tall,
  Skin skin = Skin.classic,
  PracticeConfig config = _config,
  BeatGrid? grid = _grid,
  MetronomeSettings metronome = _metronome,
  bool large = false,
  bool review = false,
  Duration b = const Duration(seconds: 12),
}) async {
  final p = await pumpPlayer(
    tester,
    size: size,
    padding: padding,
    videoSize: video,
    skin: skin,
    state: PracticeState(
      a: const Duration(seconds: 4),
      b: b,
      config: config,
      beatGrid: grid,
      beatDetected: review ? 'medium' : 'silent',
      beatAuto: review ? 'medium' : null,
    ),
    metronome: metronome,
    bigBoard: large,
  );
  // 载入后停在 A 点。
  await p.engine.seek(const Duration(seconds: 4));
  await tester.pump();
  return p;
}

/// 大字板里的大数字。
Finder get _numberText => find.descendant(
  of: find.byType(BigBoard),
  matching: find.byWidgetPredicate(
    (w) => w is Text && int.tryParse(w.data ?? '') != null,
  ),
);

int _number(WidgetTester tester) =>
    int.parse(tester.widget<Text>(_numberText).data!);

Rect _numberRect(WidgetTester tester) => tester.getRect(_numberText);

/// 大字板的底板（数字加小字）。
Rect _boardRect(WidgetTester tester) => tester.getRect(
  find.descendant(
    of: find.byType(BigBoard),
    matching: find.byWidgetPredicate((w) => w.runtimeType == Flex),
  ),
);

/// 大字板里正好是 [text] 的小字（写短了也按完整的文案找）。
Finder _onBoard(String text) =>
    find.descendant(of: find.byType(BigBoard), matching: find.text(text));

/// 全屏顶栏、底栏上的东西：按钮、进度条、第几步的徽章。
List<Element> _controls() => find
    .byWidgetPredicate(
      (w) =>
          w is SkinOverlayButton ||
          w is IconButton ||
          w is TextButton ||
          w is TimelineBar ||
          w is SkinBadge,
    )
    .evaluate()
    .where((e) {
      // 提示条上的按钮算在提示条里。
      var inNotice = false;
      e.visitAncestorElements((a) => !(inNotice = a.widget is NoticeBar));
      return !inNotice;
    })
    .toList();

/// 提示条整块；没有显示时为 null。
Element? _notice() =>
    find.byKey(const ValueKey('notice-card')).evaluate().firstOrNull;
