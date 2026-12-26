import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../beat/beat_detect.dart';
import '../beat/beat_detect_service.dart';
import '../beat/beat_grid.dart';
import '../beat/beat_widgets.dart';
import '../beat/eights.dart';
import '../beat/metronome.dart';
import '../beat/start_latency.dart';
import '../compare/record_page.dart';
import '../models.dart';
import '../native_bridge.dart';
import '../practice_engine.dart';
import '../skin/skin.dart';
import '../skin/skin_widgets.dart';
import '../store.dart';
import '../tick_sound.dart';
import '../video_library.dart';
import '../video_port.dart';
import 'big_board.dart';
import 'bili_download_page.dart';
import 'notice_bar.dart';
import 'settings_sheet.dart';
import 'timeline_bar.dart';
import 'view_framing.dart';

enum _NudgeTarget { a, b }

/// 拍号（[BeatBadge]）的高度。字体放大也不变，提示条照着往下让。
const double _kBadgeHeight = 58;

/// 全屏顶栏、底栏的渐变底，只是衬着按钮：点在按钮外面还是点画面（FEAT-06 2.2）。
/// 底栏的按钮排得密，[opaqueFrom] 往下都挡住：点在缝里、灰掉的按钮上不算点画面。
class _Shade extends BoxDecoration {
  const _Shade({super.gradient, this.opaqueFrom = double.infinity});

  final double opaqueFrom;

  @override
  bool hitTest(Size size, Offset position, {TextDirection? textDirection}) =>
      position.dy >= opaqueFrom;
}

/// 微调一次移动多少：毫秒档、一拍、一组（FEAT-03 2.3）。
enum _NudgeUnit { ms, beat, bar }

class PlayerScreen extends StatefulWidget {
  const PlayerScreen({super.key, @visibleForTesting this.stopwatch});

  /// 测试时换成跟着假时钟走的秒表（BUG-06 2.9）；平时不传，用系统时间。
  final Stopwatch Function()? stopwatch;

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final TickSound _sound = TickSound();
  final TransformationController _zoom = TransformationController();

  /// 画面放大到哪里（FEAT-06 2.3），null 是没放大。只有手指让 [_zoom] 变了才更新它，
  /// 其他时候都由它算 [_zoom]，写法见 view_framing.dart 开头。
  Framing? _framing;

  /// 画面区域的大小，[_zoom] 是按它算的。
  Size _viewport = Size.zero;

  /// 取景、镜像、视频换了，[_zoom] 等下一次排版重算。
  bool _zoomStale = false;
  bool _applyingZoom = false;

  /// 重算一次就换一个 InteractiveViewer，手指甩出去的惯性跟着旧的一起停掉。
  int _zoomGeneration = 0;

  /// 上面换 InteractiveViewer、进出全屏、转屏时，视频组件整个挪过去，不重建，画面不会闪。
  final GlobalKey _videoViewKey = GlobalKey();
  late final Ticker _ticker;
  late final Stopwatch _clock;
  Timer? _saveTimer;
  String? _savedSnapshot;

  VideoPlayerController? _controller;
  PracticeEngine? _engine;

  /// 给测试底座取引擎用（test/support/player_harness.dart）。
  @visibleForTesting
  PracticeEngine? get debugEngine => _engine;
  String? _videoKey;
  String? _videoPath;
  List<Segment> _segments = [];

  bool _loading = false;
  bool _mirrored = true;
  _NudgeTarget _nudgeTarget = _NudgeTarget.a;
  _NudgeUnit _nudgeUnit = _NudgeUnit.ms;

  /// 按拍倒计时念的数（FEAT-03 2.4），每一下提前排好。
  final List<Timer> _countTimers = [];

  /// 全屏：横屏（竖屏视频保持竖屏）、隐藏系统栏。点画面就是点播放键（FEAT-06 2.2），
  /// 控件跟着出来，播放中 3 秒没碰就藏起来。
  bool _fullscreen = false;
  bool _chromeVisible = true;
  Timer? _hideTimer;

  /// 全屏时按在屏幕上的手指；按着的时候不藏控件（拖进度条、双指缩放）。
  final Set<int> _fingers = {};

  /// 这一次按下到全部抬起，中间有过两根手指：是在缩放，不算点画面（FEAT-06 2.2）。
  bool _pinched = false;

  /// 全屏顶栏、底栏有多高，大字板照着让开。画完一帧才量得到，之前是 0。
  final ValueNotifier<double> _topBarHeight = ValueNotifier(0);
  final ValueNotifier<double> _bottomBarHeight = ValueNotifier(0);

  /// 设置里的“全屏大字”（FEAT-06 2.4），所有视频共用。
  final ValueNotifier<bool> _bigBoard = ValueNotifier(false);

  /// 画面上部的提示条（BUG-06 2.3）。
  final NoticeController _notice = NoticeController();

  /// 节拍网格、节拍器（FEAT-01）。
  final BeatController _beat = BeatController();
  final ClickSound _click = ClickSound();
  late final MetronomeDriver _metro = MetronomeDriver(
    _click.play,
    soundLead: _click.leadFor, // 报数每个字按听感起点提前（OPT-02 3.1）
  );
  MetronomeSettings? _savedMetronome;

  /// 本机起播延迟（OPT-05），全 App 共用（校准对话框里也显示）。
  final StartLatencyTracker _latency = StartLatencyTracker.instance;
  PracticePhase? _lastPhase;

  /// 最近一次开始播放（进入播放、倒计时、休息）到现在多久；没在播放时停着（OPT-06 TC-09）。
  final Stopwatch _sincePlayStart = Stopwatch();

  /// 当前发声方式、当前输出方式（外放 / 有线 / 蓝牙）的声音提前量（OPT-07 3.2）。
  /// 每帧现取：插拔耳机、连上蓝牙后，下一拍起就用新方式的值。
  int get _leadMs => _latency.leadFor(_beat.settings, _click.engine);

  /// 第一次用某种输出方式开节拍器、这种方式还没校准过：提示一次"自动校准一次"（FEAT-05 2.4；
  /// OPT-07 3.2 时只提示蓝牙）。每种输出方式、每个蓝牙设备（OPT-08 2.4）只提示一次，关掉就不再提示。
  ///
  /// 设置面板、别的页面盖着播放页时看不到提示，先不出，回来再看要不要出（[didChangeDependencies]）。
  void _maybePromptCalibrate() {
    final s = _beat.settings;
    final output = _latency.output;
    if (!mounted ||
        !_onTop ||
        !_beat.active ||
        s.promptedOutputs.contains(output) ||
        s.isCalibrated(_click.engine, output)) {
      return;
    }
    _beat.updateSettings(
      s.copyWith(promptedOutputs: {...s.promptedOutputs, output}),
    );
    _toast(
      '${_promptPrefix(output)}自动校准一次，报数会更准（约 10 秒）',
      actionLabel: '校准',
      onAction: _openCalibrate,
      long: true,
    );
  }

  /// 提示开头：蓝牙说明有延迟，知道设备名时点名哪个设备没校准过（OPT-08 2.4）。
  static String _promptPrefix(String output) {
    if (!AudioOutput.isBluetooth(output)) return '';
    final device = AudioOutput.deviceOf(output);
    return device == null ? '蓝牙有延迟，' : '蓝牙设备“$device”还没校准，';
  }

  /// 打开声音提前量校准（和设置里的"校准"一样：在播就暂停，倒计时、休息中就取消）。
  void _openCalibrate() {
    final engine = _engine;
    if (!mounted) return;
    if (engine != null) {
      if (engine.phase == PracticePhase.playing) {
        engine.togglePlay();
      } else if (engine.phase == PracticePhase.countdown ||
          engine.phase == PracticePhase.resting) {
        engine.stop();
      }
    }
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => CalibrateDialog(beat: _beat, click: _click),
    );
  }

  /// 正在跟拍：下方控件换成敲击面板。
  bool _tapAlong = false;

  /// 播放页在最上面，没有被面板、对话框、别的页面盖着。
  bool _onTop = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final onTop = ModalRoute.of(context)?.isCurrent ?? true;
    if (onTop == _onTop) return;
    _onTop = onTop;
    if (onTop) {
      // 现在正在重建，提示要等这一帧画完再出。
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _maybePromptCalibrate(),
      );
    }
  }

  @override
  void initState() {
    super.initState();
    _clock = (widget.stopwatch?.call() ?? Stopwatch())..start();
    WidgetsBinding.instance.addObserver(this);
    // 只在倒计时、休息、播放时逐帧驱动引擎，空闲时停掉省电。
    _ticker = createTicker((_) => _onFrame());
    WakelockPlus.enable().catchError((Object _) {});
    _sound.init();
    _zoom.addListener(_onZoomChanged);
    Store.loadMetronome().then((s) {
      _savedMetronome = s;
      // 按保存的"兼容发声"开关载入节拍器声音（BUG-02）。
      _click.setSound(s.sound);
      _click.init(compat: s.compatSound);
      _beat.loadSettings(s);
    });
    _beat.addListener(_onBeatChanged);
    Store.loadBigBoard().then((v) {
      if (mounted) _bigBoard.value = v;
    });
    // 起播延迟（OPT-05）：按设备保存的样本，记了新样本就存；看现在声音从哪里出。
    _latency.save = Store.saveStartLatency;
    Store.loadStartLatency().then(_latency.load);
    _latency.refreshOutput();
    _restoreLastVideo();
    NativeBridge.onSharedText(_openBili);
    // 插拔耳机、连上蓝牙：下一拍起用新输出方式的提前量（OPT-07 3.2）。
    NativeBridge.onAudioOutputChanged(_latency.setOutput);
    _latency.addListener(_maybePromptCalibrate);
    NativeBridge.takeSharedText().then((text) {
      if (text != null) _openBili(text);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _flushSave();
    _ticker.dispose();
    _engine?.removeListener(_onEngineChanged);
    _engine?.dispose();
    _controller?.dispose();
    _zoom.dispose();
    _sound.dispose();
    _metro.dispose();
    _click.dispose();
    _detectSlowTimer?.cancel();
    _beat.removeListener(_onBeatChanged);
    _latency.removeListener(_maybePromptCalibrate);
    _beat.dispose();
    _hideTimer?.cancel();
    _notice.dispose();
    _topBarHeight.dispose();
    _bottomBarHeight.dispose();
    _bigBoard.dispose();
    _cancelCountdown();
    if (_fullscreen) _restoreSystemUi();
    WakelockPlus.disable().catchError((Object _) {});
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 切到后台或来电时停下；回来后按播放键从 A 点重新开始。
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _flushSave();
      final engine = _engine;
      if (engine != null &&
          (engine.phase == PracticePhase.playing ||
              engine.phase == PracticePhase.countdown ||
              engine.phase == PracticePhase.resting)) {
        engine.stop();
      }
      _click.setActive(false); // 后台不让兼容方式空跑（OPT-02 3.3）
    } else if (state == AppLifecycleState.resumed) {
      _updateClickActive();
      _latency.refreshOutput(); // 在后台时可能换了耳机（OPT-05 E3）
    }
  }

  /// 节拍器可能要响的时候才让发声通道出声（OPT-02 3.3）：节拍器在响、正在倒计时/播放/休息、App 在前台。
  /// 倒计时、休息时就恢复，保证第一拍之前已经准备好。
  void _updateClickActive() {
    final phase = _engine?.phase;
    final state = WidgetsBinding.instance.lifecycleState;
    final foreground = state == null || state == AppLifecycleState.resumed;
    _click.setActive(
      foreground &&
          _beat.active &&
          (phase == PracticePhase.playing ||
              phase == PracticePhase.countdown ||
              phase == PracticePhase.resting),
    );
  }

  // ------------------------------------------------------------ 倒计时起拍（FEAT-03 2.4）

  /// 按拍倒计时交给节拍器的声音发：节拍器在响、声音载入好了。报数念拍号（FEAT-03 2.4），
  /// 嗒嗒声按拍号的轻重响（OPT-04 评审 R11）。两种都按声音提前量提前，最后一下之后正好一拍接第一拍。
  /// 节拍器关着时还是用原来的滴答声。
  bool get _metroCountdown =>
      _beat.active && _click.status == ClickStatus.ready;

  void _onCountTick(PracticeEngine engine, int remaining) {
    if (!engine.config.countdownSound) return;
    if (engine.countdownByBeats && _metroCountdown) {
      // 倒计时一开始就把每一下排好，按听感起点和声音提前量提前发声，和节拍器一样准。
      if (remaining == engine.countdownTotal) _scheduleCountdown(engine);
      return;
    }
    _sound.tick(last: remaining == 1);
  }

  void _scheduleCountdown(PracticeEngine engine) {
    _cancelCountdown();
    final s = _beat.settings;
    final lead = Duration(milliseconds: _leadMs);
    final numbers = engine.countdownNumberList;
    final times = engine.countdownTimes;
    final now = _clock.elapsed;
    for (var i = 0; i < times.length && i < numbers.length; i++) {
      final n = numbers[i];
      final level = clickLevelFor(n, s.accent, 8);
      final delay = times[i] - lead - _click.leadFor(n, level) - now;
      _countTimers.add(
        Timer(delay.isNegative ? Duration.zero : delay, () {
          if (_engine?.phase == PracticePhase.countdown) {
            _click.play(level, s.volume, n);
          }
        }),
      );
    }
  }

  /// 按拍倒计时由节拍器念时，字要提前多少（FEAT-05 3.1）：引擎先整体等这么久再开始倒计时。
  Duration _countdownLead(PracticeEngine engine) {
    if (!engine.config.countdownSound || !_metroCountdown) return Duration.zero;
    final d = Duration(milliseconds: _leadMs) + _click.maxLead;
    return d.isNegative ? Duration.zero : d;
  }

  void _cancelCountdown() {
    for (final t in _countTimers) {
      t.cancel();
    }
    _countTimers.clear();
  }

  // ------------------------------------------------------------ 按八拍（FEAT-03）

  /// 设 A/B 点：有节拍网格时按设置对齐到"1"或拍子，并提示对齐到了哪里（2.2）。
  void _setPoint(PracticeEngine engine, _NudgeTarget target) {
    var t = engine.position.value;
    final grid = _beat.grid;
    final snap = grid == null
        ? null
        : snapPoint(grid, t, engine.config.snapMode, engine.player.duration);
    if (snap != null) t = snap.time;
    // 在 B 或 B 之后设 A：开始选新的一段，旧的 B 不要了（BUG-06 2.2）。照旧交换的话，
    // 得到的是一段没想要的。
    final b = engine.b;
    final reselect =
        target == _NudgeTarget.a && engine.a != null && b != null && t >= b;
    if (reselect) {
      engine.setRange(t, null);
    } else if (target == _NudgeTarget.a) {
      engine.setA(t);
    } else {
      engine.setB(t);
    }
    setState(() => _nudgeTarget = target);
    if (reselect) {
      _toast('A 已设好，听到结尾再点设 B');
    } else if (snap != null) {
      _toast(snapMessage(snap, grid!));
    }
    // 没在播放时跳到对齐后的位置，能看到那一帧。
    if (snap != null && engine.phase != PracticePhase.playing) engine.seek(t);
  }

  /// 主播放键。从头开始练时，分解练习用不了就说明原因（第 4 节）。
  void _onPlayPressed(PracticeEngine engine) {
    final starting =
        engine.phase == PracticePhase.idle ||
        engine.phase == PracticePhase.finished;
    // 小屏、横屏上提示条会压在倒计时的大数字上：没有按钮的先收起来。
    if (starting &&
        engine.practiceMode &&
        engine.config.countdownType != CountdownType.off) {
      _notice.hidePlain();
    }
    if (starting &&
        engine.practiceMode &&
        engine.config.drillMode != DrillMode.off) {
      final group = _beat.grid?.beatsPerBar == 4 ? '四拍' : '八拍';
      if (_beat.grid == null) {
        _toast('先设置节拍，这次按整段循环');
      } else if (!engine.drilling) {
        _toast('段落太短，至少要一个$group，这次按整段循环');
      } else if (engine.config.drillMode == DrillMode.build &&
          engine.eights.length > kLongDrillGroups &&
          engine.drillStepIndex == 0) {
        _toast('段落较长，建议拆成几段');
      }
    }
    engine.togglePlay();
  }

  /// 分解练习的进度："第 2/4 步 · 1～2 八拍 · 第 1/3 遍"（2.5）。
  String? _drillProgress(PracticeEngine engine, {bool short = false}) {
    final plan = engine.drillPlan;
    if (plan.isEmpty) return null;
    final i = engine.drillStepIndex.clamp(0, plan.length - 1);
    final parts = [
      '第 ${i + 1}/${plan.length} 步',
      if (!short) drillStepLabel(plan[i], _beat.grid?.beatsPerBar ?? 8),
      if (engine.loopIndex > 0) '第 ${engine.loopIndex}/${engine.drillRepeat} 遍',
    ];
    return parts.join(' · ');
  }

  // ------------------------------------------------------------ 视频载入

  Future<void> _restoreLastVideo() async {
    final last = await Store.lastVideoPath();
    if (last == null || !await File(last).exists()) return;
    var path = last;
    // 旧版本直接用相册选择器在缓存里的拷贝，顺手搬进 App 目录。
    if (await VideoLibrary.isInCache(path)) {
      try {
        path = await VideoLibrary.importPicked(path);
      } catch (_) {}
    }
    await _open(path, silent: true);
  }

  Future<void> _pickVideo() async {
    if (_loading) return;
    try {
      _engine?.stop();
      final picked = await ImagePicker().pickVideo(source: ImageSource.gallery);
      if (picked == null) return;
      setState(() => _loading = true);
      final String path;
      try {
        path = await VideoLibrary.importPicked(picked.path, name: picked.name);
      } finally {
        if (mounted) setState(() => _loading = false);
      }
      await _open(path);
    } catch (e) {
      _toast('无法打开相册：$e');
    }
  }

  bool _biliOpen = false;

  /// 打开 B 站下载页；[sharedText] 是从别的 App 分享过来的文字。
  Future<void> _openBili([String? sharedText]) async {
    if (_biliOpen) return;
    _biliOpen = true;
    try {
      _engine?.stop();
      final path = await Navigator.of(context).push<String>(
        MaterialPageRoute(
          builder: (_) => BiliDownloadPage(initialText: sharedText),
        ),
      );
      if (path != null && mounted) await _open(path);
    } finally {
      _biliOpen = false;
    }
  }

  Future<void> _open(String path, {bool silent = false}) async {
    setState(() => _loading = true);
    VideoPlayerController? controller;
    try {
      final file = File(path);
      controller = VideoPlayerController.file(
        file,
        // 后台暂停由本页面自己处理，避免插件在回到前台时自动续播。
        videoPlayerOptions: VideoPlayerOptions(allowBackgroundPlayback: true),
      );
      await controller.initialize();
      await controller.setLooping(false);
      final key = Store.videoKey(
        await file.length(),
        controller.value.duration,
      );
      final segments = await Store.loadSegments(key);
      final saved = await Store.loadState(key);
      final defaults = saved == null ? await Store.loadDefaults() : null;
      final fps = await NativeBridge.frameRate(path);
      await Store.setLastVideoPath(path);
      await Store.rememberKey(path, key);
      if (!mounted) {
        await controller.dispose();
        return;
      }

      // 换视频前把上一个视频的状态存下来。
      await _flushSave();
      final oldEngine = _engine;
      final oldController = _controller;
      // 标题里写了“镜面/镜像”的视频本身已经左右翻转过，默认就不再镜像。
      final name = file.uri.pathSegments.last;
      final preMirrored = RegExp(
        '镜面|镜像|mirror',
        caseSensitive: false,
      ).hasMatch(name);
      final engine = PracticeEngine(
        VideoPlayerPort(controller),
        config: saved?.config ?? defaults,
        clock: () => _clock.elapsed,
        frameStep: fps == null
            ? kFrameStep
            : Duration(microseconds: (1e6 / fps).round()),
      );
      engine.onCountTick = (remaining) => _onCountTick(engine, remaining);
      engine.onNotice = _toast;
      engine.preRoll = _preRoll;
      engine.countdownLead = () => _countdownLead(engine);
      // 这一遍开头的"一"还没响时不排下一次跳回（OPT-08 2.1）。
      engine.firstBeatPending = _metro.primePendingFor;
      // 起播延迟补偿（OPT-05）：按当前输出方式的估计值补偿，每次起播量一次记下来。
      engine.startLatency = _latency.estimate;
      engine.onStartLatency = _latency.record;
      if (saved != null) {
        await engine.restore(
          a: saved.a,
          b: saved.b,
          config: saved.config,
          loopEnabled: saved.loopEnabled,
          bpm: saved.beatGrid?.bpm ?? saved.bpm,
          grid: saved.beatGrid,
        );
      }
      engine.addListener(_onEngineChanged);
      _metro.reset();
      setState(() {
        _tapAlong = false;
        _controller = controller;
        _engine = engine;
        _beat.load(
          saved?.beatGrid,
          legacy: saved?.beatGridLegacy ?? false,
          detected: saved?.beatDetected,
          autoConfidence: saved?.beatAuto,
          reviewPrompted: saved?.beatReviewPrompted ?? false,
          detectErrors: saved?.beatDetectErrors ?? 0,
        );
        _videoKey = key;
        _videoPath = path;
        _segments = segments;
        _framing = saved?.framing;
        _zoomStale = true;
        _mirrored = saved?.mirrored ?? !preMirrored;
        _savedSnapshot = _snapshot();
      });
      _applyMusicVolume();
      // FEAT-04：没有网格、也没识别过的视频，后台自动识别一次。
      // 修订 V6：旧版本只存了 BPM 的网格（起拍点不可信）也识别，识别出来先问再替换。
      if ((_beat.grid == null || _beat.legacy) && _beat.detected == null) {
        _pendingDetect = null;
        _autoDetect(delay: kDetectStartDelay);
      }
      if (saved != null && !silent && (saved.a != null || saved.b != null)) {
        _toast('已恢复上次的 A/B 点和设置');
      } else if (saved?.mirrored == null && preMirrored && !silent) {
        _toast('这个视频本身已经是镜面版，已关闭镜像');
      }
      oldEngine?.removeListener(_onEngineChanged);
      oldEngine?.dispose();
      await oldController?.dispose();
    } catch (e) {
      await controller?.dispose();
      if (!silent) _toast('这个视频打不开：$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  // ------------------------------------------------------------ 驱动和自动保存

  /// 每帧：驱动引擎，节拍器按视频位置打拍子。
  void _onFrame() {
    final engine = _engine;
    if (engine == null) return;
    final wall = _clock.elapsed;
    engine.tick(wall);
    // 已经知道什么时候从哪里开始播（倒计时、休息结束、快到 B 点要跳回）：提前安排第一拍（OPT-03 3.1）。
    final planned = engine.plannedStart;
    if (planned != null) {
      _metro.prime(
        grid: _beat.grid,
        settings: _beat.settings,
        from: planned.from,
        at: planned.at,
        speed: planned.speed,
        serial: planned.serial,
        now: wall,
        soundLeadMs: _leadMs,
        until: engine.loopB, // 跟着第一拍提前排的几拍不越过 B 点（OPT-08）
      );
    } else {
      _metro.dropUnstarted(engine.startSerial);
    }
    _metro.onFrame(
      grid: _beat.grid,
      settings: _beat.settings,
      position: engine.positionNow,
      speed: engine.currentSpeed,
      playing: engine.phase == PracticePhase.playing && engine.positionSettled,
      // 跳转后还没确认走起来：已排好的那一声照常响（OPT-07 3.1）。
      holding: engine.phase == PracticePhase.playing && !engine.positionSettled,
      wall: wall,
      soundLeadMs: _leadMs,
      cutAt: engine.cutAt, // 要跳回时 B 点那一拍不念（OPT-03 3.3）
      cutLead: engine.jumpLead, // 跳转命令提前这么久发，B 点前的拍子先排好（OPT-07 3.1）
    );
  }

  /// 点播放时：节拍器在响的话，视频稍等一下再开始，让第一拍的字先念起来，
  /// 听起来正好落在拍子上（OPT-03 3.1）。视频在"发命令 + 起播延迟"时才真正走起来（OPT-05），
  /// 第一拍按那个时刻排；起播延迟够长时就不用再等。
  Duration _preRoll(Duration from, double speed, int serial, Duration latency) {
    if (!_beat.active) return Duration.zero;
    final leadMs = _leadMs;
    final d = _metro.startDelay(
      grid: _beat.grid,
      settings: _beat.settings,
      from: from,
      speed: speed,
      soundLeadMs: leadMs,
      latency: latency,
    );
    final now = _clock.elapsed;
    _metro.prime(
      grid: _beat.grid,
      settings: _beat.settings,
      from: from,
      at: now + d + latency,
      speed: speed,
      serial: serial,
      now: now,
      soundLeadMs: leadMs,
      until: _engine?.loopB,
    );
    return d;
  }

  /// 引擎状态变了：需要时开关逐帧驱动，并安排自动保存。
  void _onEngineChanged() {
    final engine = _engine;
    if (engine == null) return;
    if (engine.needsTicks) {
      if (!_ticker.isActive) _ticker.start();
    } else if (_ticker.isActive) {
      _ticker.stop();
    }
    // 换了状态（开始倒计时、休息、播放、停下）时顺便看一下声音从哪里出（OPT-05 E3）。
    if (engine.phase != _lastPhase) {
      _lastPhase = engine.phase;
      _latency.refreshOutput();
      // 倒计时、休息完进入播放时从头计时，离开播放时取消（BUG-06 2.5）。
      if (_fullscreen) _scheduleHide();
      // OPT-06 TC-09：正在识别时开始 / 停止播放，解码那边跟着少开 / 多开几段。
      if (_beat.detecting) BeatDetectService.setPlaying(_practicing);
      if (!_practicing) {
        _sincePlayStart
          ..stop()
          ..reset();
      } else if (!_sincePlayStart.isRunning) {
        _sincePlayStart.start();
      }
    }
    // 暂停、倒计时、休息时不响，已经排好的那一声也取消。
    if (engine.phase != PracticePhase.playing) _metro.reset();
    // 停下、暂停、练完：提前安排的第一拍也取消。
    if (engine.phase == PracticePhase.idle ||
        engine.phase == PracticePhase.paused ||
        engine.phase == PracticePhase.finished) {
      _metro.cancelPrime();
    }
    if (engine.phase != PracticePhase.countdown) _cancelCountdown();
    _checkPendingDetect();
    _updateClickActive();
    _scheduleSave();
  }

  /// 节拍网格或节拍器设置变了：同步给按拍倒计时，保存。
  BeatGrid? _loggedGrid;

  void _onBeatChanged() {
    final engine = _engine;
    final bpm = _beat.grid?.bpm;
    final g = _beat.grid;
    if (g != _loggedGrid) {
      // OPT-06 G8：测试集的标准答案从这里抄（BPM 和起拍点的精确值，界面上只显示一位小数）。
      _loggedGrid = g;
      debugPrint(
        g == null
            ? 'DanceCoach grid: none'
            : 'DanceCoach grid: bpm=${g.bpm} downbeatMs='
                  '${(g.downbeat.inMicroseconds / 1000).toStringAsFixed(1)} '
                  'perBar=${g.beatsPerBar} auto=${_beat.autoConfidence ?? 'manual'}',
      );
    }
    if (engine != null) {
      // 分解练习、按拍倒计时都按网格走；网格变了引擎自己会从头开始（FEAT-03）。
      engine.setGrid(_beat.grid);
      if (engine.bpm != bpm) engine.setBpm(bpm);
    }
    final s = _beat.settings;
    if (_savedMetronome != null && s != _savedMetronome) {
      _savedMetronome = s;
      Store.saveMetronome(s);
      _click.setCompat(s.compatSound);
      _click.setSound(s.sound);
    }
    _applyMusicVolume();
    _maybePromptCalibrate(); // 刚打开节拍器（FEAT-05 2.4）
    _updateClickActive();
    _scheduleSave();
  }

  /// 节拍器在响时按"音乐音量"压低视频声音，其他时候视频原音量（BUG-02）。
  void _applyMusicVolume() {
    final controller = _controller;
    if (controller == null) return;
    final v = _beat.active ? _beat.settings.musicVolume : 1.0;
    if ((controller.value.volume - v).abs() > 0.001) {
      controller.setVolume(v).catchError((Object _) {});
    }
  }

  void _toggleMetronome() {
    if (_beat.grid == null) {
      if (_beat.detectPending) {
        _toast('节拍已识别，这一遍练完（或暂停）后就能用');
        return;
      }
      if (_beat.detecting) {
        _toast('正在识别节拍，稍等一下');
        return;
      }
      _toast('先设置节拍');
      _showSettings();
      return;
    }
    final s = _beat.settings;
    _beat.updateSettings(s.copyWith(enabled: !s.enabled));
    // 刚好出了校准提示（只出一次）：别的提示不急，别马上把它换掉。
    final calibratePrompted =
        _beat.settings.promptedOutputs.length > s.promptedOutputs.length;
    if (!s.enabled && _click.status == ClickStatus.failed) {
      _toast(ClickSound.failedMessage);
    } else if (calibratePrompted) {
      return;
    } else if (!s.enabled && _beat.needsReviewPrompt) {
      // FEAT-04 2.3：可信度中的网格，第一次打开节拍器时提示核对。
      _beat.markReviewPrompted();
      // 小屏上只放得下两行；怎么改，设置里写着。
      _toast(
        '节拍是自动识别的，建议核对：报数的"一"不对就去改',
        actionLabel: '去设置',
        onAction: _showSettings,
        long: true,
      );
    } else {
      _toast(s.enabled ? '节拍器已关' : '节拍器已开');
    }
  }

  // ------------------------------------------------------------ FEAT-04 自动识别节拍

  int _detectSerial = 0;
  Timer? _detectSlowTimer;

  /// 识别完了但正在练，先存着（修订 V4）。
  ({String outcome, BeatGrid grid, bool oneUnsure, bool manual, int loop})?
  _pendingDetect;

  /// 正在练：播放、倒计时、休息。
  bool get _practicing {
    final p = _engine?.phase;
    return p == PracticePhase.playing ||
        p == PracticePhase.countdown ||
        p == PracticePhase.resting;
  }

  /// 识别当前视频的节拍。[manual]：用户点了"自动识别"（已确认覆盖）。
  ///
  /// 可信度高 / 中：换成识别出的网格；低 / 失败：不动现在的网格，提示跟拍。
  /// 结果按视频缓存，打开视频时不再自动识别。识别中换了视频就丢掉结果。
  Future<void> _autoDetect({
    bool manual = false,
    Duration delay = Duration.zero,
  }) async {
    final path = _videoPath;
    final key = _videoKey;
    if (path == null || key == null || _beat.detecting) return;
    final serial = ++_detectSerial;
    _pendingDetect = null;
    _beat.setDetecting(true);
    // 修订 V7：超过 5 秒显示进度、可以取消。
    _detectSlowTimer?.cancel();
    _detectSlowTimer = Timer(const Duration(seconds: 5), _beat.setDetectSlow);
    String outcome;
    BeatDetection? r;
    try {
      r = await BeatDetectService.detectVideo(
        path,
        playing: _practicing,
        // 打开视频时照旧等 1.5 秒；播放中开始的，已经播放 1.5 秒以上就不等，否则等剩下的。
        delay: _practicing
            ? _maxDuration(delay, playingDetectDelay(_sincePlayStart.elapsed))
            : delay,
        onProgress: (p) {
          if (serial == _detectSerial) _beat.setDetectProgress(p);
        },
      );
      outcome = detectOutcome(r);
    } on DecodeCancelled {
      outcome = 'cancelled';
    } catch (e) {
      debugPrint('DanceCoach beat detect failed: $e');
      outcome = 'error';
    }
    _detectSlowTimer?.cancel();
    if (!mounted || serial != _detectSerial || key != _videoKey) return;
    final grid = r?.grid;
    if (outcome == 'cancelled') {
      // OPT-06 G6：取消不记成"识别过"，下次打开或点"自动识别"可以再识别。
      _beat.setDetecting(false);
      _toast('已取消识别节拍，可以在设置里点"自动识别"重新识别');
      return;
    }
    if (outcome == 'error' && _beat.recordDetectError() < kDetectMaxErrors) {
      // OPT-09 K3：偶发的解码错误不记成"识别过"，下次打开再试；连续出错 3 次才停。
      await _flushSave();
      if (!manual && _beat.grid != null) return;
      _toast(
        detectFailMessage(outcome),
        actionLabel: '跟拍',
        onAction: _startTapAlong,
        long: true,
      );
      return;
    }
    final oneUnsure = r != null && !r.downbeatSure;
    if (grid != null && _practicing) {
      // 修订 V4：正在练时不打断，这一遍结束或停下后再用。
      _pendingDetect = (
        outcome: outcome,
        grid: grid,
        oneUnsure: oneUnsure,
        manual: manual,
        loop: _engine?.loopIndex ?? 0,
      );
      _beat.setDetectPending(true);
      return;
    }
    await _applyDetect(outcome, grid, oneUnsure: oneUnsure, manual: manual);
  }

  static Duration _maxDuration(Duration a, Duration b) => a > b ? a : b;

  void _cancelDetect() {
    if (!_beat.detecting) return;
    BeatDetectService.cancel();
  }

  /// 正在练时挂起的识别结果：这一遍结束（换到下一遍）或停下、暂停时再用。
  void _checkPendingDetect() {
    final p = _pendingDetect;
    final engine = _engine;
    if (p == null || engine == null) return;
    if (_practicing && engine.loopIndex == p.loop) return;
    _pendingDetect = null;
    _applyDetect(p.outcome, p.grid, oneUnsure: p.oneUnsure, manual: p.manual);
  }

  Future<void> _applyDetect(
    String outcome,
    BeatGrid? grid, {
    bool oneUnsure = false,
    required bool manual,
  }) async {
    final hadGrid = _beat.grid != null;
    if (grid == null) {
      _beat.setDetected(outcome);
      await _flushSave();
      // 自动识别旧数据（legacy）的网格没识别出来：不打扰，保留原来的。
      if (!manual && hadGrid) return;
      _toast(
        manual && hadGrid
            ? '${detectFailMessage(outcome)}（已保留现在的节拍设置）'
            : detectFailMessage(outcome),
        actionLabel: '跟拍',
        onAction: _startTapAlong,
        long: true,
      );
      return;
    }
    final bpm = grid.bpm.toStringAsFixed(1);
    if (!manual && hadGrid) {
      if (!_beat.legacy) {
        // 识别期间用户自己设好了网格：不覆盖（RG-01）。
        _beat.setDetected(outcome);
        await _flushSave();
        return;
      }
      // 修订 V6：旧版本只存了 BPM 的网格，识别出来先问再替换。
      final ok = await showDialog<bool>(
        context: context,
        // OPT-06：可能在播放时弹出，不要淡入淡出（模拟器上这段过渡有 100～180ms 的帧）。
        animationStyle: AnimationStyle.noAnimation,
        builder: (context) => AlertDialog(
          title: const Text('已重新识别节拍'),
          content: Text(
            '识别出 $bpm BPM（原来是 ${_beat.grid!.bpm.toStringAsFixed(1)} BPM，'
            '旧版本只记了速度，拍子位置可能不准）。替换原来的吗？',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('保留原来的'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('替换'),
            ),
          ],
        ),
      );
      if (!mounted) return;
      if (ok != true) {
        _beat.setDetected(outcome);
        await _flushSave();
        return;
      }
    }
    final drilling = _engine?.drilling ?? false;
    _beat.setDetected(outcome, grid: grid, oneUnsure: oneUnsure);
    await _flushSave();
    // OPT-09 K2：可信度高但"1"没把握，按"建议核对"提示。
    final review = outcome != 'high' || oneUnsure;
    if (drilling) {
      // OPT-06 G2：分解练习回到第一步（引擎的"节拍改了"那句被这句换掉）。
      _toast(
        '已自动识别节拍，从头开始',
        actionLabel: review ? '核对' : '调整',
        onAction: _showSettings,
        long: true,
      );
    } else if (!review) {
      _toast(
        '已自动识别节拍：$bpm BPM。"1"不对的话点这里调整',
        actionLabel: '调整',
        onAction: _showSettings,
        long: true,
      );
    } else if (outcome == 'high') {
      _toast(
        '节拍已识别（$bpm BPM），"1"可能不对，播放时听一下',
        actionLabel: '核对',
        onAction: _showSettings,
        long: true,
      );
    } else {
      _toast(
        '已自动识别节拍：$bpm BPM，建议核对',
        actionLabel: '核对',
        onAction: _showSettings,
        long: true,
      );
    }
  }

  Future<void> _startTapAlong() async {
    if (_engine == null) return;
    if (_fullscreen) await _exitFullscreen();
    if (!mounted) return;
    setState(() => _tapAlong = true);
  }

  void _finishTapAlong(BeatGrid grid) {
    _beat.setGrid(grid);
    setState(() => _tapAlong = false);
    _toast('节拍已设置：BPM ${grid.bpm.toStringAsFixed(1)}');
  }

  /// 当前要保存的状态（JSON 字符串，用来判断有没有变化）。
  String? _snapshot() {
    final engine = _engine;
    if (engine == null) return null;
    return jsonEncode(
      PracticeState(
        a: engine.a,
        b: engine.b,
        config: engine.config,
        loopEnabled: engine.loopEnabled,
        mirrored: _mirrored,
        bpm: _beat.grid?.bpm ?? engine.bpm,
        beatGrid: _beat.grid,
        beatGridLegacy: _beat.legacy,
        beatDetected: _beat.detected,
        beatAuto: _beat.autoConfidence,
        beatReviewPrompted: _beat.reviewPrompted,
        beatDetectErrors: _beat.detectErrors,
        framing: _framing,
      ).toJson(),
    );
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 1), _flushSave);
  }

  Future<void> _flushSave() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    final engine = _engine;
    final key = _videoKey;
    final snap = _snapshot();
    if (engine == null || key == null || snap == null) return;
    if (snap == _savedSnapshot) return;
    _savedSnapshot = snap;
    await Store.saveState(
      key,
      PracticeState.fromJson((jsonDecode(snap) as Map).cast<String, Object?>()),
    );
    await Store.saveDefaults(engine.config);
  }

  void _toggleMirror() {
    setState(() {
      _mirrored = !_mirrored;
      _zoomStale = true; // 还看着同一个人（FEAT-06 2.3）
    });
    _scheduleSave();
  }

  // ------------------------------------------------------------ 放大的位置（FEAT-06 2.3）

  /// 手指缩放、拖动（包括松手后的惯性）了画面：记住现在看着哪里。
  void _onZoomChanged() {
    final controller = _controller;
    if (_applyingZoom || _zoomStale || controller == null) return;
    final next = framingFromMatrix(
      _zoom.value,
      viewport: _viewport,
      aspect: controller.value.aspectRatio,
      mirrored: _mirrored,
    );
    if (next == _framing) return;
    _framing = next;
    _scheduleSave();
  }

  /// 画面区域有多大、取景有没有换，排版时才知道，在 LayoutBuilder 里调用。
  void _syncZoom(Size viewport, double aspect) {
    if (!_zoomStale && _viewport == viewport) return;
    _viewport = viewport;
    _zoomStale = false;
    _zoomGeneration++;
    _applyingZoom = true;
    _zoom.value = matrixFromFraming(
      _framing,
      viewport: viewport,
      aspect: aspect,
      mirrored: _mirrored,
    );
    _applyingZoom = false;
  }

  /// "恢复原始大小"：记住的位置也不要了，马上存一次，这时退出 App 下次也不会又放大。
  void _resetZoom() {
    setState(() {
      _framing = null;
      _zoomStale = true;
    });
    _flushSave();
  }

  /// 提示一句，显示在画面上部（BUG-06 2.3）。普通的 4 秒后消失，带按钮的 8 秒。
  void _toast(
    String message, {
    String? actionLabel,
    VoidCallback? onAction,
    bool long = false,
  }) {
    if (!mounted) return;
    _notice.show(
      message,
      actionLabel: actionLabel,
      onAction: onAction,
      long: long,
    );
  }

  // ------------------------------------------------------------ 段落

  Future<void> _saveSegment() async {
    final engine = _engine;
    final key = _videoKey;
    if (engine == null || key == null) return;
    if (engine.a == null && engine.b == null) {
      _toast('先设置 A 点或 B 点');
      return;
    }
    final nameController = TextEditingController(
      text: '段落 ${_segments.length + 1}',
    );
    final name = await showDialog<String>(
      context: context,
      animationStyle: AnimationStyle.noAnimation, // OPT-06：同上，播放时也能存段落
      builder: (context) => AlertDialog(
        title: const Text('保存段落'),
        content: TextField(
          controller: nameController,
          autofocus: true,
          decoration: const InputDecoration(labelText: '名称'),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, nameController.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (name == null || !mounted) return;
    final segment = Segment(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      name: name.trim().isEmpty ? '段落 ${_segments.length + 1}' : name.trim(),
      a: engine.effectiveA,
      b: engine.b ?? engine.player.duration,
      config: engine.config,
    );
    setState(() => _segments = [..._segments, segment]);
    await Store.saveSegments(key, _segments);
    _toast('已保存“${segment.name}”');
  }

  Future<void> _deleteSegment(Segment s) async {
    final key = _videoKey;
    if (key == null) return;
    setState(() => _segments = _segments.where((x) => x.id != s.id).toList());
    await Store.saveSegments(key, _segments);
  }

  void _showSegments() {
    final engine = _engine;
    if (engine == null) return;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setSheetState) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_segments.isEmpty)
                const Padding(
                  padding: EdgeInsets.fromLTRB(24, 8, 24, 16),
                  child: Text('还没有保存的段落。设好 A、B 点后点“保存当前段落”。'),
                )
              else
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final s in _segments)
                        ListTile(
                          title: Text(s.name),
                          subtitle: Text(
                            '${formatTime(s.a)} – ${formatTime(s.b)}　'
                            '${formatSpeed(s.config.speed)}　'
                            '${s.config.repeatCount == 0 ? '无限' : '${s.config.repeatCount} 遍'}',
                          ),
                          onTap: () {
                            engine.loadSegment(s);
                            Navigator.pop(context);
                          },
                          trailing: IconButton(
                            icon: const Icon(Icons.delete_outline),
                            tooltip: '删除',
                            onPressed: () async {
                              await _deleteSegment(s);
                              setSheetState(() {});
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    icon: const Icon(Icons.bookmark_add_outlined),
                    label: const Text('保存当前段落'),
                    onPressed: () {
                      Navigator.pop(context);
                      _saveSegment();
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showSettings() {
    final engine = _engine;
    if (engine == null) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        maxChildSize: 0.92,
        builder: (context, scroll) => PrimaryScrollController(
          controller: scroll,
          child: SettingsSheet(
            engine: engine,
            beat: _beat,
            click: _click,
            bigBoard: _bigBoard,
            onStartTapAlong: () {
              Navigator.pop(context);
              _startTapAlong();
            },
            onAutoDetect: () => _autoDetect(manual: true),
            onCancelDetect: _cancelDetect,
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------ 录制对比

  Future<void> _openRecord() async {
    final engine = _engine;
    final path = _videoPath;
    if (engine == null || path == null) return;
    if (engine.a == null && engine.b == null) {
      _toast('先设好 A、B 点，选出要录的那一段');
      return;
    }
    final a = engine.effectiveA;
    final b = engine.effectiveB;
    if (b - a < const Duration(seconds: 1)) {
      _toast('A 到 B 太短了');
      return;
    }
    await engine.stop();
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => RecordPage(
          videoPath: path,
          a: a,
          b: b,
          speed: engine.currentSpeed,
          mirrored: _mirrored,
          config: engine.config,
          bpm: engine.bpm,
        ),
      ),
    );
  }

  // ------------------------------------------------------------ 全屏

  Future<void> _enterFullscreen() async {
    final aspect = _controller?.value.aspectRatio ?? 16 / 9;
    setState(() {
      _fullscreen = true;
      _chromeVisible = true;
    });
    _fingers.clear();
    _scheduleHide();
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    await SystemChrome.setPreferredOrientations(
      aspect >= 1
          ? const [
              DeviceOrientation.landscapeLeft,
              DeviceOrientation.landscapeRight,
            ]
          : const [DeviceOrientation.portraitUp],
    );
  }

  Future<void> _exitFullscreen() async {
    _hideTimer?.cancel();
    setState(() => _fullscreen = false);
    await _restoreSystemUi();
  }

  Future<void> _restoreSystemUi() async {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await SystemChrome.setPreferredOrientations(const []);
  }

  /// 播放中连续 3 秒没有触摸就把控件藏起来；暂停、倒计时、休息时一直显示。
  /// 进入播放、手指离开屏幕、控件点出来时都从头计时。
  void _scheduleHide() {
    _hideTimer?.cancel();
    if (_engine?.phase != PracticePhase.playing || _fingers.isNotEmpty) return;
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted || !_fullscreen || !_chromeVisible) return;
      setState(() => _chromeVisible = false);
    });
  }

  void _onFullscreenTouch(PointerEvent e) {
    if (e is PointerDownEvent) {
      if (_fingers.isEmpty) _pinched = false;
      _fingers.add(e.pointer);
      if (_fingers.length > 1) _pinched = true;
    } else {
      _fingers.remove(e.pointer);
    }
    if (_fullscreen) _scheduleHide();
  }

  /// 点全屏画面：和点播放键一样，控件也出来（FEAT-06 2.2）。
  /// 什么时候藏由 [_scheduleHide] 管：停着、倒计时、休息时不藏，播放 3 秒后藏。
  void _onFullscreenTap(PracticeEngine engine) {
    if (_pinched) return;
    if (!_chromeVisible) setState(() => _chromeVisible = true);
    _onPlayPressed(engine);
  }

  /// 全屏的大字板（FEAT-06 2.1）：让开顶栏、底栏和提示条。它们的高度、大字开关变了只重建这一块，
  /// 拍号由大字板自己跟着播放位置更新。
  Widget _fullscreenBoard(
    PracticeEngine engine,
    VideoPlayerController controller,
    ValueGetter<BigBoardContent?> content,
  ) {
    final safe = MediaQuery.paddingOf(context);
    return ListenableBuilder(
      listenable: Listenable.merge([
        _topBarHeight,
        _bottomBarHeight,
        _notice.extent,
        _bigBoard,
      ]),
      builder: (context, _) {
        // 第一次进全屏，还没量到控件多高：晚一帧再出来，免得先压在顶栏上再挪开。
        if (_chromeVisible && _topBarHeight.value == 0) {
          return const SizedBox.shrink();
        }
        // 都从屏幕边量起。左右不传：顶栏、底栏横贯屏幕，传了控件一出来大字板就换边。
        return BigBoard(
          listenable: engine.position,
          content: content,
          videoAspect: controller.value.aspectRatio,
          large: _bigBoard.value,
          insets: EdgeInsets.only(
            top: math.max(
              _chromeVisible ? safe.top + _topBarHeight.value : 0,
              _notice.extent.value,
            ),
            bottom: _chromeVisible ? safe.bottom + _bottomBarHeight.value : 0,
          ),
        );
      },
    );
  }

  Widget _fullscreenView(
    PracticeEngine engine,
    VideoPlayerController controller,
  ) {
    final skin = SkinScope.of(context);
    const white = Colors.white;
    final (IconData playIcon, String playTip) = _playIcon(engine);
    final speed = engine.currentSpeed;
    final trainer = engine.config.trainerEnabled;
    final duration = engine.player.duration;
    final screen = MediaQuery.sizeOf(context);
    final insets = MediaQuery.paddingOf(context);
    // 底栏一行放不下时分两行（BUG-06 2.4）。
    final narrow = screen.width < 600;
    // 一行也不宽裕（小手机横屏）：按钮收窄一点，给时间留地方。
    final tight = screen.width - insets.horizontal < 720;
    final labelStyle = TextStyle(
      color: white,
      fontSize: 15,
      fontFamily: skin.displayFont,
      fontFamilyFallback: skin.displayFallback,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    Widget pointButton(
      String letter,
      Duration? value,
      Color color,
      void Function() set,
    ) {
      return TextButton(
        onPressed: set,
        style: TextButton.styleFrom(
          foregroundColor: color,
          backgroundColor: value != null ? color.withValues(alpha: 0.22) : null,
          side: BorderSide(color: color.withValues(alpha: 0.8)),
          shape: const StadiumBorder(),
          padding: EdgeInsets.symmetric(horizontal: tight ? 6 : 14),
          minimumSize: const Size(48, 36),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value == null ? '设 $letter' : '$letter ${formatTime(value)}',
            style: labelStyle.copyWith(
              color: color,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      );
    }

    // 大字板写什么。只有拍号跟着播放位置变，其他的变了会整个重建，先算好。
    final progress = _drillProgress(engine, short: true);
    final loopLabel = skin.loopLabel(
      engine.loopIndex,
      engine.config.repeatCount,
    );
    final grid = _beat.settings.showBeat ? _beat.grid : null;
    BigBoardContent? board() => bigBoardContent(
      phase: engine.phase,
      beat: grid?.at(engine.position.value).number,
      practiceMode: engine.practiceMode,
      loopIndex: engine.loopIndex,
      loopLabel: loopLabel,
      drillProgress: progress,
      speed: speed,
    );
    // 大字板不显示时（关了“画面上显示当前拍”还没开始练、倒计时、休息），第几步写在顶栏。
    final step = board() == null ? progress?.split(' · ').first : null;

    // 不宽裕时图标按钮宽 44（高还是 48），图标大小不变。
    Widget slim(Widget button) =>
        tight ? SizedBox(width: 44, height: 48, child: button) : button;

    // 渐进加速时点了不改速度，说一声为什么（BUG-06 2.7）：全屏没地方写说明，灰掉又看不懂。
    void explainTrainer() => _toast(
      trainerSummary(engine.config),
      actionLabel: '去设置',
      onAction: _showSettings,
    );

    final top = Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 28),
      decoration: const _Shade(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xAA000000), Color(0x00000000)],
        ),
      ),
      child: Row(
        children: [
          SkinOverlayButton(
            icon: Icons.fullscreen_exit,
            tooltip: '退出全屏',
            onPressed: _exitFullscreen,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Row(
              children: [
                if (engine.drilling) ...[
                  SkinOverlayButton(
                    icon: Icons.chevron_left,
                    tooltip: '上一步',
                    onPressed: () => engine.jumpStep(-1),
                  ),
                  const SizedBox(width: 8),
                  SkinOverlayButton(
                    icon: Icons.chevron_right,
                    tooltip: '下一步',
                    onPressed: () => engine.jumpStep(1),
                  ),
                  const SizedBox(width: 8),
                ],
                // 时有时无，放在按钮后面，按钮不会跟着左右挪。
                // 窄屏分解练习时只剩几十 dp：放不下就缩小，不挤出去。
                if (step != null)
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: SkinBadge(step),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          _metronomeButton(),
          const SizedBox(width: 8),
          SkinOverlayButton(
            icon: Icons.flip,
            tooltip: _mirrored ? '取消镜像' : '镜像',
            active: _mirrored,
            onPressed: _toggleMirror,
          ),
        ],
      ),
    );

    // 播放、重来、时间。时间放在 Expanded 里，旁边再加按钮时它自己缩小。
    final transport = [
      IconButton(
        icon: Icon(playIcon),
        tooltip: playTip,
        iconSize: 36,
        color: white,
        onPressed: () => _onPlayPressed(engine),
      ),
      slim(
        IconButton(
          icon: const Icon(Icons.replay),
          tooltip: engine.practiceMode ? '从 A 点重来' : '从头播放',
          color: white,
          onPressed: engine.restart,
        ),
      ),
      const SizedBox(width: 4),
      Expanded(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: ValueListenableBuilder<Duration>(
            valueListenable: engine.position,
            builder: (context, pos, _) => Text(
              '${formatTime(pos)} / ${formatTime(duration)}',
              style: labelStyle,
            ),
          ),
        ),
      ),
    ];

    // 窄屏上 A、B 平分剩下的宽度；一行时最多这么宽，字体再大也留得下时间。
    Widget pointSlot(Widget button) => narrow
        ? Expanded(child: button)
        : ConstrainedBox(
            constraints: BoxConstraints(maxWidth: tight ? 84 : 140),
            child: button,
          );
    final adjust = [
      pointSlot(
        pointButton('A', engine.a, skin.colorA, () {
          _setPoint(engine, _NudgeTarget.a);
        }),
      ),
      const SizedBox(width: 6),
      pointSlot(
        pointButton('B', engine.b, skin.colorB, () {
          _setPoint(engine, _NudgeTarget.b);
        }),
      ),
      slim(
        IconButton(
          icon: Icon(engine.loopEnabled ? Icons.repeat_on : Icons.repeat),
          tooltip: engine.loopEnabled ? '关闭循环' : '开启循环',
          color: engine.loopEnabled ? skin.colorA : white,
          onPressed: () => engine.setLoopEnabled(!engine.loopEnabled),
        ),
      ),
      if (!tight) const SizedBox(width: 8),
      slim(
        IconButton(
          icon: const Icon(Icons.remove),
          tooltip: '慢一点',
          color: white,
          onPressed: trainer
              ? explainTrainer
              : speed <= kMinSpeed
              ? null
              : () => engine.setSpeed(speed - kSpeedStep),
        ),
      ),
      SizedBox(
        width: tight ? 50 : 56,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            formatSpeed(speed),
            style: labelStyle.copyWith(
              fontSize: 17,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      ),
      slim(
        IconButton(
          icon: const Icon(Icons.add),
          tooltip: '快一点',
          color: white,
          onPressed: trainer
              ? explainTrainer
              : speed >= kMaxSpeed
              ? null
              : () => engine.setSpeed(speed + kSpeedStep),
        ),
      ),
    ];

    final bottom = Container(
      padding: narrow
          ? const EdgeInsets.fromLTRB(8, 28, 8, 8)
          : const EdgeInsets.fromLTRB(12, 28, 12, 8),
      decoration: const _Shade(
        opaqueFrom: 28,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x00000000), Color(0xCC000000)],
        ),
      ),
      // 按钮的大小不跟着字体变，字再大也只会被缩回来。
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.3,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TimelineBar(
              duration: duration,
              position: engine.position,
              a: engine.a,
              b: engine.b,
              grid: _beat.grid,
              highlight: engine.drillRange,
              onSeek: engine.seek,
            ),
            if (narrow) ...[
              Row(children: transport),
              Row(children: adjust),
            ] else
              Row(children: [...transport, ...adjust]),
          ],
        ),
      ),
    );

    return ColoredBox(
      color: Colors.black,
      // 碰到屏幕任何地方都重新计时；手指按着时不计时（BUG-06 2.5）。
      child: Listener(
        onPointerDown: _onFullscreenTouch,
        onPointerUp: _onFullscreenTouch,
        onPointerCancel: _onFullscreenTouch,
        child: Stack(
          fit: StackFit.expand,
          children: [
            _videoSurface(controller, onTap: () => _onFullscreenTap(engine)),
            ..._phaseOverlays(engine, skin),
            Positioned.fill(child: _fullscreenBoard(engine, controller, board)),
            IgnorePointer(
              ignoring: !_chromeVisible,
              child: AnimatedOpacity(
                opacity: _chromeVisible ? 1 : 0,
                duration: const Duration(milliseconds: 200),
                child: SafeArea(
                  child: Stack(
                    children: [
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: ReportHeight(
                          onHeight: (h) => _topBarHeight.value = h,
                          child: top,
                        ),
                      ),
                      Positioned(
                        bottom: 0,
                        left: 0,
                        right: 0,
                        child: ReportHeight(
                          onHeight: (h) => _bottomBarHeight.value = h,
                          child: bottom,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // 从屏幕边量起：上面让开顶栏，下面让开进度条和按钮；大字板再让开它。
            NoticeBar(
              controller: _notice,
              top: insets.top + (_chromeVisible ? 72 : 12),
              bottom:
                  insets.bottom + (!_chromeVisible ? 12 : (narrow ? 158 : 110)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _metronomeButton() => SkinOverlayButton(
    icon: Icons.music_note,
    tooltip: _beat.active ? '关闭节拍器' : '打开节拍器',
    active: _beat.active,
    onPressed: _toggleMetronome,
  );

  /// 普通页画面上的当前拍（全屏用大字板）；没有节拍网格或关了显示时为 null。
  Widget? _beatBadge(PracticeEngine engine) {
    final grid = _beat.grid;
    if (grid == null || !_beat.settings.showBeat) return null;
    return BeatBadge(
      grid: grid,
      position: engine.position,
      countdown: engine.countdownNumber,
    );
  }

  (IconData, String) _playIcon(PracticeEngine engine) => switch (engine.phase) {
    PracticePhase.playing => (Icons.pause, '暂停'),
    PracticePhase.countdown || PracticePhase.resting => (Icons.close, '取消'),
    _ => (Icons.play_arrow, '播放'),
  };

  // ------------------------------------------------------------ 界面

  @override
  Widget build(BuildContext context) {
    final engine = _engine;
    final controller = _controller;
    if (engine == null || controller == null) {
      return Scaffold(
        body: SkinBackdrop(
          child: SafeArea(
            child: Stack(
              fit: StackFit.expand,
              children: [
                _emptyState(),
                NoticeBar(controller: _notice),
              ],
            ),
          ),
        ),
      );
    }
    if (_fullscreen) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _exitFullscreen();
        },
        child: Scaffold(
          backgroundColor: Colors.black,
          body: ListenableBuilder(
            listenable: Listenable.merge([engine, _beat]),
            builder: (context, _) => _fullscreenView(engine, controller),
          ),
        ),
      );
    }
    return Scaffold(
      body: SkinBackdrop(
        child: SafeArea(
          child: ListenableBuilder(
            listenable: Listenable.merge([engine, _beat]),
            builder: (context, _) => OrientationBuilder(
              builder: (context, orientation) {
                final video = _videoArea(engine, controller);
                final controls = _tapAlong
                    ? TapAlongPanel(
                        engine: engine,
                        beatsPerBar: _beat.grid?.beatsPerBar ?? 8,
                        onDone: _finishTapAlong,
                        onCancel: () => setState(() => _tapAlong = false),
                      )
                    : _controls(engine);
                if (orientation == Orientation.landscape) {
                  return Row(
                    children: [
                      Expanded(child: video),
                      SizedBox(
                        width: 380,
                        child: SingleChildScrollView(child: controls),
                      ),
                    ],
                  );
                }
                final maxControls = MediaQuery.sizeOf(context).height * 0.52;
                return Column(
                  children: [
                    Expanded(child: video),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: maxControls),
                      child: SingleChildScrollView(child: controls),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _emptyState() {
    final theme = Theme.of(context);
    final skin = SkinScope.of(context);
    final buttonPad = const EdgeInsets.symmetric(horizontal: 28, vertical: 18);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(28, 24, 28, 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SkinHeroTitle('舞蹈跟练'),
              const SizedBox(height: 14),
              Text(
                '导入一段舞蹈视频，慢放、分段循环着练。',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyLarge?.copyWith(color: skin.muted),
              ),
              const SizedBox(height: 32),
              if (_loading)
                const CircularProgressIndicator()
              else ...[
                _hardShadow(
                  skin,
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _openBili,
                      icon: const Icon(Icons.download),
                      label: const Text('从 B 站下载'),
                      style: FilledButton.styleFrom(padding: buttonPad),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                _hardShadow(
                  skin,
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _pickVideo,
                      icon: const Icon(Icons.video_library_outlined),
                      label: const Text('从相册选择视频'),
                      style: OutlinedButton.styleFrom(padding: buttonPad),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 40),
              Align(
                alignment: Alignment.centerLeft,
                child: Text('界面风格', style: theme.textTheme.titleMedium),
              ),
              const SizedBox(height: 10),
              const SkinPicker(),
            ],
          ),
        ),
      ),
    );
  }

  /// 漫画皮肤给大按钮加错位硬阴影，其他皮肤原样返回。
  Widget _hardShadow(Skin skin, Widget child) {
    if (!skin.hardShadow) return child;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(skin.radius),
        boxShadow: [BoxShadow(color: skin.ink, offset: const Offset(4, 4))],
      ),
      child: child,
    );
  }

  Widget _videoArea(PracticeEngine engine, VideoPlayerController controller) {
    final skin = SkinScope.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: skin.videoBackground,
        // 漫画皮肤：画面像一格分镜，底边一道粗墨线。
        border: skin.id == SkinId.manga
            ? Border(bottom: BorderSide(color: skin.ink, width: 3))
            : null,
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          _videoSurface(controller, onTap: () => _onPlayPressed(engine)),
          ..._phaseOverlays(engine, skin),
          Positioned(
            top: 8,
            left: 8,
            right: 8,
            // 四个按钮要 208dp。横屏的小手机上画面没这么宽，一起缩小一点，最右边的还点得到。
            child: LayoutBuilder(
              builder: (context, box) => FittedBox(
                child: SizedBox(
                  width: box.maxWidth.clamp(208, double.infinity),
                  child: Row(
                    children: [
                      SkinOverlayButton(
                        icon: Icons.video_library_outlined,
                        tooltip: '换一个视频',
                        onPressed: _pickVideo,
                      ),
                      const SizedBox(width: 8),
                      SkinOverlayButton(
                        icon: Icons.download,
                        tooltip: '从 B 站下载',
                        onPressed: _openBili,
                      ),
                      // 分解练习的进度很长，窄屏上放不下就缩小，不把右边的按钮挤出去。
                      Expanded(
                        child: Center(
                          child: switch (_loopLabel(engine, skin)) {
                            final label? => FittedBox(
                              fit: BoxFit.scaleDown,
                              child: SkinBadge(label),
                            ),
                            null => null,
                          },
                        ),
                      ),
                      SkinOverlayButton(
                        icon: Icons.flip,
                        tooltip: _mirrored ? '取消镜像' : '镜像',
                        active: _mirrored,
                        onPressed: _toggleMirror,
                      ),
                      const SizedBox(width: 8),
                      SkinOverlayButton(
                        icon: Icons.zoom_in_map,
                        tooltip: '恢复原始大小',
                        onPressed: _resetZoom,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (_mirrored)
            const Positioned(
              left: 12,
              bottom: 12,
              child: IgnorePointer(child: SkinBadge('已镜像', small: true)),
            ),
          if (_beatBadge(engine) case final badge?)
            Positioned(left: 12, top: 60, child: badge),
          Positioned(
            right: 8,
            bottom: 8,
            child: Row(
              children: [
                _metronomeButton(),
                const SizedBox(width: 8),
                SkinOverlayButton(
                  icon: Icons.videocam_outlined,
                  tooltip: '录制对比',
                  onPressed: _openRecord,
                ),
                const SizedBox(width: 8),
                SkinOverlayButton(
                  icon: Icons.fullscreen,
                  tooltip: '全屏',
                  onPressed: _enterFullscreen,
                ),
              ],
            ),
          ),
          if (_loading) const Center(child: CircularProgressIndicator()),
          // 上面让开一排按钮和拍号，下面让开右下角那排按钮。
          NoticeBar(
            controller: _notice,
            top: _beatBadge(engine) == null ? 60 : 60 + _kBadgeHeight + 4,
            bottom: 60,
          ),
        ],
      ),
    );
  }

  /// 视频画面：可双指缩放，带镜像。
  Widget _videoSurface(
    VideoPlayerController controller, {
    required VoidCallback onTap,
  }) {
    final aspect = controller.value.aspectRatio;
    return LayoutBuilder(
      builder: (context, box) {
        _syncZoom(box.biggest, aspect);
        return InteractiveViewer(
          key: ValueKey(_zoomGeneration),
          transformationController: _zoom,
          minScale: 1,
          maxScale: kMaxViewScale,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Center(
              child: AspectRatio(
                aspectRatio: aspect > 0 ? aspect : 16 / 9,
                child: Transform.flip(
                  flipX: _mirrored,
                  child: VideoPlayer(controller, key: _videoViewKey),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// 倒计时、休息的大数字。
  List<Widget> _phaseOverlays(PracticeEngine engine, Skin skin) => [
    if (engine.phase == PracticePhase.countdown && !engine.countdownWaiting)
      CountdownOverlay(
        // 按拍倒计时显示念的数（五六七八），和报数、左上角拍号一致（FEAT-03 2.4）。
        number: '${engine.countdownNumber ?? engine.countdownRemaining}',
        caption: skin.countdownCaption,
      ),
    if (engine.phase == PracticePhase.resting)
      CountdownOverlay(
        number: '${engine.restRemaining}',
        caption: skin.restCaption,
      ),
  ];

  String? _loopLabel(PracticeEngine engine, Skin skin) {
    if (_drillProgress(engine, short: true) case final p?) return p;
    if (!engine.practiceMode || engine.loopIndex == 0) return null;
    return skin.loopLabel(engine.loopIndex, engine.config.repeatCount);
  }

  Widget _controls(PracticeEngine engine) {
    final theme = Theme.of(context);
    final duration = engine.player.duration;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TimelineBar(
            duration: duration,
            position: engine.position,
            a: engine.a,
            b: engine.b,
            grid: _beat.grid,
            highlight: engine.drillRange,
            onSeek: engine.seek,
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              children: [
                ValueListenableBuilder<Duration>(
                  valueListenable: engine.position,
                  builder: (context, pos, _) => Text(
                    formatTime(pos),
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const Spacer(),
                Text(
                  formatTime(duration),
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          _abRow(engine),
          // 微调行一直占位（没有 A/B 时置灰），避免设点后控件整体移位、点错位置。
          _nudgeRow(engine),
          const SizedBox(height: 6),
          _speedRow(engine),
          if (engine.drilling) _drillRow(engine),
          const SizedBox(height: 6),
          _transportRow(engine),
        ],
      ),
    );
  }

  Widget _abRow(PracticeEngine engine) {
    final skin = SkinScope.of(context);
    Widget pointButton(
      String letter,
      Duration? value,
      Color color,
      VoidCallback onPressed,
    ) {
      final manga = skin.id == SkinId.manga;
      final isSet = value != null;
      if (skin.id == SkinId.classic) {
        // 改版前的样子。
        return Expanded(
          child: OutlinedButton(
            onPressed: onPressed,
            style: OutlinedButton.styleFrom(
              foregroundColor: color,
              side: BorderSide(color: color.withValues(alpha: 0.7)),
              padding: const EdgeInsets.symmetric(vertical: 12),
            ),
            child: Text(
              isSet ? '$letter ${formatTime(value)}' : '设 $letter',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        );
      }
      return Expanded(
        child: OutlinedButton(
          onPressed: onPressed,
          style: OutlinedButton.styleFrom(
            foregroundColor: manga ? skin.ink : color,
            backgroundColor: isSet
                ? color.withValues(alpha: manga ? 0.35 : 0.16)
                : (skin.isDark ? null : skin.surface),
            side: BorderSide(
              color: manga ? skin.ink : color.withValues(alpha: 0.8),
              width: manga ? skin.outlineWidth : 1.8,
            ),
            padding: const EdgeInsets.symmetric(vertical: 12),
          ),
          child: Text(
            isSet ? '$letter ${formatTime(value)}' : '设 $letter',
            style: TextStyle(
              fontFamily: skin.displayFont,
              fontFamilyFallback: skin.displayFallback,
              fontSize: 18,
            ),
          ),
        ),
      );
    }

    return Row(
      children: [
        pointButton('A', engine.a, skin.colorA, () {
          _setPoint(engine, _NudgeTarget.a);
        }),
        const SizedBox(width: 8),
        pointButton('B', engine.b, skin.colorB, () {
          _setPoint(engine, _NudgeTarget.b);
        }),
        const SizedBox(width: 8),
        IconButton.filledTonal(
          isSelected: engine.loopEnabled,
          icon: const Icon(Icons.repeat),
          selectedIcon: const Icon(Icons.repeat_on_outlined),
          tooltip: engine.loopEnabled ? '关闭循环' : '开启循环',
          onPressed: () => engine.setLoopEnabled(!engine.loopEnabled),
        ),
        IconButton(
          icon: const Icon(Icons.backspace_outlined),
          tooltip: '清除 A、B 点',
          onPressed: (engine.a == null && engine.b == null)
              ? null
              : () {
                  engine.stop();
                  engine.clearAB();
                },
        ),
      ],
    );
  }

  Widget _nudgeRow(PracticeEngine engine) {
    final target = _nudgeTarget;
    final hasTarget = target == _NudgeTarget.a
        ? engine.a != null
        : engine.b != null;
    final grid = _beat.grid;
    // 没有网格时只有毫秒档（FEAT-03 2.3）。
    final unit = grid == null ? _NudgeUnit.ms : _nudgeUnit;
    final group = grid?.beatsPerBar == 4 ? '四拍' : '八拍';

    void moveTo(Duration Function(Duration point) next) {
      final point = target == _NudgeTarget.a ? engine.a : engine.b;
      if (point == null) return;
      if (target == _NudgeTarget.a) {
        engine.setA(next(point));
      } else {
        engine.setB(next(point));
      }
      // 不在播放时跳到新的点，方便看清那一帧。
      if (engine.phase != PracticePhase.playing) {
        final moved = target == _NudgeTarget.a ? engine.a : engine.b;
        if (moved != null) engine.seek(moved);
      }
    }

    Widget step(String label, VoidCallback onPressed) => Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: TextButton(
          onPressed: hasTarget ? onPressed : null,
          style: TextButton.styleFrom(
            padding: EdgeInsets.zero,
            minimumSize: const Size(0, 38),
          ),
          child: Text(label, maxLines: 1, softWrap: false),
        ),
      ),
    );

    Widget ms(String label, Duration delta) =>
        step(label, () => moveTo((p) => p + delta));

    Widget beats(String label, int n) => step(
      label,
      () => moveTo((p) => shiftByBeats(grid!, p, n, engine.player.duration)),
    );

    final steps = switch (unit) {
      _NudgeUnit.ms => [
        ms('−0.5', const Duration(milliseconds: -500)),
        ms('−0.1', const Duration(milliseconds: -100)),
        ms('−帧', -kFrameStep),
        ms('+帧', kFrameStep),
        ms('+0.1', const Duration(milliseconds: 100)),
        ms('+0.5', const Duration(milliseconds: 500)),
      ],
      _NudgeUnit.beat => [beats('−1 拍', -1), beats('+1 拍', 1)],
      _NudgeUnit.bar => [
        beats('−1 个$group', -grid!.beatsPerBar),
        beats('+1 个$group', grid.beatsPerBar),
      ],
    };

    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        children: [
          SegmentedButton<_NudgeTarget>(
            showSelectedIcon: false,
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
            segments: const [
              ButtonSegment(value: _NudgeTarget.a, label: Text('A')),
              ButtonSegment(value: _NudgeTarget.b, label: Text('B')),
            ],
            selected: {target},
            onSelectionChanged: (engine.a == null && engine.b == null)
                ? null
                : (s) => setState(() => _nudgeTarget = s.first),
          ),
          // 有节拍网格时可以切换档位：毫秒 → 拍 → 八拍。
          if (grid != null)
            TextButton(
              onPressed: () => setState(
                () => _nudgeUnit = _NudgeUnit
                    .values[(unit.index + 1) % _NudgeUnit.values.length],
              ),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                minimumSize: const Size(0, 38),
              ),
              child: Text(switch (unit) {
                _NudgeUnit.ms => '按秒',
                _NudgeUnit.beat => '按拍',
                _NudgeUnit.bar => '按$group',
              }),
            )
          else
            const SizedBox(width: 4),
          ...steps,
        ],
      ),
    );
  }

  /// 分解练习：进度和上一步 / 下一步（FEAT-03 2.5）。
  Widget _drillRow(PracticeEngine engine) {
    final theme = Theme.of(context);
    final plan = engine.drillPlan;
    final i = engine.drillStepIndex;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.chevron_left),
            tooltip: '上一步',
            onPressed: i > 0 ? () => engine.jumpStep(-1) : null,
          ),
          Expanded(
            child: Text(
              _drillProgress(engine) ?? '',
              textAlign: TextAlign.center,
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.primary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.chevron_right),
            tooltip: '下一步',
            onPressed:
                i < plan.length - 1 ||
                    engine.waitingNextStep ||
                    engine.phase == PracticePhase.playing
                ? () => engine.jumpStep(1)
                : null,
          ),
        ],
      ),
    );
  }

  Widget _speedRow(PracticeEngine engine) {
    final theme = Theme.of(context);
    final speed = engine.currentSpeed;
    final trainer = engine.config.trainerEnabled;
    return Row(
      children: [
        IconButton.filledTonal(
          icon: const Icon(Icons.remove),
          tooltip: '慢一点',
          onPressed: trainer || speed <= kMinSpeed
              ? null
              : () => engine.setSpeed(speed - kSpeedStep),
        ),
        SizedBox(
          width: 76,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                formatSpeed(speed),
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        ),
        IconButton.filledTonal(
          icon: const Icon(Icons.add),
          tooltip: '快一点',
          onPressed: trainer || speed >= kMaxSpeed
              ? null
              : () => engine.setSpeed(speed + kSpeedStep),
        ),
        const SizedBox(width: 6),
        // 渐进加速时速度按钮都是灰的：在档位的位置写明原因，点一下去设置里改（BUG-06 2.7）。
        if (trainer)
          Expanded(
            child: TextButton(
              onPressed: _showSettings,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                alignment: Alignment.centerLeft,
                textStyle: theme.textTheme.labelMedium,
              ),
              child: Text(trainerSummary(engine.config)),
            ),
          )
        else
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final preset in const [0.5, 0.75, 0.9, 1.0])
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(
                          preset.toStringAsFixed(preset == 1.0 ? 1 : 2),
                        ),
                        selected: (speed - preset).abs() < 0.001,
                        onSelected: (_) => engine.setSpeed(preset),
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _transportRow(PracticeEngine engine) {
    final (IconData icon, String tip) = _playIcon(engine);
    // 每个小按钮平分剩下的宽度，窄屏（360dp）上也不会挤出屏幕。
    Widget slot(Widget button) => Expanded(child: Center(child: button));
    return Row(
      children: [
        slot(
          IconButton(
            icon: const Icon(Icons.bookmarks_outlined),
            tooltip: '段落',
            onPressed: _showSegments,
          ),
        ),
        slot(
          IconButton(
            icon: const Icon(Icons.skip_previous),
            tooltip: '上一帧',
            onPressed: () => engine.stepFrame(-1),
          ),
        ),
        slot(
          IconButton(
            icon: const Icon(Icons.replay),
            tooltip: engine.practiceMode ? '从 A 点重来' : '从头播放',
            iconSize: 30,
            onPressed: engine.restart,
          ),
        ),
        SkinPlayButton(
          icon: icon,
          tooltip: tip,
          onPressed: () => _onPlayPressed(engine),
        ),
        slot(
          IconButton(
            icon: const Icon(Icons.skip_next),
            tooltip: '下一帧',
            onPressed: () => engine.stepFrame(1),
          ),
        ),
        slot(
          IconButton(
            icon: const Icon(Icons.bookmark_add_outlined),
            tooltip: '保存当前段落',
            onPressed: _saveSegment,
          ),
        ),
        slot(
          IconButton(
            icon: const Icon(Icons.tune),
            tooltip: '练习设置',
            onPressed: _showSettings,
          ),
        ),
      ],
    );
  }
}
