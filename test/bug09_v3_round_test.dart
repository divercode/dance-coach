// BUG-09 第三版 UT-21 / AC-16 当场设 A、B 只框一拍，A 带微秒（2.7 第 7 条）。
// 产品经理验收第二版时写的检查（原样搬进来，原来只打印"判 过 / 不过"，现在不过就失败）。
// 产品经理的一次性检查（只在临时副本里）：当场对齐设的 A 带微秒（grid.beatTime(k)），有的往上进了不到 1 微秒。
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/feat07_play.dart';

final Map<int, int> number = {
  for (var n = 1; n <= 8; n++)
    for (final level in ClickLevel.values)
      ClickSound.indexFor(MetronomeSound.voice, n, level): n,
};
const first4 = PracticeConfig(
  countdownType: CountdownType.beats,
  countdownBeats: 4,
  countdownTrigger: CountdownTrigger.firstLoopOnly,
);
void say(String s) => debugPrint('PM| $s');

void main() {
  for (final (bpm, beats, jump) in [
    (110.0, 1, 264),
    (95.0, 1, 264),
    (87.0, 1, 264),
    (110.0, 2, 264),
    (110.0, 2, 560),
    (127.35, 2, 264),
    (127.35, 8, 264),
  ]) {
    for (final up in [true, false]) {
      testWidgets('R $bpm $beats $jump $up', (tester) async {
        final grid = BeatGrid(bpm: bpm);
        var k = 24; // a beat whose time was rounded up (or not)
        while (((grid.beatIndexAt(grid.beatTime(k)).ceil() != k) != up) ||
            k % 8 != 0) {
          k++;
          if (k > 4000) break;
        }
        if (k > 4000) {
          say('$bpm：没有这种拍子 up=$up');
          return;
        }
        while (grid.beatTime(k) > sec(110)) {
          k -= 8;
          if (((grid.beatIndexAt(grid.beatTime(k)).ceil() != k) != up)) {
            continue;
          }
        }
        final a = grid.beatTime(k), b = grid.beatTime(k + beats);
        final p = await open(
          tester,
          a: a.inMilliseconds / 1000,
          b: b.inMilliseconds / 1000,
          config: first4,
          duration: sec(120),
          metronome: ticking,
          grid: grid,
        );
        final t = StartLatencyTracker.instance;
        for (var i = 0; i < 8; i++) {
          t.record(StartKind.resume, ms(64));
          t.record(StartKind.seek, Duration(milliseconds: jump), a: a);
        }
        p.video
          ..seekDecodeFor = ((_) => Duration(milliseconds: jump - 64))
          ..playLatency = ms(64)
          ..seekThenStart = true
          ..earlyReport = ms(70)
          ..earlyFor = ms(100);
        p.engine.setRange(a, b);
        await p.advance(ms(300));
        final n0 = p.clicks.length;
        final laps = <Duration>[];
        DateTime? last;
        await pressPlay(p);
        final want = b - a;
        for (
          var left = sec(6) + want * 9;
          left > Duration.zero;
          left -= ms(5)
        ) {
          await p.advance(ms(5), step: ms(5));
          final m = p.player.movedAt;
          if (m != null && m != last) {
            laps.add(p.now + m.difference(p.video.clock.now()));
            last = m;
          }
        }
        final diff = [
          for (var i = 1; i < laps.length; i++)
            (laps[i] - laps[i - 1] - want).inMilliseconds,
        ];
        final ones = <String>[];
        for (final l in laps) {
          int? best;
          for (final c in p.clicks.skip(n0)) {
            if (number[c.sound] != 1) continue;
            final d = (c.at - l).inMilliseconds;
            if (d.abs() < 330 && (best == null || d.abs() < best.abs())) {
              best = d;
            }
          }
          ones.add('${best ?? "无"}');
        }
        for (final d in diff.skip(1)) {
          expect(d.abs(), lessThanOrEqualTo(15), reason: '每圈比该有的长 $diff');
        }
        say(
          '$bpm 拍/分 $beats 拍，跳回 $jump，A 第 $k 拍 ${up ? "往上进了" : "没进"}（${a.inMicroseconds}）：每圈比该有的长 $diff；"一"差 $ones',
        );
        await tester.pumpWidget(const SizedBox());
        await p.advance(sec(3));
      });
    }
  }
}
