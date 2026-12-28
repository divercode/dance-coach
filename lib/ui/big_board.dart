// 全屏大字板（FEAT-06 2.1）：站在两三米外也看得清的拍号、遍数。
//
// 分三层：bigBoardContent 决定写什么，bigBoardLayout 决定多大、放哪里，BigBoard 负责画。
// 前两个是纯函数，状态和尺寸的组合都在单元测试里过。

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../models.dart';
import '../practice_engine.dart';
import '../skin/skin.dart';
import 'view_framing.dart';

/// 数字字号占屏幕短边的比例：默认，和打开"全屏大字"以后。
const double kBigBoardScale = 0.2;
const double kBigBoardLargeScale = 0.32;

/// 特大号、两位数以上的遍数为了放进左右黑边最多缩到原来的几倍（特大号约是短边的 0.27 倍）。
const double kBigBoardMinFit = 0.85;

/// 小字是数字的 0.3 倍，最小 16。
const double kBigBoardNoteScale = 0.3;
const double kBigBoardMinNote = 16;

/// 数字四周留的空。故意留得少：20:9 的屏幕播 16:9，左边黑边只有 92 宽，要放得下 82 号的数字。
const double _pad = 4;

/// 离屏幕边（或顶栏）的距离，和竖屏的拍号徽章一致。
const double _margin = 12;

const double _noteHeight = 1.2;

/// 竖排时给一行最小的小字留的高度：16 × 1.2，排版会取整，往大了算。
const double _noteRow = 20;

/// 分解进度里"第几步"和"第几遍"之间的分隔。
const String _separator = ' · ';

/// 大字板上写什么；整个不显示时用 null。
@immutable
class BigBoardContent {
  const BigBoardContent({
    required this.number,
    this.isOne = false,
    this.notes = const [],
    this.label = '',
  });

  /// 大数字：拍号，或者没有节拍网格时的遍数。
  final int number;

  /// 是不是第 1 拍，要换颜色。
  final bool isOne;

  /// 旁边的小字，一项一行。
  final List<String> notes;

  /// 给读屏念的文字。不含拍号：一秒变两三次，念不过来。
  final String label;

  @override
  bool operator ==(Object other) =>
      other is BigBoardContent &&
      other.number == number &&
      other.isOne == isOne &&
      other.label == label &&
      listEquals(other.notes, notes);

  @override
  int get hashCode => Object.hash(number, isOne, label, Object.hashAll(notes));

  @override
  String toString() => 'BigBoardContent($number, 第一拍 $isOne, $notes)';
}

/// 按练习状态决定大字板写什么，返回 null 就是不显示。
///
/// [beat] 是当前拍号，没有节拍网格（或者用户关了"画面上显示当前拍"）时传 null。
/// [practiceMode]、[loopIndex] 照搬引擎的同名属性。
/// [loopLabel] 是皮肤的遍数文案，没在循环时传什么都不会用到；
/// [drillProgress] 是分解练习的进度（"第 2/4 步 · 第 1/3 遍"），有它就不再写 [loopLabel]。
BigBoardContent? bigBoardContent({
  required PracticePhase phase,
  required int? beat,
  required bool practiceMode,
  required int loopIndex,
  String? loopLabel,
  String? drillProgress,
  double speed = 1.0,
}) {
  // 倒计时、休息已经有居中的大数字了。
  if (phase == PracticePhase.countdown || phase == PracticePhase.resting) {
    return null;
  }
  final looping = practiceMode && loopIndex > 0;
  final progress = drillProgress ?? (looping ? loopLabel : null);
  // 差得比显示的两位小数还少，就是原速。
  final speedNote = (speed - 1).abs() < 0.005 ? null : formatSpeed(speed);
  final label = [?progress, ?speedNote].join('，');
  if (beat != null) {
    return BigBoardContent(
      number: beat,
      isOne: beat == 1,
      notes: [?progress, ?speedNote],
      label: label,
    );
  }
  if (!looping) return null;
  return BigBoardContent(
    number: loopIndex,
    // 大数字就是遍数，小字里不再写；分解练习只留前半截"第几步"。
    notes: [?drillProgress?.split(_separator).first, ?speedNote],
    label: label,
  );
}

/// 大字板放在哪里。
enum BigBoardSpot {
  /// 左侧黑边，竖排。
  left,

  /// 右侧黑边，竖排。挖孔、刘海占掉左侧时用。
  right,

  /// 上方黑边，横排。
  top,

  /// 黑边都放不下，压在画面左上角。
  onVideo,
}

/// 大字板多大、放哪里。
@immutable
class BigBoardLayout {
  const BigBoardLayout({
    required this.spot,
    required this.area,
    required this.axis,
    required this.numberSize,
    required this.noteSize,
  });

  final BigBoardSpot spot;

  /// 大字板可以用的范围，已经让开安全区、顶栏、底栏和提示条。
  final Rect area;

  /// 竖排：小字在数字下面；横排：小字在数字右边。
  final Axis axis;

  final double numberSize;
  final double noteSize;

  /// 在 [area] 里靠哪边。
  Alignment get alignment => switch (spot) {
    BigBoardSpot.left || BigBoardSpot.right => Alignment.center,
    BigBoardSpot.top => Alignment.centerLeft,
    BigBoardSpot.onVideo => Alignment.topLeft,
  };

  /// 黑边放不下，压在画面上。
  bool get onVideo => spot == BigBoardSpot.onVideo;
}

/// 算大字板的字号和位置；剩下的地方小得没法显示时返回 null。
///
/// [video] 是没放大时视频占的矩形（[videoRectIn]）。双指放大后画面会铺到黑边上，
/// 大字板仍待在原处，不跟着手指跳来跳去。
/// [safeArea] 是刘海、圆角，[insets] 是控件显示时顶栏、底栏、提示条占掉的地方。
/// 两个都从屏幕边缘量起，同一边取大的。
/// [digitWidth] 是最宽的数字有几个字号宽，各皮肤字体不同，由界面量出来。
/// [digits] 是大数字有几位：拍号总是一位，没有拍号写遍数时可能有两三位。
/// [noteRows] 是竖排时小字有几行，最多三行：第几步、第几遍、速度。
BigBoardLayout? bigBoardLayout({
  required Size viewport,
  required Rect video,
  bool large = false,
  EdgeInsets safeArea = EdgeInsets.zero,
  EdgeInsets insets = EdgeInsets.zero,
  double digitWidth = 0.6,
  int digits = 1,
  int noteRows = 3,
}) {
  final free = Rect.fromLTRB(
    math.max(safeArea.left, insets.left),
    math.max(safeArea.top, insets.top),
    viewport.width - math.max(safeArea.right, insets.right),
    viewport.height - math.max(safeArea.bottom, insets.bottom),
  );
  final number =
      viewport.shortestSide * (large ? kBigBoardLargeScale : kBigBoardScale);
  final numberWidth = digits * digitWidth; // 整个数字有几个字号宽
  final width = number * numberWidth + 2 * _pad;
  final height = number + 2 * _pad;
  final notes = noteRows == 0 ? 0.0 : noteRows * _noteRow + 2 * _pad;

  BigBoardLayout? place(BigBoardSpot spot, Rect area, Axis axis) {
    // 分屏之类的小窗口里连数字都放不下，只好缩小。
    final size = [
      number,
      area.height - 2 * _pad - (axis == Axis.vertical ? notes : 0),
      (area.width - 2 * _pad) / numberWidth,
    ].reduce(math.min);
    if (!(size >= kBigBoardMinNote)) return null;
    return BigBoardLayout(
      spot: spot,
      area: area,
      axis: axis,
      numberSize: size,
      noteSize: math.max(kBigBoardMinNote, size * kBigBoardNoteScale),
    );
  }

  // 黑边在哪边只看画面，不看横竖屏：折叠屏展开后接近方形，竖着拿两侧也有黑边。
  // 视频总会撑满一个方向，左右两侧和上方不会同时有。
  //
  // 左侧优先。横着拿时挖孔会占掉一侧：394 短边的手机播 16:9 两侧各 76 宽，左侧扣掉 47 的
  // 挖孔就放不下 79 号的数字了，这时用右侧。
  // 先按宽度定下用哪一侧，再看高度够不够：顶栏、底栏只占高度，两侧一样多，
  // 左侧高度不够时右侧也不够，不再去试，控件显示、隐藏时就不会左右来回跳。
  //
  // 特大号常常只比黑边宽几个 dp，压在画面上会挡掉一大块，跳舞的人可能正好在那里。
  // 所以缩到 0.85 倍或以上就放得下的也算放得下，place 里缩到刚好放得下。
  // 两侧各看一次就定，左侧要缩一点、右侧能原样放下时也用左侧：要是先找能原样放下的，
  // 左侧稍窄几个 dp 时，黑边一点点变窄会左、右、左、右来回换。
  //
  // 遍数到了两位数也一样算。只按一位数选地方的话，练到第 10 遍数字会突然缩掉一半，
  // 站远了正好看不清，所以宁可换一次位置。
  final fit = large || digits > 1 ? kBigBoardMinFit : 1.0;
  final needed = number * fit * numberWidth + 2 * _pad;
  final left = Rect.fromLTRB(free.left, free.top, video.left, free.bottom);
  final right = Rect.fromLTRB(video.right, free.top, free.right, free.bottom);
  final (spot, side) = left.width >= needed
      ? (BigBoardSpot.left, left)
      : (BigBoardSpot.right, right);
  if (side.width >= needed) {
    final layout = place(spot, side, Axis.vertical);
    // 控件一显示高度可能就不够了，宁可缩小一点也留在黑边里，不跳到画面上；
    // 比按宽度定好的大小再缩掉一半以上才换地方。
    final fitted = math.min(number, (side.width - 2 * _pad) / numberWidth);
    if (layout != null && layout.numberSize >= fitted / 2) return layout;
  }
  final top = Rect.fromLTRB(
    free.left + _margin,
    free.top,
    free.right - _margin,
    video.top,
  );
  // 右边还要放得下几个字的小字，不然不如到画面上去。
  if (top.height >= height && top.width >= width + 4 * kBigBoardMinNote) {
    return place(BigBoardSpot.top, top, Axis.horizontal);
  }
  // 到这里还没放下，就按原来的大小压在画面上，不再为了塞进黑边缩得更小：
  // 打开"全屏大字"就是为了站得更远也看得清，挡住一点画面是说好的。
  final area = Rect.fromLTRB(
    free.left + _margin,
    free.top + _margin,
    free.right - _margin,
    free.bottom - _margin,
  );
  return place(
    BigBoardSpot.onVideo,
    area,
    // 横屏竖着排，一部分落在左边的黑边里，挡住的画面少；高度不够才横排。
    viewport.width > viewport.height && area.height >= height + notes
        ? Axis.vertical
        : Axis.horizontal,
  );
}

/// 全屏大字板，铺满整个画面（放在 Stack 里用 Positioned.fill），不拦截点击。
///
/// 自己监听 [listenable]：每次通知重新取一遍 [content]，内容变了才重建，
/// 所以可以直接监听每帧都变的播放位置，不用播放页跟着重建。
class BigBoard extends StatefulWidget {
  const BigBoard({
    super.key,
    required this.listenable,
    required this.content,
    required this.videoAspect,
    this.large = false,
    this.insets = EdgeInsets.zero,
    this.safeArea,
  });

  final Listenable listenable;

  /// 现在该写什么，一般就是调用 [bigBoardContent]。
  final ValueGetter<BigBoardContent?> content;

  /// 视频宽高比。
  final double videoAspect;

  /// 设置里的"全屏大字"。
  final bool large;

  /// 控件显示时顶栏、底栏、提示条占掉的地方，从屏幕边缘量起；控件隐藏时传零。
  final EdgeInsets insets;

  /// 刘海、圆角，不传就用 MediaQuery 的。
  final EdgeInsets? safeArea;

  @override
  State<BigBoard> createState() => _BigBoardState();
}

class _BigBoardState extends State<BigBoard> {
  BigBoardContent? _content;

  @override
  void initState() {
    super.initState();
    _content = widget.content();
    widget.listenable.addListener(_update);
  }

  @override
  void didUpdateWidget(BigBoard old) {
    super.didUpdateWidget(old);
    if (old.listenable != widget.listenable) {
      old.listenable.removeListener(_update);
      widget.listenable.addListener(_update);
    }
    _content = widget.content();
  }

  @override
  void dispose() {
    widget.listenable.removeListener(_update);
    super.dispose();
  }

  void _update() {
    final next = widget.content();
    if (next != _content) setState(() => _content = next);
  }

  @override
  Widget build(BuildContext context) {
    final content = _content;
    if (content == null) return const SizedBox.shrink();
    final skin = SkinScope.of(context);
    final style = DefaultTextStyle.of(context).style.merge(
      TextStyle(
        color: Colors.white,
        height: 1,
        letterSpacing: 0,
        fontWeight: FontWeight.w900,
        fontFamily: skin.displayFont,
        fontFamilyFallback: skin.displayFallback,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    // 皮肤字体的数字不一定等宽（黄油体的 1 只有别的一半宽），按最宽的留位置。
    final digitWidth = _widestDigit(style);
    final safeArea = widget.safeArea ?? MediaQuery.paddingOf(context);
    return IgnorePointer(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final viewport = constraints.biggest;
          final layout = bigBoardLayout(
            viewport: viewport,
            video: videoRectIn(viewport, widget.videoAspect),
            large: widget.large,
            safeArea: safeArea,
            insets: widget.insets,
            digitWidth: digitWidth,
            digits: '${content.number}'.length,
            noteRows: _rows(content.notes).length,
          );
          if (layout == null) return const SizedBox.shrink();
          return Stack(
            children: [
              AnimatedPositioned.fromRect(
                // 摆法、大小都没变才滑过去。滑的只有范围，放哪里、横排竖排、字号都是
                // 立刻换的，换了摆法还滑，板会先闪到屏幕中间盖住人。左侧、右侧算两种摆法：
                // 手机横着掉个头，挖孔换边，板直接出现在另一侧，不从画面上滑过去。
                key: ValueKey((
                  viewport,
                  layout.spot,
                  layout.axis,
                  layout.numberSize,
                )),
                duration: const Duration(milliseconds: 200),
                rect: layout.area,
                // 正常都放得下，倍数是 1；极端的长文字、小窗口才整体缩小，保证不溢出。
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: layout.alignment,
                  // 读屏的节点只包住板，铺满屏幕会挡住底下能点的画面。
                  child: Semantics(
                    container: true,
                    label: content.label.isEmpty ? null : content.label,
                    excludeSemantics: true,
                    child: _board(skin, style, content, layout, digitWidth),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _board(
    Skin skin,
    TextStyle style,
    BigBoardContent content,
    BigBoardLayout layout,
    double digitWidth,
  ) {
    final vertical = layout.axis == Axis.vertical;
    final area = layout.area.size;
    // 字号是按这几位数算出来的，一定放得下。
    final digits = '${content.number}';
    final cell = Size(
      digits.length * digitWidth * layout.numberSize + 2 * _pad,
      layout.numberSize + 2 * _pad,
    );
    final number = Container(
      width: cell.width,
      height: cell.height,
      padding: const EdgeInsets.all(_pad),
      decoration: BoxDecoration(
        // 第 1 拍的颜色和拍号徽章一致。
        color: content.isOne ? skin.colorB : null,
        borderRadius: BorderRadius.circular(10),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          digits,
          maxLines: 1,
          softWrap: false,
          // 已经够大了，不跟系统字体再放大，不然会挡住画面、溢出。
          textScaler: TextScaler.noScaling,
          style: style.copyWith(
            fontSize: layout.numberSize,
            color: content.isOne ? Colors.black : null,
          ),
        ),
      ),
    );

    final lines = vertical ? _rows(content.notes) : content.notes;
    final noteStyle = style.copyWith(
      height: _noteHeight,
      // 皮肤自己的字体只有一种粗细，再加粗是系统描出来的，笔画多的字会糊成一团。
      fontWeight: skin.displayFont == null ? FontWeight.w700 : FontWeight.w400,
    );
    final room = vertical
        ? Size(area.width - 2 * _pad, area.height - cell.height - 2 * _pad)
        : Size(area.width - cell.width - 4 * _pad, area.height);
    final (texts, noteSize) = _fitNotes(
      lines,
      noteStyle,
      layout.noteSize,
      room,
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        // 和黑边同色：在黑边里看不出底，压在亮画面上字也看得清。
        color: skin.videoBackground.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Flex(
        direction: layout.axis,
        mainAxisSize: MainAxisSize.min,
        children: [
          number,
          if (lines.isNotEmpty)
            Padding(
              // 第 1 拍的色块和小字之间留一点空，不然连成一片。
              padding: vertical
                  ? const EdgeInsets.all(_pad)
                  : const EdgeInsets.symmetric(horizontal: 2 * _pad),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: vertical
                    ? CrossAxisAlignment.center
                    : CrossAxisAlignment.start,
                children: [
                  for (final (i, text) in texts.indexed)
                    Text.rich(
                      // 写短了还是同一条小字，留着完整的文案，按文字找得到它。
                      TextSpan(text: text, semanticsLabel: lines[i]),
                      softWrap: false,
                      textScaler: TextScaler.noScaling,
                      style: noteStyle.copyWith(fontSize: noteSize),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// 最宽的数字有几个字号宽。
double _widestDigit(TextStyle style) {
  const size = 100.0;
  var widest = 0.0;
  for (var d = 0; d <= 9; d++) {
    widest = math.max(widest, _measure('$d', style, size).width);
  }
  return widest / size;
}

/// 竖排的地方窄，"第几步 · 第几遍"分两行写。
List<String> _rows(List<String> notes) => [
  for (final n in notes) ...n.split(_separator),
];

/// 每行小字怎么写、用多大：按 [size] 放得下就写全，放不下先换短的写法，再不行才缩小。
///
/// 不折行：会从中间断成"第 3 / 10"和孤零零一个"遍"，远处更看不明白。
/// 几行一起换写法：黄油体的 1 特别窄，各换各的会写成"2/4步"底下一行"第1/3遍"。
/// 缩到 16 还放不下，就由外面的 FittedBox 连数字一起缩小。
(List<String>, double) _fitNotes(
  List<String> lines,
  TextStyle style,
  double size,
  Size room,
) {
  final forms = [
    for (final line in lines) [line, ..._shorter(line)],
  ];
  final last = forms.fold(0, (n, f) => math.max(n, f.length - 1));
  var texts = lines;
  var width = 0.0;
  var height = 0.0;
  for (var i = 0; i <= last; i++) {
    texts = [for (final f in forms) f[math.min(i, f.length - 1)]];
    final sizes = [for (final t in texts) _measure(t, style, size)];
    width = sizes.fold(0, (w, s) => math.max(w, s.width));
    height = sizes.fold(0, (h, s) => h + s.height);
    // 只超出一点点的不换，字缩小一点就放下了。
    if (width * 0.9 <= room.width) break;
  }
  if (width <= room.width && height <= room.height) return (texts, size);
  final fit = size * math.min(room.width / width, room.height / height);
  return (texts, math.max(kBigBoardMinNote, fit.floorToDouble()));
}

/// 一条小字的短写法，越往后越短："第 3 / 10 遍" → "第3/10遍" → "3/10遍" → "3/10"。
///
/// 分解进度（"第 2/4 步"，斜杠两边没有空格）留着"步""遍"，上下两行都带斜杠，省了分不清。
List<String> _shorter(String note) {
  final tight = [
    for (final part in note.split(_separator))
      part
          .replaceAll(' / ', '/')
          .replaceAll(RegExp(r' (?=[^\x00-\x7f])|(?<=[^\x00-\x7f]) '), ''),
  ].join(_separator);
  final loop = RegExp(r'(\d+) / (\d+)').firstMatch(note);
  return [
    tight,
    tight.replaceAll(RegExp(r'第(?=\d+/)'), ''),
    if (loop != null) '${loop[1]}/${loop[2]}',
  ];
}

Size _measure(String text, TextStyle style, double size) {
  final painter = TextPainter(
    text: TextSpan(
      text: text,
      style: style.copyWith(fontSize: size),
    ),
    textDirection: TextDirection.ltr,
    maxLines: 1,
  )..layout();
  final s = painter.size;
  painter.dispose();
  return s;
}
