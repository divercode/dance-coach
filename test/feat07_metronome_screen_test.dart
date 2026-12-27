// FEAT-07 UT-07：开着节拍器在各种时刻点退、进、换段、重来、练这个八拍，跑真正的 PlayerScreen，
// 视频播过的每一拍正好念一次。

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/feat07_play.dart';
import 'support/player_harness.dart';

void main() {
  group('UT-07 念拍子：不重复、不漏', () {
    /// 开着节拍器，命令要过一会儿才做完，和真机一样。
    Future<Ear> listen(
      WidgetTester tester, {
      num? a = 8,
      num? b = 12,
      PracticeConfig config = noCountdown,
    }) async => Ear(
      await open(
        tester,
        a: a,
        b: b,
        config: config,
        duration: sec(120),
        metronome: ticking,
        latency: slow,
      ),
    );

    // 每一项在拍子的不同位置都试一遍，包括快到 B、马上要跳回的时候。
    for (final (name, press) in [
      ('往后换段', (PlayerHarness p) => p.tapText('下一段')),
      ('往前换段', (PlayerHarness p) => p.tapText('上一段')),
      ('重来', (PlayerHarness p) => p.tapTooltip('从 A 点重来')),
      ('退一个八拍', (PlayerHarness p) => p.tapTooltip('退一个八拍')),
      ('进一个八拍', (PlayerHarness p) => p.tapTooltip('进一个八拍')),
      ('练这个八拍', (PlayerHarness p) => p.tapText('练这个八拍')),
    ]) {
      testWidgets('播放中$name', (tester) async {
        // 进到最后一个八拍就到头了，范围要长一点。
        final b = name == '进一个八拍' ? 40 : 32;
        for (final past in [0.05, 0.98, 1.6, 3.95, 6.5, 7.4, 7.7, 7.95]) {
          final ear = await listen(tester, a: 24, b: b);
          await pressPlay(ear.p);
          // 引擎提前一点跳回，最后这个位置可能到不了：那就是正在跳回的时候点。
          await ear.p.advanceUntil(
            () =>
                ear.p.position >= sec(24 + past) || ear.p.engine.loopIndex == 2,
          );
          await ear.check(press, reason: '$name，过了 $past 秒');
          await tester.pumpWidget(const SizedBox());
          await ear.p.advance(ms(300));
        }
      });
    }

    for (final (name, config, phase) in [
      ('倒计时', countdown3, PracticePhase.countdown),
      ('休息', noCountdown.copyWith(restSeconds: 1), PracticePhase.resting),
    ]) {
      for (final (what, press) in [
        ('退', (PlayerHarness p) => p.tapTooltip('退一个八拍')),
        ('往后换段', (PlayerHarness p) => p.tapText('下一个八拍')),
        ('重来', (PlayerHarness p) => p.tapTooltip('从 A 点重来')),
      ]) {
        testWidgets('$name快结束时$what', (tester) async {
          for (final left in [400, 250, 150, 100, 60, 20]) {
            final ear = await listen(tester, config: config);
            final p = ear.p;
            await pressPlay(p);
            await p.advanceUntil(() => p.engine.phase == phase);
            final whole = phase == PracticePhase.countdown ? 3000 : 1000;
            await p.advance(ms(whole - left));
            if (p.engine.phase == phase) {
              await ear.check(
                press,
                reason: '$name还剩 $left 毫秒时$what',
                length: ms(whole + 3000), // 又要重新等一次
              );
            } else {
              expect(left, lessThan(60)); // 掐得太准，已经开始了
            }
            await tester.pumpWidget(const SizedBox());
            await p.advance(ms(300));
          }
        });
      }
    }
  });
}

/// 听念数，和视频真正播到每一拍的时刻对照。
class Ear {
  Ear(this.p);

  final PlayerHarness p;

  /// 念的是几：每个声音对应的拍号。
  static final Map<int, int> _number = {
    for (var n = 1; n <= 8; n++)
      for (final level in ClickLevel.values)
        ClickSound.indexFor(MetronomeSound.voice, n, level): n,
  };

  /// [press] 之后听 [length]：视频每播过一拍，正好念一次对的数，一声不多、一声不少。
  Future<void> check(
    Future<void> Function(PlayerHarness p) press, {
    required String reason,
    Duration length = const Duration(milliseconds: 3000),
  }) async {
    // 按下以前已经念出去的收不回来，只看按下以后的。
    final before = p.clicks.length;
    final seeks = p.player.seeks.length;
    await press(p);

    final beats = <({Duration at, int n})>[];
    final end = p.now + length;
    while (p.now < end) {
      final t = p.now;
      final from = p.position;
      await p.advance(ms(10), step: ms(10));
      final to = p.position;
      // 跳转还没做完时播过的是老地方的拍子，不管念没念。
      if (p.player.seeks.length == seeks || !p.player.playing) continue;
      if (to <= from || to - from > ms(50)) continue;
      final k = grid120.beatIndexAt(from - const Duration(microseconds: 1));
      final next = grid120.beatTime(k.floor() + 1);
      if (next >= from && next < to) {
        beats.add((at: t + (next - from), n: grid120.at(next).number));
      }
    }
    expect(beats.length, greaterThanOrEqualTo(4), reason: reason);

    final heard = [
      for (final c in p.clicks.skip(before)) (at: c.at, n: _number[c.sound]!),
    ];
    final all =
        '$reason\n播过：${beats.map((b) => '${b.n}@${b.at.inMilliseconds}').join(' ')}'
        '\n念了：${heard.map((h) => '${h.n}@${h.at.inMilliseconds}').join(' ')}';
    final left = [...heard];
    for (final b in beats) {
      if (b.at > end - ms(150)) continue;
      final i = left.indexWhere(
        (h) => h.n == b.n && (h.at - b.at).abs() <= ms(200),
      );
      expect(i, isNot(-1), reason: '漏念了 ${b.n}：$all');
      left.removeAt(i);
    }
    left.removeWhere((h) => h.at > end - ms(350)); // 下一拍提前念的
    expect(left, isEmpty, reason: '多念了：$all');
  }
}
