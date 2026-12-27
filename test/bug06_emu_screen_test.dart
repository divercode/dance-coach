// BUG-06 模拟器走查后补的播放页用例：A、B 对齐到同一个"1"（测试文档 UT-17）。

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/feat07_play.dart';
import 'support/player_harness.dart';

/// 走查时的视频：120 BPM，"1"在 2.9966、6.9966、10.9966……秒，不是整毫秒。
const emuGrid = BeatGrid(bpm: 120, downbeat: Duration(microseconds: 2996600));

/// 一组 4 拍（四拍一组）：每组 2 秒，就是半个八拍。
const halfGrid = BeatGrid(bpm: 120, beatsPerBar: 4);

final snapBeat = noCountdown.copyWith(snapMode: SnapMode.beat);
final snapOff = noCountdown.copyWith(snapMode: SnapMode.off);

const reselectText = 'A 已设好，听到结尾再点设 B';

/// 点设 A、设 B 的按钮，不管上面写的是"设 A"还是时间。
Future<void> setPoint(PlayerHarness p, String letter) =>
    p.tap(find.textContaining(RegExp('^设 $letter\$|^$letter \\d')));

/// 停着时拖到 [seconds] 再点。
Future<void> setAt(PlayerHarness p, String letter, num seconds) async {
  await dragTo(p, seconds);
  await setPoint(p, letter);
  await p.advance(ms(100));
}

/// 播到 [seconds] 时点，不停下来。
Future<void> setWhenAt(PlayerHarness p, String letter, num seconds) async {
  await playTo(p, seconds);
  await setPoint(p, letter);
}

void expectSeconds(Duration? t, num seconds, String reason) => expect(
  t!.inMicroseconds / 1e6,
  closeTo(seconds, 0.002),
  reason: '$reason：$t',
);

void expectAB(PlayerHarness p, num a, num b) {
  expectSeconds(p.engine.a, a, 'A');
  expectSeconds(p.engine.b, b, 'B');
}

void main() {
  group('UT-17 A、B 对齐到同一个"1"', () {
    testWidgets('边播边设：B 改到 A 后面的下一个"1"，提示写清楚是哪一段，不会变成半秒一遍', (tester) async {
      final p = await open(tester, grid: emuGrid);
      await setWhenAt(p, 'A', 5.5);
      expectSeconds(p.engine.a, 6.9966, 'A');
      await setWhenAt(p, 'B', 8.9);
      expectAB(p, 6.9966, 10.9966);
      expect(noticeOf(tester), 'B 离 A 太近，改到了后面：第 2 个八拍');
      expect(p.engine.phase, PracticePhase.playing);
      expect(p.engine.looping, isTrue);
      // 接着播到新的 B 才回头，之后 4 秒一遍。
      await p.advanceUntil(() => p.position >= sec(10.7));
      expect(p.engine.loopIndex, 0);
      await p.advance(ms(14000));
      expect(p.engine.loopIndex, inInclusiveRange(3, 4));
    });

    testWidgets('停着设：B 改到下一个"1"，画面跳到新的 B', (tester) async {
      final p = await open(tester);
      await setAt(p, 'A', 5.5);
      await setAt(p, 'B', 5.7);
      expectRange(p, 4, 8);
      expect(p.position, sec(8));
      expect(noticeOf(tester), 'B 离 A 太近，改到了后面：第 2 个八拍');
    });

    testWidgets('暂停时设也一样', (tester) async {
      final p = await open(tester);
      await setWhenAt(p, 'A', 5.5);
      await pressPlay(p);
      expect(p.engine.phase, PracticePhase.paused);
      await setPoint(p, 'B');
      await p.advance(ms(100));
      expectRange(p, 4, 8);
      expect(p.position, sec(8));
    });

    testWidgets('点设 B 时在 A 前面一点点，对齐到了同一个"1"', (tester) async {
      final p = await open(tester);
      await setAt(p, 'A', 8.5);
      await setAt(p, 'B', 7.5);
      expectRange(p, 8, 12);
      expect(noticeOf(tester), 'B 离 A 太近，改到了后面：第 3 个八拍');
    });

    testWidgets('A 微调过、不在"1"上：B 对齐后跑到 A 前面，也用后面那个', (tester) async {
      final p = await open(tester, a: 4.4);
      await setAt(p, 'B', 5.5);
      expect((p.engine.a, p.engine.b), (sec(4.4), sec(8)));
    });

    testWidgets('明确点在 A 前面另一个"1"上：照旧交换', (tester) async {
      final p = await open(tester, a: 8);
      await setAt(p, 'B', 4.2);
      expectRange(p, 4, 8);
      expect(noticeOf(tester), '已对齐到第 2 个八拍');
    });

    testWidgets('隔得够远：照旧对齐到最近的"1"', (tester) async {
      final p = await open(tester);
      await setAt(p, 'A', 4.3);
      await setAt(p, 'B', 11.6);
      expectRange(p, 4, 12);
      expect(noticeOf(tester), '已对齐到第 4 个八拍');
    });

    testWidgets('四拍一组：用下一个四拍，就是半个八拍', (tester) async {
      final p = await open(tester, grid: halfGrid);
      await setAt(p, 'A', 6.3);
      await setAt(p, 'B', 6.8);
      expectRange(p, 6, 8);
      expect(noticeOf(tester), 'B 离 A 太近，改到了后面：第 4 个四拍');
    });

    testWidgets('按拍对齐：用下一拍', (tester) async {
      final p = await open(tester, config: snapBeat);
      await setAt(p, 'A', 5.1);
      await setAt(p, 'B', 5.2);
      expectRange(p, 5, 5.5);
      expect(noticeOf(tester), 'B 离 A 太近，改到了后面：第 2 个八拍的第 3 拍');
    });

    testWidgets('按拍对齐、一拍不到半秒：挪到够半秒的那一拍，B 不离开拍子', (tester) async {
      const grid = BeatGrid(bpm: 150); // 一拍 0.4 秒
      final p = await open(tester, grid: grid, config: snapBeat);
      await setAt(p, 'A', 4);
      await setAt(p, 'B', 4.4);
      expectRange(p, 4, 4.8);
    });

    testWidgets('重新设 B（A、B 本来都有）：一样挪，能撤销', (tester) async {
      final p = await open(tester, a: 8, b: 16);
      await setAt(p, 'B', 9);
      expectRange(p, 8, 12);
      expect(noticeOf(tester), 'B 离 A 太近，改到了后面：第 3 个八拍');
      expect(undoButton, findsOneWidget);
    });

    testWidgets('上一次的"撤销"还在：说明照样写出来，还能撤销到原来的 A、B', (tester) async {
      final p = await open(tester, a: 4, b: 8);
      await setAt(p, 'A', 9); // 对齐到旧的 B，重新选一段
      expect((p.engine.a, p.engine.b), (sec(8), null));
      expect(undoButton, findsOneWidget);
      await setAt(p, 'B', 9.5);
      expectRange(p, 8, 12);
      expect(noticeOf(tester), 'B 离 A 太近，改到了后面：第 3 个八拍');
      await p.tap(undoButton);
      await p.advance(ms(100));
      expectRange(p, 4, 8);
    });

    testWidgets('视频末尾没有下一个"1"了：用实际位置，提示说清楚', (tester) async {
      final p = await open(tester, duration: sec(14.5));
      await setAt(p, 'A', 12.2);
      await setAt(p, 'B', 13.5);
      expectRange(p, 12, 13.5);
      expect(p.position, sec(13.5), reason: '没有对齐，画面不动');
      expect(noticeOf(tester), '后面没有"1"了，B 没有对齐：第 4 个八拍的 1～3 拍');
    });

    testWidgets('视频末尾边播边设，按拍对齐', (tester) async {
      final p = await open(tester, config: snapBeat, duration: sec(14.45));
      await setAt(p, 'A', 14);
      await setAt(p, 'B', 14.2);
      // 离得不到半秒、后面又放不下：按原来的规则把 A 往前挪。
      expectSeconds(p.engine.b, 14.45, 'B');
      expectSeconds(p.engine.a, 13.95, 'A');
      expect(noticeOf(tester), startsWith('后面没有拍子了，B 没有对齐：'));
    });

    testWidgets('先设 B 后设 A，A 对齐到了 B 上：重新选一段', (tester) async {
      for (final playing in [false, true]) {
        final p = await open(tester);
        if (playing) {
          await setWhenAt(p, 'B', 6.5);
          expect((p.engine.a, p.engine.b), (null, sec(8)));
          await setWhenAt(p, 'A', 7);
          expect(p.engine.phase, PracticePhase.playing);
        } else {
          await setAt(p, 'B', 7);
          await setAt(p, 'A', 6.5);
          expect(p.position, sec(8));
        }
        expect((p.engine.a, p.engine.b), (sec(8), null));
        expect(noticeOf(tester), reselectText);
        // 听到结尾再点设 B，就是完整的一段。
        await setWhenAt(p, 'B', 12.1);
        expectRange(p, 8, 12);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('先设 B 后设 A，A 对齐到 B 后面：也是重新选一段', (tester) async {
      final p = await open(tester, b: 8);
      await setAt(p, 'A', 12.2);
      expect((p.engine.a, p.engine.b), (sec(12), null));
      expect(noticeOf(tester), reselectText);
    });

    testWidgets('先设 B 后设 A，A 在前面的"1"上：和原来一样', (tester) async {
      final p = await open(tester, b: 8);
      await setAt(p, 'A', 4.3);
      expectRange(p, 4, 8);
      expect(noticeOf(tester), '已对齐到第 2 个八拍');
    });

    testWidgets('关着对齐：不到半秒还是拉到半秒，在 A 前面还是交换', (tester) async {
      for (final (config, grid) in [
        (snapOff, grid120),
        (noCountdown, null), // 没有网格
      ]) {
        final p = await open(tester, config: config, grid: grid);
        await setAt(p, 'A', 5.5);
        await setAt(p, 'B', 5.7);
        expectRange(p, 5.5, 6);
        expect(noticeOf(tester), isNull);
        await setAt(p, 'B', 3);
        expectRange(p, 3, 5.5);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('关着对齐：只有 B 时在 B 后面设 A，还是交换', (tester) async {
      for (final (config, grid) in [(snapOff, grid120), (noCountdown, null)]) {
        final p = await open(tester, b: 8, config: config, grid: grid);
        await setAt(p, 'A', 9);
        expectRange(p, 8, 9);
        await tester.pumpWidget(const SizedBox());
      }
    });
  });
}
