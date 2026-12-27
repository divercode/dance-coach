// FEAT-07 UT-09：换段这一行和全屏的退、进加上以后放不放得下（AC-9、AC-10）。跑真正的 PlayerScreen。
//
// 排版溢出（RenderFlex overflowed）在组件测试里会直接报错，这里不用另外检查。

import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:dance_coach/skin/skin.dart';
import 'package:dance_coach/skin/skin_widgets.dart';
import 'package:dance_coach/store.dart';
import 'package:dance_coach/ui/segment_nav_row.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/feat07_play.dart';
import 'support/player_harness.dart';

const _redmi = Size(394, 853); // 测试用的真机

Future<PlayerHarness> _open(
  WidgetTester tester, {
  required Size size,
  EdgeInsets padding = EdgeInsets.zero,
  double textScale = 1,
  bool drill = false,
  bool trainer = false,
  Skin skin = Skin.classic,
}) => pumpPlayer(
  tester,
  size: size,
  padding: padding,
  textScale: textScale,
  skin: skin,
  duration: const Duration(minutes: 12),
  metronome: quiet,
  state: PracticeState(
    a: sec(4),
    b: sec(12),
    config: noCountdown.copyWith(
      drillMode: drill ? DrillMode.each : DrillMode.off,
      trainerEnabled: trainer,
    ),
    beatGrid: grid120,
  ),
);

String _name(Size size, EdgeInsets padding, double textScale) => [
  '${size.width.toInt()}×${size.height.toInt()}',
  if (padding.vertical > 0)
    '上 ${padding.top.toInt()} 下 ${padding.bottom.toInt()}',
  if (padding.horizontal > 0)
    '左 ${padding.left.toInt()} 右 ${padding.right.toInt()}',
  '字体 $textScale',
].join('，');

void main() {
  group('AC-9 竖屏：不用滚动就看得到、点得到播放键', () {
    void check(PlayerHarness p, {required bool drill}) {
      final tester = p.tester;
      // 换段的一行和分解练习进度的一行只出现一个。
      expect(find.byType(SegmentNavRow), drill ? findsNothing : findsOneWidget);
      expect(find.byTooltip('下一步'), drill ? findsOneWidget : findsNothing);

      final play = find.byType(SkinPlayButton);
      final scroll = find
          .ancestor(of: play, matching: find.byType(SingleChildScrollView))
          .first;
      final state = tester.state<ScrollableState>(
        find.descendant(of: scroll, matching: find.byType(Scrollable)).first,
      );
      expect(state.position.maxScrollExtent, 0, reason: '控制区要滚动');
      expect(
        tester.getRect(play).bottom,
        lessThanOrEqualTo(tester.getRect(scroll).bottom),
      );
      expect(p.canHit(play), isTrue);
      for (final tip in [
        '段落',
        '上一帧',
        '从 A 点重来',
        '下一帧',
        '保存当前段落',
        '练习设置',
        if (drill) ...['上一步', '下一步'],
      ]) {
        expect(p.canHit(find.byTooltip(tip)), isTrue, reason: '点不到“$tip”');
      }
      for (final text in [
        if (!drill) ...['上一段', '练这个八拍', '下一段'],
      ]) {
        expect(p.canHit(find.text(text)), isTrue, reason: '点不到“$text”');
      }
      // 画面再小就看不清了。
      expect(
        tester.getRect(scroll).top - tester.view.padding.top,
        greaterThanOrEqualTo(200),
      );
    }

    for (final (size, padding) in [
      (PhoneSize.small, EdgeInsets.zero),
      (PhoneSize.small, const EdgeInsets.only(top: 24, bottom: 48)),
      (PhoneSize.narrow, EdgeInsets.zero),
      (_redmi, const EdgeInsets.only(top: 40, bottom: 24)),
      (PhoneSize.normal, EdgeInsets.zero),
    ]) {
      for (final textScale in [1.0, 1.3]) {
        for (final trainer in [false, true]) {
          for (final drill in [false, true]) {
            final name = [
              _name(size, padding, textScale),
              if (trainer) '渐进加速',
              drill ? '分解练习进度' : '换段',
            ].join('，');
            testWidgets(name, (tester) async {
              final p = await _open(
                tester,
                size: size,
                padding: padding,
                textScale: textScale,
                drill: drill,
                trainer: trainer,
              );
              check(p, drill: drill);
              // 播放中两边换成了退、进，也一样。
              await pressPlay(p);
              await p.advance(ms(300));
              expect(p.engine.phase, PracticePhase.playing);
              expect(p.canHit(find.byTooltip('退一个八拍')), isTrue);
              expect(p.canHit(find.byTooltip('进一个八拍')), isTrue);
              expect(p.canHit(find.byType(SkinPlayButton)), isTrue);
            });
          }
        }
      }
    }

    for (final skin in Skin.all.where((s) => s != Skin.classic)) {
      for (final drill in [false, true]) {
        testWidgets(
          '皮肤 ${skin.id.name}，360×640，字体 1.3，${drill ? '分解练习进度' : '换段'}',
          (tester) async {
            final p = await _open(
              tester,
              size: PhoneSize.small,
              padding: const EdgeInsets.only(top: 24, bottom: 48),
              textScale: 1.3,
              drill: drill,
              trainer: true,
              skin: skin,
            );
            check(p, drill: drill);
          },
        );
      }
    }

    testWidgets('只有矮屏收紧，高屏的播放键和以前一样大', (tester) async {
      Size play() => tester.getSize(find.byType(SkinPlayButton));
      final p = await _open(tester, size: PhoneSize.small);
      final small = play();
      for (final size in [const Size(360, 700), PhoneSize.narrow, _redmi]) {
        p.resize(size);
        await tester.pump();
        expect(play().height, greaterThanOrEqualTo(72), reason: '$size');
      }
      expect(small, const Size(60, 60));
    });
  });

  group('AC-10 全屏：顶栏、底栏放得下', () {
    for (final (size, padding) in [
      (PhoneSize.small, EdgeInsets.zero),
      (PhoneSize.narrow, const EdgeInsets.only(top: 24, bottom: 24)),
      (PhoneSize.normal, EdgeInsets.zero),
      // 横屏，挖孔和手势条在两边。
      (PhoneSize.small.flipped, const EdgeInsets.only(left: 32, right: 48)),
      (_redmi.flipped, EdgeInsets.zero),
    ]) {
      for (final textScale in [1.0, 1.3]) {
        for (final drill in [false, true]) {
          final name =
              '${_name(size, padding, textScale)}，${drill ? '分解练习' : '换段'}';
          testWidgets(name, (tester) async {
            final p = await _open(
              tester,
              size: size,
              padding: padding,
              textScale: textScale,
              drill: drill,
            );
            await p.enterFullscreen();

            final rects = <String, Rect>{};
            void add(String name, Finder button) {
              expect(button, findsOneWidget, reason: name);
              expect(p.canHit(button), isTrue, reason: '点不到“$name”');
              // 按得到的范围比看得见的图标大一圈，按 IconButton 整个算。
              final whole = find.ancestor(
                of: button,
                matching: find.byType(IconButton),
              );
              rects[name] = tester.getRect(
                whole.evaluate().isEmpty ? button : whole,
              );
            }

            for (final tip in [
              '退出全屏',
              if (drill) ...['上一步', '下一步'] else ...['上一段', '下一段'],
              '打开节拍器',
              '取消镜像', // 默认开着
              '退一个八拍',
              '播放',
              '进一个八拍',
              '从 A 点重来',
              '关闭循环',
              '慢一点',
              '快一点',
            ]) {
              add(tip, find.byTooltip(tip));
            }
            for (final letter in ['A', 'B']) {
              add(
                '$letter 点',
                find.ancestor(
                  of: find.textContaining('$letter 0:'),
                  matching: find.byType(TextButton),
                ),
              );
            }
            expect(find.byTooltip(drill ? '下一段' : '下一步'), findsNothing);

            final safe = padding.deflateRect(Offset.zero & size);
            final all = rects.entries.toList();
            for (var i = 0; i < all.length; i++) {
              final MapEntry(key: name, value: rect) = all[i];
              // 底栏的按钮收窄了，也不能小于 44；顶栏的圆按钮一直是 40，没有动。
              if (rect.center.dy > size.height / 2) {
                expect(rect.width, greaterThanOrEqualTo(44), reason: name);
              }
              expect(
                safe.expandToInclude(rect),
                safe,
                reason: '“$name”$rect 出了安全区',
              );
              for (final other in all.skip(i + 1)) {
                expect(
                  rect.deflate(0.5).overlaps(other.value),
                  isFalse,
                  reason: '“$name”和“${other.key}”叠在一起',
                );
              }
            }
            // 时间会被挤小，也要看得见。
            final time = tester.getRect(find.textContaining(' / 12:00'));
            expect(time.height, greaterThan(9));
          });
        }
      }
    }
  });
}
