// 退、进一个八拍和换段的纯计算（FEAT-07）。编号对应测试文档 UT-01～UT-05、UT-08 的数据部分。
import 'dart:math' as math;

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_moves.dart';
import 'package:flutter_test/flutter_test.dart';

Duration ms(num v) => Duration(microseconds: (v * 1000).round());
Duration sec(num v) => ms(v * 1000);

/// 120 BPM：一拍 0.5 秒，一个八拍 4 秒，"1"在 1、5、9、13……秒。
const grid = BeatGrid(bpm: 120, downbeat: Duration(seconds: 1));
const four = BeatGrid(
  bpm: 120,
  downbeat: Duration(seconds: 1),
  beatsPerBar: 4,
);

void main() {
  group('UT-01 退、进的目标位置', () {
    Duration? move(
      num at,
      int direction, {
      BeatGrid? g = grid,
      num duration = 30,
    }) => moveEight(
      position: sec(at),
      direction: direction,
      duration: sec(duration),
      grid: g,
    );

    test('在八拍中间：退到这个八拍开头，进到下一个八拍开头', () {
      expect(move(11, -1), sec(9));
      expect(move(11, 1), sec(13));
    });

    test('离开头 1.9 拍退到上一个，2.1 拍、正好 2 拍退到这个', () {
      expect(move(9 + 1.9 * 0.5, -1), sec(5));
      expect(move(9 + 2.1 * 0.5, -1), sec(9));
      expect(move(9 + 2 * 0.5, -1), sec(9));
    });

    test('正好 2 拍时不受换算成微秒的舍入影响', () {
      for (final bpm in [97.3, 128.7, 133.3, 171.9]) {
        final g = BeatGrid(bpm: bpm, downbeat: ms(337));
        for (var k = 0; k < 20; k++) {
          final got = moveEight(
            position: g.beatTime(k * 8 + 2),
            direction: -1,
            duration: sec(600),
            grid: g,
          );
          expect(got, g.beatTime(k * 8), reason: '$bpm BPM 第 $k 组');
        }
      }
    });

    test('正好在开头，或者跳转后停得早一点、晚一点：结果都一样', () {
      for (final off in [-60, -20, 0, 20, 60]) {
        expect(move(9 + off / 1000, -1), sec(5), reason: '偏 $off 毫秒');
        expect(move(9 + off / 1000, 1), sec(13), reason: '偏 $off 毫秒');
      }
    });

    test('连着退：从第 3 个八拍一直退到视频开头', () {
      var p = sec(11);
      final got = <Duration>[];
      for (var i = 0; i < 5; i++) {
        p = moveEight(
          position: p,
          direction: -1,
          duration: sec(30),
          grid: grid,
        )!;
        got.add(p);
      }
      expect(got, [sec(9), sec(5), sec(1), sec(0), sec(0)]);
    });

    test('第一拍之前：退到 0，进到第一个"1"', () {
      expect(move(0.5, -1), Duration.zero);
      expect(move(0.5, 1), sec(1));
      expect(move(0, -1), Duration.zero);
    });

    test('起拍点很靠后：起拍点之前网格照常往前数', () {
      const g = BeatGrid(bpm: 120, downbeat: Duration(seconds: 13));
      expect(move(6.5, -1, g: g), sec(5));
      expect(move(6.5, 1, g: g), sec(9));
    });

    test('最后一个八拍：进不动，退照常', () {
      expect(move(26, 1, duration: 28), isNull);
      expect(move(26, -1, duration: 28), sec(25));
    });

    test('下一个"1"离视频末尾不到半拍：不去', () {
      expect(move(22, 1, duration: 25.2), isNull);
      expect(move(22, 1, duration: 25.3), sec(25));
    });

    test('四拍网格按四拍走', () {
      expect(move(6.5, -1, g: four), sec(5));
      expect(move(5.9, -1, g: four), sec(3));
      expect(move(5.9, 1, g: four), sec(7));
    });

    test('没有网格：退 3 秒、进 3 秒，到头停住，进不动返回空', () {
      expect(move(10, -1, g: null), sec(7));
      expect(move(10, 1, g: null), sec(13));
      expect(move(2, -1, g: null), Duration.zero);
      expect(move(26.7, 1, g: null), sec(29.7));
      expect(move(27.5, 1, g: null), isNull);
    });
  });

  group('UT-02 退、进的范围', () {
    // A 在 5 秒（第 2 个八拍开头），B 在 13 秒，提前 2 秒进入。
    final loop = LoopBounds(start: sec(3), a: sec(5), b: sec(13));

    Duration? move(
      num at,
      int direction, {
      LoopBounds? bounds,
      BeatGrid? g = grid,
    }) => moveEight(
      position: sec(at),
      direction: direction,
      duration: sec(30),
      grid: g,
      loop: bounds ?? loop,
    );

    test('不越过 A：退到 A 就停住', () {
      expect(move(10.5, -1), sec(9));
      expect(move(9.5, -1), sec(5));
      expect(move(5.5, -1), sec(5));
      expect(move(5, -1), sec(5));
    });

    test('不越过 B：下一个八拍在段里才去', () {
      expect(move(7, 1), sec(9));
      expect(move(10, 1), isNull);
      expect(move(12.9, 1), isNull);
    });

    test('自由播放时同样的位置可以越过 A、B', () {
      Duration? free(num at, int direction) => moveEight(
        position: sec(at),
        direction: direction,
        duration: sec(30),
        grid: grid,
      );
      expect(free(5.5, -1), sec(1));
      expect(free(10, 1), sec(13));
    });

    test('分解练习：传当前这一步的起止点，不会跑到别的八拍', () {
      final step = LoopBounds(start: sec(9), a: sec(9), b: sec(13));
      expect(move(9.5, -1, bounds: step), sec(9));
      expect(move(11, -1, bounds: step), sec(9));
      expect(move(11, 1, bounds: step), isNull);
    });

    test('提前进入那一段里：进到 A，退到起播点', () {
      expect(move(4, 1), sec(5));
      expect(move(4, -1), sec(3));
      expect(move(3, -1), sec(3));
      // 没有网格也一样。
      expect(move(4, 1, g: null), sec(5));
      expect(move(4, -1, g: null), sec(3));
    });

    test('刚跳到 A、停得早一点：不当成提前进入', () {
      expect(move(4.95, -1), sec(5));
      expect(move(4.95, 1), sec(9));
    });

    test('A 不在"1"上：退停在 A，进到段里的下一个"1"', () {
      final mid = LoopBounds(start: sec(6), a: sec(6), b: sec(14));
      expect(move(8, -1, bounds: mid), sec(6));
      expect(move(8, 1, bounds: mid), sec(9));
      expect(move(9.5, -1, bounds: mid), sec(6));
    });

    test('B 前面不到半拍有个"1"：不去，免得马上又算一遍', () {
      final b = LoopBounds(start: sec(5), a: sec(5), b: sec(9.2));
      expect(move(7, 1, bounds: b), isNull);
    });

    test('没有网格：退夹到 A，进不越过 B', () {
      expect(move(7, -1, g: null), sec(5));
      expect(move(9, 1, g: null), sec(12));
      expect(move(10, 1, g: null), isNull);
    });

    test('停着拖到段外面：按整个视频算', () {
      expect(move(20, -1), sec(17));
      expect(move(20, 1), sec(21));
      expect(move(1.5, -1), Duration.zero);
      expect(move(1.8, 1), sec(5));
    });

    test('随便什么位置：退、进都不越界，进一定往后，退一定不往后', () {
      final rnd = math.Random(7);
      for (var i = 0; i < 3000; i++) {
        final g = rnd.nextInt(4) == 0
            ? null
            : BeatGrid(
                bpm: 60 + rnd.nextInt(1400) / 10,
                downbeat: ms(rnd.nextInt(6000)),
                beatsPerBar: rnd.nextBool() ? 8 : 4,
              );
        final a = 2000 + rnd.nextInt(20000);
        final b = a + 500 + rnd.nextInt(20000);
        final bounds = LoopBounds(
          start: ms(a - rnd.nextInt(2000)),
          a: ms(a),
          b: ms(b),
        );
        final p = ms(a + rnd.nextInt(b - a));
        final back = moveEight(
          position: p,
          direction: -1,
          duration: sec(60),
          grid: g,
          loop: bounds,
        )!;
        final on = moveEight(
          position: p,
          direction: 1,
          duration: sec(60),
          grid: g,
          loop: bounds,
        );
        expect(back >= bounds.a && back <= p, isTrue, reason: '$g $bounds $p');
        if (on != null) {
          expect(on > p && on < bounds.b, isTrue, reason: '$g $bounds $p');
        }
      }
    });
  });

  group('UT-01 连着点', () {
    late EightMover mover;
    setUp(() => mover = EightMover());

    Duration? move(num at, int direction, int nowMs, {LoopBounds? loop}) =>
        mover.move(
          position: sec(at),
          direction: direction,
          duration: sec(30),
          grid: grid,
          loop: loop,
          now: ms(nowMs),
        );

    test('第二下时播放器还没跳完，位置是旧的，也能退到上一个', () {
      expect(move(11, -1, 0), sec(9));
      expect(move(11, -1, 200), sec(5));
      expect(move(11, -1, 400), sec(1));
    });

    test('连着进也一样，退完马上进能回来', () {
      expect(move(7, 1, 0), sec(9));
      expect(move(7, 1, 200), sec(13));
      expect(move(7, -1, 400), sec(9));
    });

    test('隔久了按真实位置算', () {
      expect(move(11, -1, 0), sec(9));
      expect(move(11, -1, 801), sec(9));
    });

    test('进不动时不改记住的位置', () {
      expect(move(26, 1, 0), sec(29));
      expect(move(26, 1, 200), isNull);
      expect(move(26, -1, 400), sec(25));
    });

    test('拖了时间轴（reset）或换了段：不用记住的位置', () {
      expect(move(11, -1, 0), sec(9));
      mover.reset();
      expect(move(20, -1, 100), sec(17));
      final loop = LoopBounds(start: sec(21), a: sec(21), b: sec(29));
      expect(move(27, -1, 200, loop: loop), sec(25));
    });
  });

  group('UT-03 平移整段', () {
    SegmentRange? shift(
      num a,
      num b,
      int direction, {
      BeatGrid? g = grid,
      num duration = 60,
    }) => shiftRange(
      sec(a),
      sec(b),
      direction,
      duration: sec(duration),
      grid: g,
    );

    test('一个八拍、两个八拍、4 拍、3 拍：按拍数平移', () {
      expect(shift(9, 13, 1), SegmentRange(sec(13), sec(17)));
      expect(shift(9, 13, -1), SegmentRange(sec(5), sec(9)));
      expect(shift(9, 17, 1), SegmentRange(sec(17), sec(25)));
      expect(shift(9, 11, 1), SegmentRange(sec(11), sec(13)));
      expect(shift(9, 10.5, -1), SegmentRange(sec(7.5), sec(9)));
    });

    test('不在拍子上：按时间长度平移', () {
      expect(shift(9.2, 12.3, 1), SegmentRange(sec(12.3), sec(15.4)));
      expect(shift(9, 12.3, -1), SegmentRange(sec(5.7), sec(9)));
    });

    test('没有网格：按时间长度平移', () {
      expect(shift(9.2, 12.3, 1, g: null), SegmentRange(sec(12.3), sec(15.4)));
      expect(shift(9.2, 12.3, -1, g: null), SegmentRange(sec(6.1), sec(9.2)));
    });

    test('离拍子 30ms 以内算在拍子上，偏差原样保留', () {
      expect(
        shift(9.02, 12.98, 1),
        SegmentRange(sec(13.02), sec(16.98)),
      );
      // 31ms 就不算了：按时间长度 3.949 秒平移。
      expect(
        shift(9.031, 12.98, 1),
        SegmentRange(sec(12.98), sec(16.929)),
      );
    });

    test('按时间平移会越挪越偏的 BPM，按拍数平移后每一段都正好在网格上', () {
      for (final bpm in [97.3, 128.7]) {
        final g = BeatGrid(bpm: bpm, downbeat: ms(412));
        var r = SegmentRange(g.beatTime(0), g.beatTime(8));
        for (var i = 1; i <= 20; i++) {
          r = shiftRange(r.a, r.b, 1, duration: sec(600), grid: g)!;
          expect(r.a, g.beatTime(i * 8), reason: '$bpm BPM 第 $i 次');
          expect(r.b, g.beatTime(i * 8 + 8), reason: '$bpm BPM 第 $i 次');
        }
      }
    });

    test('往后 20 次再往前 20 次，和开始时完全一样', () {
      for (final bpm in [97.3, 128.7]) {
        final g = BeatGrid(bpm: bpm, downbeat: ms(412));
        for (final (from, beats) in [(8, 8), (8, 16), (12, 4), (9, 3)]) {
          final a = g.beatTime(from);
          final b = g.beatTime(from + beats);
          var r = SegmentRange(a, b);
          for (var i = 0; i < 40; i++) {
            r = shiftRange(
              r.a,
              r.b,
              i < 20 ? 1 : -1,
              duration: sec(600),
              grid: g,
            )!;
          }
          expect(r, SegmentRange(a, b), reason: '$bpm BPM，$beats 拍');
        }
      }
    });

    test('不在拍子上的段挪到拍子附近时，不会改成按拍数平移', () {
      // 段长 3.99 秒：A 开始时离拍子 40ms，每挪一次近 10ms。
      final g = BeatGrid(bpm: 120, downbeat: ms(1000));
      final a = ms(1040);
      final b = ms(5030);
      var r = SegmentRange(a, b, grid: g);
      final path = [r];
      for (var i = 0; i < 6; i++) {
        r = shiftRange(r.a, r.b, 1, duration: sec(60), grid: g, last: r)!;
        path.add(r);
      }
      // 路上确实有两点都离拍子不到 30ms 的。
      bool on(Duration t) =>
          (t - g.nearest(t).time).abs() <= kOnBeatTolerance;
      expect(path.any((x) => on(x.a) && on(x.b)), isTrue);
      for (var i = 0; i < 6; i++) {
        r = shiftRange(r.a, r.b, -1, duration: sec(60), grid: g, last: r)!;
      }
      expect(r, SegmentRange(a, b));
      // 不带上一次的结果时按现在的位置判断。
      final near = path.firstWhere((x) => on(x.a) && on(x.b));
      final moved = shiftRange(
        near.a,
        near.b,
        1,
        duration: sec(60),
        grid: g,
      )!;
      expect(moved.byTime, isFalse);
    });

    test('随机的段落和网格：来回完全还原，长度不变，不越界', () {
      final rnd = math.Random(42);
      var moved = 0;
      for (var i = 0; i < 3000; i++) {
        final g = rnd.nextInt(5) == 0
            ? null
            : BeatGrid(
                bpm: 40 + rnd.nextInt(2001) / 10,
                downbeat: Duration(microseconds: rnd.nextInt(8000000)),
                beatsPerBar: rnd.nextBool() ? 8 : 4,
              );
        final duration = sec(60 + rnd.nextInt(200));
        Duration a;
        Duration b;
        if (g != null && rnd.nextInt(4) > 0) {
          // 在拍子上，可能带一点存盘取整或手工微调留下的偏差。
          final from = rnd.nextInt(60);
          Duration near(int k) =>
              g.beatTime(k) + Duration(microseconds: rnd.nextInt(60001) - 30000);
          a = near(from);
          b = near(from + 1 + rnd.nextInt(24));
        } else {
          a = Duration(microseconds: rnd.nextInt(40000000));
          b = a + Duration(microseconds: 500000 + rnd.nextInt(15000000));
        }
        if (a < Duration.zero || b > duration || b - a < kMinSegment) continue;

        final way = rnd.nextBool() ? 1 : -1;
        final path = <SegmentRange>[SegmentRange(a, b)];
        final steps = 1 + rnd.nextInt(8);
        for (var s = 0; s < steps; s++) {
          final now = path.last;
          final next = shiftRange(
            now.a,
            now.b,
            way,
            duration: duration,
            grid: g,
            last: now,
          );
          if (next == null) break;
          path.add(next);
          expect(next.a >= Duration.zero, isTrue);
          expect(next.b <= duration, isTrue);
          expect(next.b - next.a >= kMinSegment, isTrue);
          expect(next.a.compareTo(now.a).sign, way);
        }
        moved += path.length - 1;
        // 原路返回，每一步都和去的时候一样。
        var r = path.last;
        for (var s = path.length - 2; s >= 0; s--) {
          r = shiftRange(
            r.a,
            r.b,
            -way,
            duration: duration,
            grid: g,
            last: r,
          )!;
          expect(r.a, path[s].a, reason: '$g 视频 $duration，$path 第 $s 步');
          expect(r.b, path[s].b, reason: '$g 视频 $duration，$path 第 $s 步');
        }
      }
      // 确实换过段，不是全都放不下。
      expect(moved, greaterThan(3000));
    });
  });

  group('UT-04 平移到头、到尾', () {
    test('到头：放不下就不动', () {
      expect(
        shiftRange(sec(1), sec(5), -1, duration: sec(60), grid: grid),
        isNull,
      );
      expect(shiftRange(sec(2), sec(5), -1, duration: sec(60)), isNull);
    });

    test('第一个八拍的开头落在 0 之前几毫秒：照样能去，再往后完全还原', () {
      final g = BeatGrid(bpm: 120, downbeat: ms(-12));
      final r = shiftRange(
        g.beatTime(8),
        g.beatTime(16),
        -1,
        duration: sec(60),
        grid: g,
      )!;
      expect(r.a, Duration.zero);
      expect(r.b, g.beatTime(8));
      final back = shiftRange(
        r.a,
        r.b,
        1,
        duration: sec(60),
        grid: g,
        last: r,
      )!;
      expect(back, SegmentRange(g.beatTime(8), g.beatTime(16)));
    });

    test('末尾超出不到 1 拍：截到视频末尾，再往前回到原样', () {
      // 13～17 秒，视频只有 16.6 秒。
      final r = shiftRange(
        sec(9),
        sec(13),
        1,
        duration: sec(16.6),
        grid: grid,
      )!;
      expect((r.a, r.b), (sec(13), sec(16.6)));
      expect(r.trimmed, isTrue);
      final want = SegmentRange(sec(9), sec(13));
      expect(
        shiftRange(
          r.a,
          r.b,
          -1,
          duration: sec(16.6),
          grid: grid,
          last: r,
        ),
        want,
      );
      // 重新打开 App 后不记得上一次的结果，有网格时也还原得了。
      expect(
        shiftRange(r.a, r.b, -1, duration: sec(16.6), grid: grid),
        want,
      );
    });

    test('正好超出 1 拍还可以，再多就不动', () {
      SegmentRange? go(num duration) => shiftRange(
        sec(9),
        sec(13),
        1,
        duration: sec(duration),
        grid: grid,
      );
      expect(go(17)!.trimmed, isFalse);
      expect(go(16.5)!.b, sec(16.5));
      expect(go(16.4), isNull);
      expect(go(15), isNull);
    });

    test('没有网格：最多超出 500ms，截短后往前也还原', () {
      SegmentRange? go(num duration) =>
          shiftRange(sec(9), sec(13), 1, duration: sec(duration));
      expect(go(16.4), isNull);
      final r = go(16.6)!;
      expect(r.b, sec(16.6));
      expect(
        shiftRange(r.a, r.b, -1, duration: sec(16.6), last: r),
        SegmentRange(sec(9), sec(13)),
      );
    });

    test('截短之后用户改过 A 或 B：不再用上一次的长度', () {
      final r = shiftRange(sec(9), sec(13), 1, duration: sec(16.6))!;
      expect(r.matches(r.a, r.b, null), isTrue);
      expect(r.matches(r.a, sec(15), null), isFalse);
      expect(r.matches(r.a, r.b, grid), isFalse);
      expect(
        shiftRange(sec(13), sec(15), -1, duration: sec(16.6), last: r),
        SegmentRange(sec(11), sec(13)),
      );
    });

    test('截完不到 500ms：算放不下', () {
      // 40 BPM 一拍 1.5 秒：2 拍的段超出 1 拍后还剩 1.5 秒，1 拍的段超出 1.2 秒只剩 0.3 秒。
      const g = BeatGrid(bpm: 40);
      expect(
        shiftRange(sec(3), sec(6), 1, duration: sec(7.5), grid: g)!.b,
        sec(7.5),
      );
      expect(
        shiftRange(sec(3), sec(4.5), 1, duration: sec(4.8), grid: g),
        isNull,
      );
    });
  });

  group('UT-05 换段行显示什么', () {
    List<String?> labels(SegmentNav n) => [
      n.prev?.toString(),
      n.here?.toString(),
      n.next?.toString(),
    ];
    SegmentNav nav(num? a, num? b, {BeatGrid? g = grid, num duration = 60}) =>
        segmentNav(
          a: a == null ? null : sec(a),
          b: b == null ? null : sec(b),
          grid: g,
          duration: sec(duration),
        );

    test('有网格，没设齐：只有"练这个八拍"能点', () {
      const want = ['上一个八拍（不可点）', '练这个八拍', '下一个八拍（不可点）'];
      expect(labels(nav(null, null)), want);
      expect(labels(nav(5, null)), want);
      expect(labels(nav(null, 5)), want);
    });

    test('有网格，正好一个八拍', () {
      const want = ['上一个八拍', '练这个八拍', '下一个八拍'];
      expect(labels(nav(5, 9)), want);
      expect(labels(nav(5.02, 8.98)), want);
    });

    test('有网格，别的长度', () {
      const want = ['上一段', '练这个八拍', '下一段'];
      expect(labels(nav(5, 13)), want);
      expect(labels(nav(5, 7)), want);
      expect(labels(nav(5.2, 9.2)), want);
      // 从第 5 拍起的 8 拍不是"一个八拍"。
      expect(labels(nav(7, 11)), want);
    });

    test('没有网格：都有时没有中间的按钮，没设齐时整行不显示', () {
      expect(labels(nav(5, 9, g: null)), ['上一段', null, '下一段']);
      expect(nav(5, 9, g: null).visible, isTrue);
      expect(nav(5, null, g: null).visible, isFalse);
      expect(nav(null, null, g: null).visible, isFalse);
      expect(nav(null, null).visible, isTrue);
    });

    test('四拍网格写"四拍"', () {
      expect(labels(nav(5, 7, g: four)), ['上一个四拍', '练这个四拍', '下一个四拍']);
      expect(labels(nav(5, 9, g: four)), ['上一段', '练这个四拍', '下一段']);
      expect(nav(5, 7, g: four).here!.tooltip, contains('四拍'));
    });

    test('在视频末尾截短过的八拍仍然叫八拍', () {
      expect(labels(nav(13, 16.6, duration: 16.6)).first, '上一个八拍');
      expect(labels(nav(13, 16.6, duration: 20)).first, '上一段');
    });
  });

  group('练这个八拍', () {
    SegmentRange at(num p, {BeatGrid g = grid, num duration = 60}) =>
        eightAt(g, sec(p), sec(duration));

    test('中间、正好在开头、停得早一点', () {
      expect(at(11), SegmentRange(sec(9), sec(13)));
      expect(at(9), SegmentRange(sec(9), sec(13)));
      expect(at(8.95), SegmentRange(sec(9), sec(13)));
      expect(at(8.5), SegmentRange(sec(5), sec(9)));
      expect(at(6, g: four), SegmentRange(sec(5), sec(7)));
    });

    test('第一拍之前：不完整的不要，用第一个完整的', () {
      expect(at(0), SegmentRange(sec(1), sec(5)));
      expect(at(0.5), SegmentRange(sec(1), sec(5)));
      // 起拍点前面还有完整的八拍。
      const g = BeatGrid(bpm: 120, downbeat: Duration(seconds: 13));
      expect(at(6, g: g), SegmentRange(sec(5), sec(9)));
    });

    test('起拍点标早了几毫秒：第一个八拍从 0 开始', () {
      final r = at(2, g: BeatGrid(bpm: 120, downbeat: ms(-12)));
      expect((r.a, r.b), (Duration.zero, ms(3988)));
    });

    test('末尾不完整的按实际长度，往前换一段是完整的八拍', () {
      final r = at(18, duration: 19);
      expect((r.a, r.b), (sec(17), sec(19)));
      expect(
        shiftRange(r.a, r.b, -1, duration: sec(19), grid: grid, last: r),
        SegmentRange(sec(13), sec(17)),
      );
    });

    test('末尾剩下不到 2 拍：用前一个八拍', () {
      expect(at(17.5, duration: 17.8), SegmentRange(sec(13), sec(17)));
      expect(at(17.8, duration: 17.8), SegmentRange(sec(13), sec(17)));
    });

    test('视频比一个八拍还短：整个都练', () {
      const g = BeatGrid(bpm: 60, downbeat: Duration(seconds: 3));
      expect(at(1, g: g, duration: 4), SegmentRange(Duration.zero, sec(4)));
    });

    test('随便什么位置：在视频里、不短于最短长度、开头是"1"', () {
      final rnd = math.Random(3);
      for (var i = 0; i < 3000; i++) {
        final g = BeatGrid(
          bpm: 40 + rnd.nextInt(2001) / 10,
          downbeat: ms(rnd.nextInt(20000)),
          beatsPerBar: rnd.nextBool() ? 8 : 4,
        );
        final duration = ms(20000 + rnd.nextInt(60000));
        final p = ms(rnd.nextInt(duration.inMilliseconds + 1));
        final r = eightAt(g, p, duration);
        final why = '$g 视频 $duration，位置 $p，结果 $r';
        expect(r.a >= Duration.zero && r.b <= duration, isTrue, reason: why);
        expect(r.b - r.a >= kMinSegment, isTrue, reason: why);
        if (r.a > Duration.zero) expect(g.at(r.a).number, 1, reason: why);
        // 不在两头时一定包含现在的位置。
        final bar = g.beatLength * g.beatsPerBar;
        if (p > bar && p < duration - bar) {
          expect(
            r.a <= p + kSeekSlack && p < r.b,
            isTrue,
            reason: why,
          );
        }
      }
    });
  });

  group('换段后的提示', () {
    test('一个八拍、几个八拍', () {
      expect(segmentLabel(sec(17), sec(21), grid), '第 5 个八拍');
      expect(segmentLabel(sec(17.02), sec(20.98), grid), '第 5 个八拍');
      expect(segmentLabel(sec(17), sec(25), grid), '第 5～6 个八拍');
      expect(segmentLabel(sec(17), sec(23), grid), '第 5～6 个八拍');
      expect(segmentLabel(sec(17), sec(19), four), '第 9 个四拍');
    });

    test('不到一个八拍：写上是哪几拍', () {
      expect(segmentLabel(sec(17), sec(19), grid), '第 5 个八拍的 1～4 拍');
      expect(segmentLabel(sec(19), sec(21), grid), '第 5 个八拍的 5～8 拍');
      expect(segmentLabel(sec(19), sec(19.5), grid), '第 5 个八拍的第 5 拍');
      // 不在拍子上，只能说在哪个八拍。
      expect(segmentLabel(sec(17.2), sec(19.3), grid), '第 5 个八拍');
    });

    test('没有网格、在起拍点之前：写时间', () {
      expect(segmentLabel(sec(12), sec(16), null), '0:12～0:16');
      expect(segmentLabel(sec(11.97), sec(75.4), null), '0:12～1:15');
      expect(segmentLabel(sec(12.2), sec(12.9), null), '0:12.2～0:12.9');
      const g = BeatGrid(bpm: 120, downbeat: Duration(seconds: 13));
      expect(segmentLabel(sec(5), sec(9), g), '0:05～0:09');
    });
  });

  group('UT-08 撤销', () {
    SegmentUndo undo(num? a, num? b, {bool loop = true, PracticeConfig? c}) =>
        SegmentUndo(
          a: a == null ? null : sec(a),
          b: b == null ? null : sec(b),
          loopEnabled: loop,
          config: c,
        );

    test('哪些动作要能撤销', () {
      final a = sec(1);
      final b = sec(5);
      expect(needsUndo(UndoableAction.clear, a, b), isTrue);
      expect(needsUndo(UndoableAction.clear, a, null), isTrue);
      expect(needsUndo(UndoableAction.clear, null, null), isFalse);
      expect(needsUndo(UndoableAction.loadSegment, null, null), isTrue);
      for (final x in [
        UndoableAction.setPoint,
        UndoableAction.practiceHere,
      ]) {
        expect(needsUndo(x, a, b), isTrue);
        expect(needsUndo(x, a, null), isFalse);
        expect(needsUndo(x, null, null), isFalse);
      }
    });

    test('取出来的是原来的 A、B、循环开关和练习设置，取一次就没了', () {
      final slot = UndoSlot()
        ..put(
          'v1',
          undo(5, 9, loop: false, c: const PracticeConfig(speed: 0.75)),
        );
      final v = slot.take('v1')!;
      expect((v.a, v.b, v.loopEnabled), (sec(5), sec(9), false));
      expect(v.config!.speed, 0.75);
      expect(slot.take('v1'), isNull);
    });

    test('连着两次动作只撤销后一次', () {
      final slot = UndoSlot()
        ..put('v1', undo(5, 9))
        ..put('v1', undo(9, 13));
      expect(slot.take('v1')!.a, sec(9));
      expect(slot.take('v1'), isNull);
    });

    test('换视频后作废，再换回来也不能用', () {
      final slot = UndoSlot()..put('v1', undo(5, 9));
      expect(slot.take('v2'), isNull);
      expect(slot.take('v1'), isNull);
      slot.put('v1', undo(5, 9));
      expect(slot.take(null), isNull);
      slot
        ..put('v1', undo(5, 9))
        ..clear();
      expect(slot.take('v1'), isNull);
    });
  });
}
