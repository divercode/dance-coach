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
import '../beat/pending_detect.dart';
import '../beat/start_latency.dart';
import '../compare/record_page.dart';
import '../models.dart';
import '../native_bridge.dart';
import '../practice_engine.dart';
import '../practice_moves.dart';
import '../remote/remote_controller.dart';
import '../remote/remote_flash.dart';
import '../remote/remote_keys.dart';
import '../skin/skin.dart';
import '../skin/skin_widgets.dart';
import '../store.dart';
import '../test_log.dart';
import '../tick_sound.dart';
import '../video_library.dart';
import '../video_port.dart';
import 'big_board.dart';
import 'bili_download_page.dart';
import 'notice_bar.dart';
import 'segment_nav_row.dart';
import 'settings_sheet.dart';
import 'timeline_bar.dart';
import 'view_framing.dart';

enum _NudgeTarget { a, b }

/// 拍号（[BeatBadge]）的高度。字体放大也不变，提示条照着往下让。
const double _kBadgeHeight = 58;

/// 竖屏上给画面留这么高，控制区还放得下，就不用收紧（FEAT-07 4.5）。
const double _kGoodVideoHeight = 300;

/// 控制区收紧了也放不下，再高也要给画面留这么高。
const double _kMinVideoHeight = 200;

/// 播放键这一行下面的留白；收紧时是 4。
const double _kControlsBottom = 10;

/// 撤销按钮上的字（FEAT-07 2.3）。
const String _kUndo = '撤销';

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

/// 练习页的倒计时滴答声（测试里换成会记下每一声的，BUG-10）。
@visibleForTesting
TickSound Function() playerTickSound = TickSound.new;

class _PlayerScreenState extends State<PlayerScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final TickSound _sound = playerTickSound();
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

  /// 选相册到导入完成之间（BUG-05 1.2）：插件要把整个文件复制进缓存才返回，这期间显示"正在导入…"，
  /// 选视频的按钮不能再点。
  bool _importing = false;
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

  /// 点播放键点出来的说明（分解练习用不了……），接着的倒计时不收它。
  Notice? _startNote;

  /// 这次倒计时写在大数字上面的话，例如“第 4 个八拍”，见 [_sayRange]。
  String? _countNote;

  /// 控制区除了播放键那一行，其余几行不算留白有多高（见 [_fitControls]）。排好以后量；
  /// 第一次还没量，先按经典皮肤、字体不放大算。
  double _rowsHeight = 262;

  /// 最近一次开始播放（进入播放、倒计时、休息）到现在多久；没在播放时停着（OPT-06 TC-09）。
  final Stopwatch _sincePlayStart = Stopwatch();

  /// 退、进一个八拍，连着点时从上一次的目标接着算（FEAT-07 2.1）。
  final EightMover _mover = EightMover();

  /// 上一次按退、进时引擎是第几次开始播。循环自己回到 A 以后就不算连着点了。
  int? _moverSerial;

  /// 退、进、换段、重来的命令还有几个没做完，见 [_jump]。
  int _jumps = 0;

  /// 刚要求引擎做、还没做完的事，做完了是 null。命令要过一会儿才做完（声音要提前时，起播前
  /// 还得多等），这期间引擎报的状态、位置都是旧的，紧接着再点别的按钮照这个算（FEAT-07 4.6）。
  /// practicing：做完以后是不是在练；waiting：是不是先倒计时、休息；from：从哪里开始，
  /// null 是位置不变；step：分解练习的第几步，null 是不变。
  ({bool practicing, bool waiting, Duration? from, int? step})? _asked;

  /// 上面这些还有几件没做完。
  int _asks = 0;

  /// 上一次换段（或“练这个八拍”、改网格后对齐）的结果，接着换时用。
  SegmentRange? _lastRange;

  /// 停在换到的（或撤销回来的）一段上，还没开练：上一段练到第几遍不再显示。
  bool _parked = false;

  /// 设置面板开着时，A、B 是照哪个网格设的。
  BeatGrid? _settingsGrid;

  /// 自拍器、翻页笔、键盘（FEAT-08）。跟拍面板开着、被别的页面盖着时不响应；
  /// 正在输入文字由它自己判断。这几样变了要调 [RemoteController.sync]。
  late final RemoteController _remote = RemoteController(
    canRespond: () =>
        mounted &&
        _engine != null &&
        !_tapAlong &&
        ModalRoute.of(context)?.isCurrent == true,
    onAction: _onRemote,
    onFirstKey: () {
      _remoteHintDue = true;
      _maybeRemoteHint();
    },
  );

  /// 画面中间闪一下遥控的动作。
  final RemoteFlashController _flash = RemoteFlashController();

  /// 第一次收到遥控器的按键了，“遥控器已连上”还没说，见 [_maybeRemoteHint]。
  bool _remoteHintDue = false;

  /// 正显示着的“遥控器已连上”和它出来的时刻。没显示够就没了，还要再说一次。
  (Notice?, Duration)? _remoteHintShown;

  /// 全屏的控件是遥控器按了暂停才出来的，没有用手碰过。
  bool _chromeByRemote = false;

  /// 当前发声方式、当前输出方式（外放 / 有线 / 蓝牙）的声音提前量（OPT-07 3.2）。
  /// 每帧现取：插拔耳机、连上蓝牙后，下一拍起就用新方式的值。
  int get _leadMs => _latency.leadFor(_beat.settings, _click.engine);

  /// 节拍器打拍子用的提前量：直接循环的段太短时不超过引擎给的上限（OPT-08 Y2），
  /// 否则下一遍的"一"来不及排，会念两次、越来越早。
  int get _beatLeadMs {
    final engine = _engine;
    if (engine == null) return _leadMs;
    return _metro.loopLeadMs(
      leadMs: _leadMs,
      limit: engine.loopLeadLimit,
      grid: _beat.grid,
      settings: _beat.settings,
      from: engine.startPoint,
      speed: engine.currentSpeed,
    );
  }

  /// 已经提示过"这一段太短"的段（A、B 点），换段后再提示。
  (Duration, Duration)? _shortLoopWarned;

  /// 提前量被截短了（蓝牙 + 很短的段）：提示一次报数对不上，不悄悄念错（OPT-08 Y2）。
  void _maybeWarnShortLoop(PracticeEngine engine, int beatLead) {
    if (beatLead >= _leadMs || !_beat.active) return;
    if (engine.phase != PracticePhase.playing) return;
    final key = (engine.startPoint, engine.loopB);
    if (_shortLoopWarned == key || !mounted) return;
    _shortLoopWarned = key;
    final bt = AudioOutput.isBluetooth(_latency.output);
    // 用顶部的提示条，不用贴底的 SnackBar（BUG-06 1.2：会挡住播放键）。
    _toast(
      '这一段太短，${bt ? '蓝牙下' : ''}报数对不上（每遍的“一”会晚一点）',
      long: true,
    );
  }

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
      // 循环练习中打开校准算停下（OPT-11 2.1 表里的③）：校准完人要走回去，再点播放从这一遍的
      // 起点先倒计时。自由播放的照旧暂停。
      if (engine.phase == PracticePhase.playing && !engine.looping) {
        engine.togglePlay();
      } else if (engine.phase == PracticePhase.playing ||
          engine.phase == PracticePhase.countdown ||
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

  /// 测试记录里最后一行手动网格是哪个视频的（OPT-13：只盖同一个视频的）。
  String? _manualGridVideo;

  /// 被盖着时识别完、要问"替换原来的吗"的：回到最上面再问。
  VoidCallback? _askWhenOnTop;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final onTop = ModalRoute.of(context)?.isCurrent ?? true;
    if (onTop == _onTop) return;
    _onTop = onTop;
    _remote.sync();
    if (onTop) {
      // 现在正在重建，提示要等这一帧画完再出。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final ask = _askWhenOnTop;
        _askWhenOnTop = null;
        ask?.call();
        _maybePromptCalibrate();
        _maybeRemoteHint();
        _maybeStopHint();
      });
    }
  }

  /// 停下时要说"停在第 7 遍……"（OPT-11 2.1 第 7 条），还没说。练习页被盖着、App 不在前台时
  /// 先记着，回来再说。
  bool _stopHintDue = false;

  /// 正显示着的"停在第 7 遍……"。
  Notice? _stopHint;

  /// 去相册选视频：选的时候不说"停在第几遍"，回来再看。
  bool _holdStopHint = false;

  /// 进度没了、又开始练了：收掉"停在第几遍"，不再等着说。
  void _syncStopHint(PracticeEngine engine) {
    if (engine.phase == PracticePhase.idle && engine.resumesProgress) {
      if (_stopHintDue) {
        // 等这一帧画完：先停再打开别的页面的，停下这一刻练习页还在最上面。
        WidgetsBinding.instance.addPostFrameCallback((_) => _maybeStopHint());
        WidgetsBinding.instance.ensureVisualUpdate();
      }
      return;
    }
    _stopHintDue = false;
    final shown = _stopHint;
    _stopHint = null;
    if (shown != null && identical(_notice.current, shown)) _notice.hide();
  }

  void _maybeStopHint() {
    final engine = _engine;
    if (!_stopHintDue || !mounted || engine == null || _holdStopHint) return;
    final state = WidgetsBinding.instance.lifecycleState;
    final foreground = state == null || state == AppLifecycleState.resumed;
    if (!_onTop || !foreground) return;
    _stopHintDue = false;
    if (engine.phase != PracticePhase.idle || !engine.resumesProgress) return;
    // 正显示着带按钮的提示（例如"撤销"）：不出这句。
    if (_notice.current?.actionLabel != null) return;
    _toast(stopHintText(engine));
    _stopHint = _notice.current;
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
    _notice.addListener(_maybeDetectNote); // 识别节拍的结果更要紧，排在前面
    _notice.addListener(_maybeRemoteHint);
    _flash.addListener(_maybeRemoteHint);
    _remote.attach();
  }

  @override
  void dispose() {
    _laterShare.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _remote.detach();
    _flash.dispose();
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
      // 刚点了播放、命令还没做完的也要停，排在它后面做，不然会在后台播起来（BUG-06 2.13）。
      if (engine != null && (_practicing || _willPractice)) {
        _ask(engine.stop(), practicing: false, from: _asked?.from);
      }
      _click.setActive(false); // 后台不让兼容方式空跑（OPT-02 3.3）
    } else if (state == AppLifecycleState.resumed) {
      _maybeStopHint();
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
    if (engine.countdownByBeats) {
      // 倒计时一开始就把每一下排好，按听感起点和声音提前量提前发声，和节拍器一样准。
      // 节拍器关着时用滴答声，也按声音提前量提前发（BUG-10 2.2：原来到时刻才响，最后一声
      // 到第一拍少了提前量那么多）。按秒数的不动。
      if (remaining == engine.countdownTotal) {
        if (_metroCountdown) {
          _scheduleCountdown(engine);
        } else {
          _scheduleTicks(engine);
        }
      }
      return;
    }
    _sound.tick(last: remaining == 1);
  }

  /// 按拍倒计时、节拍器关着：每一下的滴答声按声音提前量提前发（BUG-10 2.2）。滴答声一直
  /// 走标准方式（SoundPool），用那一份提前量。
  int get _tickLeadMs => _latency.leadFor(_beat.settings, 'pool');

  void _scheduleTicks(PracticeEngine engine) {
    _cancelCountdown();
    final lead = Duration(milliseconds: _tickLeadMs);
    final times = engine.countdownTimes;
    final now = _clock.elapsed;
    for (var i = 0; i < times.length; i++) {
      final last = i == times.length - 1;
      final delay = times[i] - lead - now;
      _countTimers.add(
        Timer(delay.isNegative ? Duration.zero : delay, () {
          // 中途暂停、取消了：后面的不响。
          if (_engine?.phase == PracticePhase.countdown) {
            _sound.tick(last: last);
          }
        }),
      );
    }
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

  /// 按拍倒计时的声音要提前多少（FEAT-05 3.1、BUG-10 2.2）：引擎先整体等这么久再开始倒计时。
  Duration _countdownLead(PracticeEngine engine) {
    if (!engine.config.countdownSound) return Duration.zero;
    // 节拍器关着、用滴答声：先整体等滴答声的提前量，第一下也来得及提前（BUG-10 2.2）。
    // 只有按拍倒计时会问这里（练习页按秒的不等）。
    final d = _metroCountdown
        ? Duration(milliseconds: _leadMs) + _click.maxLead
        : Duration(milliseconds: _tickLeadMs);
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
    final before = _segmentNow(engine);
    final here = engine.position.value;
    final grid = _beat.grid;
    final mode = engine.config.snapMode;
    var snap = grid == null
        ? null
        : snapPoint(grid, here, mode, engine.player.duration);
    // 对齐以后 A、B 至少要隔这么远，不然引擎会拉成 0.5 秒，B 就不在拍子上了。
    // 存下的 A 是整毫秒，按拍对齐、一拍正好 0.5 秒时留 1 毫秒余量。
    final minGap = kMinSegment - const Duration(milliseconds: 1);
    final a = engine.a;
    final b = engine.b;
    // B 对齐到了 A 的同一个"1"上（或者 A 前面，可点的地方在 A 后面）：改用 A 后面的
    // 下一个对齐点，没有了就用实际位置（BUG-06 2.2）。明确点在 A 前面另一个"1"上的照旧交换。
    final pushed =
        target == _NudgeTarget.b &&
        snap != null &&
        a != null &&
        snap.time - a < minGap &&
        (here >= a || a - snap.time < minGap);
    if (pushed) {
      snap = nextSnapPoint(grid!, a + minGap, mode, engine.player.duration);
    }
    // 只剩这一个点：另一个没设，或者只有 B、A 又对齐到了片尾，照下面的规则 B 要去掉。
    final alone = target == _NudgeTarget.a
        ? b == null || (a == null && snap != null)
        : a == null;
    // 又贴着片尾（A）或片头（B）：这一段短得练不了，点播放会在原地不停地跳。
    bool tooShort(Duration t) =>
        alone &&
        (target == _NudgeTarget.a ? engine.player.duration - t : t) < minGap;
    // 是对齐才贴过去的，点的地方离那一头不近：不对齐，用实际位置。很短的视频里除了片头可能
    // 没有别的"1"，照"往后一点再设"做也还是设不上（BUG-06 2.2）。
    final unsnapped = snap != null && tooShort(snap.time) && !tooShort(here);
    if (unsnapped) snap = null;
    final t = snap?.time ?? here;
    if (tooShort(t)) {
      // 不设，原来有的点也不动。
      _toastKeepUndo(
        target == _NudgeTarget.a ? '已经到片尾了，往前一点再设 A' : '还在片头，往后一点再设 B',
      );
      return;
    }
    // 在 B 或 B 之后设 A：开始选新的一段，旧的 B 不要了（BUG-06 2.2）。照旧交换的话，
    // 得到的是一段没想要的。对齐以后离 B 不到 0.5 秒的也算。
    final reselect =
        target == _NudgeTarget.a &&
        b != null &&
        (snap != null || unsnapped ? b - t < minGap : a != null && t >= b);
    if (reselect) {
      engine.setRange(t, null);
    } else if (target == _NudgeTarget.a) {
      engine.setA(t);
    } else {
      engine.setB(t);
    }
    setState(() => _nudgeTarget = target);
    _toastUndoable(
      engine,
      UndoableAction.setPoint,
      before,
      reselect
          ? 'A 已设好，听到结尾再点设 B'
          : pushed
          ? _pushedMessage(engine, aligned: snap != null)
          : unsnapped
          ? (target == _NudgeTarget.a ? '对齐就到片尾了，A 没有对齐' : '对齐就到片头了，B 没有对齐')
          : snap != null
          ? snapMessage(snap, grid!)
          : null,
      always: pushed || unsnapped,
    );
    // 没在播放时跳到对齐后的位置，能看到那一帧。
    if (snap != null && engine.phase != PracticePhase.playing) {
      _mover.reset();
      engine.seek(t, byUser: false); // 不算用户拖（OPT-11 2.1 ②）
    }
  }

  /// B 没有设在最近的对齐点上时，说清楚设到了哪里、现在是哪一段。
  String _pushedMessage(PracticeEngine engine, {required bool aligned}) {
    final range = segmentLabel(engine.a!, engine.b!, _beat.grid);
    if (aligned) return 'B 离 A 太近，改到了后面：$range';
    final what = engine.config.snapMode == SnapMode.one ? '"1"' : '拍子';
    return '后面没有$what了，B 没有对齐：$range';
  }

  /// 主播放键。从头开始练时，分解练习用不了就说明原因（第 4 节）。
  void _onPlayPressed(PracticeEngine engine) {
    // 暂停着、但动过 A、B 或停在终点的，也是回到起点先倒计时（OPT-11 2.1 表里的②，和引擎
    // [PracticeEngine.togglePlay] 用同一个判断）。
    final starting =
        _asked?.practicing != true && // 刚点过、还没开始：这一下是停下
        (engine.phase == PracticePhase.idle ||
            engine.phase == PracticePhase.finished ||
            engine.resumeFromStart);
    // 接着练的（2.1 ②③）不再说一遍"先设置节拍"这类开始时的说明。
    final fresh =
        starting && !engine.resumeFromStart && !engine.resumesProgress;
    // 旧的提示先收起来，留下的就是这一下点出来的说明，开始倒计时时不收它（见 [_onEngineChanged]）。
    final counting = starting && _startsWithCountdown(engine);
    if (counting) _notice.hidePlain();
    if (fresh &&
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
    if (counting) _startNote = _notice.current;
    _ask(
      engine.togglePlay(),
      practicing: !_willPractice,
      waiting: counting,
      from: starting && engine.practiceMode ? engine.startPoint : _asked?.from,
    );
  }

  /// 分解练习的进度："第 2/4 步 · 1～2 八拍 · 第 1/3 遍"（2.5）。
  String? _drillProgress(PracticeEngine engine, {bool short = false}) {
    final plan = engine.drillPlan;
    if (plan.isEmpty || !_drillShown(engine)) return null;
    final i = engine.drillStepIndex.clamp(0, plan.length - 1);
    final parts = [
      '第 ${i + 1}/${plan.length} 步',
      if (!short) drillStepLabel(plan[i], _beat.grid?.beatsPerBar ?? 8),
      if (_shownLoop(engine) case final n when n > 0)
        '第 $n/${engine.drillRepeat} 遍',
    ];
    return parts.join(' · ');
  }

  // ------------------------------------------------------------ 退进、换段、撤销（FEAT-07）
  //
  // 屏幕上的按钮和遥控器（FEAT-08）都调用这里的方法。

  /// 要不要显示分解练习。A、B 没有都设好、又在自由播放（包括暂停）时不显示：没有在按步练，
  /// 写"第 1/19 步"会看不懂（BUG-06 2.10）。
  bool _drillShown(PracticeEngine engine) =>
      engine.looping ||
      (engine.a != null && engine.b != null) ||
      engine.phase == PracticePhase.idle ||
      engine.phase == PracticePhase.finished;

  /// 分解成 2 步以上。只有 1 步的按不分解显示：那时要的是换段，不是上一步、下一步（2.2）。
  bool _multiStep(PracticeEngine engine) =>
      engine.drillPlan.length > 1 && _drillShown(engine);

  /// 界面上显示第几遍，0 是不显示。
  int _shownLoop(PracticeEngine engine) => _parked ? 0 : engine.loopIndex;

  /// 正在循环的范围，退、进和“练这个八拍”按它算；自由播放时没有。
  LoopBounds? _loopBounds(PracticeEngine engine) => engine.looping
      ? LoopBounds(start: engine.startPoint, a: engine.loopA, b: engine.loopB)
      : null;

  /// 跳到别处接着练：[command] 是发给引擎的跳转、重来。
  ///
  /// 命令要过一会儿才做完，这期间引擎报的还是旧位置、旧计划，节拍器照着排会多念一声，
  /// 所以先把排好的都清掉，做完之前 [_onFrame] 不排新的。
  ///
  /// 其余的参数见 [_asked]。
  void _jump(
    Future<void> Function() command, {
    required bool practicing,
    bool waiting = false,
    Duration? from,
    int? step,
  }) {
    _metro.jumped();
    _cancelCountdown();
    _countNote = null;
    _jumps++;
    _ask(
      command().whenComplete(() => _jumps--),
      practicing: practicing,
      waiting: waiting,
      from: from,
      step: step,
    );
  }

  /// 记下刚要求引擎做的 [command]，见 [_asked]。
  void _ask(
    Future<void> command, {
    required bool practicing,
    bool waiting = false,
    Duration? from,
    int? step,
  }) {
    // 刚才到头了没动，这一下动了：那句再留着，会以为这一下又没生效（FEAT-08 2.1）。
    if (kAtEndTexts.contains(_notice.current?.message)) _notice.hidePlain();
    _asks++;
    _asked = (
      practicing: practicing,
      waiting: waiting,
      from: from,
      step: step ?? _asked?.step,
    );
    command.whenComplete(() {
      if (--_asks > 0) return;
      _asked = null;
      _revealIfStopped(); // 本来要接着练，做完却是停着的
    });
  }

  /// 点过的都做完以后，是不是在练。
  bool get _willPractice => _asked?.practicing ?? _practicing;

  /// 点过的都做完以后，是不是在倒计时、休息。
  bool _willWait(PracticeEngine engine) => _asked?.waiting ?? _counting(engine);

  /// 点过的都做完以后，视频在哪里。
  Duration _positionAfter(PracticeEngine engine) =>
      _asked?.from ?? engine.positionNow;

  /// 从头开始练要先倒计时。
  bool _startsWithCountdown(PracticeEngine engine) =>
      engine.practiceMode && engine.config.countdownType != CountdownType.off;

  /// 从 A 点重新开始练，遍数从 1 算；不在练习模式时从头播放。
  void _restart(PracticeEngine engine) {
    _mover.reset();
    _jump(
      engine.restart,
      practicing: true,
      waiting: _startsWithCountdown(engine),
      from: engine.practiceMode ? engine.startPoint : Duration.zero,
      step: 0,
    );
  }

  /// 退（−1）、进（+1）一个八拍；没有网格是 3 秒。
  void _moveEight(int direction) {
    final engine = _engine;
    if (engine == null) return;
    if (_willWait(engine)) {
      // 人还没开始跳：退是这一遍重新等一次，进没有意义。
      if (direction < 0) {
        _jump(
          engine.rewait,
          practicing: true,
          waiting: true,
          from: _asked?.from,
        );
      }
      return;
    }
    if (engine.startSerial != _moverSerial) _mover.reset();
    _moverSerial = engine.startSerial;
    final now = _clock.elapsed;
    final target = _mover.move(
      position: _positionAfter(engine),
      direction: direction,
      duration: engine.player.duration,
      now: now,
      grid: _beat.grid,
      loop: _loopBounds(engine),
    );
    if (target == null) {
      _toast(kNoMoreRoomText);
      return;
    }
    // 播放中：引擎先停、跳好，再像点播放一样排第一拍、接着放（BUG-08 2.2）。以前用跳回 A 点的
    // 估计直接排第一拍，要去的地方离关键帧远近不同，"一"差 0.1～0.2 秒。
    _jump(
      () => engine.moveTo(target),
      practicing: _willPractice,
      from: target,
    );
  }

  /// 换到上一段（−1）、下一段（+1）：A、B 一起平移一个段长（2.2）。
  /// 正在练就马上从新的 A 开始练，没在练就停在新的 A 点。
  void _shiftSegment(int direction) {
    final engine = _engine;
    final a = engine?.a;
    final b = engine?.b;
    if (engine == null || a == null || b == null) return;
    final r = shiftRange(
      a,
      b,
      direction,
      duration: engine.player.duration,
      grid: _beat.grid,
      last: _lastRange,
    );
    if (r == null) {
      _toast(direction < 0 ? kFirstSegmentText : kLastSegmentText);
      return;
    }
    if (_willPractice) {
      _setSegment(engine, r);
      _restart(engine);
    } else {
      _mover.reset();
      // 不用 loadSegment：它排队以后才换 A、B，连着点时下一次读到的还是旧的。
      engine.stop();
      _setSegment(engine, r);
      _ask(engine.seek(r.a), practicing: false, from: r.a);
      setState(() => _parked = true);
    }
    _sayRange(r.label);
  }

  void _setSegment(PracticeEngine engine, SegmentRange r) {
    _lastRange = r;
    if (!engine.loopEnabled) engine.setLoopEnabled(true);
    engine.setRange(r.a, r.b);
  }

  /// 练这个八拍：A、B 设成现在所在的八拍，马上开始练。没有网格时没有这个动作。
  void _practiceThisEight() {
    final engine = _engine;
    final grid = _beat.grid;
    if (engine == null || grid == null) return;
    final before = _segmentNow(engine);
    final r = eightAt(
      grid,
      _positionAfter(engine),
      engine.player.duration,
      loop: _loopBounds(engine),
    );
    _setSegment(engine, r);
    _restart(engine);
    _toastUndoable(engine, UndoableAction.practiceHere, before, r.label);
  }

  /// 上一步（−1）、下一步（+1）。最后一步正在播，或者练够了在等，“下一步”是练完了；
  /// 停着、倒计时、休息时还没练，不能算练完，只说到头了（FEAT-08 2.1）。
  void _jumpStep(PracticeEngine engine, int direction) {
    final step = _asked?.step ?? engine.drillStepIndex;
    final index = step + direction;
    final past = index >= engine.drillPlan.length;
    final waiting = _willWait(engine);
    final running = _willPractice || engine.waitingNextStep;
    if (index < 0 || (past && (waiting || !running))) {
      _toast(index < 0 ? kFirstStepText : kLastStepText);
      return;
    }
    _mover.reset();
    final practicing = running && !past;
    _jump(
      () => engine.jumpStep(direction),
      practicing: practicing,
      waiting: practicing && _startsWithCountdown(engine),
      step: past ? step : index,
    );
  }

  /// 拖时间轴。
  void _seek(PracticeEngine engine, Duration target) {
    _mover.reset();
    engine.seek(target);
  }

  void _stepFrame(PracticeEngine engine, int direction) {
    _mover.reset();
    engine.stepFrame(direction);
  }

  /// 全屏顶栏的两个按钮，也给遥控器的上一个、下一个用（FEAT-08）：分解练习是上一步、下一步；
  /// A、B 都有是上一段、下一段；否则退、进一个八拍。
  void _remoteNext(int direction) {
    final engine = _engine;
    if (engine == null) return;
    if (_multiStep(engine)) {
      _jumpStep(engine, direction);
    } else if (engine.a != null && engine.b != null) {
      _shiftSegment(direction);
    } else {
      _moveEight(direction);
    }
  }

  // ------------------------------------------------------------ 免手遥控（FEAT-08）

  /// 遥控器、键盘按了一下：做的事和点屏幕上的按钮完全一样，画面中间闪一下做了什么。
  ///
  /// 人在远处用不着控件，全屏时不把它们带出来；只有停下来时例外，和点画面停下一样（FEAT-06 2.2）。
  void _onRemote(RemoteAction action) {
    final engine = _engine;
    if (engine == null) return;
    switch (action) {
      case RemoteAction.playPause:
        // 命令要过一会儿才做完，做之前先看清是暂停、取消还是播放。上一下可能也还没做完，
        // 按它做完以后的样子算。
        final stopping = _willPractice;
        final (IconData icon, String label) = _playIcon(
          !stopping
              ? PracticePhase.paused
              : _willWait(engine)
              ? PracticePhase.countdown
              : PracticePhase.playing,
        );
        _onPlayPressed(engine);
        if (stopping && _fullscreen && !_chromeVisible) {
          _chromeByRemote = true;
          setState(() => _chromeVisible = true);
        }
        _flash.show(action, label: label, icon: icon);
      case RemoteAction.restart:
        _restart(engine);
        // 只有一个键的自拍器：第一下是暂停，把控件带出来了，第二下从头再来要收回去。
        if (_chromeByRemote && _fullscreen && _chromeVisible) {
          setState(() => _chromeVisible = false);
        }
        _flash.show(action);
      case RemoteAction.next || RemoteAction.previous:
        final direction = action == RemoteAction.next ? 1 : -1;
        final (String label, IconData? icon) = _remoteMoveLabel(
          engine,
          direction,
        );
        _remoteNext(direction);
        _flash.show(action, label: label, icon: icon);
    }
  }

  /// [_remoteNext] 这时做的是什么，用词和图标跟屏幕上的按钮一样。只有倒计时、休息里的
  /// 退、进例外：这时退是重新等一次，进什么都不做（[_moveEight]），照按钮写会以为真的动了。
  (String, IconData?) _remoteMoveLabel(PracticeEngine engine, int direction) {
    if (_multiStep(engine)) return (direction < 0 ? '上一步' : '下一步', null);
    if (engine.a != null && engine.b != null) {
      return (direction < 0 ? '上一段' : '下一段', null);
    }
    if (_willWait(engine)) {
      return direction < 0
          ? ('重新等一次', Icons.replay_rounded)
          : ('还没开始', Icons.hourglass_empty_rounded);
    }
    final side = sideButton(
      direction: direction,
      phase: engine.phase,
      grid: _beat.grid,
      fullscreen: true,
    );
    return (side.tooltip, side.icon);
  }

  /// 第一次收到遥控器的按键后说一次“遥控器已连上”（2.5）。
  ///
  /// 等画面空下来再说：别的提示（声音载入失败、撤销……）更要紧，不能顶掉；动作名、
  /// 倒计时和休息的大数字正显示着时，小屏上会叠在一起。这几样没了都会再来问一次。
  ///
  /// 刚出来就被下一次按键的提示换掉、被倒计时收起来，人还没看清，等画面空了再说一次。
  void _maybeRemoteHint() {
    if (_remoteHintShown case (final hint, final since)
        when !identical(_notice.current, hint)) {
      _remoteHintShown = null;
      _remoteHintDue = _clock.elapsed - since < const Duration(seconds: 3);
    }
    if (!_remoteHintDue) return;
    // 收起一条提示后往往马上接着出下一条，等手头的事做完再看。
    scheduleMicrotask(() {
      if (!mounted ||
          !_remoteHintDue ||
          !_onTop ||
          _flash.visible ||
          _notice.current != null ||
          _engine?.phase == PracticePhase.countdown ||
          _engine?.phase == PracticePhase.resting) {
        return;
      }
      _remoteHintDue = false;
      _toast(remoteFirstHint);
      _remoteHintShown = (_notice.current, _clock.elapsed);
    });
  }

  SegmentUndo _segmentNow(PracticeEngine engine, {bool withConfig = false}) =>
      SegmentUndo(
        a: engine.a,
        b: engine.b,
        loopEnabled: engine.loopEnabled,
        config: withConfig ? engine.config : null,
      );

  /// 做完 [action] 说一句 [message]；原来的 A、B 没了就带上“撤销”。
  ///
  /// 能撤销的只有提示条上这个按钮，记录跟着它走：到时间、被别的提示换掉，就都没了。
  /// [always]：上一次的还能撤销时也要说，按钮跟着换到这一句上。
  void _toastUndoable(
    PracticeEngine engine,
    UndoableAction action,
    SegmentUndo before,
    String? message, {
    bool always = false,
  }) {
    final a = engine.a;
    final b = engine.b;
    final key = _videoKey;
    if (key != null &&
        needsUndo(action, before.a, before.b, newA: a, newB: b)) {
      final slot = UndoSlot()..put(key, before);
      _toast(
        message ??
            'A、B 改成了 ${formatTime(a ?? Duration.zero)}～'
                '${formatTime(b ?? engine.player.duration)}',
        actionLabel: _kUndo,
        onAction: () => _undoSegment(slot),
      );
    } else if (message != null) {
      if (!_undoShown) {
        _sayRange(message);
      } else if (always) {
        _toastKeepUndo(message);
      }
      // 上一次的还能撤销时，别的话不说：顶掉那个按钮，原来的 A、B 就找不回来了。
    }
  }

  /// 说一句。提示条上还有“撤销”时，按钮跟着换到这一句上，撤销的还是原来那次。
  void _toastKeepUndo(String message) {
    final undo = _undoShown ? _notice.current : null;
    _toast(message, actionLabel: undo?.actionLabel, onAction: undo?.onAction);
  }

  /// 提示条上有“撤销”。
  bool get _undoShown => _notice.current?.actionLabel == _kUndo;

  /// 说一句现在练的是哪一段。接着要倒计时的，写在倒计时的大数字上面，不另弹提示（2.3）。
  void _sayRange(String label) {
    if (_asked?.waiting == true) {
      _notice.hide();
      _countNote = label;
    } else {
      _toast(label);
    }
  }

  /// 撤销：A、B 和循环开关变回去（载入段落的还有练习设置），停在 A 点，不自动开练。
  void _undoSegment(UndoSlot slot) {
    final engine = _engine;
    final old = slot.take(_videoKey);
    if (engine == null || old == null) return;
    _mover.reset();
    var last = engine.stop();
    engine.setRange(old.a, old.b);
    engine.setLoopEnabled(old.loopEnabled);
    if (old.config case final config?) last = engine.updateConfig(config);
    if (old.a case final a?) last = engine.seek(a);
    _ask(last, practicing: false, from: old.a);
    setState(() => _parked = true);
  }

  /// 网格从 [old] 换成了现在的：原来在拍子上的 A、B 跟着对过去（2.2 第 7 条）。
  /// 只换 A、B，不重新开练。
  void _realign(PracticeEngine engine, BeatGrid? old) {
    final grid = _beat.grid;
    final a = engine.a;
    final b = engine.b;
    if (old == null || grid == null || old == grid || a == null || b == null) {
      return;
    }
    final r = realignRange(
      a,
      b,
      from: old,
      to: grid,
      duration: engine.player.duration,
      last: _lastRange,
    );
    if (r == null) return;
    // 不是用户在选段：正在自由播放（跟拍、练完接着放）的，不因为这个变成循环练习。
    engine.setRange(r.a, r.b, byUser: false);
    _lastRange = r;
  }

  /// 引擎要说的话。练完了、节拍改了这两句不是点出来的，不顶掉“撤销”。
  /// 分解只有 1 步时没有“下一步”可点，换个说法。
  void _onEngineNotice(PracticeEngine engine, String message) {
    if (_detectShown case (final note, final since, final say)
        when message == kPracticeDoneText &&
            identical(_notice.current, note) &&
            _clock.elapsed - since < const Duration(seconds: 3)) {
      _detectNote = say; // 识别那句刚出来就要被顶掉，人还没看清，等下再说一次（2.5）
    }
    if (message == kPracticeDoneText || message == kGridChangedText) {
      _toastKeepUndo(message);
    } else {
      _toast(
        engine.waitingNextStep && !_multiStep(engine)
            ? '练了 ${PracticeEngine.manualDrillRepeat} 遍，按播放再练'
            : message,
      );
    }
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
    if (_loading || _importing) return;
    setState(() => _importing = true);
    _holdStopHint = true;
    try {
      _engine?.stop();
      final picked = await ImagePicker().pickVideo(source: ImageSource.gallery);
      if (picked == null) return;
      final path = await VideoLibrary.importPicked(
        picked.path,
        name: picked.name,
      );
      if (!mounted) return;
      setState(() => _importing = false);
      await _open(path);
    } catch (e) {
      _toast('无法打开相册：$e');
    } finally {
      _holdStopHint = false;
      if (mounted && _importing) setState(() => _importing = false);
      _maybeStopHint();
    }
  }

  bool _biliOpen = false;

  /// 下载页开着时又分享进来的文字，交给下载页换成新链接（BUG-05 1.1：原来直接丢掉）。
  final ValueNotifier<String?> _laterShare = ValueNotifier(null);

  /// 打开 B 站下载页；[sharedText] 是从别的 App 分享过来的文字。
  Future<void> _openBili([String? sharedText]) async {
    if (_biliOpen) {
      if (sharedText != null) _laterShare.value = sharedText;
      return;
    }
    _biliOpen = true;
    _laterShare.value = null;
    String? path;
    try {
      _engine?.stop();
      path = await Navigator.of(context).push<String>(
        MaterialPageRoute(
          builder: (_) =>
              BiliDownloadPage(initialText: sharedText, shares: _laterShare),
        ),
      );
      if (path != null && mounted) await _open(path);
    } finally {
      _biliOpen = false;
    }
    // 下载页正在问"换成新链接吗"时下载完成、页面关掉了：那个分享还没用，再打开一次。
    final later = _laterShare.value;
    if (later != null && mounted) {
      _laterShare.value = null;
      await _openBili(later);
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
      engine.onNotice = (message) => _onEngineNotice(engine, message);
      engine.preRoll = _preRoll;
      engine.countdownLead = () => _countdownLead(engine);
      // 这一遍开头的"一"还没响时不排下一次跳回（OPT-08 2.1）。
      engine.firstBeatPending = _metro.primePendingFor;
      // 起播延迟补偿（OPT-05）：按当前输出方式的估计值补偿，每次起播量一次记下来。
      // 跳回延迟按"视频 + A 点"记（BUG-03 2.2）。
      _latency.video = key;
      // 估计值按要跳去的那一段取（分解练习换步时是下一步），实测记进刚跳到的这一段。
      engine.startLatency = (k) =>
          _latency.estimate(k, a: engine.nextStartPoint);
      engine.latencySettled = (k) =>
          _latency.settled(k, a: engine.nextStartPoint);
      engine.onStartLatency = (k, d) =>
          _latency.record(
            k,
            d,
            a: engine.measuredStart,
            speed: engine.currentSpeed,
          );
      // 停着跳到一段起点用了多久，当这一段第一次跳回的估计（BUG-08 2.4）。
      engine.onSeekProbe = (d, a) =>
          _latency.recordProbe(d, a: a, speed: engine.currentSpeed);
      engine.needSeekProbe = _latency.needsSeekProbe;
      if (saved != null) {
        await engine.restore(
          a: saved.a,
          b: saved.b,
          config: saved.config,
          loopEnabled: saved.loopEnabled,
          bpm: saved.beatGrid?.bpm ?? saved.bpm,
          grid: saved.beatGrid,
        );
      } else if (engine.config.speed != 1) {
        // 新视频用的默认速度不是 1×：打开时就让它生效，第一次开始不用再跳（BUG-07 2.6）。
        await engine.setSpeed(engine.config.speed);
      }
      engine.addListener(_onEngineChanged);
      _metro.reset();
      // 上一个视频的 A、B 不能撤销到这个视频上（FEAT-07 2.3）。
      _detectNote = null;
      _detectShown = null;
      if (_undoShown) _notice.hide();
      _mover.reset();
      _lastRange = null;
      _parked = false;
      _stopHintDue = false; // 带着新视频回来的不说停在第几遍（OPT-11 2.1 第 7 条）
      _settingsGrid = null;
      setState(() {
        _tapAlong = false;
        _controller = controller;
        _engine = engine;
        // 先换成新视频、丢掉上一个视频挂起的识别结果，再加载网格：下面这句会通知引擎，
        // 引擎状态一变就会检查挂起的结果（OPT-06 U2）。
        _videoKey = key;
        _videoPath = path;
        _pendingDetect.clear();
        _beat.load(
          saved?.beatGrid,
          legacy: saved?.beatGridLegacy ?? false,
          detected: saved?.beatDetected,
          autoConfidence: saved?.beatAuto,
          reviewPrompted: saved?.beatReviewPrompted ?? false,
          detectErrors: saved?.beatDetectErrors ?? 0,
        );
        _segments = segments;
        _framing = saved?.framing;
        _zoomStale = true;
        _mirrored = saved?.mirrored ?? !preMirrored;
        _savedSnapshot = _snapshot();
      });
      _revealIfStopped();
      _remote.sync();
      _applyMusicVolume();
      // FEAT-04：没有网格、也没识别过的视频，后台自动识别一次。
      // 修订 V6：旧版本只存了 BPM 的网格（起拍点不可信）也识别，识别出来先问再替换。
      if ((_beat.grid == null || _beat.legacy) && _beat.detected == null) {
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
      TestLog.instance.add(TestLog.error, '视频打不开：$e');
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
    if (_jumps > 0) return; // 正在跳到别处，见 [_jump]
    // 已经知道什么时候从哪里开始播（倒计时、休息结束、快到 B 点要跳回）：提前安排第一拍（OPT-03 3.1）。
    final beatLead = _beatLeadMs;
    _maybeWarnShortLoop(engine, beatLead);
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
        soundLeadMs: beatLead,
        until: engine.loopB, // 跟着第一拍提前排的几拍不越过 B 点（OPT-08）
      );
    } else {
      _metro.dropUnstarted(engine.startSerial);
    }
    _metro.onFrame(
      grid: _beat.grid,
      settings: _beat.settings,
      position: engine.beatPosition,
      notBefore: engine.beatFloor,
      startSerial: engine.startSerial,
      speed: engine.currentSpeed,
      playing: engine.phase == PracticePhase.playing && engine.positionSettled,
      // 跳转后还没确认走起来：已排好的那一声照常响（OPT-07 3.1）。
      holding: engine.phase == PracticePhase.playing && !engine.positionSettled,
      wall: wall,
      soundLeadMs: beatLead,
      cutAt: engine.cutAt, // 要跳回时 B 点那一拍不念（OPT-03 3.3）
      cutLead: engine.jumpLead, // 跳转命令提前这么久发，B 点前的拍子先排好（OPT-07 3.1）
    );
  }

  /// 点播放时：节拍器在响的话，视频稍等一下再开始，让第一拍的字先念起来，
  /// 听起来正好落在拍子上（OPT-03 3.1）。视频在"发命令 + 起播延迟"时才真正走起来（OPT-05），
  /// 第一拍按那个时刻排；起播延迟够长时就不用再等。
  Duration _preRoll(Duration from, double speed, int serial, Duration latency) {
    if (!_beat.active) return Duration.zero;
    if (_asks > 1) return Duration.zero; // 又点了别的，这一次马上作废：不等，也不念
    final leadMs = _beatLeadMs;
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
    if (_practicing) _parked = false;
    _revealIfStopped();
    if (engine.phase != PracticePhase.countdown && _asked?.waiting != true) {
      _countNote = null;
    }
    // 换了状态（开始倒计时、休息、播放、停下）时顺便看一下声音从哪里出（OPT-05 E3）。
    if (engine.phase != _lastPhase) {
      final prev = _lastPhase;
      _lastPhase = engine.phase;
      _latency.refreshOutput();
      // 停下来了、进度留着、不是从头开始的：说一句停在第几遍（OPT-11 2.1 第 7 条）。自己点的暂停
      // 是 paused，不说；练完、等"下一步"、节拍变了从头开始的不算（[resumesProgress]、遍数）。
      if (engine.phase == PracticePhase.idle &&
          prev != null &&
          prev != PracticePhase.finished) {
        _stopHintDue =
            engine.resumesProgress &&
            (engine.loopIndex >= 2 || engine.drillStepIndex >= 1);
      }
      // 开始倒计时，不管是怎么进来的，都收起没有按钮的提示：小屏、横屏上它会压在大数字上
      // （BUG-06 2.3）。点播放键点出来的说明留着。
      if (engine.phase == PracticePhase.countdown) {
        if (_notice.current != _startNote) _notice.hidePlain();
        _startNote = null;
      }
      // 倒计时、休息完进入播放时从头计时，离开播放时取消（BUG-06 2.5）。
      if (_fullscreen) _scheduleHide();
      // OPT-06 TC-09、M2：正在识别时开始 / 停止播放，解码那边同时解的段数跟着减少 / 增加。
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
    _maybeRemoteHint();
    _syncStopHint(engine);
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
      final line = g == null
          ? 'DanceCoach grid: none'
          : 'DanceCoach grid: bpm=${g.bpm} downbeatMs='
                '${(g.downbeat.inMicroseconds / 1000).toStringAsFixed(1)} '
                'perBar=${g.beatsPerBar} auto=${_beat.autoConfidence ?? 'manual'}';
      debugPrint(line);
      // 上一行也是手动调的网格就盖掉它（点 20 下不会把识别结果挤出去）。
      bool manual(String l) =>
          l.contains('DanceCoach grid') && l.contains('auto=manual');
      // 只盖同一个视频的（上一个视频的手动节拍那一行要留着，产品经理验收 e22667f）。
      final sameVideo =
          _manualGridVideo != null && _manualGridVideo == _videoKey;
      if (manual(line)) {
        TestLog.instance.addOrReplace(
          TestLog.detect,
          line,
          replaces: (l) => sameVideo && manual(l),
        );
        _manualGridVideo = _videoKey;
      } else {
        TestLog.instance.add(TestLog.detect, line);
        _manualGridVideo = null;
      }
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
        '节拍是自动识别的，建议核对：报数快慢差一倍或"一"不对，都去设置里改',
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

  /// 识别完了但正在练，先存着（修订 V4）。换视频时清空，用之前核对是不是这个视频的（OPT-06 U2）。
  final _pendingDetect = PendingDetectSlot();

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
    _pendingDetect.clear();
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
      TestLog.instance.add(TestLog.error, '识别节拍失败：$e');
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
      _sayDetect(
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
      _pendingDetect.hold(
        PendingDetect(
          videoKey: key,
          outcome: outcome,
          grid: grid,
          oneUnsure: oneUnsure,
          manual: manual,
          loop: _engine?.loopIndex ?? 0,
        ),
      );
      _beat.setDetectPending(true);
      return;
    }
    await _applyDetect(
      key,
      outcome,
      grid,
      oneUnsure: oneUnsure,
      manual: manual,
    );
  }

  static Duration _maxDuration(Duration a, Duration b) => a > b ? a : b;

  void _cancelDetect() {
    if (!_beat.detecting) return;
    BeatDetectService.cancel();
  }

  /// 正在练时挂起的识别结果：这一遍结束（换到下一遍）或停下、暂停时再用。
  void _checkPendingDetect() {
    final engine = _engine;
    if (engine == null) return;
    final p = _pendingDetect.take(
      videoKey: _videoKey,
      practicing: _practicing,
      loop: engine.loopIndex,
    );
    if (p == null) return;
    _applyDetect(
      p.videoKey,
      p.outcome,
      p.grid,
      oneUnsure: p.oneUnsure,
      manual: p.manual,
    );
  }

  /// 说识别节拍的结果，参数同 [_toast]。提示条上有“撤销”时不顶掉它，等它没了再说。
  /// “这段练完了”也一样：练着时识别完的，停下来才用，会和这句同时出来（BUG-06 2.5）。
  /// 反过来，这句先出来的，见 [_onEngineNotice]。
  void _sayDetect(
    String message, {
    String? actionLabel,
    VoidCallback? onAction,
    bool long = false,
  }) {
    void say() {
      _toast(message, actionLabel: actionLabel, onAction: onAction, long: long);
      _detectShown = (_notice.current, _clock.elapsed, say);
    }

    final wait = _undoShown || _notice.current?.message == kPracticeDoneText;
    _detectNote = wait ? say : null;
    if (_detectNote == null) say();
  }

  /// 识别完了还没说的那句，见 [_sayDetect]。换了视频就不说了。
  VoidCallback? _detectNote;

  /// 最近说出来的识别结果：提示、什么时候说的、怎么再说一次。
  (Notice?, Duration, VoidCallback)? _detectShown;

  void _maybeDetectNote() {
    if (_detectNote == null || _notice.current != null) return;
    // 收起一条提示后往往马上接着出下一条，等手头的事做完再看。
    scheduleMicrotask(() {
      if (!mounted || _notice.current != null) return;
      _detectNote?.call();
      _detectNote = null;
    });
  }

  /// 应用视频 [key] 的识别结果。
  Future<void> _applyDetect(
    String key,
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
      _sayDetect(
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
      // 练习页被盖着（例如在录制页上）：等回到练习页再问，不弹在别的页面上面（OPT-10 第三批
      // 验收：弹在录制页上、没去点它，录到 B 点以后返回会卡在"正在保存录像…"）。
      if (!_onTop) {
        // 面板上不能一直写"正在识别…"（开着练习设置时，"取消"也没反应）。
        _beat.setDetecting(false);
        _askWhenOnTop = () {
          if (mounted && key == _videoKey) {
            _applyDetect(
              key,
              outcome,
              grid,
              oneUnsure: oneUnsure,
              manual: manual,
            );
          }
        };
        return;
      }
      // 修订 V6：旧版本只存了 BPM 的网格，识别出来先问再替换。
      // 对话框开着时可能换了视频，再画的时候 _beat 已经是新视频的了，先把旧的速度取出来。
      final oldBpm = _beat.grid!.bpm.toStringAsFixed(1);
      final ok = await showDialog<bool>(
        context: context,
        // OPT-06：可能在播放时弹出，不要淡入淡出（模拟器上这段过渡有 100～180ms 的帧）。
        animationStyle: AnimationStyle.noAnimation,
        builder: (context) => AlertDialog(
          title: const Text('已重新识别节拍'),
          content: Text(
            '识别出 $bpm BPM（原来是 $oldBpm BPM，'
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
      // 对话框开着时换了视频（例如从别的应用分享进来）：这个结果不是新视频的（OPT-06 U2）。
      if (!mounted || key != _videoKey) return;
      if (ok != true) {
        _beat.setDetected(outcome);
        await _flushSave();
        return;
      }
    }
    final drilling = _engine?.drilling ?? false;
    final oldGrid = _settingsGrid ?? _beat.grid;
    _beat.setDetected(outcome, grid: grid, oneUnsure: oneUnsure);
    if (_engine case final engine?) _realign(engine, oldGrid);
    if (_settingsGrid != null) _settingsGrid = grid;
    await _flushSave();
    // OPT-09 K2：可信度高但"1"没把握，按"建议核对"提示。
    final review = outcome != 'high' || oneUnsure;
    if (drilling) {
      // OPT-06 G2：分解练习回到第一步（引擎的"节拍改了"那句被这句换掉）。
      _sayDetect(
        '已自动识别节拍，从头开始',
        actionLabel: review ? '核对' : '调整',
        onAction: _showSettings,
        long: true,
      );
    } else if (!review) {
      _sayDetect(
        '已自动识别节拍：$bpm BPM。"1"不对的话点这里调整',
        actionLabel: '调整',
        onAction: _showSettings,
        long: true,
      );
    } else if (outcome == 'high') {
      _sayDetect(
        '节拍已识别（$bpm BPM），"1"可能不对，播放时听一下',
        actionLabel: '核对',
        onAction: _showSettings,
        long: true,
      );
    } else {
      _sayDetect(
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
    _setTapAlong(true);
  }

  void _setTapAlong(bool open) {
    setState(() => _tapAlong = open);
    _remote.sync();
  }

  void _finishTapAlong(BeatGrid grid) {
    final old = _beat.grid;
    _beat.setGrid(grid);
    if (_engine case final engine?) _realign(engine, old);
    _setTapAlong(false);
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
    // 弹框期间可能换了视频（分享进来、相册导入完成）：按记下的 key 重新读那个视频的段落再追加，
    // 不用现在的 _segments，那可能已经是新视频的（BUG-05 1.2）。
    final saved = await Store.loadSegments(key);
    if (!mounted) return;
    final segment = Segment(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      name: name.trim().isEmpty ? '段落 ${saved.length + 1}' : name.trim(),
      a: engine.effectiveA,
      b: engine.b ?? engine.player.duration,
      config: engine.config,
    );
    final next = [...saved, segment];
    await Store.saveSegments(key, next);
    if (!mounted) return;
    // 界面上的列表只在还是这个视频时更新。
    if (_videoKey == key) setState(() => _segments = next);
    _toast('已保存“${segment.name}”');
  }

  Future<void> _deleteSegment(Segment s) async {
    final key = _videoKey;
    if (key == null) return;
    setState(() => _segments = _segments.where((x) => x.id != s.id).toList());
    await Store.saveSegments(key, _segments);
  }

  void _loadSegment(PracticeEngine engine, Segment s) {
    final before = _segmentNow(engine, withConfig: true);
    _mover.reset();
    // 之前在自由播放的话，载入以后要重新算循环练习：退、进、“练这个八拍”看的是这个（FEAT-07）。
    engine.loadSegment(s).then((_) {
      if (mounted && _engine == engine) engine.setLoopEnabled(true);
    });
    _toastUndoable(
      engine,
      UndoableAction.loadSegment,
      before,
      '已载入“${s.name}”',
    );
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
                            Navigator.pop(context);
                            _loadSegment(engine, s);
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

  /// 复制测试记录时的现场情况（OPT-13 2.2）：声音从哪里出、提前量，现在的视频。不写视频名字、
  /// 路径、段落名字、蓝牙设备的名字。
  Map<String, String> _testInfo() {
    final s = _beat.settings;
    final output = _latency.output;
    final kind = AudioOutput.kindOf(output);
    final engineName = _click.engine;
    final how = switch (engineName) {
      'track' => '兼容',
      null => '没载入',
      _ => '标准',
    };
    final sound = StringBuffer(
      '输出 $kind，提前量 ${_latency.leadFor(s, engineName)}ms'
      '（${s.hasLeadFor(engineName, output) ? (kind == AudioOutput.speaker ? '外放的值' : '校准过') : '默认'}），'
      '发声方式 $how，节拍器${s.enabled ? '开' : '关'}',
    );
    if (_latency.bluetoothDefaultMs case final b?) {
      sound.write('，系统报的蓝牙延迟 ${b}ms');
    }
    final engine = _engine;
    final v = _controller?.value;
    final g = _beat.grid;
    final video = v == null || engine == null
        ? '没有打开视频'
        : '${v.size.width.round()}×${v.size.height.round()}，'
              '时长 ${formatTime(v.duration)}，'
              '${g == null ? '没有节拍' : 'BPM ${g.bpm.toStringAsFixed(2)}（${_beat.autoConfidence ?? '手动'}）'}，'
              'A ${engine.a == null ? '-' : formatTime(engine.a!)}、'
              'B ${engine.b == null ? '-' : formatTime(engine.b!)}，'
              '速度 ${engine.currentSpeed}×';
    return {'声音': sound.toString(), '现在的视频': video};
  }

  /// 打开练习设置。[toTrainer]：直接停在“渐进加速”那一组（BUG-06 2.7）。
  Future<void> _showSettings({bool toTrainer = false}) async {
    final engine = _engine;
    if (engine == null) return;
    _settingsGrid = _beat.grid;
    await showModalBottomSheet<void>(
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
            remote: _remote,
            toTrainer: toTrainer,
            onStartTapAlong: () {
              Navigator.pop(context);
              _startTapAlong();
            },
            onAutoDetect: () => _autoDetect(manual: true),
            onCancelDetect: _cancelDetect,
            testInfo: _testInfo,
          ),
        ),
      ),
    );
    // 在设置里一点一点调网格时 A、B 不跟着跳，关掉以后才对一次（FEAT-07 2.2）。
    final old = _settingsGrid;
    _settingsGrid = null;
    if (mounted && _engine == engine) _realign(engine, old);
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
    // 太短的先说，不停练习（OPT-10 验收第一批修改的第 1 条）。
    if (engine.effectiveB - engine.effectiveA < const Duration(seconds: 1)) {
      _toast('A 到 B 太短了');
      return;
    }
    // 先停引擎再取 A、B（OPT-10 验收第一批第 10 条：有挂着的识别结果时，停下才会换成新的
    // 网格和 A、B，不然传进去的是新网格、旧 A、B），停完再查一次长度。
    await engine.stop();
    if (!mounted) return;
    final a = engine.effectiveA;
    final b = engine.effectiveB;
    if (b - a < const Duration(seconds: 1)) {
      _toast('A 到 B 太短了');
      return;
    }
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
          // OPT-10：有网格才按拍数；滴答声按这种输出方式的声音提前量提前发，每次点"开始"现取
          // （进来以后才连上、断开蓝牙也对）。滴答声一直走标准方式（SoundPool），取那一份。
          grid: _beat.grid,
          soundLead: () => _latency.leadFor(_beat.settings, 'pool'),
          // 录的时候报数（OPT-10 2.2）：跟练习页的节拍器，用已经载入的这一份声音。
          metronome: _beat.settings,
          click: _click,
        ),
      ),
    );
  }

  // ------------------------------------------------------------ 全屏

  Future<void> _enterFullscreen() async {
    final aspect = _controller?.value.aspectRatio ?? 16 / 9;
    _chromeByRemote = false;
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

  /// 播放中连续 3 秒没有触摸就把控件藏起来；停着、倒计时、休息时不会自动藏。已经藏了的，
  /// 不会因为进入倒计时、休息自己出来，停下来才出来（[_revealIfStopped]，BUG-06 2.5）。
  ///
  /// 进入播放、手指离开屏幕、控件点出来时都从头计时。遥控器不碰屏幕，会正好在到时间前按下
  /// 暂停：引擎还没停下来，也不能藏。
  void _scheduleHide() {
    _hideTimer?.cancel();
    if (_engine?.phase != PracticePhase.playing || _fingers.isNotEmpty) return;
    _hideTimer = Timer(const Duration(seconds: 3), () {
      final engine = _engine;
      if (!mounted || !_fullscreen || !_chromeVisible || engine == null) return;
      if (!_willPractice || _willWait(engine)) return;
      setState(() => _chromeVisible = false);
    });
  }

  /// 全屏时停着，控件就要在，不管是怎么停下的（FEAT-06 2.2）：看得到停了，也点得到
  /// 播放、重来、下一步。只在这里判断，会停下的地方不用各自放一次。
  ///
  /// 重来、换段、换步、跳回 A 中途也会停一下，但接着就练，不算停下：引擎自己做的不会在
  /// 半路通知，用户点的看 [_willPractice]。
  void _revealIfStopped() {
    final engine = _engine;
    if (!mounted || !_fullscreen || engine == null) return;
    if (_practicing || _willPractice) return;
    // 只有遥控器按暂停带出来的，再按从头再来才收回去（见 [_onRemote]）。
    if (!_chromeVisible ||
        engine.phase == PracticePhase.finished ||
        engine.waitingNextStep) {
      _chromeByRemote = false;
    }
    if (!_chromeVisible) setState(() => _chromeVisible = true);
  }

  void _onFullscreenTouch(PointerEvent e) {
    if (e is PointerDownEvent) {
      _chromeByRemote = false;
      _fingers.add(e.pointer);
      if (_fingers.length > 1) _pinched = true;
    } else {
      _fingers.remove(e.pointer);
      // 都抬起了，等这一下的手势判完再清：当场清掉，两根手指轻点又会算成点画面。
      // 不清的话，读屏、语音控制点画面没有反应：它们的点击不带手指按下的事件。
      if (_fingers.isEmpty) {
        scheduleMicrotask(() {
          if (_fingers.isEmpty) _pinched = false;
        });
      }
    }
    if (_fullscreen) _scheduleHide();
  }

  /// 点全屏画面：和点播放键一样，控件也出来（FEAT-06 2.2）。
  /// 什么时候藏由 [_scheduleHide] 管：停着、倒计时、休息时不会自动藏，播放 3 秒后藏。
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
    final (IconData playIcon, String playTip) = _playIcon(engine.phase);
    final speed = engine.currentSpeed;
    final trainer = engine.config.trainerEnabled;
    final duration = engine.player.duration;
    final screen = MediaQuery.sizeOf(context);
    final insets = MediaQuery.paddingOf(context);
    final room = screen.width - insets.horizontal;
    // 底栏一行放不下时分两行（BUG-06 2.4）。
    final narrow = room < 600;
    // 一行也不宽裕（小手机横屏）：按钮收窄一点，给时间留地方。
    final tight = room < 800;
    final overBar = _counting(engine) && screen.width > screen.height;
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
    final loopIndex = _shownLoop(engine);
    final loopLabel = skin.loopLabel(loopIndex, engine.config.repeatCount);
    final grid = _beat.settings.showBeat ? _beat.grid : null;
    BigBoardContent? board() => bigBoardContent(
      phase: engine.phase,
      beat: grid?.shownAt(engine.position.value).number,
      practiceMode: engine.practiceMode,
      loopIndex: loopIndex,
      loopLabel: loopLabel,
      drillProgress: progress,
      speed: speed,
    );
    // 大字板不显示时（关了“画面上显示当前拍”还没开始练、倒计时、休息），第几步写在顶栏。
    final step = board() == null ? progress?.split(' · ').first : null;

    // 不宽裕时图标按钮宽 44（高还是 48），图标大小不变。
    Widget slim(Widget button) =>
        tight ? SizedBox(width: 44, height: 48, child: button) : button;

    Widget eightButton(int direction) {
      final side = sideButton(
        direction: direction,
        phase: engine.phase,
        grid: _beat.grid,
        fullscreen: true,
      );
      return slim(
        IconButton(
          icon: Icon(side.icon),
          tooltip: side.tooltip,
          color: white,
          onPressed: () => _moveEight(direction),
        ),
      );
    }

    // 顶栏的两个按钮：分解练习换步，不分解、A、B 都有时换段（FEAT-07 2.2）。
    final stepping = _multiStep(engine);
    final hasNext = stepping || (engine.a != null && engine.b != null);

    // 渐进加速时点了不改速度，说一声为什么（BUG-06 2.7）：全屏没地方写说明，灰掉又看不懂。
    void explainTrainer() => _toast(
      trainerSummary(engine.config),
      actionLabel: '去设置',
      onAction: () => _showSettings(toTrainer: true),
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
                if (hasNext) ...[
                  SkinOverlayButton(
                    icon: Icons.chevron_left,
                    tooltip: stepping ? '上一步' : '上一段',
                    onPressed: () => _remoteNext(-1),
                  ),
                  const SizedBox(width: 8),
                  SkinOverlayButton(
                    icon: Icons.chevron_right,
                    tooltip: stepping ? '下一步' : '下一段',
                    onPressed: () => _remoteNext(1),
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

    // 退、播放、进、重来、时间。时间放在 Expanded 里，旁边再加按钮时它自己缩小。
    final transport = [
      eightButton(-1),
      IconButton(
        icon: Icon(playIcon),
        tooltip: playTip,
        iconSize: 36,
        color: white,
        onPressed: () => _onPlayPressed(engine),
      ),
      eightButton(1),
      slim(
        IconButton(
          icon: const Icon(Icons.replay),
          tooltip: engine.practiceMode ? '从 A 点重来' : '从头播放',
          color: white,
          onPressed: () => _restart(engine),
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
              highlight: _drillShown(engine) ? engine.drillRange : null,
              onSeek: (t) => _seek(engine, t),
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
            _videoSurface(
              engine,
              controller,
              onTap: () => _onFullscreenTap(engine),
            ),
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
            // 横屏上倒计时、休息时盖住顶栏，再往下就压到大数字了（FEAT-07 2.3）。
            NoticeBar(
              controller: _notice,
              top: insets.top + (_chromeVisible && !overBar ? 72 : 12),
              bottom:
                  insets.bottom + (!_chromeVisible ? 12 : (narrow ? 158 : 110)),
              compact: overBar,
            ),
            Positioned.fill(child: RemoteFlash(controller: _flash)),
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

  (IconData, String) _playIcon(PracticePhase phase) => switch (phase) {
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
        // 全屏是黑底：底部三个键（划出来的时候）用浅色（OPT-14 2.3）。
        child: AnnotatedRegion<SystemUiOverlayStyle>(
          value: darkNavBarStyle,
          child: Scaffold(
            backgroundColor: Colors.black,
            body: ListenableBuilder(
              listenable: Listenable.merge([engine, _beat]),
              builder: (context, _) => _fullscreenView(engine, controller),
            ),
          ),
        ),
      );
    }
    return Scaffold(
      body: SkinBackdrop(
        child: SafeArea(
          child: ListenableBuilder(
            listenable: Listenable.merge([engine, _beat]),
            builder: (context, _) => LayoutBuilder(
              builder: (context, box) {
                final portrait = box.maxWidth <= box.maxHeight;
                final (:dense, :limit) = _fitControls(
                  box.maxHeight,
                  portrait: portrait,
                );
                final video = _videoArea(
                  engine,
                  controller,
                  dense: portrait && dense,
                );
                final controls = _tapAlong
                    ? SingleChildScrollView(
                        child: TapAlongPanel(
                          engine: engine,
                          beatsPerBar: _beat.grid?.beatsPerBar ?? 8,
                          onDone: _finishTapAlong,
                          onCancel: () => _setTapAlong(false),
                        ),
                      )
                    : _controls(engine, dense: dense);
                if (!portrait) {
                  return Row(
                    children: [
                      Expanded(child: video),
                      SizedBox(width: 380, child: controls),
                    ],
                  );
                }
                return Column(
                  children: [
                    Expanded(child: video),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: limit),
                      child: controls,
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
              else if (_importing)
                const Column(
                  children: [
                    CircularProgressIndicator(),
                    SizedBox(height: 10),
                    Text('正在导入…'),
                  ],
                )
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
              // 打不开视频、第一次下载就失败时，"练习设置"够不着：首页最下面也放版本号和
              // "复制测试记录"（OPT-13，产品经理验收 259ea48）。
              const SizedBox(height: 32),
              TestRecordRow(testInfo: _testInfo),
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

  Widget _videoArea(
    PracticeEngine engine,
    VideoPlayerController controller, {
    required bool dense,
  }) {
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
          _videoSurface(
            engine,
            controller,
            onTap: () => _onPlayPressed(engine),
          ),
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
          if (_importing && !_loading) const _ImportingHint(),
          // 上面让开一排按钮和拍号，下面让开右下角那排按钮。矮屏上画面只剩两百多高，
          // 都让开就放不下了：长的提示可以伸到那排按钮上，点上去还是点按钮。
          // 倒计时、休息时挪到最上面，盖住那排按钮，给大数字让地方（FEAT-07 2.3）。
          NoticeBar(
            controller: _notice,
            top: _counting(engine)
                ? 8
                : (_beatBadge(engine) == null ? 60 : 60 + _kBadgeHeight + 4),
            bottom: dense ? 12 : 60,
            compact: _counting(engine),
          ),
          Positioned.fill(child: RemoteFlash(controller: _flash)),
        ],
      ),
    );
  }

  /// 视频画面：可双指缩放，带镜像。
  Widget _videoSurface(
    PracticeEngine engine,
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
          // 读屏念出点一下会怎样，和播放键同一套字（FEAT-06 2.2）。
          child: Semantics(
            container: true,
            label: _playIcon(engine.phase).$2,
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
          ),
        );
      },
    );
  }

  /// 倒计时、休息的大数字。
  List<Widget> _phaseOverlays(PracticeEngine engine, Skin skin) => [
    if (engine.phase == PracticePhase.countdown && !engine.countdownWaiting)
      _bigNumber(
        // 按拍倒计时显示念的数（五六七八），和报数、左上角拍号一致（FEAT-03 2.4）。
        '${engine.countdownNumber ?? engine.countdownRemaining}',
        _countNote ?? skin.countdownCaption,
      ),
    if (engine.phase == PracticePhase.resting)
      _bigNumber('${engine.restRemaining}', skin.restCaption),
  ];

  /// 提示条在的时候，大数字让到它下面（FEAT-07 2.3）。
  Widget _bigNumber(String number, String caption) =>
      ValueListenableBuilder<double>(
        valueListenable: _notice.extent,
        builder: (context, extent, _) => CountdownOverlay(
          number: number,
          caption: caption,
          clearTop: extent == 0 ? 0 : extent + 4,
        ),
      );

  /// 在倒计时或休息，画面中间是大数字。
  bool _counting(PracticeEngine engine) =>
      engine.phase == PracticePhase.countdown ||
      engine.phase == PracticePhase.resting;

  String? _loopLabel(PracticeEngine engine, Skin skin) {
    if (_drillProgress(engine, short: true) case final p?) return p;
    final loop = _shownLoop(engine);
    if (!engine.practiceMode || loop == 0) return null;
    return skin.loopLabel(loop, engine.config.repeatCount);
  }

  /// 控制区要不要收紧（[_controls] 的 dense）、最高多少。[room] 是状态栏和导航条中间这么高。
  ///
  /// 按量出来的高度算放不放得下，不看屏幕有多高：字体放大、换皮肤、开渐进加速，控制区都会变高。
  ({bool dense, double limit}) _fitControls(
    double room, {
    required bool portrait,
  }) {
    final full =
        _rowsHeight +
        _rowSpace(dense: false) +
        SkinPlayButton.fullSize(SkinScope.of(context)) +
        _kControlsBottom;
    // 横屏在画面旁边，整个高度都能用。
    if (!portrait) return (dense: full > room, limit: room);
    // 平常半屏多一点；画面够大时可以再高一点。
    final usual = MediaQuery.sizeOf(context).height * 0.52;
    final roomy = math.max(usual, room - _kGoodVideoHeight);
    if (full <= roomy) return (dense: false, limit: roomy);
    return (dense: true, limit: math.max(usual, room - _kMinVideoHeight));
  }

  /// [_controlRows] 里的留白一共多高：最上面、三处 gap、两处 rowTop。
  double _rowSpace({required bool dense}) =>
      dense ? 4 + 3 * 2 : 6 + 3 * 6 + 2 * 4;

  /// 播放键这一行固定在最下面，任何屏幕上都不用先滚动；上面几行放不下时自己滚动（FEAT-07 AC-9）。
  /// [dense]：放不下时把行距和播放键收小，按钮的点击范围不变。
  Widget _controls(PracticeEngine engine, {required bool dense}) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Flexible(
        child: SingleChildScrollView(
          child: ReportHeight(
            onHeight: (h) {
              final rows = h - _rowSpace(dense: dense);
              if (!mounted || (rows - _rowsHeight).abs() < 0.5) return;
              setState(() => _rowsHeight = rows);
            },
            child: _controlRows(engine, dense: dense),
          ),
        ),
      ),
      Padding(
        padding: EdgeInsets.fromLTRB(12, 0, 12, dense ? 4 : _kControlsBottom),
        child: _transportRow(engine, dense: dense),
      ),
    ],
  );

  Widget _controlRows(PracticeEngine engine, {required bool dense}) {
    final theme = Theme.of(context);
    final duration = engine.player.duration;
    final gap = SizedBox(height: dense ? 2 : 6);
    final rowTop = dense ? 0.0 : 4.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(12, dense ? 4 : 6, 12, 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TimelineBar(
            duration: duration,
            position: engine.position,
            a: engine.a,
            b: engine.b,
            grid: _beat.grid,
            highlight: _drillShown(engine) ? engine.drillRange : null,
            onSeek: (t) => _seek(engine, t),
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
          gap,
          _abRow(engine),
          // 微调行一直占位（没有 A/B 时置灰），避免设点后控件整体移位、点错位置。
          _nudgeRow(engine, top: rowTop),
          gap,
          _speedRow(engine),
          // 这一行一直占位：分解练习的进度，或者换段的按钮（FEAT-07 2.2）。
          if (_multiStep(engine))
            _drillRow(engine, top: rowTop)
          else
            SegmentNavRow(
              nav: segmentNav(
                a: engine.a,
                b: engine.b,
                grid: _beat.grid,
                duration: duration,
                last: _lastRange,
              ),
              onShift: _shiftSegment,
              onPracticeHere: _practiceThisEight,
              topPadding: rowTop,
            ),
          gap,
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
                  final before = _segmentNow(engine);
                  engine.stop();
                  engine.clearAB();
                  _toastUndoable(
                    engine,
                    UndoableAction.clear,
                    before,
                    '已清除 A、B',
                  );
                },
        ),
      ],
    );
  }

  Widget _nudgeRow(PracticeEngine engine, {required double top}) {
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
      // 微调不算换段，"±1 个八拍"也不算，遍数不变（OPT-11 2.1 第 4 条）。
      if (target == _NudgeTarget.a) {
        engine.nudgeA(next(point) - point);
      } else {
        engine.nudgeB(next(point) - point);
      }
      // 不在播放时跳到新的点，方便看清那一帧。页面自己跳的，不算用户拖（2.1 ②）。
      if (engine.phase != PracticePhase.playing) {
        final moved = target == _NudgeTarget.a ? engine.a : engine.b;
        if (moved != null) {
          _mover.reset();
          engine.seek(moved, byUser: false);
        }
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
          // 窄屏、大字体放不下时缩小，不能截断：−0.5 和 −0.1 会看不出来（BUG-06 2.11）。
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(label, maxLines: 1, softWrap: false),
          ),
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
      padding: EdgeInsets.only(top: top),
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
  Widget _drillRow(PracticeEngine engine, {required double top}) {
    final theme = Theme.of(context);
    final plan = engine.drillPlan;
    final i = engine.drillStepIndex;
    return Padding(
      padding: EdgeInsets.only(top: top),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.chevron_left),
            tooltip: '上一步',
            onPressed: i > 0 ? () => _jumpStep(engine, -1) : null,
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
                ? () => _jumpStep(engine, 1)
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
          // 字体放大时缩小，不把“×”折到下一行（BUG-06 2.11）。
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              formatSpeed(speed),
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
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
              onPressed: () => _showSettings(toTrainer: true),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                alignment: Alignment.centerLeft,
                textStyle: theme.textTheme.labelMedium,
              ),
              child: Text(trainerSummary(engine.config)),
            ),
          )
        else
          // 四个档位平分剩下的宽度，都看得见、点得到，不用滑（OPT-14 2.4：原来大多数手机上
          // "1.0"在屏幕外面）。选中的用底色区分，不画勾，选哪个别的都不挪；放不下时字缩小。
          Expanded(
            child: Row(
              children: [
                for (final (preset, label) in const [
                  (0.5, '0.5'),
                  (0.75, '0.75'),
                  (0.9, '0.9'),
                  (1.0, '1.0'),
                ])
                  Expanded(
                    child: _speedPreset(
                      engine,
                      label,
                      preset,
                      selected: (speed - preset).abs() < 0.001,
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  /// 一个速度档位：能点的高度 48（和原来的 ChoiceChip 一样），看得见的一块 36 高。
  Widget _speedPreset(
    PracticeEngine engine,
    String label,
    double preset, {
    required bool selected,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Semantics(
      key: ValueKey('speed-$label'),
      button: true,
      selected: selected,
      label: '$label倍速',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.only(left: 4),
        child: InkWell(
          onTap: () => engine.setSpeed(preset),
          borderRadius: BorderRadius.circular(10),
          child: SizedBox(
            height: 48,
            child: Center(
              child: Container(
                height: 36,
                width: double.infinity,
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                decoration: BoxDecoration(
                  color: selected
                      ? scheme.primaryContainer
                      : scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: selected ? scheme.primary : scheme.outlineVariant,
                  ),
                ),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    maxLines: 1,
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                      color: selected
                          ? scheme.onPrimaryContainer
                          : scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _transportRow(PracticeEngine engine, {required bool dense}) {
    final (IconData icon, String tip) = _playIcon(engine.phase);
    // 每个小按钮平分剩下的宽度，窄屏（360dp）上也不会挤出屏幕。
    Widget slot(Widget button) => Expanded(child: Center(child: button));
    // 练着的时候是退、进一个八拍，停着时是逐帧（FEAT-07 2.1）。
    Widget sideSlot(int direction) {
      final side = sideButton(
        direction: direction,
        phase: engine.phase,
        grid: _beat.grid,
        fullscreen: false,
      );
      return slot(
        IconButton(
          icon: Icon(side.icon),
          tooltip: side.tooltip,
          onPressed: () => switch (side.action) {
            SideAction.eight => _moveEight(direction),
            SideAction.frame => _stepFrame(engine, direction),
          },
        ),
      );
    }

    return Row(
      children: [
        slot(
          IconButton(
            icon: const Icon(Icons.bookmarks_outlined),
            tooltip: '段落',
            onPressed: _showSegments,
          ),
        ),
        sideSlot(-1),
        slot(
          IconButton(
            icon: const Icon(Icons.replay),
            tooltip: engine.practiceMode ? '从 A 点重来' : '从头播放',
            iconSize: 30,
            onPressed: () => _restart(engine),
          ),
        ),
        SkinPlayButton(
          icon: icon,
          tooltip: tip,
          onPressed: () => _onPlayPressed(engine),
          compact: dense,
        ),
        sideSlot(1),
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

/// 选相册到导入完成之间的提示（BUG-05 1.2）。不挡别的按钮。
class _ImportingHint extends StatelessWidget {
  const _ImportingHint();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return IgnorePointer(
      child: Center(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.black54,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CircularProgressIndicator(),
                const SizedBox(height: 10),
                Text(
                  '正在导入…',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: Colors.white,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 停下时的提示（OPT-11 2.1 第 7 条）："停在第 7 遍，点播放接着练，点 ⟲ 从头再来"；分解练习写
/// "停在第 3 步第 2 遍"。
String stopHintText(PracticeEngine engine) {
  final where = engine.drilling
      ? '第 ${engine.drillStepIndex + 1} 步第 ${engine.loopIndex} 遍'
      : '第 ${engine.loopIndex} 遍';
  return '停在$where，点播放接着练，点 ⟲ 从头再来';
}
