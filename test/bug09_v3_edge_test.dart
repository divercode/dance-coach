// BUG-09 第三版 UT-24 / AC-19 一遍刚放完、正要倒计时或休息时点"退一个八拍"，下一遍从起点开始（2.7 第 10 条）。
// 产品经理写的检查（原样搬进来，原来只打印"判 过 / 不过"，现在不过就失败）。
// 产品经理的一次性检查（只在临时副本里）：两个八拍的段，一遍刚结束、正要倒计时 / 休息的那一小会儿里点"退 / 进一个八拍"。
import 'dart:async';

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/feat07_play.dart';

final Map<int, int> number = {
  for (var n = 1; n <= 8; n++)
    for (final level in ClickLevel.values)
      ClickSound.indexFor(MetronomeSound.voice, n, level): n,
};
void say(String s) => debugPrint('PM| $s');

void main() {
  for (final cmd in [45]) {
    for (final tip in ['退一个八拍', '进一个八拍']) {
      for (final off in [0, 60, 120]) {
        testWidgets('E $cmd $tip $off', (tester) async {
          final p = await open(
            tester,
            a: 12,
            b: 20,
            config: const PracticeConfig(
              countdownType: CountdownType.beats,
              countdownBeats: 4,
              countdownTrigger: CountdownTrigger.everyLoop,
            ),
            duration: sec(120),
            metronome: ticking,
            grid: grid120,
          );
          p.video
            ..seekDecodeFor = ((_) => ms(150))
            ..playLatency = ms(64)
            ..seekThenStart = true
            ..commandLatency = ms(cmd);
          await pressPlay(p);
          await p.advanceUntil(
            () => p.player.playing && p.position > sec(12.1),
            step: ms(20),
          );
          await dragTo(p, 18.6); // 快一点到末尾
          await p.advanceUntil(() => p.position >= sec(19.8), step: ms(8));
          await p.advance(sec(20) - p.position + ms(off), step: ms(8));
          final f = find.byTooltip(tip);
          final phase = p.engine.phase.name;
          final old = p.player.movedAt;
          if (f.evaluate().length == 1) await tester.tapAt(tester.getCenter(f));
          await tester.pump();
          final n0 = p.clicks.length;
          await p.advanceUntil(
            () =>
                p.player.movedAt != null &&
                p.player.movedAt != old &&
                !p.video.clock.now().isBefore(p.player.movedAt!),
            step: ms(16),
          );
          final from = p.player.movedFrom.inMilliseconds;
          await p.advance(ms(1600), step: ms(16));
          final said = [for (final c in p.clicks.skip(n0)) number[c.sound]]
              .join();
          say(
            '判 ${from == 12000 || (off < 0 && from == 16000) ? "过" : "不过"} 命令$cmd $tip 到 B 后 $off ms 点（那时 $phase）：从 $from 开始，念「$said」，第 ${p.engine.loopIndex} 遍',
          );
          expect(
            from == 12000 || (off < 0 && from == 16000),
            isTrue,
            reason: '从 $from 开始',
          );
          unawaited(p.engine.stop());
          await p.advance(ms(600), step: ms(16));
          await tester.pumpWidget(const SizedBox());
          await p.advance(sec(3));
        });
      }
    }
  }
}
