// FEAT-06 2.1 大字板：写什么、多大、放哪里、怎么画（测试文档 UT-01～UT-05，UT-09、UT-10 里组件自己的部分）。

import 'dart:io';

import 'package:dance_coach/practice_engine.dart';
import 'package:dance_coach/skin/skin.dart';
import 'package:dance_coach/ui/big_board.dart';
import 'package:dance_coach/ui/view_framing.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _landscape = Size(914, 411);
const _portrait = Size(411, 914);

/// 测试用的手机横着拿：1280×2772 像素、520dpi，挖孔那一侧的安全区 152 像素。
/// 播 16:9 时左右黑边各 76 宽，扣掉挖孔只剩 29。
const _phone = Size(853, 394);
const _holeLeft = EdgeInsets.only(left: 47);
const _holeRight = EdgeInsets.only(right: 47);

/// 各皮肤最宽的数字有几个字号宽，从字体文件里量的。舞台、漫画是黄油体；糖果是 Roboto 900。
/// 经典用系统字体，各家手机不一样：Roboto 是 0.58，按宽的 0.75 算。
const _digitWidths = {
  SkinId.classic: 0.75,
  SkinId.stage: 0.509,
  SkinId.manga: 0.509,
  SkinId.candy: 0.579,
};

/// 控件显示时顶栏、底栏大概占这么高。
const _bars = EdgeInsets.only(top: 58, bottom: 100);

/// 播放页上实际量出来的高度，底栏的按钮排成一行时。
const _realBars = EdgeInsets.only(top: 86, bottom: 138);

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
  double digitWidth = 0.6,
  int digits = 1,
  int noteRows = 3,
}) => bigBoardLayout(
  viewport: viewport,
  video: videoRectIn(viewport, aspect),
  large: large,
  insets: insets,
  safeArea: safeArea,
  digitWidth: digitWidth,
  digits: digits,
  noteRows: noteRows,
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
  bool settle = true,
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
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale), padding: safeArea),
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
  if (settle) await tester.pumpAndSettle();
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

    test('刘海把左侧黑边占得放不下了就用右侧；两侧都占了才压在画面上，并让开刘海', () {
      final one = _layout(
        _landscape,
        16 / 9,
        safeArea: const EdgeInsets.only(left: 45),
      )!;
      expect((one.spot, one.axis), (BigBoardSpot.right, Axis.vertical));
      final both = _layout(
        _landscape,
        16 / 9,
        safeArea: const EdgeInsets.symmetric(horizontal: 45),
      )!;
      expect(both.onVideo, isTrue);
      expect(both.area.left, greaterThan(45));
    });

    test('测试用的手机横着播 16:9：四套皮肤的默认号都放在没有挖孔的那侧黑边里', () {
      final video = videoRectIn(_phone, 16 / 9);
      final leftBand = Rect.fromLTRB(0, 0, video.left, 394);
      final rightBand = Rect.fromLTRB(video.right, 0, 853, 394);
      for (final MapEntry(key: skin, value: digitWidth)
          in _digitWidths.entries) {
        for (final (safeArea, spot, band) in [
          (_holeLeft, BigBoardSpot.right, rightBand),
          // 转到另一个横屏方向，挖孔在右。
          (_holeRight, BigBoardSpot.left, leftBand),
          (EdgeInsets.zero, BigBoardSpot.left, leftBand),
        ]) {
          final l = _layout(
            _phone,
            16 / 9,
            safeArea: safeArea,
            digitWidth: digitWidth,
          )!;
          final reason = '$skin $safeArea';
          expect((l.spot, l.axis), (spot, Axis.vertical), reason: reason);
          expect(l.alignment, Alignment.center, reason: reason);
          expect(l.area, band, reason: reason);
          expect(l.numberSize, closeTo(78.8, 1e-9), reason: reason);
          expect(
            l.numberSize * digitWidth,
            lessThan(band.width),
            reason: reason,
          );
        }
        final both = _layout(
          _phone,
          16 / 9,
          safeArea: const EdgeInsets.symmetric(horizontal: 47),
          digitWidth: digitWidth,
        )!;
        expect(both.spot, BigBoardSpot.onVideo, reason: '$skin 两侧都有挖孔');
        expect(both.area.left, 47 + 12);
        expect(both.numberSize, closeTo(78.8, 1e-9));
      }
    });

    test('19.5:9 或更长的屏幕播 16:9：默认号总在黑边里，控件显示时待在同一侧（AC-2）', () {
      for (final ratio in [19.5 / 9, 20 / 9, 21 / 9]) {
        for (final short in [360.0, 394.0, 411.0, 432.0]) {
          for (final safeArea in [EdgeInsets.zero, _holeLeft, _holeRight]) {
            for (final digitWidth in _digitWidths.values) {
              BigBoardSpot at(EdgeInsets insets) => _layout(
                Size(short * ratio, short),
                16 / 9,
                safeArea: safeArea,
                insets: insets,
                digitWidth: digitWidth,
              )!.spot;
              final reason = '$ratio × $short $safeArea 数字宽 $digitWidth';
              final hidden = at(EdgeInsets.zero);
              expect(
                hidden,
                isIn([
                  BigBoardSpot.left,
                  if (safeArea == _holeLeft) BigBoardSpot.right,
                ]),
                reason: reason,
              );
              expect(at(_realBars), hidden, reason: reason);
            }
          }
        }
      }
    });

    test('测试用的手机上的特大号：四套皮肤都在黑边里，差一点就缩到刚好放得下', () {
      // 126 号的数字：黄油体窄，连留空 72 宽，76 的黑边原样放得下；Roboto 要 81，缩到 118 号。
      // 经典皮肤在用 Roboto 当系统字体的手机上和糖果一样宽。
      final roboto = _digitWidths[SkinId.candy]!;
      final expected = {
        SkinId.classic: (roboto, 117.93),
        SkinId.stage: (_digitWidths[SkinId.stage]!, 126.08),
        SkinId.manga: (_digitWidths[SkinId.manga]!, 126.08),
        SkinId.candy: (roboto, 117.93),
      };
      final video = videoRectIn(_phone, 16 / 9);
      for (final MapEntry(key: skin, value: (digitWidth, size))
          in expected.entries) {
        for (final (safeArea, band) in [
          (_holeLeft, BigBoardSpot.right),
          (_holeRight, BigBoardSpot.left),
          (EdgeInsets.zero, BigBoardSpot.left),
        ]) {
          BigBoardLayout at(EdgeInsets insets) => _layout(
            _phone,
            16 / 9,
            large: true,
            safeArea: safeArea,
            insets: insets,
            digitWidth: digitWidth,
          )!;
          final reason = '$skin $safeArea';
          final l = at(EdgeInsets.zero);
          expect((l.spot, l.axis), (band, Axis.vertical), reason: reason);
          expect(l.numberSize, closeTo(size, 0.01), reason: reason);
          expect(l.numberSize, greaterThan(394 * 0.27), reason: reason);
          expect(l.area.overlaps(video), isFalse, reason: reason);
          expect(
            l.numberSize * digitWidth + 8,
            lessThanOrEqualTo(l.area.width + 1e-9),
            reason: '$reason 数字加留空不比黑边宽',
          );
          expect(at(_realBars).spot, band, reason: '$reason 控件显示');
        }
      }
    });

    test('特大号缩到 0.85 倍刚好放得下就进黑边，再窄一点就按原来的大小压在画面上', () {
      const full = 394 * 0.32;
      const digitWidth = 0.579;
      BigBoardLayout at(double left, double right) => _layout(
        _phone,
        16 / 9,
        large: true,
        safeArea: EdgeInsets.only(left: left, right: right),
        digitWidth: digitWidth,
      )!;
      // 黑边 76.28 宽，缩到 0.85 倍连留空要 70.05，还能被占掉 6.23。
      final spare =
          videoRectIn(_phone, 16 / 9).left - (full * 0.85 * digitWidth + 8);
      final left = at(spare - 0.01, 0);
      expect(left.spot, BigBoardSpot.left, reason: '两侧都要缩时先左侧');
      expect(left.numberSize, closeTo(full * 0.85, 0.05));
      expect(at(spare + 0.01, 0).spot, BigBoardSpot.right);
      final right = at(47, spare - 0.01);
      expect(right.spot, BigBoardSpot.right);
      expect(right.numberSize, closeTo(full * 0.85, 0.05));
      final onVideo = at(47, spare + 0.01);
      expect(onVideo.spot, BigBoardSpot.onVideo);
      expect(onVideo.numberSize, closeTo(full, 1e-9));

      // 系统字体的数字特别宽（0.75）时要缩到 0.72 倍，仍压在画面上。
      final wide = _layout(
        _phone,
        16 / 9,
        large: true,
        safeArea: _holeLeft,
        digitWidth: _digitWidths[SkinId.classic]!,
      )!;
      expect(wide.spot, BigBoardSpot.onVideo);
      expect(wide.numberSize, closeTo(full, 1e-9));
    });

    test('左侧要缩一点、右侧能原样放下的特大号，仍先用左侧', () {
      BigBoardLayout at(double left) => _layout(
        _phone,
        16 / 9,
        large: true,
        safeArea: EdgeInsets.only(left: left),
        digitWidth: _digitWidths[SkinId.stage]!,
      )!;
      // 黄油体连留空要 72.2 宽，左侧扣掉 6 剩 70.3，缩到 0.97 倍；扣掉 14 要缩到 0.85 倍以下。
      expect(at(6).spot, BigBoardSpot.left);
      expect(at(6).numberSize, closeTo(122.4, 0.1));
      expect(at(14).spot, BigBoardSpot.right);
      expect(at(14).numberSize, closeTo(394 * 0.32, 1e-9));
    });

    test('黑边一点点变窄：只会从左侧换到右侧、再换到画面上，不来回换', () {
      // 差一点点时最容易来回换：挖孔、圆角只占左侧几个 dp，两侧一个要缩、一个不用缩。
      const insets = [0.0, 3.0, 5.0, 8.0, 11.0, 24.0, 47.0];
      final seen = <BigBoardSpot>{};
      for (final size in [_phone, _landscape, const Size(1280, 800)]) {
        for (final digitWidth in _digitWidths.values.toSet()) {
          for (final (large, digits) in [(false, 1), (true, 1), (false, 2)]) {
            void check(
              String what,
              Iterable<double> values,
              (double, EdgeInsets) Function(double) at,
            ) {
              var last = BigBoardSpot.left;
              for (final value in values) {
                final (aspect, safeArea) = at(value);
                final spot = _layout(
                  size,
                  aspect,
                  large: large,
                  safeArea: safeArea,
                  digitWidth: digitWidth,
                  digits: digits,
                )!.spot;
                if (spot == last) continue;
                expect(
                  spot == BigBoardSpot.onVideo ||
                      (last == BigBoardSpot.left && spot == BigBoardSpot.right),
                  isTrue,
                  reason:
                      '$size 数字宽 $digitWidth 共 $digits 位 特大 $large $what '
                      '到 $value 时从 $last 换到 $spot',
                );
                seen.add(last = spot);
              }
            }

            final aspects = [
              for (var a = 1.0; a < size.aspectRatio; a += 0.001) a,
            ];
            final widths = [for (var w = 0.0; w <= 60; w += 0.1) w];
            for (final other in insets) {
              check(
                '左边占掉 $other，宽高比',
                aspects,
                (a) => (a, EdgeInsets.only(left: other)),
              );
              check(
                '右边占掉 $other，宽高比',
                aspects,
                (a) => (a, EdgeInsets.only(right: other)),
              );
              for (final aspect in [1.3, 1.5, 1.7, 16 / 9]) {
                if (aspect > size.aspectRatio) continue;
                check(
                  '宽高比 $aspect，右边占掉 $other，左边占掉',
                  widths,
                  (w) => (aspect, EdgeInsets.only(left: w, right: other)),
                );
                check(
                  '宽高比 $aspect，左边占掉 $other，右边占掉',
                  widths,
                  (w) => (aspect, EdgeInsets.only(left: other, right: w)),
                );
              }
            }
          }
        }
      }
      expect(seen, {BigBoardSpot.right, BigBoardSpot.onVideo});
    });

    test('默认号不为了放进黑边缩小', () {
      // 连留空要 53.6 宽，右侧剩 50.3，缩到 0.93 倍就放得下。
      final l = _layout(
        _phone,
        16 / 9,
        safeArea: const EdgeInsets.only(left: 47, right: 26),
        digitWidth: 0.579,
      )!;
      expect(l.spot, BigBoardSpot.onVideo);
      expect(l.numberSize, closeTo(78.8, 1e-9));
    });

    test('写遍数到了两位数：按两位的宽度选地方，缩到 0.85 倍以下才放得下就原样压在画面上', () {
      const roboto = 0.579;
      const huangYou = 0.509;
      // (屏幕, 安全区, 数字宽, 特大号) → 放哪里、几号字。
      final cases = {
        // 两位连留空要 99 宽，黑边 76，缩到 0.75 倍才放得下。
        (_phone, _holeLeft, roboto, false): (BigBoardSpot.onVideo, 78.8),
        // 黄油体窄，缩到 0.851 倍正好放得下。
        (_phone, _holeLeft, huangYou, false): (BigBoardSpot.right, 67.07),
        (_phone, _holeRight, huangYou, false): (BigBoardSpot.left, 67.07),
        // 黑边 91.7，缩到 0.88 倍。
        (_landscape, EdgeInsets.zero, roboto, false): (
          BigBoardSpot.left,
          72.25,
        ),
        // 特大号两位都放不进去，按原来的大小，不能和没开一样大。
        for (final width in [roboto, huangYou]) ...{
          (_phone, _holeLeft, width, true): (BigBoardSpot.onVideo, 126.08),
          (_landscape, EdgeInsets.zero, width, true): (
            BigBoardSpot.onVideo,
            131.52,
          ),
        },
        // 竖屏的黑边在上面，宽度足够。
        (_portrait, EdgeInsets.zero, roboto, false): (BigBoardSpot.top, 82.2),
        (_portrait, EdgeInsets.zero, roboto, true): (BigBoardSpot.top, 131.52),
      };
      for (final MapEntry(key: (size, safeArea, width, large), value: expected)
          in cases.entries) {
        BigBoardLayout at(int digits) => _layout(
          size,
          16 / 9,
          large: large,
          safeArea: safeArea,
          digitWidth: width,
          digits: digits,
          noteRows: 0,
        )!;
        final reason = '$size 数字宽 $width 特大 $large';
        final l = at(2);
        expect(l.spot, expected.$1, reason: reason);
        expect(l.numberSize, closeTo(expected.$2, 0.01), reason: reason);
        expect(
          l.numberSize,
          greaterThanOrEqualTo(at(1).numberSize * 0.85),
          reason: '$reason 和一位数比',
        );
        expect(
          l.numberSize * width * 2 + 8,
          lessThanOrEqualTo(l.area.width + 1e-9),
          reason: '$reason 两位数加留空放得下',
        );
      }
    });

    test('特大号按宽度缩过以后高度又不够：从缩过的大小算，再缩掉一半以上才换到画面上', () {
      BigBoardLayout at(double height) => _layout(
        _phone,
        16 / 9,
        large: true,
        safeArea: _holeLeft,
        insets: EdgeInsets.only(bottom: 394 - height),
        digitWidth: 0.579,
      )!;
      // 三行小字 68，数字上下留 8，剩下的给数字：按宽度定的是 117.9，一半 59。
      expect(at(200).spot, BigBoardSpot.right);
      expect(at(200).numberSize, closeTo(117.93, 0.01));
      expect(at(136).spot, BigBoardSpot.right);
      expect(at(136).numberSize, closeTo(60, 1e-9));
      expect(at(134).spot, BigBoardSpot.onVideo);
    });

    test('右侧同样让开右边的安全区和控件；黑边太窄时哪边都不用', () {
      // 默认的数字连留空 55.3 宽，右侧黑边 76.3。
      for (final (right, spot) in [
        (20.0, BigBoardSpot.right),
        (22.0, BigBoardSpot.onVideo),
      ]) {
        for (final l in [
          _layout(
            _phone,
            16 / 9,
            safeArea: EdgeInsets.only(left: 47, right: right),
          )!,
          _layout(
            _phone,
            16 / 9,
            safeArea: _holeLeft,
            insets: EdgeInsets.only(right: right),
          )!,
        ]) {
          expect(l.spot, spot, reason: '右边占掉 $right');
          expect(l.area.right, lessThanOrEqualTo(853 - right));
        }
      }
      // 18:9 的屏幕播 16:9，两侧各 44，没有挖孔也放不下。
      for (final safeArea in [EdgeInsets.zero, _holeLeft, _holeRight]) {
        final l = _layout(const Size(788, 394), 16 / 9, safeArea: safeArea)!;
        expect(l.spot, BigBoardSpot.onVideo, reason: '$safeArea');
      }
    });

    test('控件显示、隐藏时待在同一侧，高度再怎么不够也不会左右来回跳', () {
      const bands = {BigBoardSpot.left, BigBoardSpot.right};
      final gaveUp = <BigBoardSpot>{};
      for (final size in [_phone, _landscape, const Size(800, 360)]) {
        for (final aspect in [16 / 9, 4 / 3, 9 / 16]) {
          for (final safeArea in [EdgeInsets.zero, _holeLeft, _holeRight]) {
            for (final digitWidth in {..._digitWidths.values, 0.6}) {
              for (final large in [false, true]) {
                for (var noteRows = 0; noteRows <= 3; noteRows++) {
                  BigBoardSpot? at(EdgeInsets insets) => _layout(
                    size,
                    aspect,
                    large: large,
                    safeArea: safeArea,
                    insets: insets,
                    digitWidth: digitWidth,
                    noteRows: noteRows,
                  )?.spot;
                  final reason =
                      '$size $aspect $safeArea 数字宽 $digitWidth '
                      '特大 $large 小字 $noteRows 行';
                  final hidden = at(EdgeInsets.zero)!;
                  expect(at(_bars), hidden, reason: reason);
                  expect(at(_realBars), hidden, reason: reason);
                  // 控件占的高度从 0 加到占满：要么待在原来那一侧，要么到画面上，
                  // 到了画面上就不再回黑边。
                  var leftBand = false;
                  for (var used = 0.0; used <= size.height; used += 4) {
                    final spot = at(EdgeInsets.only(bottom: used));
                    if (bands.contains(spot)) {
                      expect(spot, hidden, reason: '$reason 占掉 $used');
                      expect(leftBand, isFalse, reason: '$reason 占掉 $used');
                    } else {
                      leftBand = true;
                      if (bands.contains(hidden)) gaveUp.add(hidden);
                    }
                  }
                }
              }
            }
          }
        }
      }
      // 确认两侧都试到了高度不够、离开黑边的情况，不然上面等于没测。
      expect(gaveUp, bands);
    });

    test('右侧高度不够也只缩小数字，要缩掉一半以上才换到画面上', () {
      BigBoardLayout at(double height) => _layout(
        _phone,
        16 / 9,
        safeArea: _holeLeft,
        insets: EdgeInsets.only(bottom: 394 - height),
      )!;
      // 三行小字 68，数字上下留 8，剩下的给数字：原来的大小 78.8，一半 39.4。
      expect(at(155).spot, BigBoardSpot.right);
      expect(at(155).numberSize, closeTo(78.8, 1e-9));
      expect(at(116).spot, BigBoardSpot.right);
      expect(at(116).numberSize, closeTo(40, 1e-9));
      expect(at(115).spot, BigBoardSpot.onVideo);
    });

    test('左右没有挖孔时一直不用右侧，和原来一样', () {
      for (final size in const [
        _phone,
        _landscape,
        _portrait,
        Size(360, 640),
        Size(640, 360),
        Size(720, 748),
        Size(673, 841),
        Size(841, 673),
      ]) {
        for (final aspect in [2.35, 16 / 9, 4 / 3, 1.0, 9 / 16]) {
          for (final large in [false, true]) {
            for (final insets in [EdgeInsets.zero, _bars, _realBars]) {
              for (final top in [0.0, 47.0]) {
                final l = _layout(
                  size,
                  aspect,
                  large: large,
                  insets: insets,
                  safeArea: EdgeInsets.only(top: top),
                )!;
                expect(
                  l.spot,
                  isNot(BigBoardSpot.right),
                  reason: '$size $aspect 特大 $large $insets 上安全区 $top',
                );
              }
            }
          }
        }
      }
    });

    test('控件显示时仍在左侧黑边里竖着排，高度不够就缩小数字，不跳到画面上', () {
      for (final (size, aspect, large) in [
        (_landscape, 16 / 9, true),
        (const Size(800, 360), 16 / 9, false),
        (const Size(800, 360), 16 / 9, true),
        (const Size(800, 360), 4 / 3, false),
        (const Size(800, 360), 4 / 3, true),
        (const Size(640, 360), 4 / 3, false),
        (const Size(640, 360), 4 / 3, true),
        (const Size(640, 360), 9 / 16, true),
      ]) {
        final reason = '$size $aspect 特大 $large';
        final hidden = _layout(size, aspect, large: large)!;
        final shown = _layout(size, aspect, large: large, insets: _realBars)!;
        for (final l in [hidden, shown]) {
          expect((l.onVideo, l.axis), (false, Axis.vertical), reason: reason);
        }
        expect(
          shown.numberSize,
          inInclusiveRange(hidden.numberSize / 2, hidden.numberSize),
          reason: reason,
        );
      }
      // 只写第几遍时，这几种放得下原来的大小。
      for (final (size, large) in [
        (_landscape, true),
        (const Size(800, 360), false),
        (const Size(640, 360), false),
      ]) {
        BigBoardLayout at(EdgeInsets insets) =>
            _layout(size, 4 / 3, large: large, insets: insets, noteRows: 1)!;
        expect(
          at(_realBars).numberSize,
          at(EdgeInsets.zero).numberSize,
          reason: '$size 特大 $large',
        );
      }
    });

    test('折叠屏展开后接近方形，黑边在哪边就用哪边', () {
      // 竖着拿播竖视频，黑边在左右。
      for (final size in const [Size(720, 748), Size(673, 841)]) {
        final l = _layout(size, 9 / 16)!;
        expect((l.onVideo, l.axis), (false, Axis.vertical), reason: '$size');
        expect(l.area.right, videoRectIn(size, 9 / 16).left);
      }
      // 横着拿播宽银幕，黑边在上下。
      const wide = Size(841, 673);
      final l = _layout(wide, 2.35)!;
      expect((l.onVideo, l.axis), (false, Axis.horizontal));
      expect(l.area.bottom, videoRectIn(wide, 2.35).top);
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
                  final reason =
                      '$size $aspect 特大 $large $insets $skin $content';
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

    testWidgets('挖孔在左时整个在右侧黑边里，挖孔在右时在左侧，文字没被压小', (tester) async {
      final video = videoRectIn(_phone, 16 / 9);
      for (final skin in [SkinId.stage, SkinId.manga]) {
        for (final large in [false, true]) {
          for (final insets in [EdgeInsets.zero, _realBars]) {
            for (final safeArea in [_holeLeft, _holeRight]) {
              await _pump(
                tester,
                size: _phone,
                skin: skin,
                large: large,
                insets: insets,
                safeArea: safeArea,
                content: () => _content(beat: 5, skin: skin),
              );
              final reason = '$skin 特大 $large $insets $safeArea';
              expect(tester.takeException(), isNull, reason: reason);
              final board = _boardRect(tester);
              final free = insets.deflateRect(Offset.zero & _phone);
              final band = safeArea == _holeLeft
                  ? Rect.fromLTRB(video.right, free.top, 853, free.bottom)
                  : Rect.fromLTRB(0, free.top, video.left, free.bottom);
              expect(band.expandToInclude(board), band, reason: reason);
              expect(
                board.center,
                within(distance: 0.01, from: band.center),
                reason: reason,
              );
              expect(
                tester.getRect(find.text('5')).height,
                closeTo(394 * (large ? 0.32 : 0.2), 0.6),
                reason: reason,
              );
            }
          }
        }
      }
    });

    testWidgets('右侧黑边里分解练习的两行小字写法一致，写得完整，不出黑边', (tester) async {
      final video = videoRectIn(_phone, 16 / 9);
      final forms = <String>{};
      for (final skin in [SkinId.stage, SkinId.manga]) {
        for (final large in [false, true]) {
          for (final insets in [EdgeInsets.zero, _realBars]) {
            for (var step = 1; step <= 4; step++) {
              for (var loop = 1; loop <= 3; loop++) {
                await _pump(
                  tester,
                  size: _phone,
                  skin: skin,
                  large: large,
                  insets: insets,
                  safeArea: _holeLeft,
                  content: () => _content(
                    beat: 5,
                    drill: '第 $step/4 步 · 第 $loop/3 遍',
                    speed: 0.75,
                    skin: skin,
                  ),
                );
                final reason = '$skin 特大 $large $insets 第 $step 步第 $loop 遍';
                expect(tester.takeException(), isNull, reason: reason);
                final band = Rect.fromLTRB(
                  video.right,
                  insets.top,
                  853,
                  394 - insets.bottom,
                ).inflate(0.01);
                final notes = [
                  for (final e in find.byType(RichText).evaluate().skip(1))
                    if (e.renderObject case final RenderParagraph p)
                      () {
                        final rect = MatrixUtils.transformRect(
                          p.getTransformTo(null),
                          Offset.zero & p.size,
                        );
                        expect(
                          band.expandToInclude(rect),
                          band,
                          reason: reason,
                        );
                        return p.text.toPlainText(
                          includeSemanticsLabels: false,
                        );
                      }(),
                ];
                expect(notes, hasLength(3), reason: reason);
                expect(notes[0], contains('$step/4'), reason: reason);
                expect(notes[1], contains('$loop/3'), reason: reason);
                expect(notes[2], '0.75×', reason: reason);
                // 黄油体的 1 很窄，各行自己决定写多短的话，会写成"2/4步""第1/3遍"。
                String form(String s) =>
                    s.replaceAll(RegExp(r'\d'), '0').replaceAll('步', '遍');
                expect(
                  form(notes[0]),
                  form(notes[1]),
                  reason: '$reason $notes',
                );
                forms.add(form(notes[0]));
              }
            }
          }
        }
      }
      // 确认长短写法都遇到了。
      expect(forms.length, greaterThan(1));
    });

    testWidgets('特大号比黑边宽一点：缩小后整个在黑边里，不溢出', (tester) async {
      final video = videoRectIn(_phone, 16 / 9);
      for (final skin in [SkinId.stage, SkinId.manga]) {
        for (final insets in [EdgeInsets.zero, _realBars]) {
          for (final content in [
            _content(beat: 1, skin: skin),
            _content(beat: 5, speed: 0.75, drill: _drill, skin: skin),
          ]) {
            await _pump(
              tester,
              size: _phone,
              skin: skin,
              large: true,
              insets: insets,
              // 右侧剩 68.3 宽，黄油体的特大号连留空要 72.2。
              safeArea: const EdgeInsets.only(left: 47, right: 8),
              content: () => content,
            );
            final reason = '$skin $insets $content';
            expect(tester.takeException(), isNull, reason: reason);
            final band = Rect.fromLTRB(
              video.right,
              insets.top,
              853 - 8,
              394 - insets.bottom,
            ).inflate(0.01);
            final board = _boardRect(tester);
            expect(band.expandToInclude(board), band, reason: reason);
            // 控件显示、又有三行小字时高度也不够，数字再小一点。
            final tight = insets == _realBars && content!.notes.length > 1;
            expect(
              tester.getRect(find.text('${content!.number}')).height,
              tight ? closeTo(94, 0.6) : closeTo(118.4, 0.6),
              reason: reason,
            );
          }
        }
      }
    });

    testWidgets('特大号比两侧黑边都宽得多：按原来的大小在画面左上角，不出屏', (tester) async {
      // 测试自带的字体数字很宽，正好用来试放不下的情形。
      for (final skin in [SkinId.classic, SkinId.candy]) {
        for (final insets in [EdgeInsets.zero, _realBars]) {
          for (final content in [
            _content(beat: 5, skin: skin),
            _content(beat: 5, speed: 0.8, drill: _drill, skin: skin),
          ]) {
            await _pump(
              tester,
              size: _phone,
              skin: skin,
              large: true,
              insets: insets,
              safeArea: _holeLeft,
              content: () => content,
            );
            final reason = '$skin $insets $content';
            expect(tester.takeException(), isNull, reason: reason);
            final board = _boardRect(tester);
            expect(
              board.topLeft,
              within(distance: 0.1, from: Offset(47 + 12, insets.top + 12)),
              reason: reason,
            );
            final free = insets.deflateRect(Offset.zero & _phone);
            expect(free.expandToInclude(board), free, reason: reason);
            expect(
              tester.getRect(find.text('5')).height,
              closeTo(394 * 0.32, 0.6),
              reason: reason,
            );
          }
        }
      }
    });

    testWidgets('手机横着掉个头、控件显示收起时，板不从画面上滑过去', (tester) async {
      final video = videoRectIn(_phone, 16 / 9).deflate(0.01);
      for (final large in [false, true]) {
        Future<void> show(
          EdgeInsets safeArea,
          EdgeInsets insets, {
          bool settle = true,
        }) => _pump(
          tester,
          size: _phone,
          skin: SkinId.stage,
          large: large,
          safeArea: safeArea,
          insets: insets,
          settle: settle,
          content: () => _content(beat: 5, speed: 0.8, skin: SkinId.stage),
        );
        await show(_holeLeft, EdgeInsets.zero);
        for (final (safeArea, insets) in [
          (_holeRight, EdgeInsets.zero),
          (_holeRight, _realBars),
          (_holeLeft, _realBars),
          (_holeLeft, EdgeInsets.zero),
        ]) {
          await show(safeArea, insets, settle: false);
          for (var ms = 0; ms <= 240; ms += 16) {
            final board = _boardRect(tester);
            final reason = '特大 $large → $safeArea $insets ${ms}ms $board';
            expect(board.overlaps(video), isFalse, reason: reason);
            expect(
              board.left > video.right,
              safeArea == _holeLeft,
              reason: reason,
            );
            await tester.pump(const Duration(milliseconds: 16));
          }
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

    testWidgets('左侧黑边里小字放不下就换短的写法，不从中间断开；特大号的小字更大', (tester) async {
      /// 每行小字实际写的文字和字号。
      Future<List<(String, double)>> notes(
        BigBoardContent? content,
        SkinId skin,
        bool large,
      ) async {
        await _pump(tester, skin: skin, large: large, content: () => content);
        expect(tester.takeException(), isNull);
        return [
          for (final e in find.byType(RichText).evaluate().skip(1))
            if (e.renderObject case final RenderParagraph p)
              () {
                final text = p.text.toPlainText(includeSemanticsLabels: false);
                final size = p.text.style!.fontSize!;
                expect(
                  p.size.height,
                  lessThan(size * 1.5),
                  reason: '$skin 特大 $large "$text" 断成了几行',
                );
                return (text, size);
              }(),
        ];
      }

      for (final skin in SkinId.values) {
        double? before;
        for (final large in [false, true]) {
          final [(text, size)] = await notes(
            _content(beat: 5, skin: skin),
            skin,
            large,
          );
          expect(text, contains(RegExp(r'3 ?/ ?10')), reason: '$skin');
          expect(size, greaterThan(before ?? 16), reason: '$skin 特大 $large');
          before = size;
          // 两行都带斜杠，"步""遍"省了就分不清。
          final drill = await notes(
            _content(beat: 5, drill: _drill, speed: 0.8, skin: skin),
            skin,
            large,
          );
          expect(drill[0].$1, matches(r'2/4 ?步$'));
          expect(drill[1].$1, matches(r'1/3 ?遍$'));
          expect(drill[2].$1, '0.80×');
          // 遍数到了三位也只是缩小。
          await notes(
            _content(beat: 5, loopIndex: 123, repeat: 200, skin: skin),
            skin,
            large,
          );
        }
      }
    });

    testWidgets('控件显示时按实际有几行小字留地方，只有一行不用缩小', (tester) async {
      Future<double> number(EdgeInsets insets, {String? drill}) async {
        await _pump(
          tester,
          aspect: 4 / 3,
          large: true,
          skin: SkinId.stage,
          insets: insets,
          content: () => _content(
            beat: 5,
            drill: drill,
            speed: drill == null ? 1 : 0.8,
            skin: SkinId.stage,
          ),
        );
        return tester.widget<Text>(find.text('5')).style!.fontSize!;
      }

      final full = await number(EdgeInsets.zero);
      expect(await number(_realBars), full);
      final three = await number(_realBars, drill: _drill);
      expect(three, inExclusiveRange(full / 2, full));
    });

    testWidgets('控件显示、收起时只在新旧位置之间挪，不闪到画面中间', (tester) async {
      for (final size in const [
        _landscape,
        _portrait,
        Size(800, 360),
        Size(640, 360),
        Size(360, 640),
        Size(720, 748),
      ]) {
        for (final aspect in [16 / 9, 4 / 3, 9 / 16]) {
          for (final large in [false, true]) {
            for (final skin in [SkinId.classic, SkinId.stage]) {
              Future<void> show(EdgeInsets insets, {bool settle = true}) =>
                  _pump(
                    tester,
                    size: size,
                    aspect: aspect,
                    large: large,
                    skin: skin,
                    insets: insets,
                    settle: settle,
                    content: () => _content(beat: 5, speed: 0.8, skin: skin),
                  );
              await show(_realBars);
              final shown = _boardRect(tester);
              await show(EdgeInsets.zero);
              // 高度紧的时候小字会小一两号，板的大小跟着差几个像素。
              final path = _boardRect(tester).expandToInclude(shown).inflate(4);
              for (final insets in [_realBars, EdgeInsets.zero]) {
                await show(insets, settle: false);
                for (var ms = 0; ms <= 240; ms += 16) {
                  final board = _boardRect(tester);
                  expect(
                    path.expandToInclude(board),
                    path,
                    reason: '$size $aspect 特大 $large $skin → $insets ${ms}ms',
                  );
                  await tester.pump(const Duration(milliseconds: 16));
                }
              }
            }
          }
        }
      }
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
                .ancestor(of: find.text(text), matching: find.byType(Container))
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

    testWidgets('小字：皮肤自己的字体不加粗，经典照旧加粗；拍号不变', (tester) async {
      for (final id in SkinId.values) {
        final content = _content(beat: 5, speed: 0.8, skin: id)!;
        await _pump(tester, skin: id, content: () => content);
        FontWeight? weight(String text) =>
            tester.widget<Text>(find.text(text)).style!.fontWeight;
        for (final note in content.notes) {
          expect(
            weight(note),
            id == SkinId.classic ? FontWeight.w700 : FontWeight.w400,
            reason: '$id $note',
          );
        }
        expect(weight('5'), FontWeight.w900, reason: '$id');
      }
    });

    testWidgets('读屏念遍数和速度，不念拍号', (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(tester, content: () => _content(beat: 5, speed: 0.8));
      expect(find.bySemanticsLabel('第 3 / 10 遍，0.80×'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('5')), findsNothing);
      handle.dispose();
    });

    testWidgets('读屏的节点只有大字板那么大，不盖住整个画面', (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(tester, onTapVideo: () {}, content: () => _content(beat: 5));
      final node = tester.getSemantics(find.bySemanticsLabel('第 3 / 10 遍'));
      final board = _boardRect(tester).size;
      expect(node.rect.width, closeTo(board.width, 0.01));
      expect(node.rect.height, closeTo(board.height, 0.01));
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
      debugOnRebuildDirtyWidget = (e, _) =>
          rebuilt.update(e.widget.runtimeType, (n) => n + 1, ifAbsent: () => 1);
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
