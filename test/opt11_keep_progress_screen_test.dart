// OPT-11 第一批（2.1）页面这一层：停在第几遍的提示（第 7 条）、校准算停下（表里的③）、
// 暂停后微调再播回到起点（表里的②）。跑真正的 PlayerScreen；引擎这一层见
// opt11_keep_progress_test.dart。
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/beat_widgets.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:dance_coach/skin/skin_widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/feat07_play.dart';
import 'support/player_harness.dart';

/// 每一遍倒计时 1 秒，A、B 隔 1 秒：一遍 2 秒，第 7 遍很快就到。
const _every = PracticeConfig(
  countdownSeconds: 1,
  countdownTrigger: CountdownTrigger.everyLoop,
);

const _hint7 = '停在第 7 遍，点播放接着练，点 ⟲ 从头再来';

void main() {
  Future<PlayerHarness> start(
    WidgetTester tester, {
    PracticeConfig config = _every,
    MetronomeSettings metronome = quiet,
    Size size = PhoneSize.narrow,
  }) async {
    final p = await open(
      tester,
      a: 4,
      b: 5,
      config: config,
      metronome: metronome,
      size: size,
    );
    await pressPlay(p);
    return p;
  }

  Future<void> untilLoop(PlayerHarness p, int loop, PracticePhase phase) =>
      p.advanceUntil(
        () => p.engine.loopIndex == loop && p.engine.phase == phase,
        timeout: const Duration(seconds: 60),
      );

  group('UT-17 停在第几遍的提示', () {
    for (final size in [
      PhoneSize.narrow,
      PhoneSize.narrow.flipped,
      const Size(0, 0), // 全屏
    ]) {
      final full = size.isEmpty;
      testWidgets('第 7 遍倒计时里点主按钮：出现，4 秒后收起，不挡主按钮（${full ? '全屏' : size}）', (
        tester,
      ) async {
        final p = await start(
          tester,
          size: full ? PhoneSize.narrow.flipped : size,
        );
        if (full) await p.enterFullscreen();
        await untilLoop(p, 7, PracticePhase.countdown);
        // 全屏的主按钮是底栏上的"取消"。
        final button = full
            ? find.byTooltip('取消')
            : find.byType(SkinPlayButton);
        await p.tap(button);
        await p.advance(ms(100));
        expect(p.engine.phase, PracticePhase.idle);
        expect(noticeOf(tester), _hint7);
        expect(
          p.canHit(full ? find.byTooltip('播放') : find.byType(SkinPlayButton)),
          isTrue,
        );
        await p.advance(ms(4500));
        expect(noticeOf(tester), isNull);
      });
    }

    testWidgets('第 1 遍停下、自己点的暂停：都没有', (tester) async {
      final p = await start(tester);
      await untilLoop(p, 1, PracticePhase.countdown);
      await pressPlay(p);
      await p.advance(ms(100));
      expect(p.engine.phase, PracticePhase.idle);
      expect(noticeOf(tester), isNot(contains('停在')));

      await pressPlay(p);
      await untilLoop(p, 7, PracticePhase.playing);
      await pressPlay(p);
      await p.advance(ms(100));
      expect(p.engine.phase, PracticePhase.paused);
      expect(noticeOf(tester), isNot(contains('停在')));
    });

    testWidgets('分解练习写"停在第 3 步第 2 遍"', (tester) async {
      final p = await open(
        tester,
        a: 4,
        b: 20,
        config: const PracticeConfig(
          countdownType: CountdownType.off,
          repeatCount: 3,
          drillMode: DrillMode.each,
        ),
      );
      await pressPlay(p);
      await p.advanceUntil(
        () => p.engine.drillStepIndex == 2 && p.engine.loopIndex == 2,
        timeout: const Duration(seconds: 60),
      );
      p.tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.inactive,
      );
      p.tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      p.tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await p.advance(ms(300));
      p.tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      p.tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.inactive,
      );
      p.tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      );
      await p.advance(ms(100));
      expect(noticeOf(tester), '停在第 3 步第 2 遍，点播放接着练，点 ⟲ 从头再来');
    });

    testWidgets('切走 30 秒再回来：回来才出现；点播放马上没了', (tester) async {
      final p = await start(tester);
      await untilLoop(p, 7, PracticePhase.playing);
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
        ..handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await p.advance(ms(500));
      expect(p.engine.phase, PracticePhase.idle);
      expect(p.engine.loopIndex, 7);
      expect(noticeOf(tester), isNull, reason: '不在前台时不出');
      await p.advance(const Duration(seconds: 30));
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await p.advance(ms(100));
      expect(noticeOf(tester), _hint7);
      await p.advance(ms(3000));
      expect(noticeOf(tester), _hint7, reason: '从回来时算 4 秒');

      await pressPlay(p);
      await p.advance(ms(50));
      expect(noticeOf(tester), isNot(_hint7));
      expect(p.engine.loopIndex, 7);
    });

    testWidgets('点 ⟲：这句马上没了', (tester) async {
      final p = await start(tester);
      await untilLoop(p, 7, PracticePhase.countdown);
      await pressPlay(p);
      await p.advance(ms(100));
      expect(noticeOf(tester), _hint7);
      await p.tapTooltip('从 A 点重来');
      await p.advance(ms(50));
      expect(noticeOf(tester), isNot(_hint7));
      expect(p.engine.loopIndex, 1);
    });
  });

  testWidgets('UT-01 ③ 播放中点提示条上的"校准"：停下，遍数留着，关掉以后点播放从起点先倒计时', (tester) async {
    final p = await start(tester, metronome: ticking);
    await untilLoop(p, 3, PracticePhase.playing);
    useBluetooth(p);
    await p.advance(ms(100));
    await p.tapText('校准');
    await p.advance(ms(300));
    expect(find.byType(CalibrateDialog), findsOneWidget);
    expect(p.engine.phase, PracticePhase.idle);
    expect(p.engine.loopIndex, 3);
    Navigator.of(tester.element(find.byType(CalibrateDialog))).pop();
    await p.advance(ms(300));
    await pressPlay(p);
    await p.advance(ms(100));
    expect(p.engine.phase, PracticePhase.countdown);
    expect(p.engine.loopIndex, 3);
    expectAt(p, 4);
  });

  testWidgets('UT-05b 暂停后点微调"−0.1"再播：从新的 A 点先倒计时，还是第 7 遍', (tester) async {
    final p = await start(tester);
    await untilLoop(p, 7, PracticePhase.playing);
    await pressPlay(p);
    await p.advance(ms(100));
    expect(p.engine.phase, PracticePhase.paused);
    await p.tapText('−0.1');
    await p.advance(ms(100));
    expect(p.engine.a, ms(3900));
    expect(p.engine.loopIndex, 7);
    await pressPlay(p);
    await p.advance(ms(100));
    expect(p.engine.phase, PracticePhase.countdown);
    expect(p.engine.loopIndex, 7);
    expectAt(p, 3.9);
  });
}
