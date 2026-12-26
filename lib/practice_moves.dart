// 退、进一个八拍和换段（FEAT-07）的纯计算：跳到哪里、平移后的 A/B、换段行显示什么、撤销记什么。
// 不依赖引擎和界面，状态都当参数传进来；播放页和遥控器（FEAT-08）用同一套。

import 'beat/beat_grid.dart';
import 'models.dart';

/// 离拍子这么近算"落在拍子上"。
const Duration kOnBeatTolerance = Duration(milliseconds: 30);

/// 跳转后播放器停的位置可能比目标早一点，判断"在哪个八拍里"时留的余量。
const Duration kSeekSlack = Duration(milliseconds: 80);

/// 离八拍开头不到这么多拍时，"退"回到上一个八拍。
const int kNearStartBeats = 2;

/// 没有节拍网格时退、进的步长。
const Duration kMoveStep = Duration(seconds: 3);

/// 没有节拍网格时，"进"的目标离终点不到这么多就算到头。
const Duration kMinMoveRoom = Duration(milliseconds: 250);

/// 没有节拍网格时，换段最多允许超出视频末尾这么多（有网格时是 1 拍）。
const Duration kMaxOverrun = Duration(milliseconds: 500);

const String kNoMoreRoomText = '这一段到头了';
const String kFirstSegmentText = '已经是第一段了';
const String kLastSegmentText = '已经是最后一段了';

String _groupName(BeatGrid grid) => grid.beatsPerBar == 8 ? '八拍' : '四拍';

Duration _max(Duration a, Duration b) => a > b ? a : b;
Duration _min(Duration a, Duration b) => a < b ? a : b;

// ---------------------------------------------------------------- 退、进一个八拍（2.1）

/// 正在循环的范围。分解练习时 [a]、[b] 是当前这一步的，不是整段的。
class LoopBounds {
  const LoopBounds({required this.start, required this.a, required this.b});

  /// 起播点：A 减去提前进入。没有提前进入时等于 [a]。
  final Duration start;
  final Duration a;
  final Duration b;

  @override
  bool operator ==(Object other) =>
      other is LoopBounds &&
      other.start == start &&
      other.a == a &&
      other.b == b;

  @override
  int get hashCode => Object.hash(start, a, b);

  @override
  String toString() => 'LoopBounds($start, $a–$b)';
}

/// 退（[direction] 为负）或进（为正）一个八拍，返回要跳到的位置；进不动时返回 null。
///
/// 循环练习时传 [loop]，自由播放时不传。"退"总有结果：到头了就停在头上。
/// 倒计时、休息中不用这个函数：那时"退"是重新等一次，"进"忽略。
Duration? moveEight({
  required Duration position,
  required int direction,
  required Duration duration,
  BeatGrid? grid,
  LoopBounds? loop,
}) {
  var lo = Duration.zero;
  var hi = duration;
  if (loop != null && position <= loop.b + kSeekSlack) {
    hi = loop.b;
    if (position >= loop.start - kSeekSlack) {
      if (position < loop.a - kSeekSlack) {
        // 还在提前进入那一段：进到 A，退到起播点。
        return direction > 0 ? loop.a : loop.start;
      }
      lo = loop.a;
    }
  }

  if (grid == null) {
    if (direction < 0) return _max(position - kMoveStep, lo);
    final t = position + kMoveStep;
    return t > hi - kMinMoveRoom ? null : t;
  }

  final n = grid.beatsPerBar;
  if (direction < 0) {
    final idx = grid.beatIndexAt(position);
    var k = (idx / n).floor();
    // 正好 2 拍时算"够远"，余量抵消换算成微秒的舍入。
    if (idx - k * n < kNearStartBeats - 1e-4) k--;
    return _max(grid.beatTime(k * n), lo);
  }
  final k = (grid.beatIndexAt(position + kSeekSlack) / n).floor() + 1;
  final t = grid.beatTime(k * n);
  // 离终点不到半拍就不去了：循环会马上结束，遍数多算一遍（切分八拍时也不把它当一组）。
  if (t > hi - Duration(microseconds: (grid.beatMicros / 2).round())) {
    return null;
  }
  return _max(t, lo);
}

/// 连着点时从上一次的目标接着算。
///
/// 跳转要等播放器完成才更新位置，马上再点一次读到的还是跳转前的位置，会退到同一个地方。
/// 用户拖了时间轴、换了段或换了视频时要 [reset]。
class EightMover {
  /// 这段时间内再点算"连着点"。
  static const Duration window = Duration(milliseconds: 800);

  Duration? _target;
  Duration _at = Duration.zero;
  LoopBounds? _loop;

  /// 参数和 [moveEight] 一样。[now] 是单调时钟（例如 `Stopwatch.elapsed`）。
  Duration? move({
    required Duration position,
    required int direction,
    required Duration duration,
    required Duration now,
    BeatGrid? grid,
    LoopBounds? loop,
  }) {
    final last = _target;
    final again = last != null && now - _at <= window && loop == _loop;
    final t = moveEight(
      position: again ? last : position,
      direction: direction,
      duration: duration,
      grid: grid,
      loop: loop,
    );
    if (t != null) {
      _target = t;
      _at = now;
      _loop = loop;
    }
    return t;
  }

  void reset() => _target = null;
}

// ---------------------------------------------------------------- 平移整段（2.2）

/// 换段后的 A、B。
class SegmentRange {
  const SegmentRange(
    this.a,
    this.b, {
    Duration? fullA,
    Duration? fullB,
    this.grid,
    this.byTime = false,
  }) : fullA = fullA ?? a,
       fullB = fullB ?? b;

  /// 真正设给引擎的，在视频范围内。
  final Duration a;
  final Duration b;

  /// 截到视频头尾之前的。下次平移按它算，截短过的段才能还原成原来的长度。
  final Duration fullA;
  final Duration fullB;

  /// 算的时候用的网格。
  final BeatGrid? grid;

  /// 是按时间长度平移来的。接着平移还按时间：挪几次以后可能碰巧落在拍子附近，
  /// 那时改按拍数算，往回走就对不上了。
  final bool byTime;

  bool get trimmed => fullA != a || fullB != b;

  /// 现在的 A、B 和网格还是不是当时的。用户改过就不是了，记下的东西不能再用。
  bool matches(Duration? a, Duration? b, BeatGrid? grid) =>
      a == this.a && b == this.b && grid == this.grid;

  /// 只比是不是同一段，不比是怎么算来的。
  @override
  bool operator ==(Object other) =>
      other is SegmentRange &&
      other.a == a &&
      other.b == b &&
      other.fullA == fullA &&
      other.fullB == fullB;

  @override
  int get hashCode => Object.hash(a, b, fullA, fullB);

  @override
  String toString() =>
      'SegmentRange($a–$b${trimmed ? '，原长 $fullA–$fullB' : ''})';
}

/// 离 [t] 最近的拍子的序号；偏差超过 [kOnBeatTolerance] 时返回 null。
int? _beatOn(BeatGrid grid, Duration t) {
  final i = grid.beatIndexAt(t).round();
  return (t - grid.beatTime(i)).abs() <= kOnBeatTolerance ? i : null;
}

/// 两点都在拍子上时的拍子序号（from < to）和各自离拍子的偏差，否则返回 null。
///
/// A 在拍子上、B 在视频末尾却不在拍子上：是换段时截短的，按截短前的那一拍算。
({int from, int to, Duration devA, Duration devB})? _beatSpan(
  BeatGrid grid,
  Duration a,
  Duration b,
  Duration duration,
) {
  final from = _beatOn(grid, a);
  if (from == null) return null;
  final devA = a - grid.beatTime(from);
  var to = _beatOn(grid, b);
  final Duration devB;
  if (to != null) {
    devB = b - grid.beatTime(to);
  } else if (duration - b <= kOnBeatTolerance) {
    to = grid.beatIndexAt(b).ceil();
    devB = devA;
  } else {
    return null;
  }
  if (to <= from) return null;
  return (from: from, to: to, devA: devA, devB: devB);
}

/// 把 A、B 一起往前（[direction] 为负）或往后（为正）平移一个段长；放不下时返回 null。
///
/// 两点都在拍子上时按拍数平移，用网格重新算时间，来回多少次都不会越挪越偏；
/// 原来离拍子有一点偏差（≤ 30ms）的保留这点偏差，这样按反方向能一模一样地回来。
///
/// [last] 是上一次换段（或 [eightAt]）的结果。A、B 和网格没再改过时，用它还原被视频头尾截掉的
/// 部分，并且沿用上一次的平移方式。
SegmentRange? shiftRange(
  Duration a,
  Duration b,
  int direction, {
  required Duration duration,
  BeatGrid? grid,
  SegmentRange? last,
}) {
  final known = last != null && last.matches(a, b, grid);
  final fa = known ? last.fullA : a;
  final fb = known ? last.fullB : b;
  if (fb <= fa) return null;

  final Duration na;
  final Duration nb;
  final span = grid == null || (known && last.byTime)
      ? null
      : _beatSpan(grid, fa, fb, duration);
  if (grid != null && span != null) {
    final n = (span.to - span.from) * direction.sign;
    na = grid.beatTime(span.from + n) + span.devA;
    nb = grid.beatTime(span.to + n) + span.devB;
  } else {
    final len = (fb - fa) * direction.sign;
    na = fa + len;
    nb = fb + len;
  }

  // 起拍点标早了几毫秒时，第一个八拍的开头会落在 0 之前一点点，不能因此不让去。
  if (na < -kOnBeatTolerance) return null;
  final over = grid == null
      ? kMaxOverrun
      : Duration(microseconds: grid.beatMicros.round());
  // 多给 1ms，正好超出 1 拍时不受舍入影响。
  if (nb > duration + over + const Duration(milliseconds: 1)) return null;
  final ra = _max(na, Duration.zero);
  final rb = _min(nb, duration);
  // 截完太短的话引擎会自己挪 A，不如算放不下。
  if (rb - ra < kMinSegment) return null;
  return SegmentRange(
    ra,
    rb,
    fullA: na,
    fullB: nb,
    grid: grid,
    byTime: span == null,
  );
}

/// "练这个八拍"要设的 A、B：[position] 所在的八拍。
///
/// 起拍点之前网格照常往前数。开头不完整的八拍不要，用第一个完整的；末尾不完整的按实际长度，
/// 剩下不到 2 拍时用前一个八拍。返回值留着当 [shiftRange] 的 last。
SegmentRange eightAt(BeatGrid grid, Duration position, Duration duration) {
  final n = grid.beatsPerBar;
  final first = (grid.beatIndexAt(-kOnBeatTolerance) / n).ceil();
  final last = ((grid.beatIndexAt(duration) - kNearStartBeats) / n).floor();
  // 视频比一个八拍还短，只能整个都练。
  if (first > last) return SegmentRange(Duration.zero, duration, grid: grid);
  final k = (grid.beatIndexAt(position + kSeekSlack) / n).floor().clamp(
    first,
    last,
  );
  final a = grid.beatTime(k * n);
  final b = grid.beatTime((k + 1) * n);
  return SegmentRange(
    _max(a, Duration.zero),
    _min(b, duration),
    fullA: a,
    fullB: b,
    grid: grid,
  );
}

/// 换段后的提示："第 5 个八拍"、"第 5～6 个八拍"；没有网格或在起拍点之前时写时间"0:12～0:16"。
///
/// 不到一个八拍的写上是哪几拍，不然连着换几段提示都一样。
String segmentLabel(Duration a, Duration b, BeatGrid? grid) {
  if (grid != null) {
    final n = grid.beatsPerBar;
    final slack = kOnBeatTolerance.inMicroseconds / grid.beatMicros;
    final first = ((grid.beatIndexAt(a) + slack) / n).floor() + 1;
    final last = ((grid.beatIndexAt(b) - slack) / n).ceil();
    if (first >= 1) {
      final group = _groupName(grid);
      if (last > first) return '第 $first～$last 个$group';
      final from = _beatOn(grid, a);
      final to = _beatOn(grid, b);
      if (from != null && to != null && to > from && to - from < n) {
        final x = from % n + 1;
        final y = (to - 1) % n + 1;
        return x == y ? '第 $first 个$group的第 $x 拍' : '第 $first 个$group的 $x～$y 拍';
      }
      return '第 $first 个$group';
    }
  }
  final x = _wholeSeconds(a);
  final y = _wholeSeconds(b);
  return x == y ? '${formatTime(a)}～${formatTime(b)}' : '$x～$y';
}

/// 分:秒。差几十毫秒到整秒的按整秒写，免得 0:12 的八拍显示成 0:11。
String _wholeSeconds(Duration d) {
  final s = (d.inMilliseconds + 50) ~/ 1000;
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

// ---------------------------------------------------------------- 换段行显示什么（2.2 的表）

/// 换段行里的一个按钮。
class NavButton {
  const NavButton(this.label, this.tooltip, {this.enabled = true});

  final String label;
  final String tooltip;
  final bool enabled;

  @override
  String toString() => '$label${enabled ? '' : '（不可点）'}';
}

/// 换段行的三个按钮，为 null 的不显示。
class SegmentNav {
  const SegmentNav({this.prev, this.here, this.next});

  static const SegmentNav hidden = SegmentNav();

  final NavButton? prev;
  final NavButton? here;
  final NavButton? next;

  /// 一个按钮都没有时整行不显示。
  bool get visible => prev != null || here != null || next != null;
}

/// 换段行该显示什么。正在分解练习时不用它，那个位置显示分解练习的进度。
///
/// 到头、到尾时按钮照样能点，点了提示"已经是第一段了"，比变灰更说得清楚。
/// [last] 的意思同 [shiftRange]：末尾截短过的八拍仍然叫"八拍"。
SegmentNav segmentNav({
  required Duration? a,
  required Duration? b,
  required BeatGrid? grid,
  required Duration duration,
  SegmentRange? last,
}) {
  final ready = a != null && b != null;
  if (grid == null) {
    if (!ready) return SegmentNav.hidden;
    return const SegmentNav(
      prev: NavButton('上一段', '往前换一段，长度不变'),
      next: NavButton('下一段', '往后换一段，长度不变'),
    );
  }
  final group = _groupName(grid);
  final here = NavButton('练这个$group', '把 A、B 设成现在这个$group，马上开始练');
  if (!ready) {
    return SegmentNav(
      prev: NavButton('上一个$group', '先设好 A、B 才能换', enabled: false),
      here: here,
      next: NavButton('下一个$group', '先设好 A、B 才能换', enabled: false),
    );
  }
  final known = last != null && last.matches(a, b, grid);
  final span = known && last.byTime
      ? null
      : _beatSpan(
          grid,
          known ? last.fullA : a,
          known ? last.fullB : b,
          duration,
        );
  final n = grid.beatsPerBar;
  final oneEight =
      span != null && span.from % n == 0 && span.to - span.from == n;
  return SegmentNav(
    prev: oneEight
        ? NavButton('上一个$group', '换到上一个$group')
        : const NavButton('上一段', '往前换一段，长度不变'),
    here: here,
    next: oneEight
        ? NavButton('下一个$group', '换到下一个$group')
        : const NavButton('下一段', '往后换一段，长度不变'),
  );
}

// ---------------------------------------------------------------- 撤销一次（2.3）

/// 会丢掉原来 A、B 的动作。换段和微调按反方向就回来了，不算。
enum UndoableAction { clear, loadSegment, setPoint, practiceHere }

/// 做 [action] 之前是 [a]、[b]，提示条要不要带"撤销"。
bool needsUndo(UndoableAction action, Duration? a, Duration? b) =>
    switch (action) {
      UndoableAction.clear => a != null || b != null,
      // 段落还会换掉速度、重复次数，没设过 A、B 也要能撤销。
      UndoableAction.loadSegment => true,
      UndoableAction.setPoint ||
      UndoableAction.practiceHere => a != null && b != null,
    };

/// 动作之前的样子，撤销时照着恢复。
class SegmentUndo {
  const SegmentUndo({
    required this.a,
    required this.b,
    required this.loopEnabled,
    this.config,
  });

  final Duration? a;
  final Duration? b;
  final bool loopEnabled;

  /// 只有载入段落要恢复练习设置，其他动作为 null。
  final PracticeConfig? config;
}

/// 只记最近一次。8 秒的有效期由提示条管：按钮没了就点不到了。
class UndoSlot {
  String? _videoKey;
  SegmentUndo? _value;

  /// 记下动作之前的样子，替换掉更早的。
  void put(String videoKey, SegmentUndo value) {
    _videoKey = videoKey;
    _value = value;
  }

  /// 取出来，取完就没了。已经换了视频时返回 null，同样清掉。
  SegmentUndo? take(String? videoKey) {
    final v = videoKey != null && videoKey == _videoKey ? _value : null;
    clear();
    return v;
  }

  void clear() {
    _videoKey = null;
    _value = null;
  }
}
