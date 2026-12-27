// v0.4.0 整体审查和模拟器测试查出来的播放页小问题，跑真正的 PlayerScreen。
// 对应的规则在需求-BUG06 2.2、2.13，需求-FEAT07 2.3，需求-FEAT08 2.1；全屏停下控件要出来的
// 在 feat06_fullscreen_stop_test.dart。

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:dance_coach/store.dart';
import 'package:dance_coach/ui/bili_download_page.dart';
import 'package:dance_coach/ui/settings_sheet.dart';
import 'package:dance_coach/ui/timeline_bar.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'beat_synth.dart';
import 'support/feat07_play.dart';
import 'support/feat08_remote.dart';
import 'support/player_harness.dart';

const _bpm118 = BeatGrid(bpm: 118);

/// 识别出 120 BPM 的声音。
final Uint8List _music = Int16List.fromList([
  for (final v in synth()) (v.clamp(-1.0, 1.0) * 32767).round(),
]).buffer.asUint8List();

void main() {
  group('识别完节拍的提示不顶掉“撤销”', () {
    testWidgets('练着时识别完，清除 A、B 停下来：“撤销”还在，点了它再说识别那句', (tester) async {
      final v = await _Undetected.open(tester);
      final p = v.p;
      await playTo(p, 10);
      v.sound.complete(_music);
      await v.untilHeld();
      await p.tapTooltip('清除 A、B 点');
      await p.advance(ms(1500));
      expect(noticeOf(tester), '已清除 A、B');
      expect(_gridOf(tester)?.bpm, closeTo(120, 0.5), reason: '识别结果照常用');
      await p.tap(undoButton);
      await p.advance(ms(200));
      expectRange(p, 8.3, 16.2);
      expect(noticeOf(tester), startsWith('已自动识别节拍'));
      await p.tapText('调整');
      await p.advance(ms(500));
      expect(find.byType(SettingsSheet), findsOneWidget);
    });

    testWidgets('练着时识别完，载入段落停下来：同样', (tester) async {
      final v = await _Undetected.open(tester);
      final p = v.p;
      await playTo(p, 10);
      v.sound.complete(_music);
      await v.untilHeld();
      await p.tapTooltip('段落');
      await p.advance(ms(500));
      await p.tapText('副歌');
      await p.advance(ms(1500));
      expect(noticeOf(tester), '已载入“副歌”');
      expect(p.engine.a, sec(20));
      await p.tap(undoButton);
      await p.advance(ms(200));
      expectRange(p, 8.3, 16.2);
      expect(noticeOf(tester), startsWith('已自动识别节拍'));
    });

    for (final (name, sound, says) in [
      ('识别出来了', () => _music, '已自动识别节拍'),
      ('没有声音', () => null, '视频里几乎没有声音'),
      ('读不出声音', () => throw PlatformException(code: 'decode'), '读不出这个视频的声音'),
    ]) {
      testWidgets('先清除、后识别完（$name）：等“撤销”到时间没了再说', (tester) async {
        final v = await _Undetected.open(tester);
        final p = v.p;
        await p.advance(ms(2000));
        await p.tapTooltip('清除 A、B 点');
        await p.advance(ms(500));
        v.sound.complete(Future.sync(sound));
        await v.untilDone();
        await p.advance(ms(500));
        expect(noticeOf(tester), '已清除 A、B');
        await p.advanceUntil(
          () => noticeOf(tester) != '已清除 A、B',
          timeout: const Duration(seconds: 8),
        );
        await p.advance(ms(20));
        expect(noticeOf(tester), startsWith(says));
        await p.advance(ms(9000));
        expect(noticeOf(tester), isNull, reason: '只说一次');
      });
    }

    testWidgets('等着的时候换了视频：不说了', (tester) async {
      final v = await _Undetected.open(tester);
      final p = v.p;
      await p.advance(ms(2000));
      await p.tapTooltip('清除 A、B 点');
      v.sound.complete(_music);
      await v.untilDone();
      expect(noticeOf(tester), '已清除 A、B');
      await _switchVideo(p);
      for (var i = 0; i < 20; i++) {
        await p.advance(ms(500));
        expect(noticeOf(tester) ?? '', isNot(startsWith('已自动识别节拍')));
      }
    });

    testWidgets('最后一遍里识别完：“这段练完了”看得到，没了再说识别那句', (tester) async {
      final v = await _Undetected.open(tester, repeat: 1);
      final p = v.p;
      await playTo(p, 10);
      v.sound.complete(_music);
      await v.untilHeld();
      await practiseToEnd(p);
      await p.advance(ms(20));
      expect(_gridOf(tester)?.bpm, closeTo(120, 0.5), reason: '识别结果照常用');
      expect(noticeOf(tester), kPracticeDoneText);
      await p.advance(ms(3500));
      expect(noticeOf(tester), kPracticeDoneText);
      await p.advance(ms(600));
      expect(noticeOf(tester), startsWith('已自动识别节拍'));
      await p.advance(ms(9000));
      expect(noticeOf(tester), isNull, reason: '只说一次');
    });

    testWidgets('“这段练完了”显示着时识别完，没有声音：也等它没了再说', (tester) async {
      final v = await _Undetected.open(tester, repeat: 1);
      final p = v.p;
      await playTo(p, 10);
      await practiseToEnd(p);
      v.sound.complete(null);
      await p.settle(rounds: 200);
      await p.advance(ms(500));
      expect(noticeOf(tester), kPracticeDoneText);
      await p.advance(ms(3600));
      expect(noticeOf(tester), startsWith('视频里几乎没有声音'));
    });

    testWidgets('“这段练完了”显示着时马上再练：识别那句接着就说', (tester) async {
      final v = await _Undetected.open(tester, repeat: 1);
      final p = v.p;
      await playTo(p, 10);
      v.sound.complete(_music);
      await v.untilHeld();
      await practiseToEnd(p);
      await p.advance(ms(500));
      expect(noticeOf(tester), kPracticeDoneText);
      await p.engine.updateConfig(countdown3);
      await pressPlay(p);
      await p.advanceUntil(() => p.engine.phase == PracticePhase.countdown);
      await p.advance(ms(200));
      expect(noticeOf(tester), startsWith('已自动识别节拍'));
    });

    testWidgets('识别那句刚出来就练完了：“这段练完了”没了再说一次', (tester) async {
      final v = await _Undetected.open(tester, b: 10.3, repeat: 2);
      final p = v.p;
      await playTo(p, 10);
      v.sound.complete(_music);
      await v.untilHeld();
      await v.untilSaid();
      await practiseToEnd(p);
      await p.advance(ms(20));
      expect(noticeOf(tester), kPracticeDoneText);
      await p.advance(ms(3500));
      expect(noticeOf(tester), kPracticeDoneText);
      await p.advance(ms(600));
      expect(noticeOf(tester), startsWith('已自动识别节拍'));
      await p.tapText('调整');
      await p.advance(ms(500));
      expect(find.byType(SettingsSheet), findsOneWidget);
    });

    testWidgets('识别那句显示够 3 秒才练完：看过了，不再说', (tester) async {
      final v = await _Undetected.open(tester, b: 13.3, repeat: 2);
      final p = v.p;
      await playTo(p, 10);
      v.sound.complete(_music);
      await v.untilHeld();
      await v.untilSaid();
      await p.advance(ms(3000));
      expect(noticeOf(tester), startsWith('已自动识别节拍'));
      await practiseToEnd(p);
      await p.advance(ms(20));
      expect(noticeOf(tester), kPracticeDoneText);
      await p.advance(ms(4100));
      expect(noticeOf(tester), isNull);
    });

    testWidgets('提示条上没有“撤销”：照常马上说', (tester) async {
      final v = await _Undetected.open(tester);
      final p = v.p;
      await p.advance(ms(2000));
      v.sound.complete(_music);
      await v.untilDone();
      expect(noticeOf(tester), startsWith('已自动识别节拍'));
    });

    testWidgets('分解练习里引擎说“节拍改了”，“撤销”也跟着留下', (tester) async {
      final sound = Completer<Uint8List?>();
      final p = await open(
        tester,
        a: 8,
        b: 24,
        grid: _bpm118,
        config: noCountdown.copyWith(drillMode: DrillMode.each),
        decodeAudio: () => sound.future,
      );
      await playTo(p, 9);
      await pressPlay(p);
      await p.tapTooltip('练习设置');
      await p.advance(ms(500));
      final auto = find.text('自动识别');
      await Scrollable.ensureVisible(auto.evaluate().single, alignment: 0.5);
      await p.advance(ms(300));
      await p.tap(auto);
      await p.advance(ms(300));
      await p.tapText('识别');
      await p.advance(ms(300));
      await tester.tapAt(const Offset(20, 20));
      await p.advance(ms(500));
      final a = p.engine.a, b = p.engine.b;
      await dragTo(p, 13);
      await p.tapText('A 0:08.0');
      await p.advance(ms(300));
      expect(undoButton, findsOneWidget);
      sound.complete(_music);
      await p.settleUntil(
        () => (_gridOf(tester)!.bpm - 120).abs() < 0.5,
        '没有识别出节拍',
      );
      expect(noticeOf(tester), '节拍改了，从头开始');
      await p.tap(undoButton);
      await p.advance(ms(200));
      expect((p.engine.a, p.engine.b), (a, b));
      expect(noticeOf(tester), '已自动识别节拍，从头开始');
    });
  });

  group('“替换原来的节拍吗”开着时换了视频', () {
    for (final answer in ['替换', '保留原来的']) {
      testWidgets('点“$answer”：新视频不受影响，也不报错', (tester) async {
        final v = await _Undetected.open(tester, old: _bpm118);
        final p = v.p;
        v.sound.complete(_music);
        await p.advance(ms(1600));
        await p.settleUntil(
          () => find.text('已重新识别节拍').evaluate().isNotEmpty,
          '没有问要不要替换',
        );
        await _switchVideo(p, seconds: 50);
        // 新视频上次识别过了，没有节拍。
        expect(find.text('已重新识别节拍'), findsOneWidget);
        // 换系统语言、深色模式这些会让整个 App 重画，对话框也跟着重画。
        tester.element(find.byType(MaterialApp)).markNeedsBuild();
        await p.advance(ms(500));
        expect(tester.takeException(), isNull);
        expect(find.textContaining('原来是 118.0 BPM'), findsOneWidget);
        await p.tapText(answer);
        await p.advance(ms(2000));
        await p.settle();
        expect(tester.takeException(), isNull);
        expect(find.text('已重新识别节拍'), findsNothing);
        expect(_gridOf(tester), isNull);
        expect(noticeOf(tester) ?? '', isNot(contains('识别节拍')));
        final saved = await Store.loadState(Store.videoKey(16, sec(50)));
        expect(saved?.beatGrid, isNull);
        expect(saved?.beatDetected, 'silent');
        // 旧视频也没有写上：下次打开还会再问。
        final old = await p.savedState();
        expect(old!.beatGrid, _bpm118);
        expect(old.beatDetected, isNull);
      });
    }

    testWidgets('没换视频，点“替换”：照常换上', (tester) async {
      final v = await _Undetected.open(tester, old: _bpm118);
      final p = v.p;
      v.sound.complete(_music);
      await p.advance(ms(1600));
      await p.settleUntil(
        () => find.text('已重新识别节拍').evaluate().isNotEmpty,
        '没有问要不要替换',
      );
      await p.tapText('替换');
      await p.advance(ms(200));
      expect(_gridOf(tester)?.bpm, closeTo(120, 0.5));
      expect(noticeOf(tester), startsWith('已自动识别节拍'));
    });
  });

  group('刚点播放、命令还没做完就切后台', () {
    // 点了播放再过 [wait] 毫秒按桌面键：这时引擎还没开始，是停着的样子。
    for (final (name, config, lead, wait) in [
      ('没有倒计时', noCountdown, 0, 20),
      ('有倒计时', countdown3, 0, 20),
      ('蓝牙提前量 300 毫秒', noCountdown, 300, 200),
    ]) {
      testWidgets('$name：回来之前一直停着', (tester) async {
        final p = await open(
          tester,
          a: 8,
          b: 16,
          config: config,
          latency: slow,
          metronome: lead == 0 ? quiet : bluetoothTicking(lead),
        );
        if (lead > 0) useBluetooth(p);
        await p.advance(ms(500));
        await pressPlay(p);
        await p.advance(ms(wait));
        expect(p.engine.phase, PracticePhase.idle);
        _toBackground(tester);
        await p.advance(ms(200)); // 等点过的命令做完
        await expectParked(p, 8);
        _toForeground(tester);
        await expectParked(p, 8);
        await pressPlay(p);
        await p.advanceUntil(() => p.engine.phase == PracticePhase.playing);
        expectFromStart(p, 8, 16);
        await p.advance(ms(500));
        expect(p.player.playing, isTrue);
      });
    }

    testWidgets('暂停着切后台：还是暂停，回来从停的地方接着放', (tester) async {
      final p = await open(tester, a: 8, b: 16, latency: slow);
      await playTo(p, 10);
      await pressPlay(p);
      await p.advance(ms(200));
      final at = p.position;
      _toBackground(tester);
      await p.advance(ms(1000));
      _toForeground(tester);
      expect(p.engine.phase, PracticePhase.paused);
      expect(p.position, at);
      await pressPlay(p);
      await p.advance(ms(300));
      expect(p.engine.phase, PracticePhase.playing);
      expect(p.position, greaterThan(at));
    });
  });

  group('只设一个点，又贴着片头、片尾', () {
    const nearEnd = '已经到片尾了，往前一点再设 A';
    const nearStart = '还在片头，往后一点再设 B';

    // 有网格的会对齐到片尾 60 秒、片头 0 秒的“1”，点的地方本来就在那头半秒以内。
    const end = 59.6, start = 0.4;
    for (final (name, grid) in [('没有网格', null), ('有网格', grid120)]) {
      testWidgets('$name，在片尾设 A：不设，说一声', (tester) async {
        final p = await open(tester, grid: grid);
        await dragTo(p, end);
        await p.tapText('设 A');
        await p.advance(ms(200));
        expect(noticeOf(tester), nearEnd);
        expect((p.engine.a, p.engine.b), (null, null));
        expect(p.position, sec(end), reason: '没设就不跳过去');
        expect(find.text('设 A'), findsOneWidget);
      });

      testWidgets('$name，在片头设 B：不设，说一声', (tester) async {
        final p = await open(tester, grid: grid);
        await dragTo(p, start);
        await p.tapText('设 B');
        await p.advance(ms(200));
        expect(noticeOf(tester), nearStart);
        expect((p.engine.a, p.engine.b), (null, null));
        expect(p.position, sec(start));
        expect(find.text('设 B'), findsOneWidget);
      });
    }

    testWidgets('正好离 0.5 秒：照常设', (tester) async {
      final p = await open(tester, grid: null);
      await dragTo(p, 59.5);
      await p.tapText('设 A');
      expect(p.engine.a, sec(59.5));
      await p.tapTooltip('清除 A、B 点');
      await dragTo(p, 0.5);
      await p.tapText('设 B');
      expect((p.engine.a, p.engine.b), (null, sec(0.5)));
    });

    // 对齐以后贴着那一头了，点的地方却离得不近：再往前、往后挪也还是对齐到那里，所以不对齐。
    const atEnd = '对齐就到片尾了，A 没有对齐';
    const atStart = '对齐就到片头了，B 没有对齐';
    final snapBeat = noCountdown.copyWith(snapMode: SnapMode.beat);
    for (final (name, point, duration, grid, config, at) in [
      // 不到一个八拍，除了片头没有别的“1”。
      ('3 秒的视频，2.9 秒设 B', 'B', 3, grid120, noCountdown, 2.9),
      // 唯一的“1”在片尾。
      (
        '3 秒的视频，0.1 秒设 A',
        'A',
        3,
        const BeatGrid(bpm: 120, downbeat: Duration(milliseconds: 2800)),
        noCountdown,
        0.1,
      ),
      ('8 秒的视频，6.1 秒设 A', 'A', 8, grid120, noCountdown, 6.1),
      ('60 秒的视频，58.5 秒设 A', 'A', 60, grid120, noCountdown, 58.5),
      ('60 秒的视频，1.5 秒设 B', 'B', 60, grid120, noCountdown, 1.5),
      ('正好离片头 0.5 秒设 B', 'B', 60, grid120, noCountdown, 0.5),
      ('按拍对齐，0.6 秒设 B', 'B', 60, const BeatGrid(bpm: 40), snapBeat, 0.6),
    ]) {
      testWidgets('$name：不对齐，设在点的地方', (tester) async {
        final p = await open(
          tester,
          duration: sec(duration),
          grid: grid,
          config: config,
        );
        await dragTo(p, at);
        await p.tapText('设 $point');
        await p.advance(ms(200));
        expect(noticeOf(tester), point == 'A' ? atEnd : atStart);
        expect((
          p.engine.a,
          p.engine.b,
        ), point == 'A' ? (sec(at), null) : (null, sec(at)));
        expect(p.position, sec(at), reason: '没有对齐，画面不动');
      });
    }

    testWidgets('3 秒的视频，边播边设 B：接着播，再设 A 就循环这一段', (tester) async {
      final p = await open(tester, duration: sec(3));
      await playTo(p, 2.5);
      await p.tapText('设 B');
      expect(noticeOf(tester), atStart);
      expect(p.engine.phase, PracticePhase.playing);
      final b = p.engine.b!;
      expect(b.inMilliseconds, inInclusiveRange(2400, 2600));
      await pressPlay(p);
      await dragTo(p, 0.3);
      await p.tapText('设 A');
      expect((p.engine.a, p.engine.b), (Duration.zero, b));
      await playTo(p, 1, loop: 2);
    });

    // 对齐以后 A 到了片尾，照“重新选一段”的规则 B 也要去掉，就只剩片尾的 A 了。
    for (final (name, duration, grid, setB, b, setA) in [
      (
        '3 秒的视频，唯一的“1”在 2.8 秒',
        3,
        const BeatGrid(bpm: 120, downbeat: Duration(milliseconds: 2800)),
        2.9,
        2.8,
        0.1,
      ),
      ('8 秒的视频', 8, grid120, 7.9, 8, 6.1),
      ('60 秒的视频', 60, grid120, 59, 60, 58.5),
    ]) {
      testWidgets('$name，先设 B 再设 A：A 不对齐，B 留着，能循环', (tester) async {
        final p = await open(tester, duration: sec(duration), grid: grid);
        await dragTo(p, setB);
        await p.tapText('设 B');
        expect((p.engine.a, p.engine.b), (null, sec(b)));
        await dragTo(p, setA);
        await p.tapText('设 A');
        await p.advance(ms(200));
        expectRange(p, setA, b);
        expect(noticeOf(tester), atEnd);
        expect(p.position, sec(setA), reason: '没有对齐，画面不动');
        await pressPlay(p);
        await p.advance(ms(4000));
        expect(p.engine.loopIndex, inInclusiveRange(2, 3));
      });
    }

    for (final (name, b, at, a, keepsB, says) in [
      ('点的地方也贴着片尾：不设，B 留着', 60, 59.8, null, true, nearEnd),
      ('B 在前面，点的地方也贴着片尾：同样', 16, 59.9, null, true, nearEnd),
      // 照样重新选一段，只是 A 设在点的地方。
      ('点在 B 后面', 56, 58.5, 58.5, false, 'A 已设好，听到结尾再点设 B'),
      ('点在 B 前面不到 0.5 秒', 59.4, 59.2, 59.2, false, 'A 已设好，听到结尾再点设 B'),
    ]) {
      testWidgets('只有 B，设 A 对齐到了片尾，$name', (tester) async {
        final p = await open(tester, b: b);
        await dragTo(p, at);
        await p.tapText('设 A');
        await p.advance(ms(200));
        expect(noticeOf(tester), says);
        expect(p.engine.a, a == null ? null : sec(a));
        expect(p.engine.b, keepsB ? sec(b) : null);
        expect(p.position, sec(at));
      });
    }

    testWidgets('没有对齐，提示条上还有“撤销”：照样说，按钮留着', (tester) async {
      final p = await open(tester, a: 8, b: 16);
      await p.tapTooltip('清除 A、B 点');
      await dragTo(p, 1.5);
      await p.tapText('设 B');
      expect((p.engine.a, p.engine.b), (null, sec(1.5)));
      expect(noticeOf(tester), atStart);
      await p.tap(undoButton);
      await p.advance(ms(200));
      expectRange(p, 8, 16);
    });

    // A、B 都有时，贴着片头、片尾照原来的规则：重新选一段、交换、拉到 0.5 秒。
    for (final (name, grid, a, b, point, at, then) in [
      ('没有网格，在片尾重设 A', null, 8, 16, 'A', 59.9, (59.9, null)),
      ('有网格，在片尾重设 A', grid120, 8, 16, 'A', 59.9, (60, null)),
      ('B 就在片尾，在它前面一点重设 A', null, 8, 60, 'A', 59.8, (59.5, 60)),
      ('没有网格，在片头重设 B', null, 8, 16, 'B', 0.2, (0.2, 8)),
      ('有网格，在片头重设 B', grid120, 8, 16, 'B', 0.2, (0, 8)),
      ('A 就在片头，在它后面一点重设 B', null, 0, 8, 'B', 0.2, (0, 0.5)),
    ]) {
      testWidgets('A、B 都有，$name：规则不变', (tester) async {
        final p = await open(tester, a: a, b: b, grid: grid);
        await dragTo(p, at);
        await p.tap(find.textContaining('$point 0:'));
        await p.advance(ms(200));
        expect(noticeOf(tester), isNot(anyOf(isNull, nearEnd, nearStart)));
        expect(
          (p.engine.a, p.engine.b),
          (sec(then.$1), then.$2 == null ? null : sec(then.$2!)),
        );
        expect(undoButton, findsOneWidget);
      });
    }

    testWidgets('已经有一个 A，在片尾再设 A：原来的 A 不变', (tester) async {
      final p = await open(tester, a: 8, grid: null);
      await dragTo(p, 59.9);
      await p.tapText('A 0:08.0');
      expect(noticeOf(tester), nearEnd);
      expect((p.engine.a, p.engine.b), (sec(8), null));
    });

    testWidgets('另一个点设好了：规则不变', (tester) async {
      final p = await open(tester, a: 8, grid: null);
      await dragTo(p, 59.9);
      await p.tapText('设 B');
      expectRange(p, 8, 59.9);
      await dragTo(p, 0.2);
      await p.tapText('A 0:08.0');
      expectRange(p, 0.2, 59.9);
    });

    testWidgets('提示条上还有“撤销”：说这句的时候按钮留着', (tester) async {
      final p = await open(tester, a: 8, b: 16, grid: null);
      await p.tapTooltip('清除 A、B 点');
      await dragTo(p, 59.9);
      await p.tapText('设 A');
      expect(noticeOf(tester), nearEnd);
      await p.tap(undoButton);
      await p.advance(ms(200));
      expectRange(p, 8, 16);
    });
  });

  group('普通循环练完停下也说“这段练完了”', () {
    PracticeConfig twice(EndAction end) =>
        noCountdown.copyWith(repeatCount: 2, endAction: end);

    for (final (name, end, at) in [
      ('停在 B', EndAction.stopAtB, 10),
      ('回到 A', EndAction.backToA, 8),
    ]) {
      testWidgets('$name：练够了才说，几秒后收掉', (tester) async {
        final p = await open(tester, a: 8, b: 10, config: twice(end));
        await playTo(p, 9, loop: 2);
        expect(noticeOf(tester), isNull);
        expect(await practiseToEnd(p), [2]);
        expect(noticeOf(tester), '这段练完了');
        await expectParked(p, at);
        await p.advance(ms(3000));
        expect(noticeOf(tester), isNull);
      });
    }

    testWidgets('继续播放：没有停下，不说', (tester) async {
      final p = await open(
        tester,
        a: 8,
        b: 10,
        config: twice(EndAction.continuePlaying),
      );
      await playTo(p, 9, loop: 2);
      for (var i = 0; i < 20; i++) {
        await p.advance(ms(200));
        expect(noticeOf(tester), isNull);
      }
      expect(p.engine.phase, PracticePhase.playing);
      expect(p.position, greaterThan(sec(12)));
    });

    testWidgets('没在练哪一段，播到视频末尾：不说', (tester) async {
      final p = await open(tester);
      await dragTo(p, 59);
      await pressPlay(p);
      await practiseToEnd(p);
      expect(noticeOf(tester), isNull);
    });

    testWidgets('提示条上还有“撤销”：说这句的时候按钮留着', (tester) async {
      final p = await open(
        tester,
        a: 8,
        b: 16,
        grid: null,
        config: noCountdown.copyWith(repeatCount: 1),
      );
      await playTo(p, 9);
      await p.tapText('B 0:16.0');
      expect(p.engine.b, lessThan(sec(9.5)));
      await practiseToEnd(p);
      expect(noticeOf(tester), '这段练完了');
      await p.tap(undoButton);
      await p.advance(ms(200));
      expectRange(p, 8, 16);
    });
  });

  group('“已经是第一步 / 最后一步 / 第一段 / 最后一段了”，接着动了就收掉', () {
    // 逐个练两个八拍，一共 3 步。遥控器按两下之间隔 1 秒，提示本来还要过 3 秒才没。
    const next = LogicalKeyboardKey.pageDown;
    const previous = LogicalKeyboardKey.pageUp;
    const enter = LogicalKeyboardKey.enter;
    const again = LogicalKeyboardKey.f5;
    final drill = noCountdown.copyWith(drillMode: DrillMode.each);

    testWidgets('停在第一步按上一步，再按下一步', (tester) async {
      final r = await openRemote(tester, a: 8, b: 16, config: drill);
      await r.press(previous);
      expect(noticeOf(tester), '已经是第一步了');
      await r.press(next);
      expect(noticeOf(tester), isNull);
      await r.p.advance(ms(200));
      expect(r.p.engine.drillStepIndex, 1);
    });

    for (final (name, key) in [('播放', enter), ('从头再来', again)]) {
      testWidgets('停在最后一步按下一步，再按$name', (tester) async {
        final r = await openRemote(tester, a: 8, b: 16, config: drill);
        await r.press(next);
        await r.press(next);
        await r.press(next);
        expect(noticeOf(tester), '已经是最后一步了');
        await r.press(key);
        expect(noticeOf(tester), isNull);
        await r.p.advance(ms(500));
        expect(r.p.engine.phase, PracticePhase.playing);
      });
    }

    for (final (name, a, key, says) in [
      ('第一段', 0, previous, '已经是第一段了'),
      ('最后一段', 56, next, '已经是最后一段了'),
    ]) {
      testWidgets('停在$name，到头了再按播放', (tester) async {
        final r = await openRemote(tester, a: a, b: a + 4);
        await r.press(key);
        expect(noticeOf(tester), says);
        await r.press(enter);
        expect(noticeOf(tester), isNull);
        await r.p.advance(ms(500));
        expect(r.p.engine.phase, PracticePhase.playing);
      });
    }

    testWidgets('又按了一下还是没动：照样说', (tester) async {
      final r = await openRemote(tester, a: 8, b: 16, config: drill);
      await r.press(previous);
      await r.press(previous);
      expect(noticeOf(tester), '已经是第一步了');
      await r.p.advance(ms(3500));
      expect(noticeOf(tester), '已经是第一步了');
    });

    testWidgets('别的提示不收', (tester) async {
      final r = await openRemote(tester, a: 8, b: 16, config: drill);
      await r.p.tapTooltip('打开节拍器');
      expect(noticeOf(tester), '节拍器已开');
      await r.press(next);
      await r.p.advance(ms(200));
      expect(r.p.engine.drillStepIndex, 1);
      expect(noticeOf(tester), '节拍器已开');
    });

    testWidgets('带“撤销”的不收', (tester) async {
      final r = await openRemote(tester, a: 8, b: 24, config: drill);
      await dragTo(r.p, 13);
      await r.p.tapText('A 0:08.0');
      expect(undoButton, findsOneWidget);
      await r.press(next);
      await r.p.advance(ms(200));
      expect(r.p.engine.drillStepIndex, 1);
      expect(undoButton, findsOneWidget);
    });
  });
}

/// 没识别过节拍的视频（A=8.3、B=[b] 秒，存着一个段落“副歌”）。声音由 [sound] 给，
/// 给了才识别得完；第二次识别（换了视频）当作没有声音。
class _Undetected {
  _Undetected._(this.p, this.sound);

  final PlayerHarness p;
  final Completer<Uint8List?> sound;

  /// [old]：旧版本只存了速度的网格，识别出来要先问。[repeat]：练几遍，0 是一直练。
  static Future<_Undetected> open(
    WidgetTester tester, {
    BeatGrid? old,
    num b = 16.2,
    int repeat = 0,
  }) async {
    final sound = Completer<Uint8List?>();
    var asked = 0;
    final p = await pumpPlayer(
      tester,
      metronome: quiet,
      prefs: {
        Store.videoKey(16, const Duration(seconds: 60)): jsonEncode([
          Segment(
            id: '1',
            name: '副歌',
            a: sec(20),
            b: sec(26),
            config: noCountdown,
          ).toJson(),
        ]),
        'state:${Store.videoKey(16, const Duration(seconds: 50))}': jsonEncode(
          kOpenedBefore.toJson(),
        ),
      },
      decodeAudio: () async => asked++ == 0 ? sound.future : null,
      state: PracticeState(
        a: sec(8.3),
        b: sec(b),
        config: noCountdown.copyWith(repeatCount: repeat),
        beatGrid: old,
        beatGridLegacy: old != null,
      ),
    );
    p.video.commandLatency = slow;
    return _Undetected._(p, sound);
  }

  /// 等到识别做完、结果先存着（正在练）。
  Future<void> untilHeld() => _askUntil('节拍已识别，这一遍练完（或暂停）后就能用');

  /// 练到这一遍结束，识别那句刚出来。
  Future<void> untilSaid() =>
      p.advanceUntil(() => noticeOf(p.tester)?.startsWith('已自动识别节拍') ?? false);

  /// 停着时等识别做完，时间不往前走。
  Future<void> untilDone() async {
    await p.settle(rounds: 200);
    expect(p.engine.phase, PracticePhase.idle);
  }

  Future<void> _askUntil(String says) async {
    for (var i = 0; i < 400; i++) {
      await p.tapTooltip('打开节拍器');
      if (noticeOf(p.tester) == says) return;
      await p.settle(rounds: 1);
    }
    fail('没有识别完');
  }
}

/// 从别的应用分享进来，下载完换成一个 [seconds] 秒的视频。
Future<void> _switchVideo(PlayerHarness p, {int seconds = 30}) async {
  final old = p.engineOrNull;
  await p.tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'dance_coach/native',
    const StandardMethodCodec().encodeMethodCall(
      const MethodCall('sharedText', ''),
    ),
    (_) {},
  );
  await p.advance(ms(500));
  await p.settle();
  p.video.duration = Duration(seconds: seconds);
  Navigator.of(p.tester.element(find.byType(BiliDownloadPage)))
      .pop(p.videoPath);
  await p.settleUntil(
    () => p.engineOrNull != null && p.engineOrNull != old,
    '没有换成新视频',
  );
  await p.advance(ms(300));
  await p.settle();
}

/// 现在的网格，时间轴上画着的那个。
BeatGrid? _gridOf(WidgetTester tester) => tester
    .widget<TimelineBar>(find.byType(TimelineBar, skipOffstage: false))
    .grid;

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
