// 换段行组件和播放键两侧按钮的选择（FEAT-07）。编号对应测试文档 UT-05、UT-09、UT-10 里不需要播放页的部分。
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:dance_coach/practice_moves.dart';
import 'package:dance_coach/skin/skin.dart';
import 'package:dance_coach/ui/segment_nav_row.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const grid = BeatGrid(bpm: 120);
const four = BeatGrid(bpm: 120, beatsPerBar: 4);

SegmentNav navFor({int? a, int? b, BeatGrid? g = grid}) => segmentNav(
  a: a == null ? null : Duration(seconds: a),
  b: b == null ? null : Duration(seconds: b),
  grid: g,
  duration: const Duration(seconds: 60),
);

/// 2.2 表里的 5 种情况，加上四拍网格。
final cases = <String, SegmentNav>{
  '有网格，没设齐': navFor(),
  '正好一个八拍': navFor(a: 4, b: 8),
  '别的长度': navFor(a: 4, b: 12),
  '没有网格，都有': navFor(a: 4, b: 8, g: null),
  '没有网格，没设齐': navFor(g: null),
  '四拍网格': navFor(a: 4, b: 6, g: four),
};

void main() {
  late List<Object> calls;
  setUp(() => calls = []);

  /// 放在播放页控制区一样宽的地方：左右各留 12。
  Widget host(
    SegmentNav nav, {
    Skin skin = Skin.classic,
    double textScale = 1,
    double width = 360,
  }) => MaterialApp(
    theme: skin.toTheme(),
    home: MediaQuery(
      data: MediaQueryData(
        size: Size(width, 640),
        textScaler: TextScaler.linear(textScale),
      ),
      child: Scaffold(
        body: Center(
          child: SizedBox(
            width: width - 24,
            child: SegmentNavRow(
              nav: nav,
              onShift: calls.add,
              onPracticeHere: () => calls.add('here'),
            ),
          ),
        ),
      ),
    ),
  );

  final buttons = find.byWidgetPredicate((w) => w is ButtonStyleButton);

  group('换段行', () {
    for (final skin in Skin.all) {
      testWidgets('${skin.name}：360dp 宽、字体 1 倍和 1.3 倍都不溢出，点击范围不小于 44dp', (
        tester,
      ) async {
        for (final scale in [1.0, 1.3]) {
          for (final MapEntry(key: name, value: nav) in cases.entries) {
            final why = '${skin.name} $scale 倍 $name';
            await tester.pumpWidget(host(nav, skin: skin, textScale: scale));
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull, reason: why);
            // 什么情况都是这么高，设好 A、B 或识别出节拍时上面的按钮不会跳。
            // 分解练习进度那一行也是（上边距 4 加 48 的图标按钮）。
            expect(
              tester.getSize(find.byType(SegmentNavRow)).height,
              52,
              reason: why,
            );
            for (final e in buttons.evaluate()) {
              final size = e.size!;
              expect(size.height, greaterThanOrEqualTo(44), reason: why);
              expect(size.width, greaterThanOrEqualTo(80), reason: why);
            }
            // 文字整个在按钮里面，没有被截掉。
            for (final e in find.byType(Text).evaluate()) {
              final text = find.byElementPredicate((x) => x == e);
              final inside = tester.getRect(text);
              final outer = tester.getRect(
                find.ancestor(of: text, matching: buttons),
              );
              expect(
                inside.left >= outer.left && inside.right <= outer.right,
                isTrue,
                reason: '$why：$inside 不在 $outer 里',
              );
            }
          }
        }
      });
    }

    testWidgets('和分解练习进度那一行一样高，换着显示时控制区不跳', (tester) async {
      await tester.pumpWidget(host(cases['别的长度']!));
      final mine = tester.getSize(find.byType(SegmentNavRow)).height;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: Padding(
                key: const Key('drill'),
                padding: const EdgeInsets.only(top: 4),
                child: Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.chevron_left),
                      onPressed: () {},
                    ),
                    const Expanded(child: Text('第 1/4 步')),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      expect(tester.getSize(find.byKey(const Key('drill'))).height, mine);
    });

    testWidgets('点三个按钮：换上一段、练这个八拍、换下一段', (tester) async {
      await tester.pumpWidget(host(cases['正好一个八拍']!));
      await tester.tap(find.text('上一个八拍'));
      await tester.tap(find.text('练这个八拍'));
      await tester.tap(find.text('下一个八拍'));
      expect(calls, [-1, 'here', 1]);
    });

    testWidgets('按钮看起来只有 40 高，点在边上那几像素也算', (tester) async {
      await tester.pumpWidget(host(cases['别的长度']!));
      final r = tester.getRect(find.widgetWithText(TextButton, '下一段'));
      expect(r.height, 48);
      await tester.tapAt(Offset(r.center.dx, r.top + 1));
      await tester.tapAt(Offset(r.center.dx, r.bottom - 1));
      expect(calls, [1, 1]);
    });

    testWidgets('没设齐 A、B：左右两个点不动，颜色变淡，长按说明为什么', (tester) async {
      await tester.pumpWidget(host(cases['有网格，没设齐']!));
      final prev = find.widgetWithText(TextButton, '上一个八拍');
      final next = find.widgetWithText(TextButton, '下一个八拍');
      expect(tester.widget<TextButton>(prev).onPressed, isNull);
      expect(tester.widget<TextButton>(next).onPressed, isNull);
      await tester.tap(prev);
      await tester.tap(next);
      expect(calls, isEmpty);

      Color colorOf(String label) => tester
          .renderObject<RenderParagraph>(find.text(label))
          .text
          .style!
          .color!;
      final off = colorOf('上一个八拍');
      await tester.longPress(prev);
      await tester.pumpAndSettle();
      expect(find.text('先设好 A、B 才能换'), findsOneWidget);

      await tester.tap(find.text('练这个八拍'));
      expect(calls, ['here']);

      await tester.pumpWidget(host(cases['正好一个八拍']!));
      await tester.pumpAndSettle();
      final on = colorOf('上一个八拍');
      expect(off, isNot(on));
      expect(off.a, lessThan(on.a));
    });

    testWidgets('没有网格：只有上一段、下一段', (tester) async {
      await tester.pumpWidget(host(cases['没有网格，都有']!));
      expect(buttons, findsNWidgets(2));
      expect(find.text('上一段'), findsOneWidget);
      expect(find.text('下一段'), findsOneWidget);
      await tester.tap(find.text('上一段'));
      expect(calls, [-1]);
    });

    testWidgets('没有网格也没设齐：两个按钮都在，点不动', (tester) async {
      await tester.pumpWidget(host(cases['没有网格，没设齐']!));
      expect(buttons, findsNWidgets(2));
      await tester.tap(find.text('上一段'));
      await tester.tap(find.text('下一段'));
      expect(calls, isEmpty);
      await tester.longPress(find.text('下一段'));
      await tester.pumpAndSettle();
      expect(find.text('先设好 A、B 才能换'), findsOneWidget);
    });

    testWidgets('读屏软件能读到名字、说明和能不能点', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(host(cases['有网格，没设齐']!));
      expect(
        tester.getSemantics(find.text('练这个八拍')),
        isSemantics(
          label: '练这个八拍',
          tooltip: '把 A、B 设成现在这个八拍，马上开始练',
          isButton: true,
          hasEnabledState: true,
          isEnabled: true,
        ),
      );
      expect(
        tester.getSemantics(find.text('上一个八拍')),
        isSemantics(
          label: '上一个八拍',
          tooltip: '先设好 A、B 才能换',
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
        ),
      );
      handle.dispose();
    });
  });

  group('UT-10 播放键两侧的按钮', () {
    SideButton side(
      int direction,
      PracticePhase phase, {
      BeatGrid? g = grid,
      bool fullscreen = false,
    }) => sideButton(
      direction: direction,
      phase: phase,
      grid: g,
      fullscreen: fullscreen,
    );

    const moving = [
      PracticePhase.playing,
      PracticePhase.countdown,
      PracticePhase.resting,
    ];

    test('播放、倒计时、休息中是退、进一个八拍；停着时是逐帧，图标和 v0.3.0 一样', () {
      for (final p in PracticePhase.values) {
        final back = side(-1, p);
        final on = side(1, p);
        if (moving.contains(p)) {
          expect((back.tooltip, on.tooltip), ('退一个八拍', '进一个八拍'));
          expect((back.icon, on.icon), (Icons.fast_rewind, Icons.fast_forward));
          expect(
            (back.action, on.action),
            (SideAction.eight, SideAction.eight),
          );
        } else {
          expect((back.tooltip, on.tooltip), ('上一帧', '下一帧'));
          expect((back.icon, on.icon), (Icons.skip_previous, Icons.skip_next));
          expect(
            (back.action, on.action),
            (SideAction.frame, SideAction.frame),
          );
        }
      }
    });

    test('全屏：任何状态都是八拍', () {
      for (final p in PracticePhase.values) {
        expect(side(-1, p, fullscreen: true).tooltip, '退一个八拍');
        expect(side(1, p, fullscreen: true).action, SideAction.eight);
      }
    });

    test('没有网格写 3 秒，四拍网格写四拍', () {
      const p = PracticePhase.playing;
      expect(side(-1, p, g: null).tooltip, '退 3 秒');
      expect(side(1, p, g: null).tooltip, '进 3 秒');
      expect(side(-1, p, g: four).tooltip, '退一个四拍');
      expect(side(1, p, g: four).tooltip, '进一个四拍');
    });
  });
}
