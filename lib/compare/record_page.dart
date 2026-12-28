import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import '../models.dart';
import '../skin/skin.dart';
import '../skin/skin_widgets.dart';
import '../tick_sound.dart';
import 'compare_page.dart';

/// 录制对比：倒计时后从 A 点播放原视频，同时用前置摄像头录下自己，到 B 点自动停，
/// 然后进入对比页。
class RecordPage extends StatefulWidget {
  const RecordPage({
    super.key,
    required this.videoPath,
    required this.a,
    required this.b,
    required this.speed,
    required this.mirrored,
    required this.config,
    this.bpm,
  });

  final String videoPath;
  final Duration a;
  final Duration b;
  final double speed;

  /// 原视频是否按镜像显示（跟练习页一致）。
  final bool mirrored;
  final PracticeConfig config;
  final double? bpm;

  @override
  State<RecordPage> createState() => _RecordPageState();
}

enum _Stage { preparing, ready, countdown, recording, finishing, failed }

/// 录制页用的计时器（测试里换成假时钟的）。
@visibleForTesting
Stopwatch Function() recordStopwatch = Stopwatch.new;

/// 倒计时音效（测试里换成不出声的）。
@visibleForTesting
TickSound Function() recordTickSound = TickSound.new;

/// 删掉临时录像。用同步删除：文件不大，而且测试的假时钟里异步文件操作不会完成。
void deleteRecording(String path) {
  try {
    File(path).deleteSync();
  } catch (_) {}
}

class _RecordPageState extends State<RecordPage> with WidgetsBindingObserver {
  final TickSound _sound = recordTickSound();

  /// 摄像头已经开始录（还没停）。
  bool _recordingStarted = false;

  /// 切到后台时释放了摄像头，回来要重新准备。
  bool _suspended = false;

  /// 上一次录制被切后台打断了，回来时提示一下。
  bool _interrupted = false;
  CameraController? _camera;
  VideoPlayerController? _video;

  _Stage _stage = _Stage.preparing;
  String? _error;

  int _count = 0;
  Timer? _countTimer;
  Timer? _watch;
  final Stopwatch _elapsed = recordStopwatch();

  /// 从"开始录制"返回到原视频真正开播之间的时间（旧算法，倒推不出来时用）。
  Duration _recordLead = Duration.zero;

  /// 这次录制的计时：调 `startVideoRecording` 之前开始。
  Stopwatch? _session;

  /// 原视频真正开播的时刻（[_session] 上的时间）。
  Duration? _sourceStartedAt;

  /// 用的是前置摄像头。没有前置时用后置，录像默认不镜像（BUG-04 1.5 e）。
  bool _frontCamera = true;

  /// 正在查原视频有没有中途停住（上一次还没查完就不再查）。
  bool _checkingStall = false;

  /// 原视频比该在的位置落后这么多（真实时间）就算中途停过（BUG-04 1.3）。
  static const Duration stallLimit = Duration(milliseconds: 100);

  /// 中途停住时保留下来的不到这么长就作废。
  static const Duration minKept = Duration(seconds: 1);

  @override
  void initState() {
    super.initState();
    // 上下排列只适合竖屏。
    SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    _sound.init();
    WidgetsBinding.instance.addObserver(this);
    _prepare();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _countTimer?.cancel();
    _watch?.cancel();
    final camera = _camera;
    if (_recordingStarted && camera != null) {
      // 没录完就离开：停掉并删掉临时录像。
      camera
          .stopVideoRecording()
          .then((f) => deleteRecording(f.path))
          .catchError((Object _) {})
          .whenComplete(camera.dispose);
    } else {
      camera?.dispose();
    }
    _video?.dispose();
    _sound.dispose();
    SystemChrome.setPreferredOrientations(const []);
    super.dispose();
  }

  Future<void> _prepare() async {
    try {
      final cams = await availableCameras();
      if (cams.isEmpty) throw Exception('没有找到摄像头');
      final front = cams.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.front,
        orElse: () => cams.first,
      );
      _frontCamera = front.lensDirection == CameraLensDirection.front;
      final camera = CameraController(
        front,
        ResolutionPreset.high,
        enableAudio: false,
      );
      _camera = camera;
      await camera.initialize();
      await camera.lockCaptureOrientation(DeviceOrientation.portraitUp);

      final video = VideoPlayerController.file(File(widget.videoPath));
      _video = video;
      await video.initialize();
      await video.setPlaybackSpeed(widget.speed);
      await video.seekTo(widget.a);
      if (!mounted) return;
      setState(() => _stage = _Stage.ready);
      if (_interrupted) {
        _interrupted = false;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('刚才的录制被打断了，没有保存。请重新开始。')));
      }
    } on CameraException catch (e) {
      _fail(
        e.code == 'CameraAccessDenied' ||
                e.code == 'CameraAccessDeniedWithoutPrompt' ||
                e.code == 'CameraAccessRestricted'
            ? '没有摄像头权限。请到手机设置里给“舞蹈跟练”打开相机权限。'
            : '摄像头打不开：${e.description ?? e.code}',
      );
    } catch (e) {
      _fail('准备失败：$e');
    }
  }

  void _fail(String message) {
    if (!mounted) return;
    setState(() {
      _stage = _Stage.failed;
      _error = message;
    });
  }

  // ------------------------------------------------------------ 流程

  void _start() {
    final cfg = widget.config;
    final bpm = widget.bpm ?? 0;
    final byBeats = cfg.countdownType == CountdownType.beats && bpm > 0;
    final interval = byBeats
        ? Duration(microseconds: (60e6 / (bpm * widget.speed)).round())
        : const Duration(seconds: 1);
    // 关了倒计时也给 3 秒走到镜头前。
    var count = switch (cfg.countdownType) {
      CountdownType.off => 3,
      CountdownType.beats when byBeats => cfg.countdownBeats,
      _ => cfg.countdownSeconds,
    };
    if (count < 3) count = 3;

    setState(() {
      _stage = _Stage.countdown;
      _count = count;
    });
    if (cfg.countdownSound) _sound.tick(last: false);
    _countTimer = Timer.periodic(interval, (t) {
      if (!mounted) return t.cancel();
      if (_count <= 1) {
        t.cancel();
        _beginRecording();
        return;
      }
      setState(() => _count--);
      if (cfg.countdownSound) _sound.tick(last: _count == 1);
    });
  }

  void _cancelCountdown() {
    _countTimer?.cancel();
    setState(() => _stage = _Stage.ready);
  }

  Future<void> _beginRecording() async {
    final camera = _camera;
    final video = _video;
    if (camera == null || video == null || _stage != _Stage.countdown) return;
    try {
      final from = await video.position ?? widget.a;
      final session = recordStopwatch()..start();
      _session = session;
      _sourceStartedAt = null;
      await camera.startVideoRecording();
      final returnedAt = session.elapsed;
      _recordingStarted = true;
      _elapsed
        ..reset()
        ..start();
      if (!mounted || _stage != _Stage.countdown) {
        // 摄像头启动过程中点了"取消"（或离开了）：摄像头其实已经在录，停掉并删掉（BUG-04 1.5 a）。
        if (camera == _camera) await _abortRecording();
        return;
      }
      setState(() => _stage = _Stage.recording);
      await video.play();
      final startedAt = await _measureStart(video, from, session);
      _sourceStartedAt = startedAt;
      final lead = startedAt - returnedAt;
      _recordLead = lead < Duration.zero ? Duration.zero : lead;
      if (!mounted || _stage != _Stage.recording) return;
      _watch = Timer.periodic(const Duration(milliseconds: 30), (_) {
        if (!mounted) return;
        if (video.value.position >= widget.b || video.value.isCompleted) {
          _finish();
        } else {
          setState(() {}); // 刷新录制时长
          _checkStall(video, from, session, startedAt);
        }
      });
    } catch (e) {
      await _abortRecording();
      _fail('开始录制失败：$e');
    }
  }

  /// 录制中核对原视频的位置（BUG-04 1.3）：应该在"开播位置 +（现在 − 开播时刻）× 速度"。
  /// 来电、闹钟时系统会把原视频暂停，铃声停了又自己接着放，录像却一直在录，之后全部错开。
  /// 落后 [stallLimit] 以上，或者播放器报告停了，就到此为止：只保留停住之前的部分。
  Future<void> _checkStall(
    VideoPlayerController video,
    Duration from,
    Stopwatch session,
    Duration startedAt,
  ) async {
    if (_checkingStall || _stage != _Stage.recording) return;
    _checkingStall = true;
    try {
      final pos = await video.position ?? video.value.position;
      if (!mounted || _stage != _Stage.recording) return;
      final expected = from + _scale(session.elapsed - startedAt, widget.speed);
      final behind = _scale(expected - pos, 1 / widget.speed);
      if (behind > stallLimit || !video.value.isPlaying) {
        await _stopAtStall(pos < from ? from : pos, from);
      }
    } finally {
      _checkingStall = false;
    }
  }

  /// 原视频中途停住了：停在 [stalledAt]（原视频的位置）。
  Future<void> _stopAtStall(Duration stalledAt, Duration from) async {
    final kept = _scale(stalledAt - from, 1 / widget.speed);
    final secs = (kept.inMilliseconds / 1000).toStringAsFixed(1);
    if (kept >= minKept) {
      await _finish(
        cutAt: stalledAt,
        notice: '原视频中途停过（可能是来电或闹钟），只保留了前 $secs 秒',
      );
      return;
    }
    // 太短，没有意义：作废，回到可以重新开始。
    _watch?.cancel();
    _elapsed.stop();
    await _abortRecording();
    final video = _video;
    try {
      await video?.pause();
      await video?.seekTo(widget.a);
    } catch (_) {}
    if (!mounted) return;
    setState(() => _stage = _Stage.ready);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('原视频刚开始就停了（只录到 $secs 秒），这条作废了，请重新开始')),
    );
  }

  static Duration _scale(Duration d, double k) =>
      Duration(microseconds: (d.inMicroseconds * k).round());

  /// 原视频真正动起来的时刻（[clock] 上的时间）。
  ///
  /// `play()` 返回不代表画面已经在走，所以反复查询播放位置，直到它第一次真正前进，
  /// 再用前进了多少倒推出开始的时刻。查不到就退回用 `play()` 返回的时间。
  Future<Duration> _measureStart(
    VideoPlayerController video,
    Duration from,
    Stopwatch clock,
  ) async {
    final fallback = clock.elapsed;
    final deadline = fallback + const Duration(seconds: 2);
    while (clock.elapsed < deadline && mounted) {
      final asked = clock.elapsed;
      final pos = await video.position;
      // 查询本身要花时间，取发出和收到的中点当作这个位置对应的时刻。
      final now = asked + (clock.elapsed - asked) ~/ 2;
      if (pos != null && pos - from > const Duration(milliseconds: 15)) {
        final played = Duration(
          microseconds: ((pos - from).inMicroseconds / widget.speed).round(),
        );
        return now - played;
      }
      await Future<void>.delayed(const Duration(milliseconds: 4));
    }
    return fallback;
  }

  /// 中途失败或切到后台：停掉录像并删掉临时文件。
  Future<void> _abortRecording({CameraController? camera}) async {
    _watch?.cancel();
    _elapsed.stop();
    camera ??= _camera;
    if (!_recordingStarted || camera == null) return;
    _recordingStarted = false;
    try {
      final file = await camera.stopVideoRecording();
      deleteRecording(file.path);
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 来电、切到别的 App：摄像头必须释放。录到一半的作废，回来后重新准备。
    // 准备阶段系统弹权限框也会触发 inactive，所以那时不处理。
    final leaving =
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        (state == AppLifecycleState.inactive &&
            (_stage == _Stage.countdown || _stage == _Stage.recording));
    // 正在保存录像时不打断：停录已经在进行，再去停一次会把这条录像丢掉（BUG-04 1.5 d）。
    if (leaving &&
        !_suspended &&
        _stage != _Stage.preparing &&
        _stage != _Stage.finishing) {
      _suspend();
    } else if (state == AppLifecycleState.resumed && _suspended) {
      _suspended = false;
      _prepare();
    }
  }

  Future<void> _suspend() async {
    _suspended = true;
    _countTimer?.cancel();
    final wasRecording = _stage == _Stage.recording;
    if (wasRecording) _interrupted = true;
    // 先把这一套摄像头、播放器拿出来再 await：很快切回来时 _prepare 已经放进了新的，
    // 不能把新的也关掉（BUG-04 1.5 b）。
    final camera = _camera;
    final video = _video;
    _camera = null;
    _video = null;
    if (mounted) setState(() => _stage = _Stage.preparing);
    await _abortRecording(camera: camera);
    await camera?.dispose();
    await video?.dispose();
  }

  /// 结束录制，进入对比页。[cutAt]：原视频中途停住的位置，只用到这里；
  /// [notice]：进对比页后提示一下。
  Future<void> _finish({Duration? cutAt, String? notice}) async {
    if (_stage != _Stage.recording) return;
    _watch?.cancel();
    _elapsed.stop();
    setState(() => _stage = _Stage.finishing);
    final video = _video!;
    final camera = _camera!;
    try {
      await video.pause();
      var end = cutAt ?? await video.position ?? video.value.position;
      if (end > widget.b) end = widget.b;
      // 停录的时刻：录像文件的时长就是从第 0 帧到这里（BUG-04 1.1）。
      final stopAt = _session?.elapsed;
      final file = await camera.stopVideoRecording();
      _recordingStarted = false;
      if (!mounted) {
        deleteRecording(file.path);
        return;
      }
      await Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(
          builder: (_) => ComparePage(
            sourcePath: widget.videoPath,
            sourceStart: widget.a,
            sourceEnd: end,
            speed: widget.speed,
            sourceMirrored: widget.mirrored,
            recordingPath: file.path,
            recordingLead: _recordLead,
            sourceRunUntilStop: stopAt != null && _sourceStartedAt != null
                ? stopAt - _sourceStartedAt!
                : null,
            notice: notice,
            recordingMirrored: _frontCamera,
            retake: () => RecordPage(
              videoPath: widget.videoPath,
              a: widget.a,
              b: widget.b,
              speed: widget.speed,
              mirrored: widget.mirrored,
              config: widget.config,
              bpm: widget.bpm,
            ),
          ),
        ),
      );
    } catch (e) {
      await _abortRecording();
      _fail('结束录制失败：$e');
    }
  }

  // ------------------------------------------------------------ 界面

  @override
  Widget build(BuildContext context) {
    final skin = SkinScope.of(context);
    final camera = _camera;
    final video = _video;
    final ready =
        _stage != _Stage.preparing &&
        _stage != _Stage.failed &&
        camera != null &&
        video != null;

    return PopScope(
      canPop: _stage != _Stage.recording && _stage != _Stage.finishing,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Stack(
            children: [
              if (ready)
                Column(
                  children: [
                    Expanded(child: _sourceView(video)),
                    const SizedBox(height: 2),
                    Expanded(child: _cameraView(camera)),
                  ],
                ),
              if (_stage == _Stage.preparing)
                const Center(child: CircularProgressIndicator()),
              if (_stage == _Stage.failed) _failedView(),
              if (_stage == _Stage.countdown)
                Positioned.fill(
                  child: CountdownOverlay(
                    number: '$_count',
                    caption: skin.countdownCaption.isEmpty
                        ? '站到镜头前'
                        : skin.countdownCaption,
                  ),
                ),
              _topBar(),
              if (ready) _bottomBar(skin),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sourceView(VideoPlayerController video) {
    final aspect = video.value.aspectRatio;
    return Center(
      child: AspectRatio(
        aspectRatio: aspect > 0 ? aspect : 16 / 9,
        child: Transform.flip(
          flipX: widget.mirrored,
          child: VideoPlayer(video),
        ),
      ),
    );
  }

  Widget _cameraView(CameraController camera) {
    // 预览本身就是镜子效果，和录好后对比页里默认的显示方式一致。
    return ClipRect(child: Center(child: CameraPreview(camera)));
  }

  Widget _topBar() {
    final recording = _stage == _Stage.recording;
    return Positioned(
      top: 4,
      left: 4,
      right: 12,
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.arrow_back),
            color: Colors.white,
            tooltip: '返回',
            onPressed: recording || _stage == _Stage.finishing
                ? null
                : () => Navigator.of(context).maybePop(),
          ),
          const Text(
            '录制对比',
            style: TextStyle(
              color: Colors.white,
              fontSize: 18,
              fontWeight: FontWeight.w700,
            ),
          ),
          const Spacer(),
          if (recording)
            DecoratedBox(
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.circle, color: Colors.redAccent, size: 12),
                    const SizedBox(width: 6),
                    Text(
                      '录制中 ${formatTime(_elapsed.elapsed)}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _bottomBar(Skin skin) {
    final (
      String label,
      IconData icon,
      VoidCallback? onPressed,
    ) = switch (_stage) {
      _Stage.ready => ('开始', Icons.fiber_manual_record, _start),
      _Stage.countdown => ('取消', Icons.close, _cancelCountdown),
      _Stage.recording => ('提前结束', Icons.stop, _finish),
      _ => ('正在保存录像…', Icons.hourglass_top, null),
    };
    final hint = _stage == _Stage.ready
        ? '把手机立在前面，退到能拍到全身的地方。'
              '倒计时后从 ${formatTime(widget.a)} 播到 ${formatTime(widget.b)}'
              '（${formatSpeed(widget.speed)}），同时录下你，到 B 点自动停。'
        : null;
    return Positioned(
      left: 16,
      right: 16,
      bottom: 16,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (hint != null)
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                hint,
                style: const TextStyle(color: Colors.white, height: 1.4),
              ),
            ),
          FilledButton.icon(
            onPressed: onPressed,
            icon: Icon(icon),
            label: Text(label),
            style: FilledButton.styleFrom(
              backgroundColor: _stage == _Stage.ready
                  ? Colors.redAccent
                  : skin.primary,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 36, vertical: 16),
              textStyle: const TextStyle(fontSize: 18),
            ),
          ),
        ],
      ),
    );
  }

  Widget _failedView() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.videocam_off, color: Colors.white70, size: 56),
            const SizedBox(height: 16),
            Text(
              _error ?? '出错了',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 16),
            ),
            const SizedBox(height: 20),
            OutlinedButton(
              onPressed: () => Navigator.of(context).maybePop(),
              child: const Text('返回'),
            ),
          ],
        ),
      ),
    );
  }
}
