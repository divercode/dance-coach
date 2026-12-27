// v0.4.0 模拟器测试查出来的界面和读屏小问题，跑真正的 PlayerScreen：
// 大字体时速度数字折行（BUG-06 2.11）、“去设置”直接到“渐进加速”（BUG-06 2.7）、
// 画面和进度条的读屏名字（FEAT-06 2.2）。

import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:dance_coach/skin/skin.dart';
import 'package:dance_coach/store.dart';
import 'package:dance_coach/ui/player_screen.dart';
import 'package:dance_coach/ui/settings_sheet.dart';
import 'package:dance_coach/ui/timeline_bar.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import 'support/feat07_play.dart';
import 'support/player_harness.dart';

/// 小手机、普通手机，竖着和横着。
final _sizes = [
  PhoneSize.small,
  PhoneSize.small.flipped,
  PhoneSize.normal,
  PhoneSize.normal.flipped,
];

String _name(Size s, double scale) =>
    '${s.width.toInt()}×${s.height.toInt()}，字体 $scale';

const _trainer = PracticeConfig(
  countdownType: CountdownType.off,
  trainerEnabled: true,
);
const _trainerText = '渐进加速中 0.6×→1.0×，每 2 遍加 0.1×';

void main() {
  group('非全屏的速度数字放不下就缩小，不折行', () {
    for (final size in _sizes) {
      for (final scale in [1.0, 1.8, 2.0]) {
        testWidgets(_name(size, scale), (tester) async {
          for (final skin in Skin.all) {
            final p = await pumpPlayer(tester, size: size, skin: skin);
            await _setTextScale(tester, scale);
            final speed = find.text('1.00×');
            await p.advance(ms(100));
            final text = tester.renderObject<RenderParagraph>(speed);
            final lines = text
                .getBoxesForSelection(
                  const TextSelection(baseOffset: 0, extentOffset: 5),
                )
                .map((b) => b.top.round())
                .toSet();
            expect(lines, hasLength(1), reason: '${skin.id} 折成了几行');

            // 夹在两个按钮中间，没盖住它们。
            final shown = tester.getRect(speed);
            final minus = tester.getRect(find.byTooltip('慢一点'));
            final plus = tester.getRect(find.byTooltip('快一点'));
            expect(shown.left, greaterThanOrEqualTo(minus.right - 0.01));
            expect(shown.right, lessThanOrEqualTo(plus.left + 0.01));
            // 只缩不放。
            expect(shown.width, lessThanOrEqualTo(text.size.width + 0.01));
            if (scale == 1) {
              expect(shown.size, text.size, reason: '${skin.id} 平常的大小不变');
            }
            await tester.pumpWidget(const SizedBox());
            await _setTextScale(tester, 1);
          }
        });
      }
    }
  });

  group('“去设置”直接到“渐进加速”', () {
    for (final size in _sizes) {
      for (final scale in [1.0, 1.3, 2.0]) {
        testWidgets('速度行的说明：${_name(size, scale)}', (tester) async {
          final p = await _pumpTrainer(tester, size, scale);
          final summary = find.text(_trainerText);
          await tester.ensureVisible(summary);
          await tester.pump();
          await _openSheet(p, () => p.tap(summary));
          _expectAtTrainer(tester);
        });

        testWidgets('全屏的提示：${_name(size, scale)}', (tester) async {
          final p = await _pumpTrainer(tester, size, scale);
          await p.enterFullscreen();
          await p.tapTooltip('慢一点');
          await _openSheet(p, () => p.tapText('去设置'));
          _expectAtTrainer(tester);
        });
      }
    }

    testWidgets('打开以后能照常往上翻回开头', (tester) async {
      final p = await _pumpTrainer(tester, PhoneSize.normal, 1);
      await p.tapText(_trainerText);
      await p.advance(ms(500));
      for (var i = 0; i < 20 && _sheetPosition(tester).pixels > 0; i++) {
        await tester.drag(find.byType(SettingsSheet), const Offset(0, 200));
        await p.advance(ms(300));
      }
      expect(find.byType(SettingsSheet), findsOneWidget);
      expect(_sheetPosition(tester).pixels, 0);
      expect(find.text('界面风格').hitTestable(), findsOneWidget);
    });

    testWidgets('练习设置按钮照旧从头开始，刚从“去设置”进过也一样', (tester) async {
      final p = await _pumpTrainer(tester, PhoneSize.normal, 1);
      await p.tapText(_trainerText);
      await p.advance(ms(500));
      expect(_sheetPosition(tester).pixels, greaterThan(0));
      Navigator.pop(tester.element(find.byType(SettingsSheet)));
      await p.advance(ms(500));
      expect(find.byType(SettingsSheet), findsNothing);

      await p.tapTooltip('练习设置');
      await p.advance(ms(500));
      expect(_sheetPosition(tester).pixels, 0);
      expect(find.text('界面风格').hitTestable(), findsOneWidget);
    });
  });

  group('读屏念得出画面和进度条是什么', () {
    for (final fullscreen in [false, true]) {
      testWidgets('画面的名字和播放键一样，跟着状态走（${fullscreen ? '全屏' : '非全屏'}）', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        final p = await open(tester, a: 9, b: 13, config: countdown3);
        if (fullscreen) await p.enterFullscreen();
        SemanticsData video() =>
            tester.getSemantics(find.byType(VideoPlayer)).getSemanticsData();

        expect(video().label, '播放');
        expect(video().hasAction(SemanticsAction.tap), isTrue);
        await _semanticTap(p);
        expect(p.engine.phase, PracticePhase.countdown);
        expect(video().label, '取消');
        await p.advanceUntil(() => p.engine.phase == PracticePhase.playing);
        await tester.pump();
        expect(video().label, '暂停');
        await p.advance(ms(500));
        await _semanticTap(p);
        expect(p.engine.phase, PracticePhase.paused);
        expect(video().label, '播放');
        expect(video().flagsCollection.isLiveRegion, isFalse);
        semantics.dispose();
      });

      testWidgets('进度条叫“播放进度”，值是当前时间，一秒才变一次（${fullscreen ? '全屏' : '非全屏'}）', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        final p = await open(tester, a: 58, b: 65, duration: sec(120));
        if (fullscreen) await p.enterFullscreen();
        final bar = find.byType(TimelineBar);
        SemanticsData progress() => tester.getSemantics(bar).getSemanticsData();

        expect(progress().label, '播放进度');
        expect(progress().value, '58 秒');
        // 不自动念出来：既不是会播报的区域，也不当滑块（系统会念滑块的新值）。
        expect(progress().flagsCollection.isLiveRegion, isFalse);
        expect(progress().flagsCollection.isSlider, isFalse);

        await p.tapTooltip('播放');
        await p.advanceUntil(() => p.engine.phase == PracticePhase.playing);
        final values = <String>[];
        final nodes = <Semantics>{};
        final rebuilt = <Type>{};
        // 全屏播放 3 秒后控件会藏起来，藏起来的读屏也读不到，只看前面这一段。
        debugOnRebuildDirtyWidget = (e, _) => rebuilt.add(e.widget.runtimeType);
        try {
          for (var i = 0; i < 125; i++) {
            await tester.pump(ms(20));
            nodes.add(
              tester.widget<Semantics>(
                find.descendant(of: bar, matching: find.byType(Semantics)),
              ),
            );
            final v = progress().value;
            if (values.lastOrNull != v) values.add(v);
          }
        } finally {
          debugOnRebuildDirtyWidget = null;
        }
        expect(values, ['58 秒', '59 秒', '1 分 0 秒']);
        expect(nodes, hasLength(3), reason: '不是每一帧都换');
        expect(rebuilt, isNot(contains(PlayerScreen)));
        expect(rebuilt, isNot(contains(TimelineBar)));
        semantics.dispose();
      });

      testWidgets('进度条照样能点、能拖（${fullscreen ? '全屏' : '非全屏'}）', (tester) async {
        final p = await open(tester);
        if (fullscreen) await p.enterFullscreen();
        final rect = tester.getRect(find.byType(TimelineBar));
        await tester.tapAt(rect.center);
        await p.advance(ms(200));
        expect(p.position.inMilliseconds, closeTo(30000, 200));
        // 拖出屏幕边也算到头。
        await tester.dragFrom(rect.center, Offset(-rect.width, 0));
        await p.advance(ms(200));
        expect(p.position, Duration.zero);
        expect(p.engine.phase, isNot(PracticePhase.playing));
      });
    }

    testWidgets('停着拖进度条，读屏的值也跟着变', (tester) async {
      final semantics = tester.ensureSemantics();
      final p = await open(tester, duration: sec(120));
      await dragTo(p, 95.9);
      expect(
        tester.getSemantics(find.byType(TimelineBar)).getSemanticsData().value,
        '1 分 35 秒',
      );
      semantics.dispose();
    });
  });
}

/// 视频载入以后再放大字体：没有视频时的“还没有视频”那一页，小屏上字体太大放不下
/// （需求 BUG-06 4.10，以前就有），和这里要查的无关。
Future<void> _setTextScale(WidgetTester tester, double scale) async {
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  await tester.pump();
}

Future<PlayerHarness> _pumpTrainer(
  WidgetTester tester,
  Size size,
  double scale,
) async {
  final p = await pumpPlayer(
    tester,
    size: size,
    state: const PracticeState(config: _trainer, beatDetected: 'silent'),
  );
  await _setTextScale(tester, scale);
  return p;
}

/// [open] 打开设置面板，等它升上来。面板开头的界面风格卡片在小屏上字体放到 2.0 倍时
/// 放不下（以前就有，需求 BUG-06 4.10），只放过这一个报错。
Future<void> _openSheet(PlayerHarness p, Future<void> Function() open) async {
  final errors = <String>[];
  final old = FlutterError.onError;
  FlutterError.onError = (details) => errors.add('$details');
  try {
    await open();
    await p.advance(ms(500));
  } finally {
    FlutterError.onError = old;
  }
  for (final error in errors) {
    expect(error, contains('overflowed'));
    expect(error, contains('skin_widgets.dart'));
  }
}

ScrollPosition _sheetPosition(WidgetTester tester) => tester
    .state<ScrollableState>(
      find
          .descendant(
            of: find.byType(SettingsSheet),
            matching: find.byType(Scrollable),
          )
          .first,
    )
    .position;

/// 设置面板停在“渐进加速”那一组：标题在最上面，开关一整个露着；
/// 后面没有东西可滚了，就是已经到底。
void _expectAtTrainer(WidgetTester tester) {
  final sheet = tester.getRect(find.byType(SettingsSheet));
  final screen = tester.view.physicalSize;
  final title = tester.getRect(find.text('渐进加速'));
  final toggle = tester.getRect(
    find.widgetWithText(SwitchListTile, '每练几遍自动加速'),
  );
  expect(title.top, greaterThanOrEqualTo(sheet.top));
  expect(toggle.bottom, lessThanOrEqualTo(screen.height));
  final at = _sheetPosition(tester);
  if (at.pixels < at.maxScrollExtent) {
    expect(title.top - sheet.top, lessThan(40));
  }
  expect(find.text('渐进加速').hitTestable(), findsOneWidget);
  expect(find.text('界面风格').hitTestable(), findsNothing);
}

/// 读屏软件点画面：不带手指按下的事件，直接执行节点上的动作。
Future<void> _semanticTap(PlayerHarness p) async {
  final node = p.tester.getSemantics(find.byType(VideoPlayer));
  p.tester.semantics.performAction(
    find.semantics.byPredicate((n) => n == node),
    SemanticsAction.tap,
  );
  await p.advance(ms(100));
}
