import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import '../beat/start_latency.dart';
import '../models.dart';
import '../native_bridge.dart';
import '../skin/skin.dart';
import '../skin/skin_widgets.dart';
import '../store.dart';
import '../test_log.dart';
import 'compare_math.dart';
import 'record_files.dart';

/// 录完后的对比页：先把原视频（A→B 段，上）和自己的录像（下）合成一个视频，
/// 再播放这一个视频。两路画面在同一个文件里，播放时绝不会一路卡、一路不卡，
/// 看到的也就是存到相册的样子。调对齐、镜像、标签后会自动重新合成。
class ComparePage extends StatefulWidget {
  const ComparePage({
    super.key,
    required this.sourcePath,
    required this.sourceStart,
    required this.sourceEnd,
    required this.speed,
    required this.sourceMirrored,
    required this.recordingPath,
    required this.recordingLead,
    this.sourceRunUntilStop,
    this.notice,
    this.recordingMirrored = true,
    required this.retake,
  });

  final String sourcePath;
  final Duration sourceStart;
  final Duration sourceEnd;
  final double speed;
  final bool sourceMirrored;
  final String recordingPath;

  /// 录像开头多出来的一小段（原视频还没开播），对比和合成时跳过。
  final Duration recordingLead;

  /// 原视频从真正开播到停录走了多久（真实时间）。有它就用录像时长倒推开头多出来的那段，
  /// 比 [recordingLead] 准（BUG-04 1.1）。
  final Duration? sourceRunUntilStop;

  /// 进来时提示一下（例如原视频中途停过，只保留了前几秒，BUG-04 1.3）。
  final String? notice;

  /// 录像默认是否镜像：前置摄像头翻过来（和录的时候看到的一样），后置不翻（BUG-04 1.5 e）。
  final bool recordingMirrored;

  /// 重录时打开的页面。
  final Widget Function() retake;

  @override
  State<ComparePage> createState() => _ComparePageState();
}

class _ComparePageState extends State<ComparePage> {
  /// 播放的是合成好的视频。
  VideoPlayerController? _player;
  String? _playerPath;

  /// 第一次合成没成功（或录像打不开）时的原因，页面上给"重试""重录""保存我的录像"。
  String? _error;
  CompareTiming? _timing;

  /// 算出来的录像开头多出来的那段（不含手动微调）。
  Duration _baseLead = Duration.zero;

  /// 手动对齐微调：正数表示录像往后挪（原视频相对提前）。
  /// 按声音输出方式记住，下次录完自动带上（BUG-04 2.1）。
  Duration _offset = Duration.zero;

  /// 进来时沿用的上次的微调（没有为 0）；改过之后不再提示"已沿用"。
  Duration _inheritedOffset = Duration.zero;

  /// 微调记在哪种声音输出方式下（进页面时的输出方式）。
  final String _output = StartLatencyTracker.instance.output;
  static const Duration _offsetStep = Duration(milliseconds: 40);
  static const Duration _offsetMax = Duration(seconds: 2);

  /// 前置摄像头录制时的预览是照镜子的样子，但 CameraX 录出来的文件没翻转（别人看你的方向），
  /// 默认翻过来，和录的时候看到的一致。后置摄像头本来就不是镜子，不翻。
  late bool _recMirrored = widget.recordingMirrored;
  late bool _srcMirrored = widget.sourceMirrored;

  /// 视频里显示"原视频""我的录像"标签（OPT-01），记住用户的选择。
  bool _labels = true;

  /// 编码器支持 1080×1920；不支持或合成失败过就用 720×1280。
  bool _fullHd = true;

  /// 打开时查到的：这台手机能不能编 1080×1920。"重试"时恢复成它。
  bool _canFullHd = true;

  // ------------------------------------------------------------ 合成状态

  bool _composing = false;
  int _progress = 0;

  /// 设置改了、还没按新设置合成好（这时不能保存，免得存成旧的）。
  bool _dirty = false;
  Timer? _debounce;

  /// 每次开始合成加一；旧的合成结果回来时发现不是最新的就丢掉。
  int _generation = 0;

  /// 合成用的临时文件，离开页面时全部删掉。
  final Set<String> _tempFiles = {};

  bool _saving = false;
  String? _savedWhere;

  /// 改了设置后重新合成失败了：画面还是旧设置的，"保存到相册"不能点，要重试（BUG-04 1.5 c）。
  bool _updateFailed = false;

  /// 原始录像存过（不合成直接存的）：录像本身不会丢了，离开、重录不再问。
  bool _recordingSaved = false;

  /// 存过某一版对比视频（之后改了设置、这一版没存时，提示改成"这一版还没保存"）。
  bool _savedAny = false;

  /// 正在进行的保存（离开时先等它存完，验收第 13 条）。
  Future<bool>? _savingFuture;

  /// 最近一次存进相册的对比视频文件。和现在播的是同一个才算这一版存过（第二轮验收：
  /// 存的过程中改了设置，存完时不能把新的一版也当成存过）。
  String? _savedPath;

  /// 正在离开或正在去重录：后来的返回、重录都不理（第二轮验收：正在保存时连按两下
  /// 返回会多退一页）。
  bool _navigating = false;

  /// 现在播的这一版对比视频存过了。
  bool get _compareSaved =>
      _savedPath != null &&
      _savedPath == _playerPath &&
      !_dirty &&
      !_composing &&
      !_updateFailed;

  /// 现在这一版存过了，或者原始录像存过了（BUG-04 2.2、验收第 12 条）：
  /// 存过一次后又改了设置，新的这一版没存，仍要提醒、离开要问。原始录像存过时录像不会丢，
  /// 离开不问。
  bool get _isSaved => _recordingSaved || _compareSaved;

  /// 用户已经确认离开，放行返回。
  bool _leaving = false;

  /// 改完设置停手这么久再合成，连续点 +/− 时不会每下都合成。
  static const Duration _debounceDelay = Duration(milliseconds: 700);

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    if (_composing) NativeBridge.cancelStackExport();
    _player?.dispose();
    // 录像和合成的临时文件不留在手机里；存到相册的那份不受影响。
    _deleteQuietly(widget.recordingPath);
    for (final p in _tempFiles) {
      _deleteQuietly(p);
    }
    super.dispose();
  }

  void _deleteQuietly(String path) {
    File(path).delete().catchError((Object _) => File(path));
  }

  Future<void> _init() async {
    try {
      // 只需要录像的时长，读完就关掉，不占解码器。
      final probe = VideoPlayerController.file(File(widget.recordingPath));
      final Duration recDuration;
      try {
        await probe.initialize();
        recDuration = probe.value.duration;
      } finally {
        await probe.dispose();
      }
      _baseLead = recordingLeadFromStop(
        recordingDuration: recDuration,
        sourceRun: widget.sourceRunUntilStop,
        fallback: widget.recordingLead,
      );
      var timing = CompareTiming(
        sourceStart: widget.sourceStart,
        sourceEnd: widget.sourceEnd,
        speed: widget.speed,
        recordingDuration: recDuration,
        lead: _baseLead,
      );
      if (timing.length <= Duration.zero) throw Exception('录像太短');
      final results = await Future.wait<Object>([
        NativeBridge.canEncode(1080, 1920),
        Store.loadExportLabels(),
        Store.loadCompareOffset(_output),
      ]);
      if (!mounted) return;
      // 沿用这种输出方式上次的微调，一进来就按它合成，只合成一次。
      var saved = Duration(milliseconds: results[2] as int);
      if (saved > _offsetMax) saved = _offsetMax;
      if (saved < -_offsetMax) saved = -_offsetMax;
      if (saved != Duration.zero) {
        final t = timing.withLead(_baseLead + saved);
        if (t.length >= const Duration(milliseconds: 500)) {
          timing = t;
          _offset = saved;
          _inheritedOffset = saved;
        }
      }
      _canFullHd = results[0] as bool;
      setState(() {
        _timing = timing;
        _fullHd = _canFullHd;
        _labels = results[1] as bool;
      });
      await _compose();
    } catch (e) {
      TestLog.instance.add(TestLog.error, '打不开录像：${_reason(e)}');
      if (mounted) setState(() => _error = '录像打不开了。请点"重录"再录一条。');
    }
  }

  // ------------------------------------------------------------ 合成

  /// 设置改了：先暂停，停手一会儿后按新设置重新合成。
  void _settingsChanged() {
    _player?.pause();
    setState(() {
      _dirty = true;
      _savedWhere = null;
    });
    _debounce?.cancel();
    _debounce = Timer(_debounceDelay, _compose);
  }

  /// 按当前设置合成，合成好就换成新视频播放，保持原来的进度。
  Future<void> _compose() async {
    _debounce?.cancel();
    final timing = _timing;
    if (timing == null) return;
    final gen = ++_generation;
    if (_composing) await NativeBridge.cancelStackExport();
    if (!mounted || gen != _generation) return;
    setState(() {
      _composing = true;
      _progress = 0;
      _dirty = false;
      _updateFailed = false;
    });

    // 对比视频也不放缓存（BUG-11 2.1）：在对比页上看、改对齐的时候系统可能清缓存。
    final out = await RecordFiles.newComparePath();
    _tempFiles.add(out);
    try {
      try {
        await _export(timing, out, _fullHd, gen);
      } on StackExportCancelled {
        rethrow;
      } catch (e) {
        // 有的手机声称支持 1080×1920 却编不出来，降到 720×1280 再试一次。空间满了不降：降了以后
        // 只有重新打开才改回来，腾出空间再合成也是 720p（产品经理验收 2477ae9）。
        if (!_fullHd || !mounted || gen != _generation) rethrow;
        if (await RecordFiles.isNoSpace(e)) rethrow;
        // 等查空间的时候可能离开了、又开始了新的一次合成。
        if (!mounted || gen != _generation) rethrow;
        _fullHd = false;
        if (mounted) setState(() => _progress = 0);
        await _export(timing, out, false, gen);
      }
    } on StackExportCancelled {
      // 被更新的一次合成取代了，或者离开了页面。
      _deleteQuietly(out);
      return;
    } catch (e) {
      _deleteQuietly(out);
      TestLog.instance.add(TestLog.error, '合成失败：$e');
      final reason = await _composeReason(e);
      if (!mounted || gen != _generation) return;
      setState(() {
        _composing = false;
        if (_player == null) {
          _error = reason;
        } else {
          // 改了设置后重新合成失败：现在播的是旧设置的视频，不能当成新的存（BUG-04 1.5 c）。
          _updateFailed = true;
        }
      });
      if (_player != null) _toast('按新设置更新画面失败：$reason');
      return;
    }
    if (!mounted || gen != _generation) {
      _deleteQuietly(out);
      return;
    }

    final next = VideoPlayerController.file(File(out));
    try {
      await next.initialize();
      await next.setLooping(false);
    } catch (e) {
      await next.dispose();
      _deleteQuietly(out);
      TestLog.instance.add(TestLog.error, '合成的视频打不开：${_reason(e)}');
      if (mounted && gen == _generation) {
        // 按合成失败处理（验收第 14 条）：第一次就去失败页；改设置后的这一次就标记
        // "画面没更新"，不能把旧的当成新的存下来。
        setState(() {
          _composing = false;
          if (_player == null) {
            _error = '合成好的视频打不开。请点"重试"；还不行就点"保存我的录像"，录像还在。';
          } else {
            _updateFailed = true;
          }
        });
        if (_player != null) _toast('按新设置更新画面失败：合成的视频打不开');
      }
      return;
    }
    if (!mounted || gen != _generation) {
      await next.dispose();
      _deleteQuietly(out);
      return;
    }
    final old = _player;
    final oldPath = _playerPath;
    final keep = old?.value.position;
    if (keep != null && keep < next.value.duration) await next.seekTo(keep);
    if (!mounted || gen != _generation) {
      await next.dispose();
      _deleteQuietly(out);
      return;
    }
    setState(() {
      _player = next;
      _playerPath = out;
      _composing = false;
    });
    await old?.dispose();
    if (oldPath != null) {
      _deleteQuietly(oldPath);
      _tempFiles.remove(oldPath);
    }
  }

  Future<void> _export(CompareTiming timing, String out, bool fullHd, int gen) {
    // 和保存到相册的是同一个视频：9:16 竖屏，上下等分，各自完整显示、居中。
    final layout = stackLayout(16 / 9, 9 / 16, fullHd: fullHd);
    final length = timing.length;
    return NativeBridge.stackExport(
      source: widget.sourcePath,
      sourceStart: timing.sourceFrom,
      sourceEnd: timing.srcAt(length),
      speed: widget.speed,
      sourceMirror: _srcMirrored,
      recording: widget.recordingPath,
      recordingStart: timing.recordingStart,
      recordingEnd: timing.recAt(length),
      recordingMirror: _recMirrored,
      width: layout.width,
      half: layout.half,
      divider: layout.divider,
      labels: _labels,
      out: out,
      onProgress: (p) {
        if (mounted && gen == _generation) setState(() => _progress = p);
      },
    );
  }

  // ------------------------------------------------------------ 保存

  bool get _canSave =>
      _player != null &&
      _playerPath != null &&
      !_composing &&
      !_dirty &&
      !_updateFailed;

  /// 存合成好的对比视频。返回是否存成了。
  Future<bool> _save() async {
    final path = _playerPath;
    if (!_canSave || path == null || _saving) return false;
    return _saveFile(path, '舞蹈对比', compare: true);
  }

  /// 不合成，直接存自己的录像（合成失败时用，BUG-04 2.2）。
  Future<bool> _saveRecording() =>
      _saveFile(widget.recordingPath, '舞蹈录像', compare: false);

  Future<bool> _saveFile(
    String path,
    String prefix, {
    required bool compare,
  }) async {
    if (_saving) return false;
    setState(() => _saving = true);
    final done = _doSave(path, prefix, compare: compare);
    _savingFuture = done;
    try {
      return await done;
    } finally {
      if (identical(_savingFuture, done)) _savingFuture = null;
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<bool> _doSave(
    String path,
    String prefix, {
    required bool compare,
  }) async {
    try {
      final where = await NativeBridge.saveToGallery(
        path,
        '${prefix}_${_stamp(DateTime.now())}.mp4',
      );
      if (!mounted) return true;
      setState(() {
        if (compare) {
          _savedWhere = where;
          _savedPath = path;
          _savedAny = true;
        } else {
          _recordingSaved = true;
        }
      });
      // 没裁过的录像开头多出准备和数拍的几秒（OPT-10：先录上再数拍，需求 2.6）。
      _toast(compare ? '已保存到$where' : '录像已保存到$where（开头几秒是准备和数拍）');
      return true;
    } catch (e) {
      // 英文原因进测试记录，页面上写中文（BUG-11 2.3）。
      TestLog.instance.add(TestLog.error, '存相册失败：$e');
      final full = await RecordFiles.isNoSpace(e);
      _toast(full ? '手机空间不够，没存进相册。清出一些空间再点一次，录像还在。' : '没存进相册，请再点一次。录像还在。');
      return false;
    }
  }

  /// 合成失败时页面上写的（BUG-11 2.3）：空间不够的说清楚、录像还在；HDR、录像太短换成看得懂的话；
  /// 别的原因写一句中文（英文原因已经进了测试记录）。
  static Future<String> _composeReason(Object e) async {
    if (await RecordFiles.isNoSpace(e)) {
      return '手机空间不够，没能生成对比视频。清出一些空间，再点"重试"，你的录像还在。';
    }
    final msg = e.toString();
    if (msg.contains('HDR') || msg.contains('录像太短')) return _reason(e);
    return '这台手机合成时出错了。请点"重试"；还不行就点"保存我的录像"，录像还在。';
  }

  /// 合成出错的原因，换成看得懂的话。
  static String _reason(Object e) {
    final msg = e.toString().replaceFirst('Exception: ', '');
    if (msg.contains('HDR')) {
      // 英文原因不接在后面（已经进了测试记录）。
      return '原视频是 HDR（高动态范围）格式，这台手机合成不了。可以点"保存我的录像"。';
    }
    if (msg.contains('录像太短')) return '录像太短，请重录。';
    return msg;
  }

  // ------------------------------------------------------------ 离开、重录、重试

  /// 没保存时先问一次（BUG-04 2.2）。返回 true 表示可以离开（录像会删）。
  Future<bool> _confirmLeave() async {
    // 正在存：等它存完再决定（验收第 13 条），不然点"保存录像"没反应、还可能存出两份。
    final saving = _savingFuture;
    if (saving != null) await saving;
    if (!mounted) return false;
    if (_isSaved) return true;
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_savedAny ? '改过之后的这一版还没保存' : '这条录像还没保存'),
        content: const Text('离开就会删除。要先保存吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, 'discard'),
            child: const Text('不要了'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, 'save'),
            child: const Text('保存录像'),
          ),
        ],
      ),
    );
    if (!mounted) return false;
    if (choice == 'discard') return true;
    if (choice == 'save') {
      // 有合成好的就存对比视频（就是现在看到的），否则存原始录像。
      return _canSave ? _save() : _saveRecording();
    }
    return false;
  }

  Future<void> _leave() async {
    if (_navigating) return;
    _navigating = true;
    try {
      if (!await _confirmLeave() || !mounted) return;
      // PopScope 要按 canPop = true 重建，确认框也要真正关掉，再返回：
      // 不然这次返回又会被拦下来，或者落在还没关完的确认框上。
      setState(() => _leaving = true);
      await _untilOnTop();
      if (mounted) Navigator.of(context).pop();
    } finally {
      if (!_leaving) _navigating = false;
    }
  }

  Future<void> _retake() async {
    if (_navigating) return;
    _navigating = true;
    try {
      if (!await _confirmLeave() || !mounted) return;
      _leaving = true;
      await _untilOnTop();
      if (!mounted) return;
      await Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(builder: (_) => widget.retake()),
      );
    } finally {
      if (!_leaving) _navigating = false;
    }
  }

  /// 等到这一页重新在最上面（盖在上面的确认框关完了）。
  Future<void> _untilOnTop() async {
    final route = ModalRoute.of(context);
    for (
      var i = 0;
      i < 120 && mounted && route != null && !route.isCurrent;
      i++
    ) {
      await WidgetsBinding.instance.endOfFrame;
    }
    if (mounted) await WidgetsBinding.instance.endOfFrame;
  }

  void _retry() {
    setState(() {
      _error = null;
      _fullHd = _canFullHd; // 上一次降到 720p 的，重试时恢复成原来查到的能力
    });
    if (_timing == null) {
      _init();
    } else {
      _compose();
    }
  }

  String _stamp(DateTime d) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}${two(d.month)}${two(d.day)}_'
        '${two(d.hour)}${two(d.minute)}${two(d.second)}';
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  // ------------------------------------------------------------ 播放

  Future<void> _togglePlay() async {
    final p = _player;
    if (p == null) return;
    if (p.value.isPlaying) {
      await p.pause();
      return;
    }
    if (p.value.position >=
        p.value.duration - const Duration(milliseconds: 100)) {
      await p.seekTo(Duration.zero);
    }
    await p.play();
  }

  /// 手动微调对齐，改完自动重新合成。
  void _nudgeOffset(Duration delta) {
    final timing = _timing;
    if (timing == null) return;
    var next = _offset + delta;
    if (next > _offsetMax) next = _offsetMax;
    if (next < -_offsetMax) next = -_offsetMax;
    final t = timing.withLead(_baseLead + next);
    if (t.length < const Duration(milliseconds: 500)) return;
    _offset = next;
    _timing = t;
    Store.saveCompareOffset(_output, next.inMilliseconds);
    _settingsChanged();
  }

  /// 微调的显示，例如"+0.12 秒"。
  static String offsetText(Duration d) {
    final ms = d.inMilliseconds;
    final sign = ms > 0 ? '+' : (ms < 0 ? '−' : '±');
    return '$sign${(ms.abs() / 1000).toStringAsFixed(2)} 秒';
  }

  /// 正数表示录像跳过更多开头，画面里的动作整体提前。
  String get _offsetLabel => offsetText(_offset);

  // ------------------------------------------------------------ 界面

  @override
  Widget build(BuildContext context) {
    final player = _player;
    return PopScope(
      // 正在离开 / 去重录时不放行别的返回，免得多退一页。
      canPop: _leaving || (_isSaved && !_navigating),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave();
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: darkNavBarStyle, // 底部三个键用浅色（OPT-14 2.3）
        child: Scaffold(
          appBar: AppBar(title: const Text('对比')),
          body: Column(
            children: [
              // 这一条为什么短：一直写着，直到离开（OPT-10 2.4），不用只闪几秒的提示条。
              if (widget.notice case final n?) _noticeBanner(n),
              Expanded(
                child: _error != null
                    ? _failedView(_error!)
                    : LayoutBuilder(
                        builder: (context, box) => Column(
                          children: [
                            Expanded(
                              child: player == null
                                  ? _firstComposeView()
                                  : _videoView(player),
                            ),
                            // 字号很大、小屏又有横条时控件区放不下："保存到相册"会整个跑到屏幕
                            // 外面（OPT-10 第四批验收）。最多占六成，放不下就能滚动。
                            if (player != null)
                              ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxHeight: box.maxHeight * 0.6,
                                ),
                                child: SingleChildScrollView(
                                  child: _controls(player),
                                ),
                              ),
                          ],
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _noticeBanner(String message) {
    final theme = Theme.of(context);
    return Material(
      key: const ValueKey('compare-notice'),
      color: theme.colorScheme.tertiaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            Icon(
              Icons.info_outline,
              color: theme.colorScheme.onTertiaryContainer,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: TextStyle(color: theme.colorScheme.onTertiaryContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 第一次合成失败（或录像打不开）：说明原因，给"重试""重录""保存我的录像"（BUG-04 2.2）。
  Widget _failedView(String reason) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('没能生成对比视频', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(reason, textAlign: TextAlign.center),
            const SizedBox(height: 20),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                FilledButton(onPressed: _retry, child: const Text('重试')),
                OutlinedButton(onPressed: _retake, child: const Text('重录')),
                OutlinedButton(
                  onPressed: _saving ? null : _saveRecording,
                  child: const Text('保存我的录像'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 第一次合成时：还没有视频可播。
  Widget _firstComposeView() {
    final theme = Theme.of(context);
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: SizedBox(
              width: 260,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _timing == null ? '正在准备' : '正在生成对比视频 $_progress%',
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: 14),
                  LinearProgressIndicator(
                    value: _timing == null ? null : _progress / 100,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '先把原视频和录像合成一个视频再播放，两路画面完全同步、不会卡。',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _videoView(VideoPlayerController player) {
    final aspect = player.value.aspectRatio;
    return GestureDetector(
      onTap: _togglePlay,
      child: ColoredBox(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Center(
              child: AspectRatio(
                aspectRatio: aspect > 0 ? aspect : 9 / 16,
                child: VideoPlayer(player),
              ),
            ),
            if (_composing || _dirty)
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                child: ColoredBox(
                  color: Colors.black.withValues(alpha: 0.7),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Text(
                          _composing ? '正在按新设置更新画面 $_progress%' : '停手后更新画面…',
                          style: const TextStyle(color: Colors.white),
                        ),
                      ),
                      LinearProgressIndicator(
                        value: _composing ? _progress / 100 : null,
                        minHeight: 3,
                      ),
                    ],
                  ),
                ),
              ),
            if (_updateFailed && !_composing && !_dirty)
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                child: ColoredBox(
                  color: Colors.black.withValues(alpha: 0.7),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          child: Text(
                            '按新设置更新画面失败，现在播的还是改之前的',
                            style: TextStyle(color: Colors.white),
                          ),
                        ),
                      ),
                      TextButton(
                        // 和失败页的"重试"一样先按手机本来的能力（1080p 偶尔失败过一次、又不是
                        // 空间的原因时，不一直停在 720p，产品经理验收 e22667f）。
                        onPressed: () {
                          _fullHd = _canFullHd;
                          _compose();
                        },
                        child: const Text('重试'),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _controls(VideoPlayerController player) {
    final theme = Theme.of(context);
    final skin = SkinScope.of(context);
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ValueListenableBuilder<VideoPlayerValue>(
              valueListenable: player,
              builder: (context, v, _) {
                final ms = v.duration.inMilliseconds.toDouble();
                return Row(
                  children: [
                    IconButton.filled(
                      iconSize: 32,
                      icon: Icon(v.isPlaying ? Icons.pause : Icons.play_arrow),
                      tooltip: v.isPlaying ? '暂停' : '播放',
                      onPressed: _togglePlay,
                    ),
                    Expanded(
                      child: Slider(
                        value: v.position.inMilliseconds
                            .clamp(0, ms > 0 ? ms : 0)
                            .toDouble(),
                        max: ms > 0 ? ms : 1,
                        onChangeStart: (_) => player.pause(),
                        onChanged: (x) =>
                            player.seekTo(Duration(milliseconds: x.round())),
                      ),
                    ),
                    // 字号很大时缩小，不把这一行撑出屏幕（OPT-10 第四批验收）。
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 120),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '${formatTime(v.position)} / ${formatTime(v.duration)}',
                          style: theme.textTheme.labelMedium?.copyWith(
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
            // 窄屏、字号放大时换行，不把"重录"挤出去（BUG-04）。
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilterChip(
                  label: const Text('原视频镜像'),
                  selected: _srcMirrored,
                  onSelected: (v) {
                    _srcMirrored = v;
                    _settingsChanged();
                  },
                ),
                FilterChip(
                  label: const Text('录像镜像'),
                  selected: _recMirrored,
                  onSelected: (v) {
                    _recMirrored = v;
                    _settingsChanged();
                  },
                ),
                TextButton.icon(
                  onPressed: _retake,
                  icon: const Icon(Icons.replay),
                  label: const Text('重录'),
                ),
              ],
            ),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '对不齐？我慢了点 +',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: skin.muted,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.remove),
                  tooltip: '录像往后挪 0.04 秒',
                  onPressed: () => _nudgeOffset(-_offsetStep),
                ),
                GestureDetector(
                  onLongPress: _offset == Duration.zero
                      ? null
                      : () => _nudgeOffset(-_offset),
                  child: SizedBox(
                    width: 74,
                    child: Text(
                      _offsetLabel,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.add),
                  tooltip: '录像往前挪 0.04 秒',
                  onPressed: () => _nudgeOffset(_offsetStep),
                ),
              ],
            ),
            if (_offset != Duration.zero)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _offset == _inheritedOffset
                          ? '已沿用上次的 ${offsetText(_offset)}'
                                '（${AudioOutput.label(_output)}）'
                          : '会记住这次的微调，下次录完自动带上',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: skin.muted,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => _nudgeOffset(-_offset),
                    child: const Text('归零'),
                  ),
                ],
              ),
            Row(
              children: [
                Expanded(
                  // 没存过时常驻提醒：离开或重录会删掉这条录像（BUG-04 2.2）。
                  child: Text(
                    _saving
                        ? '正在保存…'
                        : _compareSaved
                        ? '保存的视频就是上面播放的这个'
                        : _recordingSaved
                        ? '你的录像已经存了，这个对比视频还没存'
                        : _savedAny
                        ? '改过之后的这一版还没保存：离开或重录前先存'
                        : '还没保存：离开或重录会删掉这条录像',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: _isSaved || _saving
                          ? skin.muted
                          : theme.colorScheme.error,
                    ),
                  ),
                ),
                Text('在视频里显示标签', style: theme.textTheme.bodySmall),
                Switch(
                  value: _labels,
                  onChanged: (v) {
                    _labels = v;
                    Store.saveExportLabels(v);
                    _settingsChanged();
                  },
                ),
              ],
            ),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _canSave && !_saving ? _save : null,
                icon: Icon(_compareSaved ? Icons.check : Icons.download),
                label: Text(
                  _composing || _dirty
                      ? '正在更新画面…'
                      : _updateFailed
                      ? '画面没更新，先重试'
                      : _saving
                      ? '正在保存…'
                      : (_compareSaved ? '已保存，再存一份' : '保存到相册'),
                ),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ),
            if (_savedWhere case final where? when _compareSaved)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '在$where',
                  style: theme.textTheme.bodySmall?.copyWith(color: skin.muted),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
