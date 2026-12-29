// UT-25（BUG-09 测试文档 5.2）：随机的速度、段长、提前量、倒计时、休息、分解练习、播放器快慢，
// 随机点 4～8 下按钮，用假时钟核对每一声。真正的画面在哪、每个数就该在哪一刻念；漏念、重念、
// 多念、差太多都算不过。种子固定，不过时打印种子和整个经过。
//
// 多跑一些：flutter test --dart-define=FROM=0 --dart-define=SEEDS=700 test/bug09_random_test.dart
// 看某一种的全部经过：--dart-define=FROM=434 --dart-define=SEEDS=1 --dart-define=VERBOSE=true
import 'dart:math';

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/feat07_play.dart';
import 'support/player_harness.dart';

const int kFrom = int.fromEnvironment('FROM', defaultValue: 0);
const int kSeeds = int.fromEnvironment('SEEDS', defaultValue: 50);
const bool kVerbose = bool.fromEnvironment('VERBOSE');

final Map<int, int> number = {
  for (var n = 1; n <= 8; n++)
    for (final level in ClickLevel.values)
      ClickSound.indexFor(MetronomeSound.voice, n, level): n,
};
const onset = {1: 25, 2: 0, 3: 50, 4: 50, 5: 20, 6: 45, 7: 90, 8: 40};
void say(String s) => debugPrint('PM| $s');
double msd(Duration d) => d.inMicroseconds / 1000;

/// 一段连续的画面：从哪一刻、哪个位置走起来，怎么走的，怎么结束的。
class Run {
  Run(this.at, this.from, this.how, this.settledMs);
  final Duration at, from;
  final String how; // 怎么开始的
  final double settledMs; // 走起来以前最后一次用户操作离现在多久
  final List<(Duration, Duration, double)> track = []; // 时刻、位置、速度
  Duration? end; // 结束的时刻
  bool byUser = false;
  Duration get loopB {
    var v = bs.first.$2;
    final e = end;
    for (final (at, b) in bs) {
      if (e == null || at <= e - ms(150)) v = b;
    }
    return v;
  }

  final bs = <(Duration, Duration)>[];
  double get sp {
    if (track.length < 4) return track.last.$3;
    final a = track[track.length > 8 ? track.length - 8 : 1], b = track.last;
    final dt = (b.$1 - a.$1).inMicroseconds;
    if (dt <= 0) return track.last.$3;
    final v = (b.$2 - a.$2).inMicroseconds / dt;
    return v < 0.2 ? track.last.$3 : v;
  }

  final List<Duration> speedChanges = [];
  int lead = 0;
}

class Expect {
  Expect(this.run, this.beat, this.n, this.at, this.must, this.why);
  final Run run;
  final int beat, n;
  final Duration at;
  final bool must;
  final String why;
  final List<Duration> got = [];
}

class Fuzz {
  Fuzz(this.p, this.grid, this.lead, this.f, this.drain);
  final int drain;
  final PlayerHarness p;
  final BeatGrid grid;
  final int lead;
  final int f;
  final runs = <Run>[];
  DateTime? _last;
  bool _acted = false;
  String _how = '开始';
  Duration _lastAct = Duration.zero;
  Run? _cur;
  final phases = <(Duration, PracticePhase)>[];
  final log = <String>[];
  double _speed = 1;

  void act(String what, {bool ends = true}) {
    log.add('${msd(p.now).round()} $what');
    _how = what;
    _lastAct = p.now;
    if (ends) _acted = true;
    if (!ends && what.endsWith('一点')) _cur?.speedChanges.add(p.now);
  }

  void _tick() {
    if (_acted &&
        _cur != null &&
        _cur!.at < _lastAct &&
        p.now - _lastAct > ms(_how == '拖' ? 900 : 300)) {
      _acted = false; // 点了没反应（到头了）
    }
    final e = p.engine;
    if (phases.isEmpty || phases.last.$2 != e.phase) {
      phases.add((p.now, e.phase));
    }
    final m = p.player.movedAt;
    final cur = _cur;
    if (cur != null && (m == null || m != _last)) {
      cur.end = p.now;
      cur.byUser = _acted || p.now - _lastAct < ms(300);
      _cur = null;
    }
    if (m != null && m != _last) {
      final at = p.now + m.difference(p.video.clock.now());
      if (at <= p.now) {
        final r = Run(
          at,
          p.player.movedFrom,
          _acted ? _how : '跳回',
          msd(p.now - _lastAct),
        );
        r.lead = lead;
        r.bs.add((at, p.engine.looping ? p.engine.loopB : p.player.duration));
        r.track.add((at, p.player.movedFrom, p.player.speed));
        runs.add(r);
        _cur = r;
        _last = m;
        _acted = false;
        _speed = p.player.speed;
      }
    }
    final c = _cur;
    if (c != null) {
      if (p.player.speed != _speed) {
        c.speedChanges.add(p.now);
        _speed = p.player.speed;
      }
      c.track.add((p.now, p.player.truePosition, p.player.speed));
      c.bs.add((p.now, e.looping ? e.loopB : p.player.duration));
    }
  }

  Future<void> run(Duration d) async {
    for (var left = d; left > Duration.zero; left -= ms(f)) {
      await p.advance(ms(f), step: ms(f));
      _tick();
    }
  }

  /// 画面播到 [v] 的时刻（最后一点之后按最后的速度往后推）。
  Duration timeOf(Run r, Duration v) {
    for (var i = 1; i < r.track.length; i++) {
      final a = r.track[i - 1], b = r.track[i];
      if (b.$2 >= v && b.$2 > a.$2) {
        final k = (v - a.$2).inMicroseconds / (b.$2 - a.$2).inMicroseconds;
        return a.$1 + (b.$1 - a.$1) * k;
      }
    }
    final l = r.track.last;
    return l.$1 + (v - l.$2) * (1 / r.sp);
  }

  PracticePhase phaseAt(Duration t) {
    var v = phases.first.$2;
    for (final (at, x) in phases) {
      if (at <= t) v = x;
    }
    return v;
  }

  /// 对一遍：返回不对的。
  List<String> check({
    required int from,
    required double tolMs,
    required bool exact,
  }) {
    final out = <String>[];
    final exp = <Expect>[];
    final stop = p.now;
    double at0(String l) => double.parse(l.split(' ').first);
    final drags = [
      for (final l in log)
        if (l.endsWith('拖')) at0(l),
    ];
    final speeds = [
      for (final l in log)
        if (l.endsWith('一点') || l.endsWith('改速度')) at0(l),
    ];
    final presses = [
      for (final l in log)
        if (!l.endsWith('一点')) at0(l),
    ];
    bool dragged(double t) => drags.any((d) => t > d - 100 && t < d + 1200);
    // 没有样本、也没有停着量过的第一次跳回（需求 2.8）：每个起点只有一次。
    bool blind(int i) {
      final r = runs[i];
      if (exact || r.how != '跳回') return false;
      bool lost(Run x) =>
          speeds.any((s) => s > msd(x.at) - 700 && s < msd(x.at) + 350);
      if (runs
          .take(i)
          .any((x) => x.how == '跳回' && x.from == r.from && !lost(x))) {
        return false;
      }
      var since = Duration.zero;
      for (final x in runs.take(i)) {
        if (x.from != r.from && x.how != '接着播' && x.end != null) since = x.end!;
      }
      return !phases.any(
        (e) =>
            (e.$2 == PracticePhase.countdown ||
                e.$2 == PracticePhase.resting) &&
            e.$1 >= since &&
            e.$1 < r.at,
      );
    }

    for (var i = 0; i < runs.length; i++) {
      final r = runs[i];
      final end = r.end ?? stop;
      final lastPos = r.track.last.$2;
      // 最后一遍放完就停的：提前量大、歌快时，B 点以后那一个会先念出来（需求 2.8），不算错。
      final done =
          r.end != null &&
          phases.any(
            (x) =>
                x.$2 == PracticePhase.finished &&
                x.$1 >= r.end! - ms(20) &&
                x.$1 <= r.end! + ms(2 * f + 60),
          );
      final upto = r.end == null || r.byUser
          ? lastPos + ms(400)
          : r.loopB + ms(done ? ((lead + 100) * r.sp).round() : 2);
      final k0 = (grid.beatIndexAt(r.from) - 0.2).ceil();
      final noSample = blind(i);
      var cut = msd(end);
      if (r.byUser) {
        for (final t in presses) {
          if (t <= msd(end) && t > msd(r.at)) cut = t;
        }
      } // 点下去的时刻
      for (var k = k0; grid.beatTime(k) < upto; k++) {
        final bt = grid.beatTime(k);
        final n = grid.beat(k).number;
        final sp = r.sp;
        if (bt <
            r.from - ms(((r.how == '接着播' ? 26 + drain : 26) * sp).round())) {
          continue;
        }
        final t = timeOf(r, bt < r.from ? r.from : bt);
        final at = t - ms(r.lead + onset[n]!);
        var must = true;
        var why = '';
        if (bt < r.from - ms(2)) {
          must = false;
          why = '起点前一点';
        }
        if (bt > r.loopB - ms(2)) {
          must = false;
          why = r.end != null && !r.byUser ? 'B 上的' : 'B 以后';
        }
        if ((r.end == null || r.byUser) && msd(at) > cut - 60) {
          must = false;
          why = '快停了';
        }
        if (noSample && k < k0 + 3) {
          must = false;
          why = '没有样本的第一次跳回';
        }
        if (dragged(msd(at)) || dragged(msd(t))) {
          must = false;
          why = '拖动前后';
        }
        for (final s in [for (final x in r.speedChanges) msd(x), ...speeds]) {
          if (msd(t) > s - 100 && msd(t) < s + 2600) {
            must = false;
            why = '刚换速度';
          }
        }
        exp.add(Expect(r, k, n, at, must, why));
      }
    }
    final beatMs = 60000 / grid.bpm;
    bool isKnown(Run x) =>
        x.how != '跳回' &&
        x.end != null &&
        x.from > x.loopB - ms((1.1 * beatMs).round());
    for (final c in p.clicks.skip(from)) {
      final n = number[c.sound];
      if (n == null) continue;
      Expect? best;
      var bd = 1e9;
      for (final e in exp) {
        if (e.n != n) continue;
        final d = msd(c.at - e.at).abs() + (e.must ? 0 : 80);
        if (d < bd) {
          bd = d;
          best = e;
        }
      }
      final sp = best?.run.sp ?? 1;
      if (best != null &&
          (bd <= 0.45 * beatMs / sp + (best.must ? 0 : 80) ||
              (best.why == '没有样本的第一次跳回' && bd <= 400))) {
        best.got.add(c.at);
        continue;
      }
      if (phaseAt(c.at) == PracticePhase.countdown ||
          phaseAt(c.at + ms(f + 10)) == PracticePhase.countdown ||
          phaseAt(c.at) == PracticePhase.resting) {
        continue;
      }
      if (runs.any((x) => isKnown(x) && (msd(c.at - x.at)).abs() < 700)) {
        out.add('（已知：最后一拍里继续）多一声"$n"');
        continue;
      }
      final acts = [for (final l in log) int.parse(l.split(' ').first)];
      if (acts.any((t) => msd(c.at) > t - 350 && msd(c.at) < t + 60)) {
        continue; // 刚排好就被点掉了
      }
      if (dragged(msd(c.at))) continue;
      if (c.at > stop - ms(1200)) continue;
      final near = [
        for (final e in exp)
          if (msd(c.at - e.at).abs() < 1.2 * beatMs / (e.run.track.last.$3))
            '${e.n}@${msd(e.at).round()}',
      ].join(' ');
      out.add('多念"$n"@${msd(c.at).round()}（附近该念 $near）');
    }
    for (final e in exp) {
      if (e.why != 'B 上的' || e.got.isEmpty) continue;
      final i = runs.indexOf(e.run);
      if (i + 1 >= runs.length) continue;
      for (final x in exp) {
        if (x.run == runs[i + 1] &&
            !const ['B 上的', 'B 以后', '起点前一点'].contains(x.why) &&
            x.n == e.n &&
            x.got.isEmpty &&
            msd(x.at - e.got.first).abs() < beatMs / e.run.sp) {
          x.got.add(e.got.removeLast());
          break;
        }
      }
    }
    bool known(Run r) {
      final i = runs.indexOf(r);
      bool last(Run x) =>
          x.how != '跳回' &&
          x.end != null &&
          x.from > x.loopB - ms((1.1 * beatMs).round());
      return last(r) || (i > 0 && last(runs[i - 1]));
    }

    for (final e in exp) {
      if (known(e.run)) {
        if (e.got.length != 1 && e.must) {
          out.add('（已知：最后一拍里继续）"${e.n}" ${e.got.length} 声');
        }
        continue;
      }
      final where =
          '第${runs.indexOf(e.run) + 1}段(${e.run.how})第${e.beat - (grid.beatIndexAt(e.run.from) - 0.2).ceil() + 1}拍';
      if (e.got.isEmpty) {
        if (e.must) out.add('漏念"${e.n}"@${msd(e.at).round()} $where');
        continue;
      }
      final split =
          e.got.length > 1 &&
          presses.any(
            (t) => t >= msd(e.got.first) - 1 && t <= msd(e.got[1]) + 20,
          );
      final said =
          split && (e.got.last - e.at).abs() < (e.got.first - e.at).abs()
          ? e.got.last
          : e.got.first;
      final g0 = msd(said);
      if (dragged(g0) ||
          e.why == '起点前一点' ||
          (!e.must && presses.any((t) => g0 > t - 350 && g0 < t + 60))) {
        continue;
      }
      if (e.why == 'B 上的' &&
          phases.any(
            (x) =>
                x.$2 == PracticePhase.finished &&
                x.$1 >= e.run.end! - ms(20) &&
                x.$1 <= e.run.end! + ms(2 * f + 60),
          )) {
        continue; // 最后一遍：B 点念一声是对的
      }
      if (e.why == 'B 上的' &&
          runs.last == e.run &&
          e.run.end! > stop - ms(1200)) {
        continue; // 正要跳回时模拟就结束了
      }
      if (e.why == 'B 上的' && msd(e.got.first - e.at).abs() < 60) {
        final next = phaseAt(e.run.end! + ms(2 * f + 50));
        if (next == PracticePhase.countdown || next == PracticePhase.resting) {
          out.add('倒计时、休息前多念 B 上的"${e.n}"@${msd(e.got.first).round()} $where');
        } else if (next == PracticePhase.playing) {
          out.add('跳回前多念 B 上的"${e.n}"@${msd(e.got.first).round()} $where');
        }
      }
      if (e.got.length > 1 &&
          !presses.any(
            (t) => t >= msd(e.got.first) && t <= msd(e.got[1]) + 20,
          )) {
        out.add(
          '重念"${e.n}"@${[for (final g in e.got) msd(g).round()].join("、")} $where${e.why.isEmpty ? "" : "（${e.why}）"}',
        );
      }
      if (e.must) {
        final d = msd(said - e.at);
        if (d.abs() > tolMs) {
          out.add(
            '偏"${e.n}"${d > 0 ? "+" : ""}${d.round()}@${msd(e.at).round()} $where',
          );
        }
      }
    }
    return out;
  }
}

Future<bool> tapTip(PlayerHarness p, String tip) async {
  final f = find.byTooltip(tip);
  if (f.evaluate().length != 1 || !p.canHit(f)) return false;
  await p.tester.tapAt(p.tester.getCenter(f));
  return true;
}

void main() {
  for (var seed = kFrom; seed < kFrom + kSeeds; seed++) {
    testWidgets('乱点 $seed', (tester) async {
      final r = Random(seed * 7919 + 17);
      T pick<T>(List<T> v) => v[r.nextInt(v.length)];
      final exact = r.nextBool(); // 精确：每处跳回一样慢，样本是对的，差一点都算
      final bpm = pick([90.0, 104.0, 120.0, 132.0, 138.0, 150.0, 172.0]);
      final beat = 60 / bpm;
      final grid = BeatGrid(
        bpm: bpm,
        downbeat: ms(r.nextInt((beat * 1000).round())),
      );
      final speed = pick([1.0, 1.0, 1.0, 0.75, 0.5, 1.25]);
      final beats = pick([2, 3, 4, 6, 8, 8, 8, 10, 16, 16, 24]);
      final k0 = pick([8, 16, 16, 24, 17, 20]);
      final a = ms(grid.beatTime(k0).inMilliseconds);
      final b = ms(grid.beatTime(k0 + beats).inMilliseconds);
      final longLoop = (b - a).inMilliseconds / speed > 1500;
      final lead = longLoop ? pick([0, 0, 60, 90, 200]) : pick([0, 60]);
      final trigger = pick([
        CountdownTrigger.firstLoopOnly,
        CountdownTrigger.firstLoopOnly,
        CountdownTrigger.everyLoop,
      ]);
      final count = pick([
        CountdownType.off,
        CountdownType.off,
        CountdownType.beats,
        CountdownType.beats,
      ]);
      final drill = beats >= 10
          ? pick([DrillMode.off, DrillMode.each, DrillMode.build])
          : DrillMode.off;
      final early = pick([0.0, 0.0, 0.0, 0.5, 1.0]);
      final rest = pick([0, 0, 0, 0, 1]);
      final rep = pick([0, 0, 2, 3]);
      final cmd = pick([0, 20, 45]);
      final d = pick([0, 70, 85]);
      final slowly = r.nextBool();
      final drain = pick([0, 70]);
      final play = pick([40, 64, 64]);
      final f = pick([16, 16, 16, 8, 33]);
      final gop = pick([1000, 2000, 5000]);
      final config = PracticeConfig(
        speed: speed,
        repeatCount: rep,
        restSeconds: rest,
        leadInSeconds: early,
        countdownType: count,
        countdownBeats: 4,
        countdownTrigger: trigger,
        drillMode: drill,
        endAction: pick([
          EndAction.stopAtB,
          EndAction.backToA,
          EndAction.continuePlaying,
        ]),
      );
      final p = await open(
        tester,
        a: a.inMicroseconds / 1e6,
        b: b.inMicroseconds / 1e6,
        config: config,
        duration: sec(120),
        metronome: ticking.copyWith(soundLeadMs: lead),
        grid: grid,
      );
      Duration dec(Duration t) {
        if (exact) return ms(150);
        final key = (t.inMilliseconds ~/ gop) * gop;
        return Duration(
          microseconds:
              ((65 + 1.5 * (t.inMilliseconds - key) * 30 / 1000) * 1000)
                  .round(),
        );
      }

      p.video
        ..seekDecodeFor = dec
        ..playLatency = ms(play)
        ..seekThenStart = true
        ..earlyReport = ms(d)
        ..earlyFor = ms(100)
        ..earlyGradual = slowly
        ..commandLatency = ms(cmd)
        ..pauseDrain = ms(drain);
      if (exact) {
        final t = StartLatencyTracker.instance;
        for (var i = 0; i < 4; i++) {
          t.record(StartKind.resume, ms(play + cmd));
          t.record(StartKind.seek, ms(cmd + 150 + play), a: a);
          for (final k in StartKind.values) {
            if (k.name == 'cont') t.record(k, ms(play + cmd - drain));
          }
        }
      }
      final z = Fuzz(p, grid, lead, f, drain);
      final n0 = p.clicks.length;
      z.act('播放');
      await pressPlay(p);
      await z.run(ms(800 + r.nextInt(5000)));
      final steps = 4 + r.nextInt(5);
      for (var i = 0; i < steps; i++) {
        final playing = p.engine.phase == PracticePhase.playing;
        final counting =
            p.engine.phase == PracticePhase.countdown ||
            p.engine.phase == PracticePhase.resting;
        var what = pick([
          '停',
          '停',
          '停',
          '重来',
          '退八',
          '进八',
          '上段',
          '下段',
          '慢',
          '快',
          '等',
          '上步',
          '下步',
          '拖',
          '帧',
          '练这个',
        ]);
        if (counting && what != '重来') what = '等';
        if (!playing && !counting) {
          what = pick(['播', '播', '播', '重来', '慢', '拖', '帧', '退八']);
        }
        switch (what) {
          case '停':
            z.act('暂停');
            await pressPlay(p);
            await z.run(ms(pick([120, 300, 700, 2500])));
            if (r.nextInt(5) == 0 && await tapTip(p, pick(['慢一点', '快一点']))) {
              z.act('停着改速度');
              await z.run(ms(pick([30, 400])));
            }
            z.act('接着播');
            await pressPlay(p);
          case '播':
            z.act('播放');
            await pressPlay(p);
          case '重来':
            if (await tapTip(p, '从 A 点重来')) z.act('重来');
          case '退八':
            if (await tapTip(p, '退一个八拍')) z.act('退八');
          case '进八':
            if (await tapTip(p, '进一个八拍')) z.act('进八');
          case '上段':
            if (await tapTip(p, '上一段')) z.act('上段');
          case '下段':
            if (await tapTip(p, '下一段')) z.act('下段');
          case '上步':
            if (await tapTip(p, '上一步')) z.act('上步');
          case '下步':
            if (await tapTip(p, '下一步')) z.act('下步');
          case '慢':
            if (await tapTip(p, '慢一点')) z.act('慢一点', ends: !playing);
          case '快':
            if (await tapTip(p, '快一点')) z.act('快一点', ends: !playing);
          case '拖':
            z.act('拖');
            await dragTo(
              p,
              msd(a) / 1000 + r.nextDouble() * (msd(b) - msd(a)) / 1000,
            );
          case '帧':
            if (await tapTip(p, pick(['上一帧', '下一帧']))) z.act('帧');
          case '练这个':
            break;
        }
        await z.run(ms(pick([250, 900, 2500, 4000, 6000]) + r.nextInt(400)));
      }
      // 每一拍 45ms 以内（精确），不精确的只看差得离谱的。
      final wrong = z.check(from: n0, tolMs: exact ? 45 : 170, exact: exact);
      final head =
          '$seed ${exact ? "精确" : "一般"} ${bpm.round()}BPM $speed× $beats拍 A=${a.inMilliseconds} 提前$lead 倒计时${count.name}/${trigger.name} 分解${drill.name} 早$early 休$rest 遍$rep 命令$cmd 偏前$d${slowly ? "慢" : ""} 余音$drain 起播$play 帧$f gop$gop';
      final real = [
        for (final w in wrong)
          if (!w.startsWith('（已知')) w,
      ];
      // 平时不出声；不过的，或者带 VERBOSE 时才打印经过。
      if (real.isNotEmpty || kVerbose) {
        say('${real.isEmpty ? "过" : "不过"} $head 段数${z.runs.length}');
        say('   操作 ${z.log.join(" | ")}');
        for (final w in wrong.take(12)) {
          say('   · $w');
        }
        if (kVerbose) {
          for (final x in z.runs) {
            say(
              '   段 ${msd(x.at).round()} 从${x.from.inMilliseconds} ${x.how} 到${x.end == null ? "" : msd(x.end!).round()} ${x.byUser ? "人停" : "自己"}',
            );
          }
          say(
            '   念 ${[for (final c in p.clicks.skip(n0)) '${number[c.sound] ?? "?"}@${msd(c.at).round()}'].join(" ")}',
          );
          say(
            '   状态 ${[for (final (t, x) in z.phases) '${msd(t).round()}${x.name}'].join(" ")}',
          );
        }
      }
      p.engine.stop();
      await p.advance(ms(600), step: ms(20));
      await tester.pumpWidget(const SizedBox());
      await p.advance(sec(3));
      expect(real, isEmpty, reason: '种子 $head\n${z.log.join(" | ")}');
    });
  }
}
