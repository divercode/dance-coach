// FEAT-06 2.1 大字板：写什么、多大、放哪里、怎么画（测试文档 UT-01～UT-05，UT-09、UT-10 里组件自己的部分）。

import 'dart:io';

import 'package:dance_coach/practice_engine.dart';
import 'package:dance_coach/skin/skin.dart';
import 'package:dance_coach/ui/big_board.dart';
import 'package:dance_coach/ui/view_framing.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _landscape = Size(914, 411);
const _portrait = Size(411, 914);

/// 控件显示时顶栏、底栏大概占这么高。
const _bars = EdgeInsets.only(top: 58, bottom: 100);

const _drill = '第 2/4 步 · 第 1/3 遍';

/// 默认是循环练习、第 3 遍（共 10 遍）、原速。
BigBoardContent? _content({
  PracticePhase phase = PracticePhase.playing,
  int? beat,
  bool practiceMode = true,
  int loopIndex = 3,
  int repeat = 10,
  String? drill,
  double speed = 1.0,
  SkinId skin = SkinId.classic,
}) => bigBoardContent(
  phase: phase,
  beat: beat,
  practiceMode: practiceMode,
  loopIndex: loopIndex,
  loopLabel: Skin.of(skin).loopLabel(loopIndex, repeat),
  drillProgress: drill,
  speed: speed,
);

BigBoardLayout? _layout(
  Size viewport,
  double aspect, {
  bool large = false,
  EdgeInsets insets = EdgeInsets.zero,
  EdgeInsets safeArea = EdgeInsets.zero,
}) => bigBoardLayout(
  viewport: viewport,
  video: videoRectIn(viewport, aspect),
  large: large,
  insets: insets,
  safeArea: safeArea,
);

class _Signal extends ChangeNotifier {
  bool get watched => hasListeners;

  void fire() => notifyListeners();
}

/// 底板的矩形（数字加小字）。
Rect _boardRect(WidgetTester tester) =>
    tester.getRect(find.byWidgetPredicate((w) => w.runtimeType == Flex));

Future<void> _pump(
  WidgetTester tester, {
  Size size = _landscape,
  double aspect = 16 / 9,
  SkinId skin = SkinId.classic,
  bool large = false,
  EdgeInsets insets = EdgeInsets.zero,
  EdgeInsets safeArea = EdgeInsets.zero,
  double textScale = 1,
  Listenable? listenable,
  VoidCallback? onTapVideo,
  required ValueGetter<BigBoardContent?> content,
}) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size;
  addTearDown(tester.view.reset);
  final controller = SkinController()..value = Skin.of(skin);
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          padding: safeArea,
        ),
        child: child!,
      ),
      home: SkinScope(
        controller: controller,
        child: Material(
          child: Stack(
            fit: StackFit.expand,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onTapVideo,
              ),
              Positioned.fill(
                child: BigBoard(
                  listenable: listenable ?? _Signal(),
                  content: content,
                  videoAspect: aspect,
                  large: large,
                  insets: insets,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    // 测试自带的字体每个字都一样宽，看不出数字晃不晃，舞台、漫画皮肤用真的字体测。
    final font = File('assets/fonts/ZCOOLQingKeHuangYou-Regular.ttf');
    final loader = FontLoader(kFontHuangYou)
      ..addFont(Future.value(ByteData.sublistView(font.readAsBytesSync())));
    await loader.load();
  });

  group('写什么（UT-01）', () {
    test('有网格：大数字是拍号，小字是第几遍', () {
      for (final phase in [
        PracticePhase.idle,
        PracticePhase.playing,
        PracticePhase.paused,
        PracticePhase.finished,
      ]) {
        for (var beat = 1; beat <= 8; beat++) {
          final c = _content(phase: phase, beat: beat)!;
          expect(c.number, beat, reason: '$phase');
          expect(c.isOne, beat == 1);
          expect(c.notes, ['第 3 / 10 遍']);
        }
      }
    });

    test('倒计时、休息不显示，不管别的条件', () {
      for (final phase in [PracticePhase.countdown, PracticePhase.resting]) {
        for (final beat in [null, 1, 5]) {
          for (final drill in [null, _drill]) {
            expect(_content(phase: phase, beat: beat, drill: drill), isNull);
          }
        }
      }
    });

    test('遍数的文字跟皮肤走，不限次数时没有总数', () {
      List<String> notes(SkinId skin, int repeat) =>
          _content(beat: 5, skin: skin, repeat: repeat)!.notes;
      expect(notes(SkinId.classic, 0), ['第 3 遍']);
      expect(notes(SkinId.stage, 10), ['COMBO 3 / 10']);
      expect(notes(SkinId.stage, 0), ['COMBO ×3']);
      expect(notes(SkinId.manga, 10), ['第 3 / 10 遍！']);
      expect(notes(SkinId.candy, 0), ['♡ 第 3 遍']);
    });

    test('没在循环练习，或者一遍还没开始：不写遍数', () {
      expect(_content(beat: 5, practiceMode: false)!.notes, isEmpty);
      expect(_content(beat: 5, loopIndex: 0)!.notes, isEmpty);
    });

    test('分解练习显示分解进度，代替遍数', () {
      expect(_content(beat: 5, drill: _drill)!.notes, [_drill]);
      // 刚开始还没数遍数，也要看得到第几步。
      expect(_content(beat: 5, loopIndex: 0, drill: '第 1/4 步')!.notes, [
        '第 1/4 步',
      ]);
    });

    test('不是原速时加速度', () {
      expect(_content(beat: 5, speed: 0.8)!.notes, ['第 3 / 10 遍', '0.80×']);
      expect(_content(beat: 5, speed: 0.8, drill: _drill)!.notes, [
        _drill,
        '0.80×',
      ]);
      expect(_content(beat: 5, speed: 1.25, practiceMode: false)!.notes, [
        '1.25×',
      ]);
      // 渐进加速加出来的 0.9999… 也是原速，不写"1.00×"。
      expect(_content(beat: 5, speed: 0.7 + 0.1 * 3)!.notes, hasLength(1));
      expect(_content(beat: 5, speed: 0.99999)!.notes, hasLength(1));
    });

    test('没有网格：循环练习时大数字是遍数，小字不重复写', () {
      final c = _content(speed: 0.8)!;
      expect(c.number, 3);
      expect(c.notes, ['0.80×']);
      expect(_content(loopIndex: 12, repeat: 0)!.number, 12);
      // 第 1 遍不是第 1 拍，不换颜色。
      expect(_content(loopIndex: 1)!.isOne, isFalse);
    });

    test('没有网格的分解练习：小字只留第几步', () {
      final c = _content(loopIndex: 1, drill: _drill, speed: 0.8)!;
      expect(c.number, 1);
      expect(c.notes, ['第 2/4 步', '0.80×']);
    });

    test('没有网格也没在循环：不显示', () {
      expect(_content(practiceMode: false), isNull);
      expect(_content(loopIndex: 0), isNull);
      expect(_content(practiceMode: false, speed: 0.8), isNull);
    });

    test('给读屏的文字写全遍数，不念拍号', () {
      expect(_content(beat: 5, speed: 0.8)!.label, '第 3 / 10 遍，0.80×');
      expect(_content(speed: 0.8)!.label, '第 3 / 10 遍，0.80×');
      expect(_content(beat: 5, practiceMode: false)!.label, isEmpty);
    });

    test('内容一样就相等，界面靠它决定要不要重建', () {
      final c = _content(beat: 5, speed: 0.8);
      expect(c, _content(beat: 5, speed: 0.8));
      expect(c.hashCode, _content(beat: 5, speed: 0.8).hashCode);
      expect(c, isNot(_content(beat: 6, speed: 0.8)));
      expect(c, isNot(_content(beat: 5, speed: 0.9)));
      expect(c, isNot(_content(beat: 5, speed: 0.8, loopIndex: 4)));
    });
  });

  group('多大、放哪里（UT-02）', () {
    // (屏幕, 视频宽高比, 特大号, 控件显示) → 压在画面上吗、横排还是竖排。
    final cases = <(Size, double, bool, bool), (bool, Axis)>{
      for (final large in [false, true])
        for (final bars in [false, true]) ...{
          for (final aspect in [16 / 9, 4 / 3, 9 / 16])
            (_landscape, aspect, large, bars): (false, Axis.vertical),
          (_portrait, 16 / 9, large, bars): (false, Axis.horizontal),
          // 上方黑边 92 高：默认号正好放得下，特大号放不下；控件显示时黑边只剩一条。
          (_portrait, 9 / 16, large, bars): (large || bars, Axis.horizontal),
          (const Size(360, 640), 9 / 16, large, bars): (true, Axis.horizontal),
          (const Size(360, 640), 16 / 9, large, bars): (false, Axis.horizontal),
          (const Size(640, 360), 9 / 16, large, bars): (false, Axis.vertical),
        },
      (const Size(640, 360), 16 / 9, false, false): (true, Axis.vertical),
      (const Size(640, 360), 16 / 9, false, true): (true, Axis.vertical),
      (const Size(640, 360), 16 / 9, true, false): (true, Axis.vertical),
      // 中间只剩 200 高，竖着排不下。
      (const Size(640, 360), 16 / 9, true, true): (true, Axis.horizontal),
    };

    for (final MapEntry(key: (size, aspect, large, bars), value: expected)
        in cases.entries) {
      final name =
          '${size.width.toInt()}×${size.height.toInt()} 播 '
          '${aspect.toStringAsFixed(2)}${large ? ' 特大' : ''}${bars ? ' 控件显示' : ''}';
      test(name, () {
        final insets = bars ? _bars : EdgeInsets.zero;
        final l = _layout(size, aspect, large: large, insets: insets)!;
        expect((l.onVideo, l.axis), expected);
        // 字号只看短边，不受控件影响。
        final short = size.shortestSide;
        expect(l.numberSize, closeTo(short * (large ? 0.32 : 0.2), 1e-9));
        expect(l.noteSize, closeTo(l.numberSize * 0.3, 1e-9));
        final free = insets.deflateRect(Offset.zero & size);
        expect(free.expandToInclude(l.area), free, reason: '不和顶栏、底栏重叠');
        final video = videoRectIn(size, aspect);
        if (l.onVideo) {
          expect(l.alignment, Alignment.topLeft);
        } else {
          expect(l.area.overlaps(video), isFalse, reason: '整个在黑边里');
        }
      });
    }

    test('刘海和顶栏占同一边时取大的，不叠加', () {
      BigBoardLayout at(EdgeInsets safeArea, EdgeInsets insets) => _layout(
        const Size(360, 640),
        9 / 16,
        safeArea: safeArea,
        insets: insets,
      )!;
      final bar = at(EdgeInsets.zero, const EdgeInsets.only(top: 58));
      final both = at(
        const EdgeInsets.only(top: 30),
        const EdgeInsets.only(top: 58),
      );
      expect(both.area, bar.area);
      final notch = at(const EdgeInsets.only(top: 30), EdgeInsets.zero);
      expect(notch.area.top, bar.area.top - 28);
    });

    test('刘海把左侧黑边占得放不下了，就压在画面上并让开刘海', () {
      final l = _layout(
        _landscape,
        16 / 9,
        safeArea: const EdgeInsets.only(left: 45),
      )!;
      expect(l.onVideo, isTrue);
      expect(l.area.left, greaterThan(45));
    });

    test('小字最小 16', () {
      expect(_layout(const Size(320, 200), 16 / 9)!.noteSize, 16);
    });

    test('分屏小窗口：先缩数字，实在太小就不显示', () {
      final small = _layout(const Size(360, 260), 16 / 9, insets: _bars)!;
      expect(small.numberSize, inInclusiveRange(16, 52));
      expect(_layout(const Size(300, 190), 16 / 9, insets: _bars), isNull);
      expect(_layout(const Size(70, 60), 16 / 9), isNull);
      expect(_layout(Size.zero, 16 / 9), isNull);
    });
  });

  group('画出来', () {
    testWidgets('各种屏幕、画幅、皮肤、内容都不溢出，不碰顶栏底栏，要么在黑边里要么在画面左上角（UT-02、UT-09）', (
      tester,
    ) async {
      const sizes = [_landscape, _portrait, Size(360, 640), Size(640, 360)];
      var inBand = 0;
      for (final size in sizes) {
        for (final aspect in [16 / 9, 4 / 3, 9 / 16]) {
          for (final large in [false, true]) {
            for (final insets in [EdgeInsets.zero, _bars]) {
              for (final skin in [SkinId.classic, SkinId.stage]) {
                for (final content in [
                  _content(beat: 1, practiceMode: false),
                  _content(beat: 8, speed: 0.8, drill: _drill, skin: skin),
                  _content(beat: 4, loopIndex: 123, repeat: 200, skin: skin),
                  _content(loopIndex: 123, repeat: 0, speed: 0.8),
                ]) {
                  await _pump(
                    tester,
                    size: size,
                    aspect: aspect,
                    large: large,
                    insets: insets,
                    skin: skin,
                    content: () => content,
                  );
                  final reason = '$size $aspect 特大 $large $insets $skin $content';
                  expect(tester.takeException(), isNull, reason: reason);
                  final board = _boardRect(tester);
                  // 留一点浮点误差。
                  final free = insets
                      .deflateRect(Offset.zero & size)
                      .inflate(0.01);
                  expect(free.expandToInclude(board), free, reason: reason);
                  final video = videoRectIn(size, aspect).deflate(0.01);
                  if (board.overlaps(video)) {
                    // 压在画面上就得老实待在左上角，不能是从黑边里探出来半截。
                    final corner = board.topLeft - free.topLeft;
                    expect(corner.dx, closeTo(12, 0.1), reason: reason);
                    expect(corner.dy, closeTo(12, 0.1), reason: reason);
                  } else {
                    inBand++;
                  }
                  expect(find.text('${content!.number}'), findsOneWidget);
                }
              }
            }
          }
        }
      }
      // 该不该在黑边里前面算过了，这里防止全都跑到画面上去了还算过。
      expect(inBand, greaterThan(100));
    });

    testWidgets('横屏播 16:9：默认号整个在左侧黑边里，文字没被压小', (tester) async {
      for (final skin in SkinId.values) {
        await _pump(
          tester,
          skin: skin,
          content: () =>
              _content(beat: 5, speed: 0.8, drill: _drill, skin: skin),
        );
        final board = _boardRect(tester);
        final video = videoRectIn(_landscape, 16 / 9);
        expect(board.right, lessThanOrEqualTo(video.left), reason: '$skin');
        expect(board.center.dy, closeTo(_landscape.height / 2, 0.01));
        // 数字没被 FittedBox 缩过：画出来的高度就是字号（排版会取整）。
        expect(tester.getRect(find.text('5')).height, closeTo(82.2, 0.6));
        // 竖排：第几步、第几遍、速度各占一行，都在数字下面。
        for (final line in ['第 2/4 步', '第 1/3 遍', '0.80×']) {
          final rect = tester.getRect(find.text(line));
          expect(rect.top, greaterThan(tester.getRect(find.text('5')).bottom));
          expect(rect.height, greaterThanOrEqualTo(16));
        }
      }
    });

    testWidgets('竖屏播 9:16：小字在数字右边；控件显示时挪到顶栏下面', (tester) async {
      Future<Rect> show(EdgeInsets insets) async {
        await _pump(
          tester,
          size: _portrait,
          aspect: 9 / 16,
          insets: insets,
          content: () => _content(beat: 5),
        );
        expect(
          tester.getRect(find.text('第 3 / 10 遍')).left,
          greaterThan(tester.getRect(find.text('5')).right),
        );
        return _boardRect(tester);
      }

      final hidden = await show(EdgeInsets.zero);
      expect(
        hidden.bottom,
        lessThanOrEqualTo(videoRectIn(_portrait, 9 / 16).top),
      );
      final shown = await show(_bars);
      expect(shown.top, greaterThan(_bars.top));
      expect(shown.size, hidden.size);
    });

    testWidgets('不传安全区时用系统的', (tester) async {
      await _pump(
        tester,
        size: const Size(640, 360),
        safeArea: const EdgeInsets.only(left: 40, top: 24),
        content: () => _content(beat: 5),
      );
      final board = _boardRect(tester);
      expect(board.left, greaterThan(40));
      expect(board.top, greaterThan(24));
    });

    testWidgets('数字 1～8 切换，小字和底板不动（UT-03）', (tester) async {
      for (final size in [_landscape, _portrait]) {
        for (final skin in [SkinId.classic, SkinId.stage]) {
          final beat = ValueNotifier(1);
          await _pump(
            tester,
            size: size,
            skin: skin,
            listenable: beat,
            content: () => _content(beat: beat.value, speed: 0.8, skin: skin),
          );
          final note = find.text(Skin.of(skin).loopLabel(3, 10));
          final noteRect = tester.getRect(note);
          final board = _boardRect(tester);
          final center = tester.getCenter(find.text('1'));
          final widths = <double>{};
          for (var i = 1; i <= 8; i++) {
            beat.value = i;
            await tester.pump();
            final reason = '$size $skin 第 $i 拍';
            expect(tester.getRect(note), noteRect, reason: reason);
            expect(_boardRect(tester), board, reason: reason);
            final digit = tester.getRect(find.text('$i'));
            expect(digit.center.dx, closeTo(center.dx, 0.01), reason: reason);
            widths.add(digit.width);
          }
          // 确认测到了不等宽的字体，不然这个用例等于没测。
          if (skin == SkinId.stage) {
            expect(widths.length, greaterThan(1));
          }
        }
      }
    });

    testWidgets('系统字体放大 1.3、2.0 倍：大小不变，不溢出（UT-04）', (tester) async {
      for (final size in [_landscape, _portrait, const Size(360, 640)]) {
        for (final large in [false, true]) {
          List<Rect>? first;
          for (final scale in [1.0, 1.3, 2.0]) {
            await _pump(
              tester,
              size: size,
              aspect: 9 / 16,
              large: large,
              textScale: scale,
              content: () => _content(beat: 8, speed: 0.8),
            );
            expect(tester.takeException(), isNull);
            final rects = [
              _boardRect(tester),
              for (final text in ['8', '第 3 / 10 遍', '0.80×'])
                tester.getRect(find.text(text)),
            ];
            first ??= rects;
            expect(rects, first, reason: '$size 特大 $large ×$scale');
          }
        }
      }
    });

    testWidgets('点在大字板上等于点画面（UT-05）', (tester) async {
      var taps = 0;
      await _pump(
        tester,
        size: const Size(640, 360),
        onTapVideo: () => taps++,
        content: () => _content(beat: 5),
      );
      await tester.tapAt(tester.getCenter(find.text('5')));
      await tester.tapAt(tester.getCenter(find.text('第 3 / 10 遍')));
      await tester.tapAt(_boardRect(tester).topLeft + const Offset(3, 3));
      expect(taps, 3);
    });

    testWidgets('第 1 拍换成和拍号徽章一样的颜色', (tester) async {
      final beat = ValueNotifier(1);
      for (final skin in SkinId.values) {
        beat.value = 1;
        await _pump(
          tester,
          skin: skin,
          listenable: beat,
          content: () => _content(beat: beat.value),
        );
        Color? background(String text) {
          final box = tester.widget<Container>(
            find
                .ancestor(
                  of: find.text(text),
                  matching: find.byType(Container),
                )
                .first,
          );
          return (box.decoration! as BoxDecoration).color;
        }

        expect(background('1'), Skin.of(skin).colorB);
        expect(tester.widget<Text>(find.text('1')).style!.color, Colors.black);
        beat.value = 2;
        await tester.pump();
        expect(background('2'), isNull);
        expect(tester.widget<Text>(find.text('2')).style!.color, Colors.white);
      }
    });

    testWidgets('读屏念遍数和速度，不念拍号', (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(tester, content: () => _content(beat: 5, speed: 0.8));
      expect(find.bySemanticsLabel('第 3 / 10 遍，0.80×'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('5')), findsNothing);
      handle.dispose();
    });
  });

  group('只在内容变了才重建（UT-10）', () {
    testWidgets('播放位置每帧都在变，拍号没变就不重建；父级一次都不重建', (tester) async {
      final position = ValueNotifier(0);
      var asked = 0;
      await _pump(
        tester,
        listenable: position,
        content: () {
          asked++;
          return _content(beat: position.value ~/ 30 % 8 + 1);
        },
      );
      asked = 0;
      final rebuilt = <Type, int>{};
      debugOnRebuildDirtyWidget = (e, _) => rebuilt.update(
        e.widget.runtimeType,
        (n) => n + 1,
        ifAbsent: () => 1,
      );
      try {
        // 60 帧走过 30，正好换了 2 次拍。
        for (var i = 1; i <= 60; i++) {
          position.value = i;
          await tester.pump(const Duration(milliseconds: 16));
        }
      } finally {
        debugOnRebuildDirtyWidget = null;
      }
      expect(asked, 60);
      expect(rebuilt[BigBoard], 2);
      expect(rebuilt.keys, isNot(contains(MaterialApp)));
      expect(rebuilt.keys, isNot(contains(Material)));
      expect(find.text('3'), findsOneWidget);
    });

    testWidgets('倒计时开始就收起，数完又出来', (tester) async {
      var phase = PracticePhase.playing;
      final engine = _Signal();
      await _pump(
        tester,
        listenable: engine,
        content: () => _content(phase: phase, beat: 5),
      );
      expect(find.text('5'), findsOneWidget);
      phase = PracticePhase.countdown;
      engine.fire();
      await tester.pump();
      expect(find.byType(Text), findsNothing);
      phase = PracticePhase.playing;
      engine.fire();
      await tester.pump();
      expect(find.text('5'), findsOneWidget);
    });

    testWidgets('换了监听对象、页面关掉以后，不再听旧的', (tester) async {
      final a = _Signal();
      final b = _Signal();
      var beat = 5;
      BigBoardContent? content() => _content(beat: beat);
      await _pump(tester, listenable: a, content: content);
      expect(a.watched, isTrue);
      await _pump(tester, listenable: b, content: content);
      expect((a.watched, b.watched), (false, true));
      beat = 6;
      b.fire();
      await tester.pump();
      expect(find.text('6'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      expect(b.watched, isFalse);
    });
  });
}
