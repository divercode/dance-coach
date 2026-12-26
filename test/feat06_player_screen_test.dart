// FEAT-06 播放页接线：跑真正的 PlayerScreen（测试文档 UT-08～UT-10，AC-1～AC-8）。
//
// 大字板、取景换算自己的规则在 big_board_test.dart、view_framing_test.dart 里测，
// 这里只看接到播放页上以后对不对。

import 'package:dance_coach/store.dart';
import 'package:dance_coach/ui/view_framing.dart';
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
}
