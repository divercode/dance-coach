import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

/// 测试记录（OPT-13）：真手机上试的时候，起播量到多少、每一条录制的时间表、校准结果、出的错，
/// 都记在 App 自己的目录里，"练习设置"最下面一点就能复制出来发给开发者。
///
/// - **只收点了名的**：各处一行一行调 [add]，不收所有 `debugPrint`，免得以后谁随手打一行日志就
///   把视频名字带出去。原来的系统日志照样打；
/// - 进来的每一行都先洗一遍（[sanitize]）：链接、BV 号、文件路径换掉。蓝牙设备的名字由调用的
///   地方先换成种类（`AudioOutput.kindOf`）；
/// - 文件最多 [maxBytes]，满了丢旧的；攒着写（[flushDelay] 一次，切到后台马上写），写不进去就算了；
/// - 复制出来的最多 [maxCopy] 个字，放不下的先丢旧的。
class TestLog with WidgetsBindingObserver {
  TestLog._({Future<File?> Function()? file, DateTime Function()? now})
    : _fileOf = file ?? _defaultFile,
      _now = now ?? DateTime.now;

  static TestLog instance = TestLog._();

  /// 测试用：换一个新的（当作重开 App）。[file] 返回 null 表示没有地方存。
  @visibleForTesting
  static TestLog reset({
    Future<File?> Function()? file,
    DateTime Function()? now,
  }) {
    instance._dispose();
    return instance = TestLog._(file: file, now: now);
  }

  static const int maxBytes = 64 * 1024;
  static const int maxCopy = 4000;
  static const Duration flushDelay = Duration(seconds: 2);

  /// 记录的种类（每一行的第二列）。
  static const String latency = '起播';
  static const String take = '录制';
  static const String calibrate = '校准';
  static const String error = '出错';
  static const String sound = '声音';
  static const String detect = '识别';

  /// 每次打开 App 记一行"启动 0.4.1-test.2（2006）"：记录会跨着安装包留下来，没有这一行就分不清
  /// 哪几条是上一个包的。
  static const String launch = '启动';

  final Future<File?> Function() _fileOf;
  final DateTime Function() _now;
  final List<String> _lines = [];
  int _bytes = 0;
  File? _file;
  bool _ready = false;
  bool _dirty = false;
  Timer? _timer;

  /// 写文件一共写了几次（测试看"攒着写"用）。
  @visibleForTesting
  int writes = 0;

  static Future<File?> _defaultFile() async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}/test_log.txt');
  }

  /// 读回上次存的，开始攒着写。App 启动时调一次；没调的（例如测试里）只记在内存里。
  Future<void> init() async {
    try {
      final f = await _fileOf();
      _file = f;
      if (f != null && f.existsSync()) {
        final old = f
            .readAsStringSync()
            .split('\n')
            .where((l) => l.isNotEmpty)
            .toList();
        // 先放旧的，再接着放启动以后已经记下的。
        final since = List<String>.of(_lines);
        _lines.clear();
        _bytes = 0;
        for (final l in [...old, ...since]) {
          _push(l);
        }
      }
    } catch (_) {
      // 存不了就只记在内存里，不影响练习和录制。
    }
    _ready = true;
    WidgetsBinding.instance.addObserver(this);
    if (_lines.isNotEmpty) _schedule();
  }

  void _dispose() {
    _timer?.cancel();
    if (_ready) WidgetsBinding.instance.removeObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      flush();
    }
  }

  /// 记一行。[kind] 用上面的几种。
  void add(String kind, String line) {
    final t = _now();
    String two(int v) => v.toString().padLeft(2, '0');
    final stamp =
        '${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
    _push('$stamp $kind ${sanitize(line).replaceAll('\n', ' ')}');
    if (_ready) _schedule();
  }

  /// 记一行；最后一行要是 [replaces] 认的那种，就盖掉它（手动调 BPM、位置时每点一下记一行
  /// "DanceCoach grid"，点 20 下会把识别结果挤出复制的内容）。
  void addOrReplace(
    String kind,
    String line, {
    required bool Function(String last) replaces,
  }) {
    if (_lines.isNotEmpty && replaces(_lines.last)) {
      _bytes -= _size(_lines.removeLast());
    }
    add(kind, line);
  }

  /// 没接住的错误：留第一行和前 5 层属于本 App 的调用（OPT-13 2.3）。
  void addError(Object error, StackTrace? stack, {String where = '没接住'}) {
    final first = error.toString().split('\n').first;
    final frames = (stack?.toString() ?? '')
        .split('\n')
        .where((l) => l.contains('package:dance_coach/'))
        .take(5)
        .map((l) => l.replaceAll(RegExp(r'\s+'), ' ').trim())
        .join(' | ');
    add(TestLog.error, '$where：$first${frames.isEmpty ? '' : ' @ $frames'}');
  }

  /// 每种自己的上限（产品经理验收 259ea48：原来满了不分种类丢最旧的，正常循环练十几分钟，
  /// 每跳回一次记的"起播"就把录制、校准、出错、启动全挤掉了）。起播按"哪种 + 哪种输出"分开算。
  static const Map<String, int> caps = {
    latency: 15,
    take: 40,
    error: 40,
    calibrate: 20,
    launch: 20,
    sound: 30,
    detect: 30,
  };

  /// 这一行算哪一组（[caps] 的种类；起播再加上哪种、哪种输出）。
  static String groupOf(String line) {
    final parts = line.split(' ');
    if (parts.length < 3) return '';
    final kind = parts[2];
    if (kind != latency) return kind;
    final mark = _kinds.keys.firstWhere(line.contains, orElse: () => '');
    final out = RegExp(r'output=(\S+)').firstMatch(line)?.group(1) ?? '';
    return '$kind|$mark|$out';
  }

  void _push(String line) {
    _lines.add(line);
    _bytes += _size(line);
    final group = groupOf(line);
    final cap = caps[group.split('|').first];
    if (cap != null) {
      var count = 0;
      for (final l in _lines) {
        if (groupOf(l) == group) count++;
      }
      // 这一组超了：丢这一组最旧的。
      for (var i = 0; count > cap && i < _lines.length;) {
        if (groupOf(_lines[i]) == group) {
          _bytes -= _size(_lines.removeAt(i));
          count--;
        } else {
          i++;
        }
      }
    }
    while (_bytes > maxBytes && _lines.length > 1) {
      _bytes -= _size(_lines.removeAt(0));
    }
    _dirty = true;
  }

  /// 真的字节数（产品经理验收 2477ae9：原来每个字按 3 字节算，实际 23KB 就当成超过 64KB，
  /// 把校准、启动一起丢了）。
  static int _size(String l) => utf8.encode(l).length + 1;

  void _schedule() {
    _timer ??= Timer(flushDelay, () {
      _timer = null;
      flush();
    });
  }

  /// 马上写文件（切到后台时）。写不进去就算了。
  Future<void> flush() async {
    _timer?.cancel();
    _timer = null;
    final f = _file;
    if (!_dirty || f == null) return;
    _dirty = false;
    // 先写到同一个目录里的临时文件，写成了再盖过去（产品经理验收：直接写原文件是先清空再写，
    // 手机空间满了写不进去就剩 0 字节，以前的记录全没了，偏偏这时候最需要看）。没写成就留着
    // 旧文件，下次再试。
    final tmp = File('${f.path}.tmp');
    try {
      writes++;
      writeFile(tmp, '${_lines.join('\n')}\n');
      tmp.renameSync(f.path);
    } catch (_) {
      _dirty = true;
      try {
        if (tmp.existsSync()) tmp.deleteSync();
      } catch (_) {}
    }
  }

  /// 测试用：换掉写文件的办法（模拟空间满了写不进去）。
  @visibleForTesting
  static void Function(File file, String text) writeFile = _write;

  static void _write(File file, String text) => file.writeAsStringSync(text);

  /// 某一种最近的 [n] 行（旧的在前）。
  List<String> recent(String kind, int n) {
    final mark = ' $kind ';
    final all = _lines.where((l) => l.contains(mark)).toList();
    return all.length <= n ? all : all.sublist(all.length - n);
  }

  static List<String> _last(Iterable<String> all, int n) {
    final l = all.toList();
    return l.length <= n ? l : l.sublist(l.length - n);
  }

  @visibleForTesting
  List<String> get lines => List.unmodifiable(_lines);

  /// 复制出来的一段文字：[header] 是第一行（版本、安卓版本、型号、时间），[sections] 是"声音"
  /// "现在的视频"这些现场的情况，后面接最近 3 次启动、起播（每种一行）、录制、校准、出错、声音和
  /// 识别。最多 [maxCopy] 个字：放不下时每组至少留最近 3 条，从字数最多的那组丢最旧的。
  String report({
    required String header,
    Map<String, String> sections = const {},
  }) {
    final latencyLines = latencySummary();
    final logs = <String, List<String>>{
      '启动（最近 3 次）': recent(launch, 3),
      '录制（最近 20 条）': recent(take, 20),
      // 一次校准加"用这个值"占两行，取最近 12 行（约 5 次）。
      '校准（最近 5 次）': recent(calibrate, 12),
      '出错（最近 20 条）': recent(error, 20),
      // 照记下来的顺序取，不排序（时间没写年份，跨年会排反）。
      '声音和识别': _last(
        _lines.where((l) => l.contains(' $sound ') || l.contains(' $detect ')),
        20,
      ),
    };
    String build() {
      final b = StringBuffer(header);
      sections.forEach((k, v) => b.write('\n【$k】$v'));
      if (latencyLines.isNotEmpty) {
        b.write('\n【起播（最近 10 次，* 是没计入的）】');
        for (final l in latencyLines) {
          b.write('\n$l');
        }
      }
      logs.forEach((k, v) {
        if (v.isEmpty) return;
        b.write('\n【$k】');
        for (final l in v) {
          b.write('\n$l');
        }
      });
      return b.toString();
    }

    var text = build();
    while (text.length > maxCopy) {
      MapEntry<String, List<String>>? most;
      var mostChars = 0;
      for (final e in logs.entries) {
        if (e.value.length <= 3) continue;
        final chars = e.value.fold<int>(0, (n, l) => n + l.length);
        if (chars > mostChars) {
          most = e;
          mostChars = chars;
        }
      }
      if (most == null) return text.substring(0, maxCopy);
      most.value.removeAt(0);
      text = build();
    }
    return text;
  }

  static const _kinds = <String, String>{
    'kind=resume': '停着开始',
    'kind=seek': '跳回',
    'kind=cont': '接着放',
    ' probe ': '跳好',
    ' 录制页 ': '录制页',
  };

  /// "1.00" → "1×"，"0.50" → "0.5×"，"0.55" → "0.55×"。
  static String _speedText(String s) {
    final v = double.tryParse(s);
    if (v == null) return '$s×';
    var t = v.toStringAsFixed(2);
    t = t.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
    return '$t×';
  }

  static const _outputs = <String, String>{
    'speaker': '外放',
    'wired': '有线',
    'usb': 'USB',
    'bluetooth': '蓝牙',
  };

  /// 起播每种、每种输出一行：`跳回（外放）：88 90 87* 91 ms，现在估计 89`（最近 10 次）。
  List<String> latencySummary() {
    // 只汇总最近一次"换了版本"的启动之后的（不把上一个包、前几天的数混在一起）。
    var from = 0;
    String? lastVersion;
    for (var i = 0; i < _lines.length; i++) {
      final l = _lines[i];
      if (!l.contains(' $launch ')) continue;
      final v = l.substring(l.indexOf(' $launch ') + launch.length + 2);
      if (v != lastVersion) {
        from = i;
        lastVersion = v;
      }
    }
    final mark = ' $latency ';
    final all = [
      for (final l in _lines.skip(from))
        if (l.contains(mark)) l,
    ];
    final out = <String>[];
    for (final MapEntry(key: mark, value: name) in _kinds.entries) {
      final byOutput = <String, List<String>>{};
      for (final l in all.where((l) => l.contains(mark))) {
        final o = RegExp(r'output=(\S+)').firstMatch(l)?.group(1) ?? '?';
        (byOutput[o] ??= []).add(l);
      }
      byOutput.forEach((o, lines) {
        final last = _last(lines, 10);
        // 只在速度变了的地方标一下："1× 88 90 87* 91，0.5× 52 54"（BUG-12 顺带：跳回的延迟
        // 1× 和 0.55× 差得多，先看真机的数字）。没写速度的旧行不标。
        final values = StringBuffer();
        String? lastSpeed;
        for (final l in last) {
          final s = RegExp(r'speed=(\d+(?:\.\d+)?)').firstMatch(l)?.group(1);
          final v =
              '${RegExp(r'(?:measured|seek-ready)=(-?\d+)ms').firstMatch(l)?.group(1) ?? '?'}'
              '${l.contains('不计入') ? '*' : ''}';
          if (s != null && s != lastSpeed) {
            if (values.isNotEmpty) values.write('，');
            values.write('${_speedText(s)} ');
            lastSpeed = s;
          } else if (values.isNotEmpty) {
            values.write(' ');
          }
          values.write(v);
        }
        final next = RegExp(r'next=(-?\d+)ms').firstMatch(last.last)?.group(1);
        out.add(
          '$name（${_outputs[o] ?? o}）：$values ms'
          '${next == null ? '' : '，现在估计 $next'}',
        );
      });
    }
    return out;
  }

  /// 文件路径的开头：手机上 App 能碰到的文件都在这几处下面。
  static const _roots =
      r'(?:(?:content|file)://\S*?|/data/|/storage/|/sdcard/|/mnt/)';

  /// 文件的扩展名：路径换到这里为止（下载的文件名一定带空格、括号，`标题 [1080P 高清] BV….mp4`）。
  static const _exts =
      r'(?:mp4|m4s|m4a|part|mov|mkv|webm|3gp|aac|wav|mp3|jpg|jpeg|png|json|txt|tmp)';

  /// 洗掉不能出现的：文件路径（从 [_roots] 一直换到扩展名，找不到扩展名就换到行尾，中间的空格
  /// 和标点都算进去）、链接、BV 号、av 号。`package:dance_coach/...:行号` 这种调用栈不动。
  static String sanitize(String s) => s
      .replaceAll(
        RegExp('$_roots[^\\n]*\\.$_exts(?![0-9A-Za-z])', caseSensitive: false),
        '<文件>',
      )
      .replaceAll(RegExp('$_roots[^\\n]*'), '<文件>')
      .replaceAll(RegExp(r'https?://\S+'), '<链接>')
      .replaceAll(RegExp(r'BV[0-9A-Za-z]{10}'), '<BV号>')
      .replaceAll(RegExp(r'\bav\d{4,}\b', caseSensitive: false), '<av号>');
}
