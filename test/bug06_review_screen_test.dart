// BUG-06 代码审查后补的播放页用例：被面板挡住的校准提示、倒计时前收掉旧提示、BPM 输错的提示、
// 最长提示放得下、画面上方的按钮行不溢出，以及安全区、2.0 倍字体、很多步的分解练习。
import 'dart:io';

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/beat_widgets.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:dance_coach/skin/skin.dart';
import 'package:dance_coach/skin/skin_widgets.dart';
import 'package:dance_coach/store.dart';
import 'package:dance_coach/ui/settings_sheet.dart';
import 'package:dance_coach/ui/timeline_bar.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/player_harness.dart';

Duration ms(int v) => Duration(milliseconds: v);
Duration s(int v) => Duration(seconds: v);

const noCountdown = PracticeConfig(countdownType: CountdownType.off);

/// 每种输出方式都提示过校准了，免得和要测的提示混在一起。
const metronomeOff = MetronomeSettings(promptedOutputs: {'speaker'});

/// 120 BPM：一个八拍 4 秒。[autoMedium] 为 true 时，打开节拍器会出最长的那条"建议核对"。
PracticeState withGrid({
  Duration? a,
  Duration? b,
  PracticeConfig config = noCountdown,
  bool autoMedium = false,
}) => PracticeState(
  a: a,
  b: b,
  config: config,
  beatGrid: const BeatGrid(bpm: 120),
  beatDetected: autoMedium ? 'medium' : null,
  beatAuto: autoMedium ? 'medium' : null,
);

void main() {
  group('在练习设置里打开节拍器', () {
    final notice = find.textContaining('自动校准一次，报数会更准');

    Future<PlayerHarness> turnOnInSheet(WidgetTester tester) async {
      final p = await pumpPlayer(
        tester,
        state: withGrid(),
        metronome: const MetronomeSettings(),
      );
      await _openSettings(p);
      await _tapInSheet(p, find.widgetWithText(SwitchListTile, '节拍器'));
      return p;
    }

    testWidgets('校准提示等面板关掉再出，能看到、能点', (tester) async {
      final p = await turnOnInSheet(tester);
      expect(notice, findsNothing, reason: '面板的遮罩会挡住它');
      await p.advance(s(9)); // 比提示显示的 8 秒还久
      expect(notice, findsNothing);

      await _closeSheet(p);
      expect(notice, findsOneWidget);
      await p.advance(ms(7500));
      expect(notice, findsOneWidget);
      await p.tapText('校准');
      await tester.pump();
      expect(find.byType(CalibrateDialog), findsOneWidget);
    });

    testWidgets('面板里又关掉了：不提示，下次打开再提示', (tester) async {
      final p = await turnOnInSheet(tester);
      await _tapInSheet(p, find.widgetWithText(SwitchListTile, '节拍器'));
      await _closeSheet(p);
      expect(notice, findsNothing);
      await p.tapTooltip('打开节拍器');
      await tester.pump();
      expect(notice, findsOneWidget);
    });
  });

  group('点播放开始倒计时', () {
    for (final size in [PhoneSize.small, PhoneSize.small.flipped]) {
      testWidgets('还没消失的普通提示收起来，不压在大数字上：${_name(size)}', (tester) async {
        final p = await pumpPlayer(
          tester,
          size: size,
          state: withGrid(a: s(4), b: s(12), config: const PracticeConfig()),
          metronome: metronomeOff,
        );
        await p.tapTooltip('打开节拍器');
        expect(_noticeRect(tester), isNotNull);
        await p.tapTooltip('播放');
        await p.advance(ms(200));
        expect(p.engine.phase, PracticePhase.countdown);
        expect(find.byType(CountdownOverlay), findsOneWidget);
        expect(_noticeRect(tester), isNull);
      });
    }

    testWidgets('带按钮的留着：还要点它', (tester) async {
      final p = await pumpPlayer(
        tester,
        state: withGrid(
          a: s(4),
          b: s(12),
          config: const PracticeConfig(),
          autoMedium: true,
        ),
        metronome: metronomeOff,
      );
      await p.tapTooltip('打开节拍器');
      await p.tapTooltip('播放');
      await p.advance(ms(200));
      expect(p.engine.phase, PracticePhase.countdown);
      expect(find.text('去设置'), findsOneWidget);
    });

    testWidgets('这一下点出来的分解练习说明留着', (tester) async {
      final p = await pumpPlayer(
        tester,
        state: PracticeState(
          a: s(4),
          b: s(12),
          config: const PracticeConfig(drillMode: DrillMode.each),
          beatDetected: 'silent',
        ),
      );
      await p.tapTooltip('播放');
      await p.advance(ms(200));
      expect(p.engine.phase, PracticePhase.countdown);
      expect(find.text('先设置节拍，这次按整段循环'), findsOneWidget);
    });

    testWidgets('暂停后接着播（不倒计时）：提示留着', (tester) async {
      final p = await pumpPlayer(
        tester,
        state: withGrid(a: s(4), b: s(12), config: const PracticeConfig()),
        metronome: metronomeOff,
      );
      await p.tapTooltip('播放');
      await p.advanceUntil(() => p.engine.phase == PracticePhase.playing);
      await p.tapTooltip('暂停');
      await p.tapTooltip('打开节拍器');
      await p.tapTooltip('播放');
      await p.advance(ms(200));
      expect(p.engine.phase, PracticePhase.playing);
      expect(find.text('节拍器已开'), findsOneWidget);
    });
  });

  group('输入 BPM', () {
    Future<PlayerHarness> openDialog(WidgetTester tester) async {
      final p = await pumpPlayer(tester, state: withGrid());
      await _openSettings(p);
      await _tapInSheet(p, find.text('120.0'));
      expect(find.text('输入 BPM'), findsOneWidget);
      return p;
    }

    BeatGrid gridOf(WidgetTester tester) =>
        tester.widget<SettingsSheet>(find.byType(SettingsSheet)).beat.grid!;

    testWidgets('超出范围、不是数字：对话框不关，在输入框下面说明', (tester) async {
      final p = await openDialog(tester);
      for (final bad in ['300', '39', '', 'NaN', '1e999']) {
        await tester.enterText(find.byType(TextField), bad);
        await p.tapText('确定');
        await p.advance(ms(300));
        expect(find.text('输入 BPM'), findsOneWidget, reason: '输入"$bad"');
        expect(find.text('BPM 要在 40～240 之间'), findsOneWidget);
        expect(find.byType(SnackBar), findsNothing);
        expect(gridOf(tester).bpm, 120);
      }
      await tester.enterText(find.byType(TextField), '128');
      await p.tapText('确定');
      await p.advance(ms(300));
      expect(find.text('输入 BPM'), findsNothing);
      expect(gridOf(tester).bpm, 128);
    });

    testWidgets('键盘上的完成键也一样；取消不改', (tester) async {
      final p = await openDialog(tester);
      await tester.enterText(find.byType(TextField), '300');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await p.advance(ms(300));
      expect(find.text('BPM 要在 40～240 之间'), findsOneWidget);
      await p.tapText('取消');
      await p.advance(ms(300));
      expect(find.text('输入 BPM'), findsNothing);
      expect(gridOf(tester).bpm, 120);
    });
  });

  test('播放页不用 SnackBar：贴底，会盖住播放键和全屏底栏', () {
    // 别的分支合进来时可能不冲突地带回来（v0.3.1 的"这段太短"提示就是）。
    final source = File('lib/ui/player_screen.dart').readAsStringSync();
    for (final word in ['SnackBar(', 'ScaffoldMessenger']) {
      expect(source.contains(word), isFalse, reason: '改用 _toast()：$word');
    }
  });

  group('提示条放得下', () {
    for (final (size, padding) in const [
      (PhoneSize.small, EdgeInsets.zero),
      (PhoneSize.small, EdgeInsets.only(top: 24, bottom: 24)),
      (PhoneSize.narrow, EdgeInsets.only(top: 24, bottom: 48)),
      (PhoneSize.normal, EdgeInsets.only(top: 40, bottom: 48)),
      (Size(640, 360), EdgeInsets.zero),
      (Size(914, 411), EdgeInsets.only(left: 40, right: 24)),
    ]) {
      for (final scale in [1.0, 1.3]) {
        testWidgets('"建议核对"能看全：${_name(size)}，上下的边 '
            '${padding.vertical.toInt()}，字体 $scale', (tester) async {
          final p = await pumpPlayer(
            tester,
            size: size,
            padding: padding,
            textScale: scale,
            state: withGrid(autoMedium: true),
            metronome: metronomeOff,
          );
          await p.tapTooltip('打开节拍器');
          final text = tester.renderObject<RenderParagraph>(
            find.textContaining('节拍是自动识别的'),
          );
          expect(text.didExceedMaxLines, isFalse);
        });
      }
    }

    // 刘海、挖孔、手势条占掉的边。
    for (final (size, padding) in const [
      (PhoneSize.small, EdgeInsets.only(top: 24, bottom: 48)),
      (PhoneSize.normal, EdgeInsets.only(top: 40, bottom: 24)),
      (Size(640, 360), EdgeInsets.only(left: 32, right: 48)),
      (Size(914, 411), EdgeInsets.only(left: 40, top: 24, right: 24)),
    ]) {
      for (final scale in [1.0, 2.0]) {
        testWidgets('再长也不挡全屏的顶栏、底栏、拍号：${_name(size)} 带安全区，字体 $scale', (
          tester,
        ) async {
          final p = await pumpPlayer(
            tester,
            size: size,
            padding: padding,
            state: withGrid(a: s(4), b: s(12)),
            metronome: metronomeOff,
          );
          await _setTextScale(tester, scale);
          await p.enterFullscreen();
          p.engine.onNotice!('很长的提示，' * 40);
          await p.advance(ms(300));
          final card = _noticeRect(tester)!;
          for (final f in [
            for (final tip in ['退出全屏', '打开节拍器', '取消镜像']) find.byTooltip(tip),
            for (final tip in _bottomTips) find.byTooltip(tip),
            find.byType(TimelineBar),
          ]) {
            final r = tester.getRect(f);
            expect(card.overlaps(r), isFalse, reason: '提示条 $card 盖住了 $f $r');
          }
          final text = tester.renderObject<RenderParagraph>(
            find.textContaining('很长的提示'),
          );
          expect(
            text.textSize.height,
            lessThanOrEqualTo(text.size.height),
            reason: '最后一行被切掉半截',
          );
          final safe = padding.deflateRect(Offset.zero & size);
          for (final tip in _bottomTips) {
            final r = tester.getRect(find.byTooltip(tip));
            expect(safe.expandToInclude(r), safe, reason: '$tip 出了安全区 $r');
          }

          // 拍号在大字板里（FEAT-06 2.1）。小屏幕被这么长的提示占满时没地方放，先不显示，
          // 提示收掉再出来。
          final board = p.boardRect;
          if (size == PhoneSize.normal) expect(board, isNotNull);
          if (board != null) {
            expect(
              card.overlaps(board),
              isFalse,
              reason: '提示条 $card 盖住了拍号 $board',
            );
          }
          await p.advance(s(8));
          expect(_noticeRect(tester), isNull);
          expect(p.boardRect, isNotNull);
        });
      }
    }
  });

  group('2.0 倍字体', () {
    for (final size in [
      PhoneSize.small,
      PhoneSize.normal,
      PhoneSize.small.flipped,
      PhoneSize.normal.flipped,
    ]) {
      testWidgets('全屏底栏和 1.0 倍时一样高，每个按钮至少 44dp：${_name(size)}', (tester) async {
        final p = await pumpPlayer(
          tester,
          size: size,
          duration: const Duration(minutes: 12, seconds: 34),
          state: withGrid(
            a: const Duration(minutes: 10, seconds: 58),
            b: const Duration(minutes: 11, seconds: 30),
          ),
          metronome: metronomeOff,
        );
        await _setTextScale(tester, 2.0);
        await p.enterFullscreen();
        for (final f in [
          for (final tip in _bottomTips) find.byTooltip(tip),
          find.textContaining('A 10:58'),
          find.textContaining('B 11:30'),
        ]) {
          final button = f.evaluate().single.widget is Text
              ? find.ancestor(of: f, matching: find.byType(TextButton))
              : f;
          final c = tester.getCenter(button);
          for (final d in const [
            Offset.zero,
            Offset(21.5, 0),
            Offset(-21.5, 0),
            Offset(0, 21.5),
            Offset(0, -21.5),
          ]) {
            expect(p.canHit(button, at: c + d), isTrue, reason: '$f 偏 $d 点不到');
          }
        }
        final height =
            size.height - tester.getRect(find.byType(TimelineBar)).top;
        expect(height, lessThanOrEqualTo(size.width < 600 ? 158 : 110));
      });
    }
  });

  group('很多步的分解练习', () {
    final state = withGrid(
      a: Duration.zero,
      b: s(48), // 12 个八拍
      config: noCountdown.copyWith(drillMode: DrillMode.each),
    );

    Future<void> toStep10(PlayerHarness p) async {
      for (var i = 0; i < 9; i++) {
        await p.engine.jumpStep(1);
      }
      await p.advance(ms(300));
      expect(p.engine.drillStepIndex, 9);
    }

    for (final skin in Skin.all) {
      for (final scale in [1.0, 2.0]) {
        testWidgets('窄屏全屏第 10 步：徽章还是一行，按钮都在（${skin.name}，字体 $scale）', (
          tester,
        ) async {
          final p = await pumpPlayer(
            tester,
            size: PhoneSize.small,
            skin: skin,
            state: state,
            metronome: metronomeOff,
          );
          await _setTextScale(tester, scale);
          await p.enterFullscreen();
          await p.tapTooltip('播放');
          await toStep10(p);
          // 练的时候进度写在大字板里，不在顶栏（FEAT-06 2.1）。
          final label = tester.getRect(
            find.textContaining(RegExp(r'^第 10/\d+ 步 · 第 1/3 遍$')),
          );
          expect(label.height, lessThan(30), reason: '换行了');
          for (final tip in ['退出全屏', '上一步', '下一步', '打开节拍器', '取消镜像']) {
            expect(p.canHit(find.byTooltip(tip)), isTrue, reason: tip);
            expect(
              tester.getRect(find.byTooltip(tip)).overlaps(label),
              isFalse,
            );
          }
        });
      }

      for (final (size, padding) in const [
        (PhoneSize.small, EdgeInsets.zero),
        (Size(640, 360), EdgeInsets.zero),
        (Size(640, 360), EdgeInsets.only(left: 32, right: 32)),
      ]) {
        for (final scale in [1.0, 1.3, 2.0]) {
          testWidgets(
            '普通页画面上方的按钮行不溢出：${skin.name}，${_name(size)}，边 ${padding.horizontal.toInt()}，字体 $scale',
            (tester) async {
              final p = await pumpPlayer(
                tester,
                size: size,
                padding: padding,
                skin: skin,
                state: state,
                metronome: metronomeOff,
              );
              await _setTextScale(tester, scale);
              await p.engine.togglePlay(); // 播放键可能要往下滚才看得到
              await toStep10(p);
              expect(tester.takeException(), isNull);
              for (final tip in ['换一个视频', '从 B 站下载', '取消镜像', '恢复原始大小']) {
                expect(p.canHit(find.byTooltip(tip)), isTrue, reason: tip);
              }
            },
          );
        }
      }
    }
  });
}

const _bottomTips = ['播放', '从 A 点重来', '关闭循环', '慢一点', '快一点'];

String _name(Size size) => '${size.width.toInt()}×${size.height.toInt()}';

/// 视频载入以后再放大字体：空状态页的皮肤卡片在 2.0 倍时自己会溢出（和 BUG-06 无关）。
Future<void> _setTextScale(WidgetTester tester, double scale) async {
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  await tester.pump();
}

/// 提示条整块的位置；没有显示时为 null。
Rect? _noticeRect(WidgetTester tester) {
  final f = find.byKey(const ValueKey('notice-card'));
  return f.evaluate().isEmpty ? null : tester.getRect(f);
}

Future<void> _openSettings(PlayerHarness p) async {
  await p.tapTooltip('练习设置');
  await p.tester.pump(ms(500));
  expect(find.byType(SettingsSheet), findsOneWidget);
}

/// 滚到能看到 [finder] 再点。
Future<void> _tapInSheet(PlayerHarness p, Finder finder) async {
  await Scrollable.ensureVisible(finder.evaluate().single, alignment: 0.5);
  await p.tester.pump(ms(300));
  await p.tester.tap(finder);
  await p.tester.pump(ms(300));
}

/// 点面板上面空出来的地方关掉它。
Future<void> _closeSheet(PlayerHarness p) async {
  await p.tester.tapAt(const Offset(20, 20));
  await p.advance(ms(500));
  expect(find.byType(SettingsSheet), findsNothing);
}
