// BUG-09 第三版 UT-17 / AC-13 短段估计偏大改得回来（2.7 第 3 条）。
// 产品经理验收第二版时写的检查（原样搬进来，原来只打印"判 过 / 不过"，现在不过就失败）。
// 产品经理的一次性检查（只在临时副本里）：只框 1 拍的短段，跳回的估计偏大以后能不能自己改回来（审查员报的）。
// 情形一：这一段已有准的样本，第 6、7 次跳回各多用一会儿（手机卡了两下），之后都正常。
// 情形二：播着设 A、B，这一段没有自己的样本，用别的段的估计，它比真正的大 1.3～1.9 倍。
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/feat07_play.dart';
import 'support/player_harness.dart';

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
void judge(String name, List<String> wrong) {
  say(
    '判 ${wrong.isEmpty ? "过" : "不过"} $name${wrong.isEmpty ? "" : "：${wrong.join("；")}"}',
  );
  expect(wrong, isEmpty, reason: name);
}

class Lap {
  Lap(this.at, this.from);
  final Duration at;
  final Duration from;
}

class Rec {
  Rec(this.p);
  final PlayerHarness p;
  final laps = <Lap>[];
  DateTime? _last;
  int n0 = 0;
  void start() {
    n0 = p.clicks.length;
    laps.clear();
  }

  void tick() {
    final m = p.player.movedAt;
    if (m != null && m != _last) {
      final at = p.now + m.difference(p.video.clock.now());
      if (laps.isNotEmpty && laps.last.at > p.now) laps.removeLast();
      laps.add(Lap(at, p.player.movedFrom));
      _last = m;
    }
  }

  Future<void> run(Duration d) async {
    for (var left = d; left > Duration.zero; left -= ms(5)) {
      await p.advance(ms(5), step: ms(5));
      tick();
    }
  }

  /// 每圈实际比应该的长多少（毫秒）。
  List<int> diff(Duration want) => [
    for (var i = 0; i + 1 < laps.length; i++)
      ((laps[i + 1].at - laps[i].at) - want).inMilliseconds,
  ];

  /// 每圈的第一声比真正走起来晚多少。
  List<String> ones(int first) {
    final cl = p.clicks.skip(n0).toList();
    final out = <String>[];
    for (var i = 0; i < laps.length; i++) {
      int? best;
      for (final c in cl) {
        if (number[c.sound] != first) continue;
        final d = (c.at - laps[i].at).inMilliseconds;
        if (d.abs() < 330 && (best == null || d.abs() < best.abs())) best = d;
      }
      out.add('${best ?? "无"}');
    }
    return out;
  }
}

void main() {
  for (final early in [
    ('偏前70 站稳快', 70, 100, false),
    ('偏前70 慢慢', 70, 800, true),
    ('偏前0', 0, 100, false),
  ]) {
    for (final (bpm, extra) in [
      (90, 160),
      (90, 200),
      (90, 260),
      (100, 140),
      (100, 160),
      (100, 200),
      (120, 160),
      (120, 200),
    ]) {
      testWidgets('K1 $bpm $extra ${early.$1}', (tester) async {
        final beat = 60000 / bpm;
        final grid = BeatGrid(bpm: bpm.toDouble());
        final a = (24 * beat).round(), b = (25 * beat).round();
        final p = await open(
          tester,
          a: a / 1000,
          b: b / 1000,
          config: first4,
          duration: sec(120),
          metronome: ticking,
          grid: grid,
        );
        final t = StartLatencyTracker.instance;
        for (var i = 0; i < 8; i++) {
          t.record(StartKind.resume, ms(64));
          t.record(StartKind.seek, ms(264), a: ms(a));
        }
        final r = Rec(p);
        p.video
          ..seekDecodeFor = ((_) => ms(
            200 + ((r.laps.length == 6 || r.laps.length == 7) ? extra : 0),
          ))
          ..playLatency = ms(64)
          ..seekThenStart = true
          ..earlyReport = ms(early.$2)
          ..earlyFor = ms(early.$3)
          ..earlyGradual = early.$4;
        await pressPlay(p);
        r.start();
        await r.run(ms((beat * 32).round() + 2500));
        final want = ms(b - a);
        final d = r.diff(want);
        final wrong = <String>[];
        for (var i = 12; i < d.length; i++) {
          if (d[i].abs() > 25) wrong.add('第${i + 1}圈差${d[i]}');
        }
        judge(
          'K1 $bpm 拍/分 1 拍 两次慢 $extra ${early.$1}',
          wrong.length > 4 ? [...wrong.take(4), '…共 ${wrong.length} 圈'] : wrong,
        );
        say('   圈长差 ${d.join(" ")}');
        say('   第一声晚 ${r.ones(1).join(" ")}');
        say('   样本 ${t.model.toJson()}');
        await tester.pumpWidget(const SizedBox());
        await p.advance(sec(3));
      });
    }
    for (final (lapMs, est, real) in [
      (500, 396, 264),
      (600, 430, 264),
      (600, 500, 350),
      (667, 430, 264),
      (500, 340, 264),
    ]) {
      testWidgets('K2 $lapMs $est $real ${early.$1}', (tester) async {
        final bpm = 60000 / lapMs;
        final grid = BeatGrid(bpm: bpm);
        final beat = 60000 / bpm;
        final a = (24 * beat).round(), b = (25 * beat).round();
        final p = await open(
          tester,
          a: a / 1000,
          b: b / 1000,
          config: first4,
          duration: sec(120),
          metronome: ticking,
          grid: grid,
        );
        final t = StartLatencyTracker.instance;
        for (var i = 0; i < 8; i++) {
          t.record(StartKind.resume, ms(64));
          t.record(StartKind.seek, ms(est), a: sec(80));
        }
        // 这一段自己停着量过的先不要（播着设 A、B 就是这样）。
        final key = [
          for (final k in t.model.toJson().keys)
            if (k.contains('probe')) k,
        ];
        final r = Rec(p);
        p.video
          ..seekDecodeFor = ((_) => ms(real - 64))
          ..playLatency = ms(64)
          ..seekThenStart = true
          ..earlyReport = ms(early.$2)
          ..earlyFor = ms(early.$3)
          ..earlyGradual = early.$4;
        await pressPlay(p);
        r.start();
        await r.run(ms((beat * 30).round() + 2500));
        final want = ms(b - a);
        final d = r.diff(want);
        final wrong = <String>[];
        for (var i = 8; i < d.length; i++) {
          if (d[i].abs() > 25) wrong.add('第${i + 1}圈差${d[i]}');
        }
        judge(
          'K2 $lapMs ms 的段 别的段 $est 真正 $real ${early.$1} probe=$key',
          wrong.length > 4 ? [...wrong.take(4), '…共 ${wrong.length} 圈'] : wrong,
        );
        say('   圈长差 ${d.join(" ")}');
        say('   第一声晚 ${r.ones(1).join(" ")}');
        say('   样本 ${t.model.toJson()}');
        await tester.pumpWidget(const SizedBox());
        await p.advance(sec(3));
      });
    }
  }
}
