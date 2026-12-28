// FEAT-08 播放页接线：跑真正的 PlayerScreen（测试文档 UT-04～UT-08，AC-1～AC-6、AC-8、AC-9）。
//
// 哪个键是什么动作、连按、去重在 remote_keys_test.dart 里测，按键怎么收、面板自己的样子在
// remote_widgets_test.dart，连按两下从各种状态重来在 feat08_double_press_test.dart；
// 这里看接到播放页上以后，按了键对不对。

import 'package:dance_coach/beat/beat_widgets.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:dance_coach/remote/remote_flash.dart';
import 'package:dance_coach/remote/remote_keys.dart';
import 'package:dance_coach/remote/remote_panel.dart';
import 'package:dance_coach/skin/skin.dart';
import 'package:dance_coach/skin/skin_widgets.dart';
import 'package:dance_coach/ui/bili_download_page.dart';
import 'package:dance_coach/ui/player_screen.dart';
import 'package:dance_coach/ui/settings_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/feat07_play.dart';
import 'support/feat08_remote.dart';
import 'support/player_harness.dart';

void main() {
  group('AC-1 每个键做什么，按一次只做一次', () {
    for (final key in [
      LogicalKeyboardKey.space,
      LogicalKeyboardKey.enter,
      LogicalKeyboardKey.numpadEnter,
      LogicalKeyboardKey.mediaPlayPause,
    ]) {
      testWidgets('${key.debugName}：播放 / 暂停', (tester) async {
        final r = await openRemote(tester, a: 8, b: 12);
        final p = r.p;
        expect(await r.press(key), isTrue);
        expect(r.flash, '播放');
        await p.advance(ms(300));
        expect(p.engine.phase, PracticePhase.playing);
        expectAt(p, 8, within: 300);

        await r.press(key);
        expect(r.flash, '暂停');
        await p.advance(ms(300));
        expect(p.engine.phase, PracticePhase.paused);
        final at = p.position;

        await r.press(key);
        await p.advance(ms(300));
        expect(p.engine.phase, PracticePhase.playing);
        expect(p.position, greaterThanOrEqualTo(at), reason: '接着播，不是重来');
      });
    }

    for (final (key, direction) in [
      (LogicalKeyboardKey.pageDown, 1),
      (LogicalKeyboardKey.arrowRight, 1),
      (LogicalKeyboardKey.arrowDown, 1),
      (LogicalKeyboardKey.pageUp, -1),
      (LogicalKeyboardKey.arrowLeft, -1),
      (LogicalKeyboardKey.arrowUp, -1),
    ]) {
      testWidgets('${key.debugName}：${direction > 0 ? '下' : '上'}一段', (
        tester,
      ) async {
        final r = await openRemote(tester, a: 24, b: 28);
        final p = r.p;
        await playTo(p, 25);
        expect(await r.press(key), isTrue);
        expect(r.flash, direction > 0 ? '下一段' : '上一段');
        await p.advance(ms(200));
        // 只挪了一段，从新的 A 开始练。
        expectFromStart(p, 24 + 4 * direction, 28 + 4 * direction, within: 200);
      });
    }

    for (final key in [
      LogicalKeyboardKey.f5,
      LogicalKeyboardKey.keyB,
      LogicalKeyboardKey.period,
      LogicalKeyboardKey.home,
      LogicalKeyboardKey.escape,
    ]) {
      testWidgets('${key.debugName}：从头再来', (tester) async {
        final r = await openRemote(tester, a: 8, b: 12);
        final p = r.p;
        await playTo(p, 8, loop: 2);
        await p.advance(ms(500)); // 等画面真的跳回 A
        final seeks = p.player.seeks.length;
        expect(await r.press(key), isTrue);
        expect(r.flash, '从头再来');
        await p.advance(ms(200));
        expectFromStart(p, 8, 12, within: 200);
        expect(p.player.seeks.skip(seeks), [sec(8)]);
      });
    }

    testWidgets('倒计时、休息中按播放键是取消', (tester) async {
      final r = await openRemote(
        tester,
        a: 8,
        b: 12,
        config: countdown3.copyWith(restSeconds: 3),
      );
      final p = r.p;
      for (final phase in [PracticePhase.countdown, PracticePhase.resting]) {
        await r.press(LogicalKeyboardKey.enter);
        await p.advanceUntil(() => p.engine.phase == phase);
        await r.press(LogicalKeyboardKey.enter);
        expect(r.flash, '取消');
        await p.advance(ms(200));
        expect(p.engine.phase, PracticePhase.idle);
        expect(p.player.playing, isFalse);
      }
    });

    testWidgets('分解练习等下一步时按播放键：再练这一步', (tester) async {
      final r = await openRemote(
        tester,
        a: 8,
        b: 16,
        config: noCountdown.copyWith(drillMode: DrillMode.each),
      );
      final p = r.p;
      await r.press(LogicalKeyboardKey.enter);
      await p.advanceUntil(() => p.engine.waitingNextStep);
      await r.press(LogicalKeyboardKey.enter);
      await p.advance(ms(200));
      expect(p.engine.phase, PracticePhase.playing);
      expect(p.engine.drillStepIndex, 0);
      expect(p.engine.loopIndex, 1);
    });

    testWidgets('屏幕上的按钮有焦点时，回车、空格不会再点一次它', (tester) async {
      final r = await openRemote(tester, a: 8, b: 12);
      final p = r.p;
      for (final button in [
        find.byType(SkinPlayButton),
        find.byTooltip('从 A 点重来'),
        find.byTooltip('练习设置'),
      ]) {
        if (p.engine.phase == PracticePhase.playing) {
          await r.press(LogicalKeyboardKey.enter);
          await p.advance(ms(1000));
        }
        await playTo(p, 9);
        final icon = find.descendant(of: button, matching: find.byType(Icon));
        final focus = Focus.of(tester.element(icon))..requestFocus();
        await tester.pump();
        expect(focus.hasPrimaryFocus, isTrue);

        for (final key in [LogicalKeyboardKey.enter, LogicalKeyboardKey.space]) {
          final seeks = p.player.seeks.length;
          await r.press(key);
          await p.advance(ms(300));
          expect(p.engine.phase, PracticePhase.paused, reason: '$button $key');
          expect(p.player.seeks.length, seeks, reason: '没有重来');
          expect(find.byType(SettingsSheet), findsNothing);
          await r.press(key);
          await p.advance(ms(300));
          expect(p.engine.phase, PracticePhase.playing, reason: '$button $key');
        }
        expect(focus.hasPrimaryFocus, isTrue);
        focus.unfocus();
        await tester.pump();
      }
    });
  });

  group('AC-2、AC-3 音量键', () {
    testWidgets('外接设备的音量加、音量减、拍照键：播放 / 暂停', (tester) async {
      final r = await openRemote(tester, a: 8, b: 12);
      expect(r.intercepts.last, interceptOn);
      for (final code in [24, 25, 27]) {
        await r.p.advance(ms(1000));
        final playing = r.p.engine.phase == PracticePhase.playing;
        expect(await r.native(code), isTrue);
        await r.p.advance(ms(200));
        expect(
          r.p.engine.phase,
          playing ? PracticePhase.paused : PracticePhase.playing,
          reason: '$code',
        );
      }
    });

    testWidgets('机身的音量键不当遥控，也不吃掉', (tester) async {
      final r = await openRemote(tester, a: 8, b: 12);
      await playTo(r.p, 9);
      for (final key in [
        LogicalKeyboardKey.audioVolumeUp,
        LogicalKeyboardKey.audioVolumeDown,
      ]) {
        expect(await r.press(key), isFalse);
        await r.p.advance(ms(200));
        expect(r.p.engine.phase, PracticePhase.playing);
        expect(r.flash, isNull);
      }
      expect(r.p.engine.loopIndex, 1);
    });

    testWidgets('Android 10 以下默认不拦音量键，其他键照常', (tester) async {
      final r = await openRemote(tester, a: 8, b: 12, externalSupported: false);
      expect(r.intercepts.last, (active: true, volumeKeys: false));
      expect(r.intercepts.any((i) => i.volumeKeys), isFalse);
      await r.press(LogicalKeyboardKey.enter);
      await r.p.advance(ms(200));
      expect(r.p.engine.phase, PracticePhase.playing);
    });
  });

  group('AC-4 什么时候不响应', () {
    /// 现在按什么都不管用，音量键也不拦。[engine]：播放页被盖住时要先拿好。
    Future<void> expectIgnored(Remote r, PracticeEngine engine) async {
      final p = r.p;
      expect(r.intercepts.last, interceptOff);
      final (phase, position, since) = (engine.phase, p.position, p.now);
      final playing = p.player.playing; // 跟拍面板开着时放着音乐
      final (a, b) = (engine.a, engine.b);
      for (final key in [
        LogicalKeyboardKey.pageDown, // 系统可能拿去滚动
        LogicalKeyboardKey.space,
        LogicalKeyboardKey.f5,
      ]) {
        final handled = await r.press(key);
        if (key == LogicalKeyboardKey.f5) {
          expect(handled, isFalse, reason: '没有吃掉');
        }
        await p.advance(ms(100));
        expect(r.flash, isNull);
      }
      // 状态刚变、安卓端还没收到时可能多拦一下。
      await r.native(24);
      await p.advance(ms(100));
      expect(r.flash, isNull);
      expect(engine.phase, phase);
      expect(p.player.playing, playing);
      expect(
        (p.position - position).inMilliseconds,
        closeTo(playing ? (p.now - since).inMilliseconds : 0, 60),
        reason: '没有跳走',
      );
      expect((engine.a, engine.b), (a, b));
    }

    /// 又管用了。
    Future<void> expectBack(Remote r) async {
      expect(r.intercepts.last, interceptOn);
      await r.p.advance(ms(1000));
      final playing = r.p.engine.phase == PracticePhase.playing;
      await r.native(24);
      await r.p.advance(ms(200));
      expect(
        r.p.engine.phase,
        playing ? PracticePhase.paused : PracticePhase.playing,
      );
      await r.press(LogicalKeyboardKey.pageDown);
      expect(r.flash, '下一段');
      await r.p.advance(ms(300));
    }

    void pop(Remote r) => Navigator.of(
      r.tester.element(find.byType(PlayerScreen, skipOffstage: false)),
    ).pop();

    for (final (name, tooltip, shown) in [
      ('设置面板', '练习设置', find.byType(SettingsSheet)),
      ('段落列表', '段落', find.text('保存当前段落')),
      ('保存段落的对话框', '保存当前段落', find.byType(TextField)),
    ]) {
      testWidgets('$name打开时不响应，关掉恢复', (tester) async {
        final r = await openRemote(tester, a: 8, b: 12);
        expect(r.intercepts.last, interceptOn);
        await r.p.tapTooltip(tooltip);
        await r.p.advance(ms(500));
        expect(shown, findsOneWidget);
        await expectIgnored(r, r.p.engine);
        pop(r);
        await r.p.advance(ms(500));
        expect(shown, findsNothing);
        await expectBack(r);
      });
    }

    testWidgets('在保存段落的对话框里打字：空格、句点是字', (tester) async {
      final r = await openRemote(tester, a: 8, b: 12);
      await r.p.tapTooltip('保存当前段落');
      await r.p.advance(ms(500));
      await tester.showKeyboard(find.byType(TextField));
      await expectIgnored(r, r.p.engine);
      expect(await r.press(LogicalKeyboardKey.period), isFalse);
      expect(r.flash, isNull);
    });

    testWidgets('跟拍面板开着时不响应，取消后恢复', (tester) async {
      final r = await openRemote(tester, a: 8, b: 12);
      await r.p.tapTooltip('练习设置');
      await r.p.advance(ms(500));
      final entry = find.text('重新跟拍');
      await Scrollable.ensureVisible(entry.evaluate().single, alignment: 0.5);
      await tester.pump();
      await tester.tap(entry);
      await r.p.advance(ms(500));
      expect(find.byType(SettingsSheet), findsNothing);
      expect(find.byType(TapAlongPanel), findsOneWidget);
      await expectIgnored(r, r.p.engine);
      await r.p.tap(
        find.descendant(
          of: find.byType(TapAlongPanel),
          matching: find.text('取消'),
        ),
      );
      await r.p.advance(ms(300));
      expect(find.byType(TapAlongPanel), findsNothing);
      await expectBack(r);
    });

    testWidgets('打开下载页时不响应，回来恢复', (tester) async {
      final r = await openRemote(tester, a: 8, b: 12);
      final engine = r.p.engine;
      await r.p.tapTooltip('从 B 站下载');
      await r.p.advance(ms(500));
      await r.p.settle();
      expect(find.byType(BiliDownloadPage), findsOneWidget);
      await expectIgnored(r, engine);
      pop(r);
      await r.p.advance(ms(500));
      expect(find.byType(BiliDownloadPage), findsNothing);
      await expectBack(r);
    });

    testWidgets('还没有视频时不响应，载入后马上能用', (tester) async {
      final r = await openRemote(tester, withVideo: false);
      expect(r.intercepts, [interceptOff]);
      expect(await r.press(LogicalKeyboardKey.f5), isFalse);
      await r.native(24);
      expect(r.p.engineOrNull, isNull);

      // 从下载页带一个视频回来。
      await tester.tap(find.text('从 B 站下载'));
      await r.p.advance(ms(500));
      await r.p.settle();
      Navigator.of(
        tester.element(find.byType(BiliDownloadPage)),
      ).pop(r.p.videoPath);
      await r.p.advance(ms(500));
      await r.p.settleUntil(() => r.p.engineOrNull != null, '视频没有载入');
      expect(r.intercepts.last, interceptOn);
      await r.press(LogicalKeyboardKey.enter);
      await r.p.advance(ms(300));
      expect(r.p.engine.phase, PracticePhase.playing);
      // 新视频 1.5 秒后自动识别节拍，等它跑完。
      await r.p.advance(ms(2000));
      await r.p.settle();
    });

    testWidgets('关掉播放页：停止拦截，晚到的按键没人收', (tester) async {
      final r = await openRemote(tester, a: 8, b: 12);
      await r.press(LogicalKeyboardKey.enter);
      expect(r.flash, '播放');
      await tester.pumpWidget(const SizedBox());
      await r.p.advance(ms(1000));
      expect(r.intercepts.last, interceptOff);
      expect(await r.native(24), isFalse);
      expect(await r.press(LogicalKeyboardKey.enter), isFalse);
    });
  });

  testWidgets('AC-5 按住不放只触发一次', (tester) async {
    final r = await openRemote(tester, a: 8, b: 12);
    final p = r.p;
    await p.advance(ms(1000));
    for (final key in [LogicalKeyboardKey.enter, LogicalKeyboardKey.pageDown]) {
      await p.advance(ms(1000));
      expect(await tester.sendKeyDownEvent(key), isTrue);
      for (var i = 0; i < 20; i++) {
        await p.advance(ms(50));
        expect(await tester.sendKeyRepeatEvent(key), isTrue);
      }
      expect(await tester.sendKeyUpEvent(key), isTrue);
    }
    expect(p.engine.phase, PracticePhase.playing);
    expectRange(p, 12, 16); // 只挪了一段
  });

  group('AC-6 全屏', () {
    /// 全屏播放，控件已经自己藏起来了。
    Future<Remote> hidden(
      WidgetTester tester, {
      PracticeConfig config = noCountdown,
      num? a = 24,
      num? b = 40,
    }) async {
      final r = await openRemote(tester, a: a, b: b, config: config);
      await r.p.enterFullscreen();
      await r.press(LogicalKeyboardKey.enter);
      await r.p.advanceUntil(() => r.p.engine.phase == PracticePhase.playing);
      await r.p.advance(ms(3300));
      expect(r.p.chromeVisible, isFalse);
      return r;
    }

    testWidgets('控件藏着时按键有效，中间闪动作名 0.6 秒，控件不出来', (tester) async {
      final r = await hidden(tester);
      final p = r.p;
      for (final (key, label) in [
        (LogicalKeyboardKey.pageDown, '下一段'),
        (LogicalKeyboardKey.pageUp, '上一段'),
        (LogicalKeyboardKey.f5, '从头再来'),
      ]) {
        await r.press(key);
        expect(r.flash, label);
        expect(
          (r.flashRect.center - const Offset(411 / 2, 914 / 2)).distance,
          lessThan(1),
          reason: '在画面正中间',
        );
        expect(p.chromeVisible, isFalse);
        await p.advance(ms(580));
        expect(r.flash, label);
        await p.advance(ms(40));
        expect(r.flash, isNull);
        expect(p.chromeVisible, isFalse);
        expect(p.engine.phase, PracticePhase.playing);
      }
      expectRange(p, 24, 40);
    });

    testWidgets('暂停后控件显示着，继续播 3 秒后又藏起来（和点画面一样）', (tester) async {
      final r = await hidden(tester);
      await r.native(24);
      await r.p.advance(ms(300));
      expect(r.p.engine.phase, PracticePhase.paused);
      expect(r.p.chromeVisible, isTrue);
      await r.p.advance(ms(5000));
      expect(r.p.chromeVisible, isTrue);
      await r.native(24);
      await r.p.advance(ms(2900));
      expect(r.p.chromeVisible, isTrue);
      await r.p.advance(ms(400));
      expect(r.p.chromeVisible, isFalse);
    });

    testWidgets('倒计时中按一下取消，控件也出来', (tester) async {
      final r = await hidden(
        tester,
        config: countdown3.copyWith(countdownTrigger: CountdownTrigger.everyLoop),
      );
      await r.press(LogicalKeyboardKey.f5);
      await r.p.advance(ms(1000));
      expect(r.p.engine.phase, PracticePhase.countdown);
      expect(r.p.chromeVisible, isFalse, reason: '重来不把控件带出来');
      await r.native(24);
      await r.p.advance(ms(300));
      expect(r.p.engine.phase, PracticePhase.idle);
      expect(r.p.chromeVisible, isTrue);
    });

    testWidgets('单键自拍器连按两下：第一下带出来的控件收回去', (tester) async {
      final r = await hidden(tester, config: countdown3);
      await r.doubleTap();
      await r.p.advance(ms(250));
      expect(r.p.engine.phase, PracticePhase.countdown);
      expect(r.p.chromeVisible, isFalse);
    });

    testWidgets('两下之间手点过屏幕：控件留着', (tester) async {
      final r = await hidden(tester, config: countdown3);
      await r.native(24);
      await r.p.advance(ms(600));
      await tester.tap(find.byTooltip('镜像', skipOffstage: false).evaluate().isEmpty
          ? find.byTooltip('取消镜像')
          : find.byTooltip('镜像'));
      await r.press(LogicalKeyboardKey.f5);
      await r.p.advance(ms(300));
      expect(r.p.engine.phase, PracticePhase.countdown);
      expect(r.p.chromeVisible, isTrue);
    });

    testWidgets('控件本来就显示着：按键不动它', (tester) async {
      final r = await openRemote(tester, a: 24, b: 40, config: countdown3);
      await r.p.enterFullscreen();
      await r.press(LogicalKeyboardKey.enter);
      await r.p.advance(ms(300));
      await r.press(LogicalKeyboardKey.f5);
      await r.p.advance(ms(300));
      expect(r.p.engine.phase, PracticePhase.countdown);
      expect(r.p.chromeVisible, isTrue);
    });

    testWidgets('动作名闪着时不拦点击，消失时不重建整个播放页', (tester) async {
      final r = await hidden(tester, a: null, b: null);
      await r.press(LogicalKeyboardKey.pageUp);
      expect(r.flash, '退一个八拍');
      await r.p.advance(ms(400));

      final builds = <Type>[];
      debugOnRebuildDirtyWidget = (e, _) => builds.add(e.widget.runtimeType);
      addTearDown(() => debugOnRebuildDirtyWidget = null);
      await r.p.advance(ms(300));
      debugOnRebuildDirtyWidget = null;
      expect(r.flash, isNull);
      expect(builds, contains(ListenableBuilder));
      expect(builds, isNot(contains(PlayerScreen)));
      expect(builds, isNot(contains(InteractiveViewer)));

      await r.press(LogicalKeyboardKey.pageUp);
      expect(r.flash, isNotNull);
      expect(r.flashRect.contains(const Offset(411 / 2, 914 / 2)), isTrue);
      await r.p.tapVideo();
      await r.p.advance(ms(200));
      expect(r.p.engine.phase, PracticePhase.paused);
    });
  });

  group('AC-8 下一个、上一个', () {
    testWidgets('分解练习：下一步、上一步', (tester) async {
      final r = await openRemote(
        tester,
        a: 8,
        b: 16,
        config: noCountdown.copyWith(drillMode: DrillMode.each),
      );
      await r.press(LogicalKeyboardKey.enter);
      await r.p.advance(ms(500));
      for (final (key, label, step) in [
        (LogicalKeyboardKey.pageDown, '下一步', 1),
        (LogicalKeyboardKey.pageUp, '上一步', 0),
      ]) {
        await r.press(key);
        expect(r.flash, label);
        await r.p.advance(ms(300));
        expect(r.p.engine.drillStepIndex, step);
        expect(r.p.engine.phase, PracticePhase.playing);
        expectRange(r.p, 8, 16);
      }
    });

    testWidgets('A、B 都有：换段；停着换就停在新的 A；到尾了说一声', (tester) async {
      final r = await openRemote(tester, a: 8, b: 12, duration: sec(16.5));
      await r.press(LogicalKeyboardKey.pageDown);
      expect(r.flash, '下一段');
      await expectParked(r.p, 12);
      expectRange(r.p, 12, 16);
      await r.press(LogicalKeyboardKey.pageDown);
      expect(noticeOf(tester), '已经是最后一段了');
      expectRange(r.p, 12, 16);
    });

    testWidgets('没设齐 A、B：退、进一个八拍，用词和屏幕按钮一样', (tester) async {
      final r = await openRemote(tester);
      await playTo(r.p, 13);
      await r.press(LogicalKeyboardKey.pageDown); // 这时在 14 秒
      expect(r.flash, '进一个八拍');
      await r.p.advance(ms(150));
      expectAt(r.p, 16, within: 150);
      await r.press(LogicalKeyboardKey.pageUp);
      expect(r.flash, '退一个八拍');
      await r.p.advance(ms(150));
      expect(r.p.engine.phase, PracticePhase.playing);
      expect(r.p.position, lessThan(sec(17)));
    });

    testWidgets('没有网格：3 秒', (tester) async {
      final r = await openRemote(tester, grid: null);
      await playTo(r.p, 10);
      await r.press(LogicalKeyboardKey.arrowLeft);
      expect(r.flash, '退 3 秒');
      await r.p.advance(ms(100));
      expect(
        r.p.player.seeks.last.inMilliseconds,
        closeTo(8000, 60),
        reason: '按的时候在 11 秒',
      );
      await r.press(LogicalKeyboardKey.arrowRight);
      expect(r.flash, '进 3 秒');
      await r.p.advance(ms(300));
    });
  });

  group('AC-9 设置里的“遥控器”', () {
    Finder tile() => find.widgetWithText(ListTile, '遥控器');

    Future<void> openPanel(Remote r) async {
      await r.p.tapTooltip('练习设置');
      await r.p.advance(ms(500));
      await Scrollable.ensureVisible(tile().evaluate().single, alignment: 0.5);
      await r.tester.pump();
      await r.tester.tap(tile());
      await r.p.advance(ms(500));
      expect(find.byType(RemotePanel), findsOneWidget);
    }

    testWidgets('按一下试试：显示键名和动作，不影响播放；两层都关掉后照常遥控', (tester) async {
      final r = await openRemote(tester, a: 8, b: 12, hintShown: false);
      final p = r.p;
      await openPanel(r);
      expect(r.intercepts.last, interceptOn, reason: '试键时也要能收到音量键');

      await r.native(24);
      expect(find.text('收到：音量加'), findsOneWidget);
      await r.press(LogicalKeyboardKey.pageDown);
      expect(find.text('收到：翻页（Page Down）'), findsOneWidget);
      await r.press(LogicalKeyboardKey.keyA);
      expect(find.text('这个键没有对应的动作'), findsOneWidget);
      await p.advance(ms(1000));
      expect(p.engine.phase, PracticePhase.idle);
      expectRange(p, 8, 12);
      expect(r.flash, isNull);
      expect(noticeOf(tester), isNull, reason: '试键不算第一次用');

      final navigator = Navigator.of(tester.element(find.byType(RemotePanel)));
      navigator.pop();
      await p.advance(ms(500));
      expect(find.byType(SettingsSheet), findsOneWidget);
      expect(r.intercepts.last, interceptOff, reason: '设置面板还开着');
      navigator.pop();
      await p.advance(ms(500));
      expect(r.intercepts.last, interceptOn);
      await r.press(LogicalKeyboardKey.enter);
      await p.advance(ms(200));
      expect(p.engine.phase, PracticePhase.playing);
    });

    testWidgets('四种皮肤，360×640、字体 1.3 倍：入口不溢出、点得到', (tester) async {
      for (final skin in Skin.all) {
        final r = await openRemote(
          tester,
          a: 8,
          b: 12,
          size: PhoneSize.small,
          textScale: 1.3,
          skin: skin,
        );
        await openPanel(r);
        await tester.pumpWidget(const SizedBox());
        await r.p.advance(ms(300));
      }
    });
  });

  group('第一次收到按键的提示', () {
    testWidgets('闪完动作名才出，只出一次，重开 App 也不再出', (tester) async {
      final r = await openRemote(tester, a: 8, b: 12, hintShown: false);
      final p = r.p;
      await r.press(LogicalKeyboardKey.enter);
      expect(r.flash, '播放');
      expect(noticeOf(tester), isNull, reason: '不和动作名挤在一起');
      await p.advance(ms(640));
      expect(r.flash, isNull);
      expect(noticeOf(tester), remoteFirstHint);
      await p.advance(ms(4100));
      expect(noticeOf(tester), isNull);
      await r.press(LogicalKeyboardKey.enter);
      await p.advance(ms(1000));
      expect(noticeOf(tester), isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('remote.hintShown'), isTrue);
    });

    testWidgets('倒计时中不出，开始练了才出', (tester) async {
      final r = await openRemote(
        tester,
        a: 8,
        b: 12,
        config: countdown3,
        hintShown: false,
      );
      final p = r.p;
      await r.press(LogicalKeyboardKey.enter);
      await p.advanceUntil(() {
        if (p.engine.phase == PracticePhase.playing) return true;
        expect(noticeOf(tester), isNull);
        return false;
      });
      await p.advance(ms(40));
      expect(noticeOf(tester), remoteFirstHint);
    });

    testWidgets('不顶掉别的提示，等它到时间消失以后再说', (tester) async {
      for (final noticeFirst in [true, false]) {
        final r = await openRemote(
          tester,
          a: 8,
          b: 12,
          hintShown: false,
        );
        final p = r.p;
        if (noticeFirst) await p.tapTooltip('打开节拍器');
        await r.press(LogicalKeyboardKey.enter);
        if (!noticeFirst) await p.tapTooltip('打开节拍器');
        expect(noticeOf(tester), '节拍器已开');
        await p.advance(ms(2500));
        expect(noticeOf(tester), '节拍器已开');
        await p.advanceUntil(
          () => noticeOf(tester) != '节拍器已开',
          timeout: ms(2000),
        );
        await p.advance(ms(40));
        expect(noticeOf(tester), remoteFirstHint);
        await tester.pumpWidget(const SizedBox());
        await p.advance(ms(300));
      }
    });

    testWidgets('不顶掉“撤销”', (tester) async {
      final r = await openRemote(tester, a: 8, b: 16, hintShown: false);
      await r.p.tapText('练这个八拍');
      expect(undoButton, findsOneWidget);
      await r.press(LogicalKeyboardKey.enter);
      await r.p.advance(ms(3000));
      expect(undoButton, findsOneWidget);
      await r.p.advance(ms(4500));
      expect(noticeOf(tester), remoteFirstHint);
    });

    testWidgets('这时打开了设置：关掉以后才说', (tester) async {
      final r = await openRemote(tester, a: 8, b: 12, hintShown: false);
      await r.press(LogicalKeyboardKey.enter);
      await r.p.tapTooltip('练习设置');
      await r.p.advance(ms(2000));
      expect(noticeOf(tester), isNull);
      Navigator.of(tester.element(find.byType(SettingsSheet))).pop();
      await r.p.advance(ms(500));
      expect(noticeOf(tester), remoteFirstHint);
    });
  });

  group('动作名的位置', () {
    for (final skin in Skin.all) {
      testWidgets('${skin.name}：盖在倒计时、大字板上面，底色不透，字体 1.3 倍不溢出', (
        tester,
      ) async {
        final r = await openRemote(
          tester,
          a: 24,
          b: 40,
          config: countdown3,
          size: PhoneSize.small,
          // 舞台皮肤的倒计时在小视频框里、字体 1.3 倍时自己就高出 5 像素，不是动作名的事。
          textScale: skin.id == SkinId.stage ? 1 : 1.3,
          skin: skin,
          bigBoard: true,
          hintShown: false,
        );
        final p = r.p;

        void check(Rect area, String reason) {
          expect(r.flash, isNotNull, reason: reason);
          final rect = r.flashRect;
          expect(area.contains(rect.topLeft), isTrue, reason: reason);
          expect(area.contains(rect.bottomRight), isTrue, reason: reason);
          final stack = tester.widget<Stack>(
            find
                .ancestor(
                  of: find.byType(RemoteFlash),
                  matching: find.byType(Stack),
                )
                .first,
          );
          expect(
            (stack.children.last as Positioned).child,
            isA<RemoteFlash>(),
            reason: '在最上层',
          );
          final card = tester.widget<Container>(
            find.descendant(
              of: find.byType(RemoteFlash),
              matching: find.byType(Container),
            ),
          );
          expect(
            (card.decoration! as BoxDecoration).color!.a,
            greaterThanOrEqualTo(0.85),
            reason: '底下的大数字不能透出来',
          );
        }

        // 竖屏的小视频框。
        await r.press(LogicalKeyboardKey.enter);
        await p.advance(ms(100));
        expect(p.engine.phase, PracticePhase.countdown);
        final controls = tester.getRect(find.byTooltip('退一个八拍'));
        check(Rect.fromLTRB(0, 0, 360, controls.top), '竖屏倒计时');
        await p.advanceUntil(() => p.engine.phase == PracticePhase.playing);
        await r.press(LogicalKeyboardKey.enter);
        await p.advance(ms(300));

        tester.platformDispatcher.textScaleFactorTestValue = 1.3;
        await p.enterFullscreen();
        for (final size in [PhoneSize.small, PhoneSize.small.flipped]) {
          p.resize(size);
          await p.advance(ms(300));
          await r.press(LogicalKeyboardKey.f5);
          await p.advance(ms(100));
          expect(p.engine.phase, PracticePhase.countdown);
          check(Offset.zero & size, '全屏倒计时 $size');
          await p.advanceUntil(() => p.engine.phase == PracticePhase.playing);
          await r.press(LogicalKeyboardKey.pageDown);
          await p.advanceUntil(() => p.engine.phase == PracticePhase.playing);
          await r.press(LogicalKeyboardKey.enter);
          await p.advance(ms(100));
          expect(p.boardRect, isNotNull);
          check(Offset.zero & size, '和大字板一起 $size');
        }
      });
    }
  });
}
