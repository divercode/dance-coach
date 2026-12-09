import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

import '../models.dart';
import '../native_bridge.dart';
import '../skin/skin.dart';
import '../store.dart';
import 'compare_math.dart';

/// 录完后的对比页：上面原视频（A→B 段），下面自己的录像，一起播放；
/// 可以把两段上下拼成一个视频存到相册。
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

  /// 重录时打开的页面。
  final Widget Function() retake;

  @override
  State<ComparePage> createState() => _ComparePageState();
}

class _ComparePageState extends State<ComparePage> {
  late final VideoPlayerController _src = VideoPlayerController.file(
    File(widget.sourcePath),
  );
  late final VideoPlayerController _rec = VideoPlayerController.file(
    File(widget.recordingPath),
  );

  bool _ready = false;
  String? _error;
  bool _playing = false;
  Timer? _sync;

  /// 对比时间轴上的位置（0 到 [_length]），按真实时间算。
  final ValueNotifier<Duration> _t = ValueNotifier(Duration.zero);
  late CompareTiming _timing;
  Duration get _length => _timing.length;

  /// 手动对齐微调：正数表示录像往后挪（原视频相对提前）。
  Duration _offset = Duration.zero;
  static const Duration _offsetStep = Duration(milliseconds: 40);
  static const Duration _offsetMax = Duration(seconds: 2);

  /// 录制时的预览是照镜子的样子，但 CameraX 录出来的文件没翻转（别人看你的方向），
  /// 默认翻过来，和录的时候看到的一致。
  bool _recMirrored = true;
  late bool _srcMirrored = widget.sourceMirrored;

  bool _exporting = false;
  int _progress = 0;
  String? _savedWhere;
  String? _exportPath;

  /// 合成视频里显示标签（OPT-01），记住用户的选择。
  bool _exportLabels = true;

  @override
  void initState() {
    super.initState();
    _init();
    Store.loadExportLabels().then((v) {
      if (mounted) setState(() => _exportLabels = v);
    });
  }

  @override
  void dispose() {
    _sync?.cancel();
    if (_exporting) NativeBridge.cancelStackExport();
    _src.dispose();
    _rec.dispose();
    _t.dispose();
    // 录像和合成的临时文件不留在手机里；存到相册的那份不受影响。
    _deleteQuietly(widget.recordingPath);
    if (_exportPath case final p?) _deleteQuietly(p);
    super.dispose();
  }

  void _deleteQuietly(String path) {
    File(path).delete().catchError((Object _) => File(path));
  }

  Future<void> _init() async {
    try {
      await Future.wait([_src.initialize(), _rec.initialize()]);
      await _src.setPlaybackSpeed(widget.speed);
      await _src.setLooping(false);
      await _rec.setLooping(false);
      await _rec.setVolume(0);
      _timing = CompareTiming(
        sourceStart: widget.sourceStart,
        sourceEnd: widget.sourceEnd,
        speed: widget.speed,
        recordingDuration: _rec.value.duration,
        lead: widget.recordingLead,
      );
      if (_length <= Duration.zero) throw Exception('录像太短');
      await _seek(Duration.zero);
      if (!mounted) return;
      setState(() => _ready = true);
    } catch (e) {
      if (mounted) setState(() => _error = '打不开录像：$e');
    }
  }

  // ------------------------------------------------------------ 同步播放

  Duration _srcAt(Duration t) => _timing.srcAt(t);

  Future<void> _seek(Duration t) async {
    if (t < Duration.zero) t = Duration.zero;
    if (t > _length) t = _length;
    _t.value = t;
    await Future.wait([_src.seekTo(_srcAt(t)), _rec.seekTo(_timing.recAt(t))]);
  }

  /// 手动微调对齐，停在当前画面上方便对照。
  Future<void> _nudgeOffset(Duration delta) async {
    var next = _offset + delta;
    if (next > _offsetMax) next = _offsetMax;
    if (next < -_offsetMax) next = -_offsetMax;
    final timing = _timing.withLead(widget.recordingLead + next);
    if (timing.length < const Duration(milliseconds: 500)) return;
    await _pause();
    setState(() {
      _offset = next;
      _timing = timing;
    });
    await _seek(_t.value);
  }

  /// 正数表示录像跳过更多开头，画面里的动作整体提前。
  String get _offsetLabel {
    final ms = _offset.inMilliseconds;
    final sign = ms > 0 ? '+' : (ms < 0 ? '−' : '±');
    return '$sign${(ms.abs() / 1000).toStringAsFixed(2)} 秒';
  }

  // 同步策略（BUG-01）：原视频带声音，是用户在跟的那一路，播放中从不跳转它；
  // 只校正静音的录像——偏差明显时用固定速度慢慢追、追平就恢复，大偏差才跳转。
  // 录像的速度尽量少改：每改一次播放器都会重置出帧节奏，改得勤录像就会卡。

  /// 最近几次的偏差（录像实际位置 − 应在的位置）。
  final List<Duration> _drifts = [];

  /// 录像当前的播放速度（避免重复设置同一个值）。
  double _recRate = 1.0;

  /// 校正还没做完时跳过下一次检查。
  bool _syncBusy = false;

  /// 在这个时刻之前不判断偏差（刚开播、刚拖动、刚跳转，两路还没稳定）。
  final Stopwatch _clock = Stopwatch()..start();
  Duration _settleUntil = Duration.zero;

  static const Duration _syncInterval = Duration(milliseconds: 100);
  static const Duration _settleAfterPlay = Duration(milliseconds: 500);
  static const Duration _settleAfterRecSeek = Duration(seconds: 1);

  Future<void> _setRecRate(double rate) async {
    if ((rate - _recRate).abs() < 0.001) return;
    _recRate = rate;
    await _rec.setPlaybackSpeed(rate);
  }

  Future<void> _play() async {
    if (_t.value >= _length - const Duration(milliseconds: 100)) {
      await _seek(Duration.zero);
    }
    await _setRecRate(1.0);
    await Future.wait([_src.play(), _rec.play()]);
    if (!mounted) return;
    _settleUntil = _clock.elapsed + _settleAfterPlay;
    _drifts.clear();
    setState(() => _playing = true);
    _sync?.cancel();
    _sync = Timer.periodic(_syncInterval, (_) => _onTick());
  }

  Future<void> _pause() async {
    _sync?.cancel();
    await Future.wait([_src.pause(), _rec.pause()]);
    await _setRecRate(1.0);
    if (mounted) setState(() => _playing = false);
  }

  Future<void> _onTick() async {
    if (!_playing || _syncBusy) return;
    _syncBusy = true;
    try {
      // 实时位置，而不是插件每 100ms 才更新一次的缓存值。
      final positions = await Future.wait([_src.position, _rec.position]);
      if (!_playing || !mounted) return;
      final srcPos = positions[0] ?? _src.value.position;
      final recPos = positions[1] ?? _rec.value.position;

      // 进度条和结束判定都按原视频算。
      final t = _timing.tAtSource(srcPos);
      _t.value = t < Duration.zero
          ? Duration.zero
          : (t > _length ? _length : t);
      if (t >= _length || srcPos >= widget.sourceEnd) {
        await _pause();
        await _seek(Duration.zero);
        return;
      }

      if (_clock.elapsed < _settleUntil) return;
      final expected = _timing.recAt(t);
      // 两路位置是分两次读的，单次读数有几十毫秒的抖动，取最近 3 次的中位数。
      _drifts.add(recPos - expected);
      if (_drifts.length > 3) _drifts.removeAt(0);
      if (_drifts.length < 3) return;
      switch (recordingCorrection(medianDrift(_drifts), currentRate: _recRate)) {
        case SyncSetRate(:final rate):
          await _setRecRate(rate);
        case SyncSeek():
          await _setRecRate(1.0);
          await _rec.seekTo(expected);
          _drifts.clear();
          _settleUntil = _clock.elapsed + _settleAfterRecSeek;
      }
    } finally {
      _syncBusy = false;
    }
  }

  // ------------------------------------------------------------ 合成

  Future<void> _export() async {
    await _pause();
    setState(() {
      _exporting = true;
      _progress = 0;
    });
    try {
      final dir = await getTemporaryDirectory();
      final stamp = DateTime.now();
      final out = '${dir.path}/stack_${stamp.millisecondsSinceEpoch}.mp4';
      _exportPath = out;
      Future<void> run(bool fullHd) {
        // 和对比页一样：9:16 竖屏，上下等分，各自完整显示、居中。
        final layout = stackLayout(
          _src.value.aspectRatio,
          _rec.value.aspectRatio,
          fullHd: fullHd,
        );
        return NativeBridge.stackExport(
          source: widget.sourcePath,
          sourceStart: _timing.sourceFrom,
          sourceEnd: _srcAt(_length),
          speed: widget.speed,
          sourceMirror: _srcMirrored,
          recording: widget.recordingPath,
          recordingStart: _timing.recordingStart,
          recordingEnd: _timing.recAt(_length),
          recordingMirror: _recMirrored,
          width: layout.width,
          half: layout.half,
          divider: layout.divider,
          labels: _exportLabels,
          out: out,
          onProgress: (p) {
            if (mounted) setState(() => _progress = p);
          },
        );
      }

      final fullHd = await NativeBridge.canEncode(1080, 1920);
      try {
        await run(fullHd);
      } on StackExportCancelled {
        rethrow;
      } catch (_) {
        // 有的手机声称支持 1080×1920 却编不出来，降到 720×1280 再试一次。
        if (!fullHd || !mounted || !_exporting) rethrow;
        setState(() => _progress = 0);
        await run(false);
      }
      final where = await NativeBridge.saveToGallery(
        out,
        '舞蹈对比_${_stamp(stamp)}.mp4',
      );
      if (!mounted) return;
      setState(() => _savedWhere = where);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('已保存到$where')));
    } on StackExportCancelled {
      // 用户点了取消
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _cancelExport() => NativeBridge.cancelStackExport();

  String _stamp(DateTime d) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}${two(d.month)}${two(d.day)}_'
        '${two(d.hour)}${two(d.minute)}${two(d.second)}';
  }

  // ------------------------------------------------------------ 界面

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_exporting,
      child: Scaffold(
        appBar: AppBar(title: const Text('对比')),
        body: _error != null
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Text(_error!, textAlign: TextAlign.center),
                ),
              )
            : !_ready
            ? const Center(child: CircularProgressIndicator())
            : Stack(
                children: [
                  Column(
                    children: [
                      Expanded(child: _videoBox(_src, _srcMirrored, '原视频')),
                      const SizedBox(height: 2),
                      Expanded(child: _videoBox(_rec, _recMirrored, '我的录像')),
                      _controls(),
                    ],
                  ),
                  if (_exporting) _exportOverlay(),
                ],
              ),
      ),
    );
  }

  Widget _videoBox(VideoPlayerController c, bool mirrored, String label) {
    final aspect = c.value.aspectRatio;
    return GestureDetector(
      onTap: _playing ? _pause : _play,
      child: ColoredBox(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Center(
              child: AspectRatio(
                aspectRatio: aspect > 0 ? aspect : 16 / 9,
                child: Transform.flip(flipX: mirrored, child: VideoPlayer(c)),
              ),
            ),
            Positioned(
              left: 10,
              top: 8,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  child: Text(
                    label,
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _controls() {
    final theme = Theme.of(context);
    final skin = SkinScope.of(context);
    final ms = _length.inMilliseconds.toDouble();
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ValueListenableBuilder<Duration>(
              valueListenable: _t,
              builder: (context, t, _) => Row(
                children: [
                  IconButton.filled(
                    iconSize: 32,
                    icon: Icon(_playing ? Icons.pause : Icons.play_arrow),
                    tooltip: _playing ? '暂停' : '一起播放',
                    onPressed: _playing ? _pause : _play,
                  ),
                  Expanded(
                    child: Slider(
                      value: t.inMilliseconds.clamp(0, ms).toDouble(),
                      max: ms,
                      onChangeStart: (_) => _pause(),
                      onChanged: (v) =>
                          _seek(Duration(milliseconds: v.round())),
                    ),
                  ),
                  Text(
                    '${formatTime(t)} / ${formatTime(_length)}',
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
            Row(
              children: [
                FilterChip(
                  label: const Text('原视频镜像'),
                  selected: _srcMirrored,
                  onSelected: (v) => setState(() => _srcMirrored = v),
                ),
                const SizedBox(width: 8),
                FilterChip(
                  label: const Text('录像镜像'),
                  selected: _recMirrored,
                  onSelected: (v) => setState(() => _recMirrored = v),
                ),
                const Spacer(),
                TextButton.icon(
                  onPressed: () => Navigator.of(context).pushReplacement(
                    MaterialPageRoute<void>(builder: (_) => widget.retake()),
                  ),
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
                  onPressed: _exporting
                      ? null
                      : () => _nudgeOffset(-_offsetStep),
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
                  onPressed: _exporting
                      ? null
                      : () => _nudgeOffset(_offsetStep),
                ),
              ],
            ),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '保存的视频和上面看到的画面一致',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: skin.muted,
                    ),
                  ),
                ),
                Text('在视频里显示标签', style: theme.textTheme.bodySmall),
                Switch(
                  value: _exportLabels,
                  onChanged: _exporting
                      ? null
                      : (v) {
                          setState(() => _exportLabels = v);
                          Store.saveExportLabels(v);
                        },
                ),
              ],
            ),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _exporting ? null : _export,
                icon: Icon(_savedWhere == null ? Icons.download : Icons.check),
                label: Text(_savedWhere == null ? '合成上下视频，保存到相册' : '已保存，再存一份'),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ),
            if (_savedWhere case final where?)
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

  Widget _exportOverlay() {
    final theme = Theme.of(context);
    return Positioned.fill(
      child: ColoredBox(
        color: Colors.black54,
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
                      '正在合成 $_progress%',
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: 14),
                    LinearProgressIndicator(value: _progress / 100),
                    const SizedBox(height: 10),
                    Text(
                      '上面原视频、下面录像，声音用原视频的。',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 8),
                    TextButton(
                      onPressed: _cancelExport,
                      child: const Text('取消'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
