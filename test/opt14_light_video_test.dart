// OPT-14 浅色画面上也看得清：大数字的对比度（UT-01～UT-03）、速度档位都在屏幕里（UT-07）、
// 底部导航栏跟着皮肤走（UT-05）。
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:dance_coach/compare/record_page.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/skin/skin.dart';
import 'package:dance_coach/skin/skin_widgets.dart';
import 'package:dance_coach/store.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_media.dart';
import 'support/player_harness.dart';

/// sRGB 的相对亮度（WCAG）。
double luminance(int r, int g, int b) {
  double c(int v) {
    final s = v / 255;
    return s <= 0.03928
        ? s / 12.92
        : math.pow((s + 0.055) / 1.055, 2.4) as double;
  }

  return 0.2126 * c(r) + 0.7152 * c(g) + 0.0722 * c(b);
}

double contrast(double a, double b) =>
    (math.max(a, b) + 0.05) / (math.min(a, b) + 0.05);

class Shot {
  Shot(this.bytes, this.width);
  final ByteData bytes;
  final int width;

  (int, int, int) at(double x, double y) {
    final i = (y.round() * width + x.round()) * 4;
    return (bytes.getUint8(i), bytes.getUint8(i + 1), bytes.getUint8(i + 2));
  }

  double lum(double x, double y) {
    final (r, g, b) = at(x, y);
    return luminance(r, g, b);
  }
}

const _key = ValueKey('overlay-shot');

/// 把大数字画在 [background] 这种底色（纯白、灰、纯黑的视频）上，截图。
Future<Shot> shoot(
  WidgetTester tester,
  Skin skin,
  Color background, {
  String number = '8',
  String caption = 'READY',
}) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = const Size(400, 700);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: SkinScope(
        controller: SkinController()..value = skin,
        child: RepaintBoundary(
          key: _key,
          child: ColoredBox(
            color: background,
            child: CountdownOverlay(number: number, caption: caption),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(_key));
  final image = (await tester.runAsync(() => boundary.toImage()))!;
  final bytes = (await tester.runAsync(
    () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
  ))!;
  return Shot(bytes, image.width);
}

void main() {
  group('UT-01 / AC-1 大数字每一段和旁边的底色 ≥ 3 : 1', () {
    for (final skin in Skin.all) {
      for (final (name, bg) in [
        ('纯白', const Color(0xFFFFFFFF)),
        ('中间灰', const Color(0xFF808080)),
        ('纯黑', const Color(0xFF000000)),
      ]) {
        for (final n in ['1', '4', '8']) {
          testWidgets('${skin.id.name} $name 数字 $n', (tester) async {
            final shot = await shoot(tester, skin, bg, number: n);
            // 数字这个字的框（测试字体里每个字是一个实心方块）：上、中、下三段的中间，
            // 和框外 8 像素的底色比。
            // 在这个字自己的坐标里取点（打歌舞台是斜的，直接用外框会取到字上）。
            final box = tester.renderObject<RenderBox>(find.text(n).last);
            final s = box.size;
            final ratios = <String, double>{};
            for (final (part, f) in [('上', 0.2), ('中', 0.5), ('下', 0.8)]) {
              final stroke = box.localToGlobal(
                Offset(s.width / 2, s.height * f),
              );
              final side = box.localToGlobal(Offset(-8, s.height * f));
              ratios[part] = contrast(
                shot.lum(stroke.dx, stroke.dy),
                shot.lum(side.dx, side.dy),
              );
            }
            // 测试字体只有英文字母有字形，小字用 READY 量。
            final c = tester.getRect(find.text('READY').first);
            final capStroke = shot.lum(c.center.dx, c.center.dy);
            final capSide = shot.lum(c.left - 8, c.center.dy);
            ratios['小字'] = contrast(capStroke, capSide);
            for (final MapEntry(:key, :value) in ratios.entries) {
              expect(
                value,
                greaterThanOrEqualTo(3),
                reason: '$key ${value.toStringAsFixed(2)}：$ratios',
              );
            }
          });
        }
      }
    }
  });

  testWidgets('打歌舞台：光、描边那两层和数字一样大（字号放大 1.3 倍时也对得齐）', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(400, 700);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: Size(400, 700),
          textScaler: TextScaler.linear(1.3),
        ),
        child: MaterialApp(
          home: SkinScope(
            controller: SkinController()..value = Skin.stage,
            child: const CountdownOverlay(number: '8', caption: 'READY'),
          ),
        ),
      ),
    );
    final text = tester.getSize(find.text('8'));
    for (final r in find.byType(RichText).evaluate()) {
      final rt = r.widget as RichText;
      if (rt.text.toPlainText() != '8') continue;
      expect(tester.getSize(find.byWidget(rt)), text);
    }
  });

  testWidgets('UT-02 / AC-2 打歌舞台、纯白底：数字四周一圈亮度连着变，没有方块的边', (tester) async {
    // 不要小字：那一圈会穿过小字的笔画。
    final shot = await shoot(
      tester,
      Skin.stage,
      const Color(0xFFFFFFFF),
      caption: '',
    );
    final box = tester.renderObject<RenderBox>(find.text('8').last);
    final c = box.localToGlobal(box.size.center(Offset.zero));
    // 测试字体里每个字是实心方块，斜过来以后角伸得更远：从对角线外面 30 像素绕一圈。
    final radius = box.size.longestSide * 0.75 + 30;
    final lums = [
      for (var i = 0; i < 180; i++)
        shot.lum(
          c.dx + radius * math.cos(i * math.pi / 90),
          c.dy + radius * math.sin(i * math.pi / 90),
        ),
    ];
    var worst = 0.0;
    for (var i = 0; i < lums.length; i++) {
      worst = math.max(worst, (lums[i] - lums[(i + 1) % lums.length]).abs());
    }
    expect(worst, lessThanOrEqualTo(0.03), reason: '相邻两点亮度差 $worst');
  });

  for (final skin in Skin.all) {
    testWidgets('UT-03 / AC-3 ${skin.id.name}、纯白底：四个角还看得出原画面', (tester) async {
      final shot = await shoot(tester, skin, const Color(0xFFFFFFFF));
      var sum = 0;
      for (final (x, y) in [
        (4.0, 4.0),
        (395.0, 4.0),
        (4.0, 695.0),
        (395.0, 695.0),
      ]) {
        final (r, g, b) = shot.at(x, y);
        sum += r + g + b;
      }
      expect(sum / 12, greaterThanOrEqualTo(38));
    });
  }

  group('UT-05 / AC-5 底部导航栏跟着皮肤走', () {
    for (final skin in Skin.all) {
      testWidgets('${skin.id.name}：图标深浅对、没有系统垫的灰条；录制页黑底浅图标，离开换回来', (
        tester,
      ) async {
        installFakes(tester);
        final nav = GlobalKey<NavigatorState>();
        // 和 main.dart 一样：整个 App 外面一层跟着皮肤的样式。
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: nav,
            builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
              value: navBarStyle(skin),
              child: child!,
            ),
            home: const Scaffold(body: Text('练习页')),
          ),
        );
        await tester.pump();
        final want = skin.brightness == Brightness.dark
            ? Brightness.light
            : Brightness.dark;
        var s = SystemChrome.latestStyle!;
        expect(s.systemNavigationBarIconBrightness, want);
        expect(s.systemNavigationBarColor, skin.background);
        expect(s.systemNavigationBarContrastEnforced, isFalse);
        nav.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => const RecordPage(
              videoPath: 'source.mp4',
              a: Duration(seconds: 10),
              b: Duration(seconds: 14),
              speed: 1,
              mirrored: false,
              config: PracticeConfig(),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        s = SystemChrome.latestStyle!;
        expect(s.systemNavigationBarIconBrightness, Brightness.light);
        expect(s.systemNavigationBarColor, Colors.black);
        nav.currentState!.pop();
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        s = SystemChrome.latestStyle!;
        expect(s.systemNavigationBarIconBrightness, want, reason: '离开后换回来');
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 12));
      });
    }
  });

  group('UT-07 / AC-7 四个速度档位都在屏幕里', () {
    for (final size in const [Size(360, 640), Size(393, 851), Size(411, 914)]) {
      for (final scale in [1.0, 1.3]) {
        for (final skin in Skin.all) {
          testWidgets('${size.width.toInt()} 宽、${scale}x、${skin.id.name}', (
            tester,
          ) async {
            final p = await pumpPlayer(
              tester,
              size: size,
              textScale: scale,
              skin: skin,
            );
            await p.settle();
            Finder preset(String label) => find.byKey(ValueKey('speed-$label'));
            final labels = ['0.5', '0.75', '0.9', '1.0'];
            final rects = <Rect>[];
            for (final l in labels) {
              expect(preset(l), findsOneWidget, reason: '档位 $l');
              final r = tester.getRect(preset(l));
              expect(r.left, greaterThanOrEqualTo(0), reason: '$l $r');
              expect(r.right, lessThanOrEqualTo(size.width), reason: '$l $r');
              rects.add(r);
            }
            for (var i = 1; i < rects.length; i++) {
              expect(
                rects[i].left,
                greaterThanOrEqualTo(rects[i - 1].right - 0.5),
              );
            }
            for (final (i, l) in labels.indexed) {
              await tester.tap(preset(l));
              await p.settle();
              expect(p.engine.currentSpeed, double.parse(l));
              for (final (j, other) in labels.indexed) {
                expect(
                  tester.getRect(preset(other)),
                  rects[j],
                  reason: '点 $l 以后 $other 没动',
                );
              }
              expect(
                tester.getSemantics(preset(l)),
                isSemantics(isSelected: true),
                reason: '读屏念得出选中了 $l',
              );
              expect(i, i);
            }
            expect(tester.takeException(), isNull);
            await p.advance(const Duration(seconds: 2));
          });
        }
      }
    }

    testWidgets('渐进加速开着：没有档位，有那句说明', (tester) async {
      final p = await pumpPlayer(
        tester,
        defaults: const PracticeConfig(trainerEnabled: true),
        state: const PracticeState(
          beatDetected: 'silent',
          config: PracticeConfig(trainerEnabled: true),
        ),
      );
      await p.settle();
      expect(find.byKey(const ValueKey('speed-1.0')), findsNothing);
      await p.advance(const Duration(seconds: 2));
    });
  });
}
