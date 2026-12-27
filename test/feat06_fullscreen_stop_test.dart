// FEAT-06 2.2：全屏时，练习停下来控件就出来，不管是怎么停下的；
// 重来、换段、换步、跳回 A 中途停一下的不算，控件一下都不能闪出来。
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/beat_widgets.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:dance_coach/ui/bili_download_page.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/feat07_play.dart';
import 'support/feat08_remote.dart';
import 'support/player_harness.dart';

const _everyLoop = CountdownTrigger.everyLoop;

const _stopped = [
  PracticePhase.idle,
  PracticePhase.paused,
  PracticePhase.finished,
];

void main() {
  /// 全屏播放，控件已经自己藏起来了。命令像真机一样要 45 毫秒才做完。
  Future<PlayerHarness> hidden(
    WidgetTester tester, {
    num? a = 8,
    num? b = 24,
    PracticeConfig config = noCountdown,
    Duration duration = const Duration(seconds: 60),
    MetronomeSettings metronome = quiet,
  }) async {
    final p = await open(
      tester,
      a: a,
      b: b,
      config: config,
      duration: duration,
      metronome: metronome,
      latency: slow,
    );
    await p.enterFullscreen();
    await p.tapVideo();
    await _hide(p);
    return p;
  }

  group('停下来，控件就出来', () {
    /// 停好了，控件在，过几秒还在；再播 3 秒，照常藏起来。
    Future<void> expectShown(PlayerHarness p) async {
      await p.advance(ms(200));
      expect(p.engine.phase, isIn(_stopped));
      expect(p.chromeVisible, isTrue);
      await p.advance(ms(5000));
      expect(p.engine.phase, isIn(_stopped));
      expect(p.chromeVisible, isTrue, reason: '停着时一直在');
      await p.tapTooltip('播放');
      await _hide(p);
    }

    testWidgets('没设 A、B，播到视频结尾', (tester) async {
      final p = await hidden(tester, a: null, b: null, duration: sec(8));
      await p.advanceUntil(() => p.engine.phase == PracticePhase.finished);
      await expectShown(p);
    });

    testWidgets('节拍改了，分解练习停下从头开始', (tester) async {
      final p = await hidden(
        tester,
        config: noCountdown.copyWith(drillMode: DrillMode.each),
      );
      p.engine.setGrid(const BeatGrid(bpm: 100));
      await expectShown(p);
    });

    for (final (name, config, wait) in [
      ('播放中', noCountdown, null),
      (
        '倒计时中',
        countdown3.copyWith(countdownTrigger: _everyLoop),
        PracticePhase.countdown,
      ),
      ('休息中', noCountdown.copyWith(restSeconds: 5), PracticePhase.resting),
    ]) {
      testWidgets('切到后台：$name', (tester) async {
        final p = await hidden(tester, b: 12, config: config);
        if (wait != null) {
          await p.advanceUntil(() => p.engine.phase == wait);
          await p.advance(ms(500));
          expect(p.chromeVisible, isFalse);
        }
        _toBackground(tester);
        await p.advance(ms(1000));
        _toForeground(tester);
        await expectShown(p);
      });
    }

    testWidgets('点了“撤销”', (tester) async {
      final p = await open(tester, a: 8, b: 24, latency: slow);
      await p.tapTooltip('清除 A、B 点');
      await p.enterFullscreen();
      await p.tapVideo();
      await _hide(p);
      await p.tap(undoButton);
      await p.advance(ms(100));
      expectRange(p, 8, 24);
      await expectShown(p);
    });

    testWidgets('点了提示条上的“校准”', (tester) async {
      final p = await hidden(tester, metronome: ticking);
      useBluetooth(p);
      await p.advance(ms(100));
      await p.tapText('校准');
      await p.advance(ms(300));
      expect(find.byType(CalibrateDialog), findsOneWidget);
      Navigator.of(tester.element(find.byType(CalibrateDialog))).pop();
      await p.advance(ms(300));
      await expectShown(p);
    });

    testWidgets('从别的应用分享进来，又返回', (tester) async {
      final p = await hidden(tester);
      await _share(p);
      Navigator.of(tester.element(find.byType(BiliDownloadPage))).pop();
      await p.advance(ms(500));
      await expectShown(p);
    });

    testWidgets('从别的应用分享进来，换了视频', (tester) async {
      final p = await hidden(tester);
      final old = p.engine;
      await _share(p);
      p.video.duration = const Duration(seconds: 30);
      Navigator.of(tester.element(find.byType(BiliDownloadPage)))
          .pop(p.videoPath);
      await p.settleUntil(
        () => p.engineOrNull != null && p.engine != old,
        '视频没有换',
      );
      await p.advance(ms(2000)); // 新视频自动识别节拍，等它跑完
      await p.settle();
      await expectShown(p);
    });

    testWidgets('还在播着就换了视频：打开后停着，控件也在', (tester) async {
      final p = await hidden(tester);
      final old = p.engine;
      await _share(p);
      p.video.duration = const Duration(seconds: 30);
      // 换掉的时候旧的还在播，不会再有“停下了”的通知。
      old.playFree();
      await p.advance(ms(3500));
      expect(old.phase, PracticePhase.playing);
      Navigator.of(tester.element(find.byType(BiliDownloadPage)))
          .pop(p.videoPath);
      await p.settleUntil(
        () => p.engineOrNull != null && p.engine != old,
        '视频没有换',
      );
      expect(p.engine.phase, PracticePhase.idle);
      await p.advance(ms(500));
      expect(p.chromeVisible, isTrue);
      await p.advance(ms(1500));
      await p.settle();
    });
  });

  group('遥控器停下的，和原来一样', () {
    Future<Remote> remote(
      WidgetTester tester, {
      PracticeConfig config = noCountdown,
    }) async {
      final r = await openRemote(tester, a: 8, b: 24, config: config);
      await r.p.enterFullscreen();
      await r.press(LogicalKeyboardKey.enter);
      await _hide(r.p);
      return r;
    }

    // 离结尾 80 毫秒以内引擎就当播完了。
    for (final early in [80, 90, 100, 120]) {
      testWidgets('播到结尾前 $early 毫秒按上一个：最后停着的话，控件就在', (tester) async {
        final r = await openRemote(tester, duration: sec(8));
        final p = r.p;
        await p.enterFullscreen();
        await r.press(LogicalKeyboardKey.enter);
        await _hide(p);
        await p.advanceUntil(
          () => p.position >= sec(8) - ms(early),
          step: ms(10),
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
        await p.advance(ms(1000), step: ms(10));
        expect(
          p.chromeVisible,
          p.engine.phase != PracticePhase.playing,
          reason: '状态 ${p.engine.phase.name}',
        );
      });
    }

    testWidgets('暂停好了再按从头再来：带出来的控件收回去', (tester) async {
      final r = await remote(tester);
      await r.native(24);
      await r.p.advance(ms(1000));
      expect(r.p.engine.phase, PracticePhase.paused);
      expect(r.p.chromeVisible, isTrue);
      await r.press(LogicalKeyboardKey.f5);
      expect(r.p.chromeVisible, isFalse);
      await _expectNeverShown(r.p, ms(1500));
    });

    testWidgets('连按两下，隔多久都是收回去', (tester) async {
      final r = await remote(tester);
      for (final gap in [100, 120, 200, 300, 440]) {
        await r.p.advance(ms(1000));
        await r.doubleTap(gap: ms(gap));
        expect(r.p.chromeVisible, isFalse, reason: '隔 $gap 毫秒');
        await _expectNeverShown(r.p, ms(1500), reason: '隔 $gap 毫秒');
        expect(r.p.engine.phase, PracticePhase.playing);
      }
    });

    testWidgets('手机慢，第一下还没停好第二下就来了：控件不闪', (tester) async {
      final r = await remote(tester);
      r.p.video.commandLatency = ms(200);
      await r.p.advance(ms(1000));
      await r.doubleTap(gap: ms(100));
      expect(r.p.chromeVisible, isFalse);
      await _expectNeverShown(r.p, ms(1500));
      expect(r.p.engine.phase, PracticePhase.playing);
    });

    for (final (name, config) in [
      ('不倒计时', noCountdown),
      ('倒计时', countdown3.copyWith(countdownTrigger: _everyLoop)),
      ('休息', noCountdown.copyWith(restSeconds: 3)),
      ('分解练习', noCountdown.copyWith(drillMode: DrillMode.each)),
      (
        '分解练习加倒计时',
        countdown3.copyWith(
          countdownTrigger: _everyLoop,
          drillMode: DrillMode.each,
        ),
      ),
    ]) {
      testWidgets('重来、下一个、上一个，等着和播着时按都不带出来：$name', (tester) async {
        final r = await remote(tester, config: config);
        for (final key in [
          LogicalKeyboardKey.f5,
          LogicalKeyboardKey.pageDown,
          LogicalKeyboardKey.pageUp,
        ]) {
          for (final again in [false, true]) {
            final reason = '${key.keyLabel}${again ? '，刚按过一下' : ''}';
            await tester.sendKeyEvent(key);
            await _expectNeverShown(r.p, ms(700), reason: reason);
          }
          await r.p.advanceUntil(
            () => r.p.engine.phase == PracticePhase.playing,
          );
        }
      });
    }
  });

  group('练习中自己停一下的，控件不闪出来', () {
    for (final (name, config) in [
      ('直接跳回 A', noCountdown),
      ('每遍都倒计时', countdown3.copyWith(countdownTrigger: _everyLoop)),
      ('每遍都休息', noCountdown.copyWith(restSeconds: 2)),
      (
        '分解练习自动换步',
        noCountdown.copyWith(repeatCount: 1, drillMode: DrillMode.each),
      ),
      (
        '分解练习，每步倒计时、休息',
        countdown3.copyWith(
          countdownTrigger: _everyLoop,
          restSeconds: 2,
          repeatCount: 1,
          drillMode: DrillMode.each,
        ),
      ),
    ]) {
      testWidgets(name, (tester) async {
        final p = await hidden(tester, a: 8, b: 16, config: config);
        final serial = p.engine.startSerial;
        await p.advanceUntil(() {
          expect(p.engine.phase, isNot(isIn(_stopped)));
          expect(p.chromeVisible, isFalse, reason: '播到 ${p.position}');
          return p.engine.startSerial > serial;
        }, step: ms(10));
        await _expectNeverShown(p, ms(3000));
      });
    }

    testWidgets('改了设置，接着练', (tester) async {
      final p = await hidden(tester);
      p.engine.setSpeed(0.8);
      await _expectNeverShown(p, ms(500));
      p.engine.updateConfig(
        p.engine.config.copyWith(repeatCount: 5, restSeconds: 3),
      );
      await _expectNeverShown(p, ms(500));
      expect(p.engine.phase, PracticePhase.playing);
    });
  });
}

/// 播够 3 秒，控件藏起来。
Future<void> _hide(PlayerHarness p) => p.advanceUntil(
  () => p.engine.phase == PracticePhase.playing && !p.chromeVisible,
  reason: '控件没有藏起来',
);

/// [total] 这么久里，每一帧控件都藏着。
Future<void> _expectNeverShown(
  PlayerHarness p,
  Duration total, {
  String reason = '',
}) async {
  for (var t = Duration.zero; t < total; t += ms(10)) {
    await p.tester.pump(ms(10));
    expect(
      p.chromeVisible,
      isFalse,
      reason: '$reason 过了 $t，状态 ${p.engine.phase.name}',
    );
  }
}

void _toBackground(WidgetTester tester) => [
  AppLifecycleState.inactive,
  AppLifecycleState.hidden,
  AppLifecycleState.paused,
].forEach(tester.binding.handleAppLifecycleStateChanged);

void _toForeground(WidgetTester tester) => [
  AppLifecycleState.hidden,
  AppLifecycleState.inactive,
  AppLifecycleState.resumed,
].forEach(tester.binding.handleAppLifecycleStateChanged);

/// 从别的应用分享过来，打开下载页。文字是空的，不会去解析。
Future<void> _share(PlayerHarness p) async {
  await p.tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'dance_coach/native',
    const StandardMethodCodec().encodeMethodCall(
      const MethodCall('sharedText', ''),
    ),
    (_) {},
  );
  await p.advance(ms(500));
  await p.settle();
  expect(find.byType(BiliDownloadPage), findsOneWidget);
}
