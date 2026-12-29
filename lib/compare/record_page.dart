import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import '../beat/beat_grid.dart';
import '../beat/metronome.dart';
import '../beat/start_latency.dart';
import '../models.dart';
import '../native_bridge.dart';
import '../practice_engine.dart';
import '../skin/skin.dart';
import '../skin/skin_widgets.dart';
import '../store.dart';
import '../test_log.dart';
import '../tick_sound.dart';
import '../video_port.dart';
import 'compare_page.dart';
import 'record_files.dart';

/// 录制对比：先让摄像头录上，再数拍（和练习页的倒计时一样），原视频从起播点走起来、正好
/// 接上第一拍，同时用前置摄像头录下自己，到 B 点自动停，然后进入对比页（OPT-10）。
/// 数拍、放原视频用的是练习引擎。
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
    this.grid,
    this.soundLead,
    this.metronome,
    this.click,
    this.voice,
  });

  final String videoPath;
  final Duration a;
  final Duration b;
  final double speed;

  /// 原视频是否按镜像显示（跟练习页一致）。
  final bool mirrored;
  final PracticeConfig config;
  final double? bpm;

  /// 练习页的节拍网格（OPT-10 2.1 第 3 条：有网格才按拍数）。
  final BeatGrid? grid;

  /// 练习页当前输出方式的声音提前量（毫秒）：滴答声按它提前发（2.1 第 3 条）。每次点"开始"
  /// 现取（进来以后才连上、断开蓝牙也对，验收第一批第 2 条）。不给时当作 0。
  final int Function()? soundLead;

  /// 练习页的节拍器设置（OPT-10 2.2：拍号、报数还是嗒嗒声、音量、音乐音量、声音提前量都跟它）。
  final MetronomeSettings? metronome;

  /// 练习页已经载入的报数声音（全 App 只有一份，2.2）：录制页不另外载入，离开、重录时只停掉
  /// 还没响的，不释放。
  final ClickSound? click;

  /// 录制页的"报数"开关：点"重录"时保持刚才的选择；不给时和练习页的节拍器一样（2.2）。
  final bool? voice;

  @override
  State<RecordPage> createState() => _RecordPageState();
}

/// [walkIn]：点了"开始"，留给人走到镜头前的时间（OPT-10 2.3）。
/// [opening]：走位完了，摄像头还没录上（先录上再数拍，OPT-10 2.1 第 1 条）。
enum _Stage {
  preparing,
  ready,
  walkIn,
  opening,
  countdown,
  recording,
  finishing,
  failed,
}

/// 录制页自己的起播延迟样本（OPT-10 2.1 第 7 条），全 App 一份，第一次用时从存档读。
StartLatencyModel? _recordLatency;
Future<StartLatencyModel>? _recordLatencyLoading;

Future<StartLatencyModel> _loadRecordLatency() =>
    _recordLatencyLoading ??= Store.loadRecordStartLatency().then(
      (m) => _recordLatency = m,
      onError: (Object _) => _recordLatency = StartLatencyModel(),
    );

/// 测试用：清掉录制页的起播延迟样本（换成 [model]）。
@visibleForTesting
void resetRecordStartLatency([StartLatencyModel? model]) {
  _recordLatency = model ?? StartLatencyModel();
  _recordLatencyLoading = Future.value(_recordLatency!);
}

/// 录制页用的起播延迟估计：只用"停着开始播"这一种（BUG-09 的 `resume3`），录制页没有接着播、
/// 没有跳回。录制页还没有样本时用练习页的估计；录制页量到的不写进练习页那一份。
Duration recordStartEstimate() {
  final main = StartLatencyTracker.instance;
  final own = _recordLatency;
  if (own != null && own.count(main.output, StartKind.resume) > 0) {
    return Duration(
      milliseconds: own.estimateMs(main.output, StartKind.resume),
    );
  }
  return main.estimate(StartKind.resume);
}

void _recordStartSample(Duration measured) {
  final own = _recordLatency;
  if (own == null) return;
  final out = StartLatencyTracker.instance.output;
  final ms = (measured.inMicroseconds / 1000).round();
  final ok = own.record(out, StartKind.resume, ms);
  debugPrint(
    'record start latency measured=${ms}ms '
    'next=${own.estimateMs(out, StartKind.resume)}ms output=$out'
    '${ok ? '' : ' (不计入)'}',
  );
  TestLog.instance.add(
    TestLog.latency,
    '录制页 measured=${ms}ms next=${own.estimateMs(out, StartKind.resume)}ms '
    'output=${AudioOutput.kindOf(out)}${ok ? '' : ' (不计入)'}',
  );
  Store.saveRecordStartLatency(own).catchError((Object _) {});
}

/// 一条录制的日志（OPT-10 2.6 最后一条）：发布版也打，真手机上查问题靠它。时间都是从点"开始"
/// 算起的毫秒，"-" 是这一条没走到那一步：让摄像头开始录、录上、最后一声该响、发放原视频的命令、
/// 原视频走起来、经过 A 点、停；再加上录像开头裁掉多少（trim）、合成时两边各多长、为什么停的。
class _TakeLog {
  _TakeLog(this.tap, {required this.walkInSec});
  _TakeLog.none() : tap = null, walkInSec = 0, _done = true;

  final Duration? tap;
  final int walkInSec;
  bool _done = false;

  /// 都是录制页时钟上的时刻。
  Duration? cameraStart, cameraReady, lastTick, playCommand;

  /// 这一条录像的计时（`_session`）从时钟上的这一刻开始。
  Duration? sessionAt;

  /// 只打一次。时间带 `session` 的是录像计时上的。
  void write(
    String reason, {
    Duration? startedSession,
    Duration? passASession,
    Duration? stopSession,
    Duration? trim,
    Duration? sourceSpan,
    Duration? recordingSpan,
  }) {
    if (_done || tap == null) return;
    _done = true;
    String at(Duration? d) => d == null ? '-' : '${(d - tap!).inMilliseconds}';
    String session(Duration? d) =>
        d == null || sessionAt == null ? '-' : at(sessionAt! + d);
    String len(Duration? d) => d == null ? '-' : '${d.inMilliseconds}';
    final line =
        'record take reason=$reason walk=${walkInSec}s '
        'camStart=${at(cameraStart)} camReady=${at(cameraReady)} '
        'lastTick=${at(lastTick)} play=${at(playCommand)} '
        'started=${session(startedSession)} passA=${session(passASession)} '
        'stop=${session(stopSession)} trim=${len(trim)} '
        'source=${len(sourceSpan)} recording=${len(recordingSpan)}';
    debugPrint(line);
    TestLog.instance.add(TestLog.take, line);
  }
}

/// 还活着的录制页有几个（竖屏锁等最后一个走了才放开）。
int _alivePages = 0;

/// 录制页用的计时器（测试里换成假时钟的）。
@visibleForTesting
Stopwatch Function() recordStopwatch = Stopwatch.new;

/// 倒计时音效（测试里换成不出声的）。
@visibleForTesting
TickSound Function() recordTickSound = TickSound.new;

/// 停录最多等这么久，超时就进失败页，不把用户困在"正在保存录像…"（BUG-04 验收第 3 条）。
const Duration recordStopTimeout = Duration(seconds: 10);

/// 释放摄像头、播放器排成一条链，跨页面共用（BUG-04 验收第 3、4 条）：
/// 摄像头插件的 `dispose` 不看编号，会把同时建好的新摄像头一起关掉，所以下一次准备
/// 要等上一次放完；释放前先等"开始录制"返回，再停录、删文件。
Future<void> _releaseChain = Future<void>.value();

/// 等前面排着的释放都做完（测试用）。
@visibleForTesting
Future<void> recordReleaseIdle() => _releaseChain;

/// 每个测试开始时清掉上一个测试留下的释放链（上一个测试的假时钟停了，那条链不会再往下走）。
@visibleForTesting
void resetRecordReleaseChain() => _releaseChain = Future<void>.value();

/// 在释放链上先占的位置：页面要离开了（按了返回、去了对比页），但要等退场动画放完
/// 才 `dispose`、才知道要放掉什么。占了位，新页面准备时就会等它（BUG-04 第二轮：按返回后
/// 0.5 秒内又点进来，新摄像头会被旧页面晚到的 `dispose` 一起关掉，预览全黑）。
class _ReleaseSlot {
  _ReleaseSlot(this.before);

  /// 占位之前链上排着的。
  final Future<void> before;
  final Completer<void> done = Completer<void>();
}

_ReleaseSlot _reserveRelease() {
  final slot = _ReleaseSlot(_releaseChain);
  _releaseChain = slot.done.future;
  return slot;
}

/// 把一套摄像头、播放器放掉。[slot] 不为空时放在占好的位置上，否则排到链的最后。
void _release(
  CameraController? camera,
  VideoPlayerController? video,
  Future<void>? busy, {
  _ReleaseSlot? slot,
  Duration busyLimit = recordStopTimeout,
}) {
  if (slot != null) {
    slot.before
        .then((_) => _releaseNow(camera, video, busy, busyLimit: busyLimit))
        .whenComplete(() {
          if (!slot.done.isCompleted) slot.done.complete();
        });
    return;
  }
  if (camera == null && video == null) return;
  _releaseChain = _releaseChain.then(
    (_) => _releaseNow(camera, video, busy, busyLimit: busyLimit),
  );
}

/// 每台摄像头这一条录像的停录（同一条录像只叫停一次）。
final Expando<Future<XFile>> _stops = Expando<Future<XFile>>('stop');

/// 这一条的停录已经成功回来了：文件已经有了着落（交给对比页、或者删掉），释放时不再管它
/// （产品经理读 09ff590 时发现：不这样的话，录制页拆掉时会把交给对比页的录像删掉）。
final Expando<bool> _stopDone = Expando<bool>('stopDone');

/// 这一条的停录已经等满过一次、放弃了：晚到的文件到了就删掉。
final Expando<bool> _stopGaveUp = Expando<bool>('stopGaveUp');

/// 这台摄像头这一条录像写在哪（产品经理验收 2477ae9：停录报错、超时的，文件没人删）。
final Expando<String> _takeFiles = Expando<String>('takeFile');

/// 新的一条录像开始录之前调：还没叫停过，写在 [path]。
void _resetStop(CameraController camera, String path) {
  _stops[camera] = null;
  _stopDone[camera] = null;
  _stopGaveUp[camera] = null;
  _takeFiles[camera] = path;
}

/// 停掉 [camera] 上这一条录像：同一条录像只叫停一次，再叫拿到的是同一个 Future（OPT-10 第四批
/// 验收第 1 条：`android_camera_camerax` 一条录像只有一个 Finalize 事件，停两次的话没等到的那次
/// 一直挂着，下一条开始录以后把下一条的 Finalize 抢走，之后每一条都"保存录像超时"）。
Future<XFile> _stopOnce(CameraController camera) {
  final had = _stops[camera];
  if (had != null) return had;
  final stop = camera.stopVideoRecording();
  stop.then<void>((_) => _stopDone[camera] = true, onError: (Object _) {});
  return _stops[camera] = stop;
}

/// 这台摄像头上有没停完的录像：在录、还没叫停，或者叫停了还没回来（报错的也算，摄像头要放掉）。
bool _stopPending(CameraController camera) {
  if (_stops[camera] != null) return _stopDone[camera] != true;
  return camera.value.isRecordingVideo;
}

/// 等停录最多 [limit]；第一次等满还没回来的，晚到的文件到了就删掉（不留在缓存里）。
Future<XFile> _stopWithin(
  CameraController camera, {
  Duration limit = recordStopTimeout,
}) {
  final stop = _stopOnce(camera);
  return stop.timeout(
    limit,
    onTimeout: () {
      if (_stopGaveUp[camera] != true) {
        _stopGaveUp[camera] = true;
        stop.then((f) => deleteRecording(f.path), onError: (Object _) {});
      }
      throw TimeoutException('stopVideoRecording', limit);
    },
  );
}

/// 放掉一台摄像头时，等"开始录制"返回和等停录一共最多这么久，到点直接关掉。新的一页等释放链
/// 是 10 秒（[_RecordPageState.oldCameraLimit]），这里要比它短，取消时停录卡住、马上返回再进来
/// 这几种走法才不会写成"摄像头还没关掉"。
const Duration releaseBudget = Duration(seconds: 8);

Future<void> _releaseNow(
  CameraController? camera,
  VideoPlayerController? video,
  Future<void>? busy, {
  Duration busyLimit = recordStopTimeout,
}) async {
  final watch = recordStopwatch()..start();
  Duration left() => releaseBudget - watch.elapsed;
  try {
    if (busy != null) {
      final wait = busyLimit < releaseBudget ? busyLimit : releaseBudget;
      await busy.timeout(wait, onTimeout: () {});
    }
    // 只管"叫停了还没回来"、或者还在录没叫停的：停成功了的文件已经有了着落。
    if (camera != null && _stopPending(camera) && left() > Duration.zero) {
      final f = await _stopWithin(camera, limit: left());
      deleteRecording(f.path);
    }
  } catch (_) {}
  // 播放器放不掉的不用等（2.5）：新的播放器和它不冲突。摄像头要放完，新的才能开。
  if (video != null) unawaited(video.dispose().catchError((Object _) {}));
  try {
    await camera?.dispose();
  } catch (_) {}
  // 这一条没停成（停录报错、超时、一直没回来）：摄像头放掉以后按路径删掉，不留半截文件占着空间
  // （录到一半满了又切走时，几百 MB 的半截文件会一直占着）。停成了的文件已经有了着落，不动。
  if (camera != null && _stopDone[camera] != true) {
    final path = _takeFiles[camera];
    if (path != null) deleteRecording(path);
  }
}

/// 删掉临时录像。用同步删除：文件不大，而且测试的假时钟里异步文件操作不会完成。
void deleteRecording(String path) {
  try {
    File(path).deleteSync();
  } catch (_) {}
}

class _RecordPageState extends State<RecordPage>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  final TickSound _sound = recordTickSound();

  /// 练习引擎（OPT-10 2.1 第 8 条）：数拍、提前起播、放到 B 点。和 [_video] 同生同灭。
  PracticeEngine? _engine;

  /// 驱动引擎的时钟和每帧的回调。
  final Stopwatch _clock = recordStopwatch()..start();
  late final Ticker _ticker = createTicker((_) => _onFrame());

  /// 排好的滴答声（按声音提前量提前发）。
  final List<Timer> _tickTimers = [];

  /// 大数字上现在显示的。
  String _shownCount = '';

  /// 这一条录像写在哪（BUG-11）：开始录制失败、空间满了时按它删掉半截文件。
  String? _takePath;

  /// 点"开始"以后正在看空间（连点两下只算一次）。
  bool _starting = false;

  /// 剩余空间不太够时"开始"上面写的（BUG-11 2.2）；够的时候是 null。
  String? _spaceText;

  /// 连录像都放不下："开始"变灰。
  bool _spaceBlocked = false;

  static const int _mb = 1024 * 1024;

  /// 看剩余空间够不够（打开、回来、点"开始"时各看一次）。问不到就当够。
  Future<void> _checkSpace() async {
    final free = await NativeBridge.freeBytes();
    if (!mounted) return;
    String? text;
    var blocked = false;
    if (free != null) {
      final need = RecordPageSpace.needed(
        from: _startPoint,
        to: widget.b,
        speed: widget.speed,
      );
      int mbOf(int bytes) => (bytes / _mb).round();
      if (free < need.record + 50 * _mb) {
        blocked = true;
        final lack = ((need.total - free) / _mb / 10).ceil() * 10;
        text = '手机空间不够，录不了。清出大约 $lack MB 再回来。';
      } else if (free < need.total) {
        text =
            '手机空间不多了，还剩 ${mbOf(free)} MB，录这一段大约要 '
            '${mbOf(need.total)} MB。先清出一些再录，不然可能存不下。';
      }
    }
    if (text != _spaceText || blocked != _spaceBlocked) {
      setState(() {
        _spaceText = text;
        _spaceBlocked = blocked;
      });
    }
    // 有空间提示时每 2 秒再看一次（产品经理验收 2477ae9）：点"重录"后新的一页好了就查，旧对比页
    // 要等转场放完才删旧文件，快的手机会读到删之前的数；用户没离开这一页腾出空间也能自己恢复。
    if (text == null) {
      _spaceTimer?.cancel();
      _spaceTimer = null;
    } else {
      _spaceTimer ??= Timer.periodic(const Duration(seconds: 2), (_) {
        if (mounted && _stage == _Stage.ready) unawaited(_checkSpace());
      });
    }
  }

  Timer? _spaceTimer;

  static const String noSpaceRecording = '手机空间满了，这条没能存下来。清出一些空间，再点"重试"。';

  /// 这一条的日志（2.6 最后一条）：点"开始"时新建，停的时候打一行。
  _TakeLog _log = _TakeLog.none();

  /// 走位时间（秒，2.3），会记住。读到存档以后才算准备好（才能点"开始"）。
  int _walkInSec = 10;
  Future<void> _walkInLoad = Future<void>.value();

  /// 走位走完的时刻（[_clock] 上的时间）。
  Duration _walkEnd = Duration.zero;

  /// 走位走完了（或者点了"马上开始"、走位 0 秒）。
  bool _walkDone = false;

  /// 已经让摄像头开始录了（这一次"开始"里只做一次）。
  bool _cameraStarting = false;

  /// 摄像头录上了。
  bool _cameraReady = false;

  /// 走位的大数字上现在显示的。
  String _shownWalk = '';

  /// 重新准备好以后要提示的（摄像头太久没录上，AC-5）。
  String? _pendingNotice;

  /// 正在重新打开摄像头（太久没录上、停录没成功）：转圈下面写的那句。
  String? _reopening;

  /// 等上一次的摄像头放完超过 2 秒：转圈下面写"正在关掉上一次的摄像头…"（第四批验收第 3 条）。
  String? _waitingOldText;

  /// 取消以后 0.5 秒内"走位""报数"两行不接受点击：连点两下"取消"，第二下不会点在它们上面
  /// （第四批验收第 6 条）。
  bool _optionsBlocked = false;
  Timer? _optionsTimer;

  void _blockOptionsAfterCancel() {
    _optionsBlocked = true;
    _optionsTimer?.cancel();
    _optionsTimer = Timer(const Duration(milliseconds: 500), () {
      if (mounted) setState(() => _optionsBlocked = false);
    });
  }

  /// 录制页的"报数"开关（2.2）：没有节拍网格时没有这个开关，也不报数。
  late bool _voice =
      _canVoice && (widget.voice ?? (widget.metronome?.enabled ?? false));

  /// 能报数：有网格、练习页给了节拍器设置和声音。
  bool get _canVoice =>
      widget.grid != null && widget.metronome != null && widget.click != null;

  /// 这一条真的报数：点"开始"时开关开着、声音已经载入好了，定下来一直用到停（声音正好在录的
  /// 时候才载入好，也不会半路开始报数，第二批验收第 4 条）。
  bool _voiceOn = false;

  /// 报数的声音载入失败了（第二批验收第 2 条：开关变灰，写练习页那句提示）。
  bool get _voiceFailed =>
      _canVoice && widget.click!.status == ClickStatus.failed;

  /// 按练习页的节拍器打拍子（报数开着时）。
  late final MetronomeDriver? _metro = widget.click == null
      ? null
      : MetronomeDriver(widget.click!.play, soundLead: widget.click!.leadFor);

  /// 打拍子用的设置：练习页的，开关由录制页的"报数"决定。
  MetronomeSettings get _metroSettings =>
      widget.metronome!.copyWith(enabled: true);

  /// 这一条报数用的声音提前量（毫秒），按练习页现在用的发声方式现取：点"开始"、开始数拍时各取
  /// 一次，录的时候每帧再取（走位时连上、断开蓝牙也对，第三批验收第 3 条）。
  int _voiceLeadMs = 0;

  void _readVoiceLead() {
    _voiceLeadMs = StartLatencyTracker.instance.leadFor(
      _metroSettings,
      widget.click!.engine,
    );
  }

  /// 停掉还没响的报数（不释放声音，2.2），关掉这一条打开的发声通道（第二批验收第 1 条：
  /// 兼容发声时一直开着会空写静音）。[deactivate] 为 false：`dispose` 里不关，点"重录"时
  /// 新的一页已经打开了它。
  void _stopVoice({bool deactivate = true}) {
    _metro?.reset();
    _metro?.cancelPrime();
    if (_voiceOn && deactivate) widget.click!.setActive(false);
    _voiceOn = false;
  }

  /// 这一条用的声音提前量（毫秒），点"开始"时现取。
  int _leadMs = 0;

  /// 原视频从这里开始放：A 点减去练习页设的"提前进入"（OPT-10 2.1 第 5 条）。
  Duration get _startPoint => _engine?.startPoint ?? widget.a;

  /// 摄像头已经开始录（还没停）。
  bool _recordingStarted = false;

  /// 每次"开始"、取消、离开、切走都加一；摄像头启动回来时编号对不上，就停掉并删掉
  /// 这条（BUG-04 验收第 3、9 条）。
  int _attempt = 0;

  /// 每次准备加一；旧的准备回来时发现不是最新的，就把建好的放掉（验收第 10 条）。
  int _prepareSerial = 0;

  /// 当前这台摄像头上还没做完的"开始录制"、停录（下一次开始、释放之前都要先等它）。
  Future<void> _cameraBusy = Future<void>.value();

  /// 中途停住的检测：连续落后 / 超前了几次；最近一次正常时原视频的位置。
  int _offCount = 0;
  Duration? _lastGood;

  /// 慢慢跟着走的基准偏移（真实时间，正数表示原视频比开播时估的靠前）。播放器刚开播时
  /// 位置是估的，之后每秒最多修正 0.1 秒（Media3 AudioTrackPositionTracker）；基准每秒最多
  /// 跟 [trackRate] 秒，慢慢修正不会被当成停过，突然停住、跳走照样查得出（第二轮验收）。
  Duration _track = Duration.zero;
  Duration? _lastAsked;

  /// "开始录制"返回的时刻（[_session] 上的时间），录完按跟到最后的基准重算旧算法的提前量。
  Duration _returnedAt = Duration.zero;

  /// 上一次查到的位置；从什么时候起（[_session] 上的时间）位置没再动过、停在哪。
  Duration? _lastPos;
  Duration? _frozenSince;
  Duration? _frozenAt;

  /// 开播后头这么久里拿到过一个来回快的读数当基准没有。
  bool _haveBase = false;

  /// 开播后这么久里按"只会晚报、不会早报"处理基准。
  static const Duration warmup = Duration(seconds: 1);

  /// 查询来回不超过这么久才算快（头 [warmup] 里慢的读数不用）。
  static const Duration fastQuery = Duration(milliseconds: 20);

  /// 位置一直不动超过这么久才算停住（短一点的多半是播放器忙、没更新位置）。
  static const Duration frozenLimit = Duration(milliseconds: 500);

  /// 基准每秒最多跟多少秒。
  static const double trackRate = 0.15;

  /// 页面要离开时在释放链上占的位置（真正 dispose 时放在这里）。
  _ReleaseSlot? _slot;

  /// 准备摄像头失败时可以点"重试"。
  bool _canRetry = false;

  void _reserve() => _slot ??= _reserveRelease();

  /// 页面上提示（作废、被打断），显示在按钮上面，不挡按钮（验收第 11 条）。
  String? _notice;

  /// 切到后台时释放了摄像头，回来要重新准备。
  bool _suspended = false;

  /// 上一次录制被切后台打断了，回来时提示一下。
  bool _interrupted = false;

  /// 走位、正在打开录像、数拍时被切走了（还没开始录），回来时提示一下（2.4）。
  bool _interruptedEarly = false;
  CameraController? _camera;
  VideoPlayerController? _video;

  _Stage _stage = _Stage.preparing;
  String? _error;

  Timer? _watch;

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
    _alivePages++;
    _sound.init();
    WidgetsBinding.instance.addObserver(this);
    _loadRecordLatency();
    _walkInLoad = Store.loadRecordWalkIn().then((s) {
      if (mounted) _walkInSec = s;
    }, onError: (Object _) {});
    _prepare();
  }

  void _setWalkIn(int seconds) {
    setState(() => _walkInSec = seconds);
    Store.saveRecordWalkIn(seconds).catchError((Object _) {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _attempt++;
    _cancelTicks();
    _stopVoice(deactivate: false);
    _watch?.cancel();
    _stopPrepareWatch();
    _optionsTimer?.cancel();
    _spaceTimer?.cancel();
    _ticker.dispose();
    _engine?.dispose();
    _engine = null;
    // 没录完就离开：先等"开始录制"返回，再停掉、删掉、释放（放在离开时占好的位置上，
    // 没占过就排进释放链）。
    // 还在准备（可能卡住了）：建了一半的也在这里放掉，那一次准备回来时不再放（2.5）。
    final halfCamera = _halfCamera, halfVideo = _halfVideo;
    if (halfCamera != null || halfVideo != null) {
      _abandonedSerial = _prepareSerial;
      _halfCamera = null;
      _halfVideo = null;
    }
    _release(
      _camera ?? halfCamera,
      _video ?? halfVideo,
      // 建了一半的已经接过来了：不用再等卡住的那次准备，只等"开始录制"（第四批验收第 3 条：
      // 原来新的一页要先等满旧的 10 秒）。换成 Future<void>：Future<List<void>> 上调
      // timeout(onTimeout: () {}) 会类型出错。
      halfCamera != null || halfVideo != null
          ? _cameraBusy
          : Future.wait([_cameraBusy, _prepareTask]).then((_) {}),
      slot: _slot,
    );
    _camera = null;
    _video = null;
    _sound.dispose();
    // 最后一个录制页走了才放开竖屏锁（产品经理验收：离开后马上又点进来，旧的一页退场动画放完才
    // dispose，会把新的一页刚设好的竖屏锁清掉，手机一歪画面就横过来）。
    if (--_alivePages == 0) SystemChrome.setPreferredOrientations(const []);
    super.dispose();
  }

  /// 这一页最近一次准备（做完时，它过期没交出去的摄像头、播放器也已经放掉了）。
  Future<void> _prepareTask = Future<void>.value();

  Future<void> _prepare() {
    final previous = _prepareTask;
    final task = _prepareOnce(previous);
    _prepareTask = task.catchError((Object _) {});
    return task;
  }

  Future<void> _prepareOnce(Future<void> previous) async {
    final serial = ++_prepareSerial;
    CameraController? camera;
    VideoPlayerController? video;
    PracticeEngine? engine;
    // 准备过程中离开、切走、又开始了一次新的准备：建好的都放掉。
    bool stale() => !mounted || _suspended || serial != _prepareSerial;
    try {
      // 这一页上一次准备收完尾（例如切走又很快切回来），再开始。
      await previous;
      // 上一次（可能是上一个页面）的摄像头放完了再建新的，不然新的会被一起关掉。最多等
      // [oldCameraLimit]，还没放完就说明（2.5）；这段不算在准备的 10 秒里。
      // 等了 2 秒还没放完，转圈下面写一句（第四批验收第 3 条）。
      final hint = Timer(const Duration(seconds: 2), () {
        if (!stale()) setState(() => _waitingOldText = '正在关掉上一次的摄像头…');
      });
      try {
        await _releaseChain.timeout(oldCameraLimit);
      } on TimeoutException {
        hint.cancel();
        _waitingOldText = null;
        if (!stale()) {
          TestLog.instance.add(TestLog.error, '录制页：上一次的摄像头 10 秒还没关掉');
          _fail('摄像头还没关掉，请把舞蹈跟练完全关掉再打开', retry: true);
        }
        return;
      }
      hint.cancel();
      if (_waitingOldText != null && mounted) {
        setState(() => _waitingOldText = null);
      }
      if (stale()) return;
      _watchPrepare(serial);
      final cams = await availableCameras();
      if (stale()) return;
      if (cams.isEmpty) throw Exception('没有找到摄像头');
      final front = cams.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.front,
        orElse: () => cams.first,
      );
      camera = CameraController(
        front,
        ResolutionPreset.high,
        enableAudio: false,
      );
      _halfCamera = camera;
      await camera.initialize();
      if (stale()) return;
      await camera.lockCaptureOrientation(DeviceOrientation.portraitUp);
      if (stale()) return;

      // 写明不和别的声音混放（2.4）：校准声音时把全 App 设成了混放，来电时原视频就不会停，
      // "被打断了"这种原因就查不出来。
      video = VideoPlayerController.file(
        File(widget.videoPath),
        videoPlayerOptions: VideoPlayerOptions(mixWithOthers: false),
      );
      _halfVideo = video;
      await video.initialize();
      if (stale()) return;
      // 引擎设速度时马上生效、清掉按 1× 缓冲的声音，再跳到起播点（BUG-04 验收第 1、2 条，
      // BUG-07）：不然非 1× 时开头约 0.5 秒按 1× 放，录像整体错开。
      engine = _makeEngine(video);
      await engine.restore(
        a: widget.a,
        b: widget.b,
        config: _engineConfig(),
        bpm: widget.bpm,
        grid: widget.grid,
      );
      if (stale()) return;
      await _walkInLoad;
      if (stale()) return;
      _frontCamera = front.lensDirection == CameraLensDirection.front;
      final c = camera, v = video, e = engine;
      camera = null;
      video = null;
      engine = null;
      _halfCamera = null;
      _halfVideo = null;
      _stopPrepareWatch();
      setState(() {
        _camera = c;
        _video = v;
        _engine = e;
        _cameraBusy = Future<void>.value();
        _stage = _Stage.ready;
        if (_interrupted) {
          _interrupted = false;
          _notice = '刚才的录制被打断了，没有保存。请重新开始。';
        } else if (_interruptedEarly) {
          _notice = '刚才被打断了，还没开始录，请重新开始';
        }
        _interruptedEarly = false;
        if (_pendingNotice != null) {
          _notice = _pendingNotice;
          _pendingNotice = null;
        }
        _reopening = null;
      });
      unawaited(_checkSpace());
    } on CameraException catch (e) {
      if (!stale()) {
        _fail(
          e.code == 'CameraAccessDenied' ||
                  e.code == 'CameraAccessDeniedWithoutPrompt' ||
                  e.code == 'CameraAccessRestricted'
              ? '没有摄像头权限。请到手机设置里给“舞蹈跟练”打开相机权限。'
              : '摄像头打不开。请点"重试"；还不行就退出这一页再进来。',
          retry: true,
        );
        debugPrint('DanceCoach camera open failed: ${e.code} ${e.description}');
        TestLog.instance.add(
          TestLog.error,
          '摄像头打不开：${e.code} ${e.description}',
        );
      }
    } catch (e) {
      if (!stale()) {
        _fail('准备失败。请点"重试"；还不行就退出这一页再进来。', retry: true);
        debugPrint('DanceCoach record prepare failed: $e');
        TestLog.instance.add(TestLog.error, '录制页准备失败：$e');
      }
    } finally {
      if (serial == _watchSerial) _stopPrepareWatch();
      // 准备超时已经把建了一半的放掉了（[_prepareTooSlow]）：这里不再放第二次。
      if (serial == _abandonedSerial) {
        camera = null;
        video = null;
      } else if (serial == _prepareSerial) {
        _halfCamera = null;
        _halfVideo = null;
      }
      // 没交给页面的（过期了或出错了）当场放掉、放完这次准备才算做完：离开时占的位置要等
      // 这一步（第三轮验收：摄像头还没打开完就按返回、马上再进，新的会被它晚到的释放关掉）。
      engine?.dispose();
      if (camera != null || video != null) {
        await _releaseNow(camera, video, null);
      }
    }
  }

  /// 准备（建摄像头、原视频、引擎）最多这么久，App 不在最前面的时间不算（2.5）。
  static const Duration prepareLimit = Duration(seconds: 10);

  /// 等上一页的摄像头放完最多这么久（2.5）。
  static const Duration oldCameraLimit = Duration(seconds: 10);

  /// 正在准备、还没交给页面的摄像头和播放器（超时时放掉它们）。
  CameraController? _halfCamera;
  VideoPlayerController? _halfVideo;

  Timer? _prepareWatch;
  int _watchSerial = 0;
  int _abandonedSerial = 0;

  /// 开始给第 [serial] 次准备计时：只在 App 在最前面时走（第一次用时系统的权限弹窗盖在上面，
  /// 看弹窗的时间不算）。
  void _watchPrepare(int serial) {
    _stopPrepareWatch();
    _watchSerial = serial;
    var used = Duration.zero;
    const step = Duration(milliseconds: 100);
    _prepareWatch = Timer.periodic(step, (_) {
      final state = WidgetsBinding.instance.lifecycleState;
      if (state != null && state != AppLifecycleState.resumed) return;
      used += step;
      if (used >= prepareLimit) _prepareTooSlow(serial);
    });
  }

  void _stopPrepareWatch() {
    _prepareWatch?.cancel();
    _prepareWatch = null;
  }

  /// 准备超时：当作失败，建了一半的放掉，可以重试（2.5、AC-8）。卡住的那一步回来时什么都不做。
  void _prepareTooSlow(int serial) {
    _stopPrepareWatch();
    if (serial != _prepareSerial || !mounted) return;
    TestLog.instance.add(
      TestLog.error,
      '录制页准备 10 秒没好（摄像头${_halfCamera == null ? '没建' : '建了'}、'
      '原视频${_halfVideo == null ? '没建' : '建了'}）',
    );
    _abandonedSerial = serial;
    _prepareSerial++; // 卡住的那一次过期
    _release(_halfCamera, _halfVideo, null);
    _halfCamera = null;
    _halfVideo = null;
    // 卡住的那一次可能永远不返回：下一次准备不等它。
    _prepareTask = Future<void>.value();
    _fail('准备失败，请点"重试"；还不行就退出这一页再进来。', retry: true);
  }

  void _fail(String message, {bool retry = false}) {
    _logTake('fail');
    if (!mounted) return;
    setState(() {
      _stage = _Stage.failed;
      _error = message;
      _canRetry = retry;
    });
  }

  void _retryPrepare() {
    setState(() {
      _stage = _Stage.preparing;
      _error = null;
      _canRetry = false;
    });
    _prepare();
  }

  // ------------------------------------------------------------ 引擎

  /// 录制页给引擎的设置（OPT-10 2.1 第 3、4、6 条）：只放一遍、每次都数拍、到 B 点引擎不停也不
  /// 跳回（停由录制页自己做，先记下停在哪、录了多久）。重复次数、休息、渐进加速、分解练习、
  /// 练完做什么都不管。
  PracticeConfig _engineConfig() {
    final p = widget.config;
    // 有网格、练习页选"按拍"或者关着：按拍；选"按秒"或者没有网格：按秒。
    final byBeats =
        widget.grid != null &&
        (widget.bpm ?? 0) > 0 &&
        p.countdownType != CountdownType.seconds;
    return PracticeConfig(
      speed: widget.speed,
      repeatCount: 1,
      endAction: EndAction.continuePlaying,
      leadInSeconds: p.leadInSeconds,
      countdownType: byBeats ? CountdownType.beats : CountdownType.seconds,
      // 长度用练习页设的；练习页关了倒计时：按拍 4 拍，按秒 3 秒。
      countdownBeats: p.countdownType == CountdownType.beats
          ? p.countdownBeats
          : 4,
      // 没有网格、练习页选"按拍"的，和练习页一样数设置里的秒数；只有关了倒计时才是 3 秒
      // （验收第一批第 3 条）。
      countdownSeconds: p.countdownType == CountdownType.off
          ? 3
          : p.countdownSeconds,
      countdownTrigger: CountdownTrigger.everyLoop,
      snapMode: p.snapMode,
    );
  }

  PracticeEngine _makeEngine(VideoPlayerController video) {
    final e = PracticeEngine(
      VideoPlayerPort(video),
      clock: () => _clock.elapsed,
    );
    // 起播延迟录制页自己记一份（2.1 第 7 条）；不接 onSeekProbe / needSeekProbe（2.6）。
    e.startLatency = (_) => recordStartEstimate();
    e.onStartLatency = (kind, d) {
      if (kind == StartKind.resume) _recordStartSample(d);
    };
    // 滴答声按声音提前量提前发：倒计时先整体等这么久，按秒数的也一样（2.1 第 3 条）。
    e.countdownLead = () {
      // 报数：声音提前量 + 最长的字的起点（和练习页一样，FEAT-05 3.1）；滴答声：声音提前量。
      if (_voiceOn && e.countdownByBeats) {
        final d = Duration(milliseconds: _voiceLeadMs) + widget.click!.maxLead;
        return d.isNegative ? Duration.zero : d;
      }
      final ms = _leadMs.clamp(0, 1000);
      return Duration(milliseconds: ms);
    };
    e.countdownLeadForSeconds = true;
    e.onCountTick = (remaining) {
      if (remaining != e.countdownTotal) return;
      final times = e.countdownTimes;
      _log.lastTick = times.isEmpty ? null : times.last;
      // 按拍数、报数开着：用练习页选的那种声音念拍号；否则滴答声（2.1 第 3 条）。
      if (_voiceOn && e.countdownByBeats) {
        _scheduleVoiceCountdown(e);
      } else {
        _scheduleTicks(e);
      }
    };
    e.onPlayCommand = _onSourcePlay;
    return e;
  }

  /// 倒计时一开始就把每一下的滴答声排好，按声音提前量提前发。练习页关了"滴答声"的照样响
  /// （人在三米外，全靠听，2.1 第 3 条）。
  void _scheduleTicks(PracticeEngine e) {
    _cancelTicks();
    final attempt = _attempt;
    final lead = Duration(milliseconds: _leadMs);
    final times = e.countdownTimes;
    final now = _clock.elapsed;
    for (var i = 0; i < times.length; i++) {
      final last = i == times.length - 1;
      final d = times[i] - lead - now;
      _tickTimers.add(
        Timer(d.isNegative ? Duration.zero : d, () {
          if (!mounted || attempt != _attempt) return;
          // 提前量是负数（字比拍子晚念）时，最后一声可能在进入录制以后才到时刻（第 8 条）。
          if (_stage != _Stage.countdown && _stage != _Stage.recording) return;
          _sound.tick(last: last);
        }),
      );
    }
  }

  /// 报数开着、按拍数：倒计时每一下按拍号念，按字的听感起点和声音提前量提前发（和练习页一样）。
  void _scheduleVoiceCountdown(PracticeEngine e) {
    _cancelTicks();
    final attempt = _attempt;
    final click = widget.click!;
    final s = _metroSettings;
    final lead = Duration(milliseconds: _voiceLeadMs);
    final numbers = e.countdownNumberList;
    final times = e.countdownTimes;
    final now = _clock.elapsed;
    for (var i = 0; i < times.length && i < numbers.length; i++) {
      final n = numbers[i];
      final level = clickLevelFor(n, s.accent, 8);
      final d = times[i] - lead - click.leadFor(n, level) - now;
      _tickTimers.add(
        Timer(d.isNegative ? Duration.zero : d, () {
          if (!mounted || attempt != _attempt) return;
          if (_stage != _Stage.countdown && _stage != _Stage.recording) return;
          click.play(level, s.volume, n);
        }),
      );
    }
  }

  void _cancelTicks() {
    for (final t in _tickTimers) {
      t.cancel();
    }
    _tickTimers.clear();
  }

  void _onFrame() {
    final e = _engine;
    if (e == null) return;
    final wall = _clock.elapsed;
    e.tick(wall);
    if (_voiceOn &&
        (_stage == _Stage.countdown || _stage == _Stage.recording)) {
      _driveMetronome(e, wall);
    }
    if (_stage == _Stage.walkIn) _walkFrame();
    if (_stage == _Stage.countdown) {
      // 数完了、原视频按计划走起来：开始算录制（引擎在最后一下之后正好一拍进入播放）。
      if (e.phase == PracticePhase.playing) {
        setState(() => _stage = _Stage.recording);
      } else {
        // 数字变了才重画（验收第一批第 9 条：边录边报数时手机更忙）。
        final text = _countText();
        if (text != _shownCount) setState(() => _shownCount = text);
      }
    }
  }

  /// 边录边报数（2.2）：和练习页一样，起播的第一拍提前排好，之后按视频位置打拍子，不越过 B 点。
  void _driveMetronome(PracticeEngine e, Duration wall) {
    final metro = _metro;
    if (metro == null) return;
    _readVoiceLead();
    final s = _metroSettings;
    final planned = e.plannedStart;
    if (planned != null) {
      metro.prime(
        grid: widget.grid,
        settings: s,
        from: planned.from,
        at: planned.at,
        speed: planned.speed,
        serial: planned.serial,
        now: wall,
        soundLeadMs: _voiceLeadMs,
        until: widget.b,
      );
    } else {
      metro.dropUnstarted(e.startSerial);
    }
    metro.onFrame(
      grid: widget.grid,
      settings: s,
      position: e.beatPosition,
      notBefore: e.beatFloor,
      startSerial: e.startSerial,
      speed: e.currentSpeed,
      playing: e.phase == PracticePhase.playing && e.positionSettled,
      holding: e.phase == PracticePhase.playing && !e.positionSettled,
      wall: wall,
      soundLeadMs: _voiceLeadMs,
      // 到 B 点录制页自己停：B 点那一拍及以后的不排。
      cutAt: widget.b,
    );
  }

  /// 原视频经过 A 点的时刻（[_session] 上的时间）：开播时刻 + (A − 起播点) ÷ 速度（2.6）。
  Duration _passA(Duration started) =>
      started + _scale(widget.a - _startPoint, 1 / widget.speed);

  /// 打这一条的日志（只打一次）。[reason]：b 到 B 点、early 提前结束、stall 原视频中途停住、
  /// void 作废、cancel 取消、back 按返回、left 切走、camera-slow 摄像头太久没录上、fail 出错。
  void _logTake(
    String reason, {
    Duration? stop,
    Duration? trim,
    Duration? sourceSpan,
    Duration? recordingSpan,
  }) {
    final started = _log.sessionAt == null ? null : _sourceStartedAt;
    _log.write(
      reason,
      startedSession: started,
      passASession: started == null ? null : _passA(started),
      stopSession: stop ?? (_log.sessionAt == null ? null : _session?.elapsed),
      trim: trim,
      sourceSpan: sourceSpan,
      recordingSpan: recordingSpan,
    );
  }

  /// 从 A 点算起已经录了多久（"录制中 0:00"，不含数拍和提前进入的那一段，2.1 第 5 条）。
  Duration get _recordedFromA {
    final session = _session;
    final started = _sourceStartedAt;
    if (session == null || started == null) return Duration.zero;
    final d = session.elapsed - _passA(started);
    return d.isNegative ? Duration.zero : d;
  }

  // ------------------------------------------------------------ 流程

  /// 点"开始"：先走位（2.3，默认 10 秒，剩 3 秒时让摄像头开始录、每秒一声提示音），走位完了、
  /// 摄像头也录上了才数拍（2.1 第 1 条）。摄像头快慢都不影响接拍，多录的开头合成时本来就会跳过。
  /// 走位 0 秒：直接"正在打开录像…"，录上再数。
  Future<void> _start() async {
    final camera = _camera;
    final video = _video;
    final engine = _engine;
    if (camera == null || video == null || engine == null) return;
    if (video.value.hasError) {
      TestLog.instance.add(
        TestLog.error,
        '点"开始"时原视频已经报错：${video.value.errorDescription}',
      );
      _reopenAfterSourceError();
      return;
    }
    // 点"开始"时再看一次空间（BUG-11 2.2）：连录像都放不下就不开始。
    if (_starting) return;
    _starting = true;
    try {
      await _checkSpace();
    } finally {
      _starting = false;
    }
    if (!mounted || _stage != _Stage.ready || _spaceBlocked) return;
    final attempt = ++_attempt;
    _log = _TakeLog(_clock.elapsed, walkInSec: _walkInSec);
    _leadMs = widget.soundLead?.call() ?? 0;
    _voiceOn = _voice && _canVoice && widget.click!.status == ClickStatus.ready;
    // 报数（2.2）：按练习页现在用的发声方式取提前量；打开发声通道（练习页切回前台时会把它
    // 关掉，2.6）；原视频按"音乐音量"压低，报数关着时原音量。
    if (_voiceOn) {
      _readVoiceLead();
      widget.click!.setActive(true);
    }
    video
        .setVolume(_voiceOn ? _metroSettings.musicVolume : 1.0)
        .catchError((Object _) {});
    final walk = Duration(seconds: _walkInSec);
    _walkEnd = _clock.elapsed + walk;
    _walkDone = walk <= Duration.zero;
    _cameraStarting = false;
    _cameraReady = false;
    setState(() {
      _stage = _walkDone ? _Stage.opening : _Stage.walkIn;
      _notice = null;
      _shownWalk = _walkText();
    });
    if (!_ticker.isActive) _ticker.start();
    _scheduleCues(attempt);
    if (walk <= _cameraBefore) unawaited(_startCamera(attempt));
  }

  /// 走位剩这么久时让摄像头开始录（2.1 第 1 条）。
  static const Duration _cameraBefore = Duration(seconds: 3);

  /// 让摄像头开始录多久还没录上，就停下来提示、放掉重新准备（AC-5）。
  static const Duration cameraStartLimit = Duration(seconds: 5);

  /// 放弃以后释放时最多再等"开始录制"返回多久（第四批验收第 2 条）。
  static const Duration cameraGiveUpWait = Duration(seconds: 4);

  /// 走位最后 3 秒，每秒一声提示音（2.3，和倒计时的"滴"不一样）。
  void _scheduleCues(int attempt) {
    final now = _clock.elapsed;
    for (var k = 3; k >= 1; k--) {
      final at =
          _walkEnd - Duration(seconds: k) - Duration(milliseconds: _leadMs);
      final d = at - now;
      if (_walkEnd - Duration(seconds: k) < now) continue; // 走位不够这么长
      _tickTimers.add(
        Timer(d.isNegative ? Duration.zero : d, () {
          if (!mounted || attempt != _attempt) return;
          if (_stage != _Stage.walkIn) return;
          _sound.cue();
        }),
      );
    }
  }

  /// 走位剩下的整秒数（往上取）。
  String _walkText() {
    final left = _walkEnd - _clock.elapsed;
    if (left <= Duration.zero) return '0';
    return '${(left.inMilliseconds / 1000).ceil()}';
  }

  /// 走位每帧：剩 3 秒让摄像头开始录，走完了就数拍（摄像头还没录上的先"正在打开录像…"）。
  void _walkFrame() {
    final left = _walkEnd - _clock.elapsed;
    if (!_cameraStarting && left <= _cameraBefore) {
      unawaited(_startCamera(_attempt));
    }
    if (left <= Duration.zero) {
      _walkFinished();
      return;
    }
    final text = _walkText();
    if (text != _shownWalk) setState(() => _shownWalk = text);
  }

  void _walkFinished() {
    if (_walkDone) return;
    _walkDone = true;
    if (_cameraReady) {
      unawaited(_beginCount(_attempt));
    } else {
      setState(() => _stage = _Stage.opening);
    }
  }

  /// "马上开始"：剩下的走位跳过；还没录上的先等录上（2.3）。
  void _skipWalk() {
    if (_stage != _Stage.walkIn) return;
    _cancelTicks(); // 剩下的提示音不响了
    _walkEnd = _clock.elapsed;
    if (!_cameraStarting) unawaited(_startCamera(_attempt));
    _walkFinished();
  }

  /// 让摄像头开始录（走位剩 3 秒时，或者走位 0 秒、点"马上开始"时）。录上以后，走位也完了
  /// 就数拍。从这一刻起 [cameraStartLimit] 还没录上：停下来提示，放掉这台摄像头重新准备（AC-5）。
  Future<void> _startCamera(int attempt) async {
    if (_cameraStarting) return;
    final camera = _camera;
    if (camera == null) return;
    _cameraStarting = true;
    bool current() =>
        mounted &&
        attempt == _attempt &&
        (_stage == _Stage.walkIn || _stage == _Stage.opening) &&
        camera == _camera;
    final limit = Timer(cameraStartLimit, () {
      if (current() && !_cameraReady) _cameraTooSlow();
    });
    try {
      // 上一次取消时的停录还没做完，先等它，不然这次开始会撞上"已经在录"。等的时候前一次的
      // "开始录制"回来了、又排上了停录（取消后马上点开始），接着等，直到这台摄像头没事了。
      Future<void> busy;
      do {
        busy = _cameraBusy;
        await busy;
        if (!current()) return;
      } while (!identical(busy, _cameraBusy));
      final session = recordStopwatch()..start();
      _session = session;
      _log.sessionAt = _clock.elapsed;
      _log.cameraStart = _clock.elapsed;
      _sourceStartedAt = null;
      // 录像从开始录的那一刻起就写在 App 自己的目录里（BUG-11 2.1）：清缓存可能正好发生在录的时候。
      final path = await RecordFiles.newRecordingPath();
      if (!current()) return;
      _resetStop(camera, path); // 新的一条录像，还没叫停过
      RecordFiles.nextRecordingPath = path;
      _takePath = path;
      final starting = camera.startVideoRecording();
      _cameraBusy = starting.catchError((Object _) {});
      await starting;
      final returnedAt = session.elapsed;
      if (!current()) {
        // 摄像头启动过程中点了"取消"、离开、切走了，或者太慢被放弃了：摄像头其实已经在录，
        // 停掉并删掉（BUG-04 1.5 a、验收第 3、9 条）。离开、切走时释放链会先等它返回再停。
        if (mounted && camera == _camera) {
          _stopAndDelete(camera).then((ok) {
            if (!ok) _reopenAfterStopFailure(camera);
          });
        }
        return;
      }
      _recordingStarted = true;
      _cameraReady = true;
      _log.cameraReady = _clock.elapsed;
      _offCount = 0;
      _lastGood = _startPoint;
      _track = Duration.zero;
      _lastAsked = null;
      _lastPos = null;
      _frozenSince = null;
      _frozenAt = null;
      _haveBase = false;
      _returnedAt = returnedAt;
      if (_walkDone) await _beginCount(attempt);
    } catch (e) {
      if (attempt != _attempt) return;
      await _abortRecording();
      debugPrint('DanceCoach record start failed: $e');
      TestLog.instance.add(TestLog.error, '开始录制失败：$e');
      _logTake('start-failed');
      final full = await RecordFiles.isNoSpace(e);
      if (!mounted) return;
      _failAndRelease(
        full ? noSpaceRecording : '摄像头没能开始录。请点"重试"重新准备。',
        deletePath: _takePath,
      );
    } finally {
      limit.cancel();
    }
  }

  /// 摄像头太久还没录上（AC-5）：停下来提示，放掉这台摄像头、重新准备，好了回到可以开始。
  void _cameraTooSlow() {
    _logTake('camera-slow');
    _pendingNotice = '摄像头还没准备好，已经重新打开了，请再点一次"开始"';
    // 转圈下面当场写一句，人从远处走回来不会以为卡死了（第三批验收第 2 条）。
    _reopening = '摄像头还没准备好，正在重新打开…';
    _suspend(busyLimit: cameraGiveUpWait);
    _interruptedEarly = false; // 不是被切走的，写上面那句
    _suspended = false;
    _prepare();
  }

  /// 走位完了、摄像头也录上了：从起播点开始数拍；最后一下之后正好一拍接上起播点之后的第一拍，
  /// 播放命令提前"起播延迟"发（2.1 第 2 条，和练习页一样）。
  Future<void> _beginCount(int attempt) async {
    final engine = _engine;
    if (engine == null || !mounted || attempt != _attempt) return;
    // 走位、打开录像时原视频已经报错了：不白数一遍拍子再等 2 秒，当场作废、重新打开
    // （产品经理验收 259ea48 记的不急的一条）。
    if (_video?.value.hasError ?? false) {
      await _voidRecording(
        sourceErrorNotice,
        reason: 'source-error-void',
        reopenAfter: true,
      );
      return;
    }
    // 走位这十来秒里可能连上、断开了蓝牙：数拍前再取一次提前量（第三批验收第 3 条）。
    _leadMs = widget.soundLead?.call() ?? 0;
    if (_voiceOn) _readVoiceLead();
    setState(() => _stage = _Stage.countdown);
    if (!_ticker.isActive) _ticker.start();
    await engine.togglePlay();
  }

  /// 引擎刚发出播放命令（倒计时结束前提前发的）：量原视频真正走起来的时刻，开始核对它有没有
  /// 中途停住（BUG-04）。到 B 点、中途停住都要等数完拍、进入录制以后才处理。
  void _onSourcePlay() {
    _log.playCommand = _clock.elapsed;
    final video = _video;
    final session = _session;
    if (video == null || session == null || !_recordingStarted) return;
    final attempt = _attempt;
    final from = _startPoint;
    () async {
      final startedAt = await _measureStart(video, from, session);
      if (!mounted || attempt != _attempt || video != _video) return;
      if (startedAt == null) {
        // 播放器报错了：不是响铃，作废以后就地重新准备（第四批验收第 4 条）。
        if (video.value.hasError) {
          await _voidRecording(
            sourceErrorNotice,
            reason: 'source-error-void',
            reopenAfter: true,
          );
          return;
        }
        // 数完拍原视频一直没走起来：作废，写明原因，不写"手机太忙"（2.4、AC-4）。
        await _voidRecording(
          '原视频放不出来，可能正在响铃，或者别的 App 在出声。等停了再开始',
          reason: 'no-start',
        );
        return;
      }
      _sourceStartedAt = startedAt;
      final lead = _passA(startedAt) - _returnedAt;
      _recordLead = lead < Duration.zero ? Duration.zero : lead;
      _watch?.cancel();
      _watch = Timer.periodic(const Duration(milliseconds: 30), (_) {
        if (!mounted || _stage != _Stage.recording) return;
        // 放到一半播放器报错：时长变成 0，引擎把 B 点也算成 0，不先查的话会当成正常到了 B 点
        // （第四批验收第 5 条）。用最后一次好的位置，保留前面这一段，不到 1 秒的作废。
        if (video.value.hasError) {
          _watch?.cancel();
          final cut = _lastGood ?? from;
          _stopAtStall(cut < from ? from : cut, from, sourceError: true);
          return;
        }
        if (_reachedEnd(video, video.value.position)) {
          _finish();
        } else {
          setState(() {}); // 刷新录制时长
          _checkStall(video, from, session, startedAt);
        }
      });
    }();
  }

  /// 正在打开录像、数拍时点"取消"：停掉引擎（命令已经提前发出去的，原视频停下、跳回起播点），
  /// 停录、删文件，回到可以开始（2.1 第 2 条、2.6）。
  void _cancelCountdown() {
    // 摄像头还在启动：当场排上停录，下一次"开始"一定等它（取消后马上点开始时，旧的那次
    // 启动回来、新的一次开始，谁先谁后说不定，会撞上"已经在录"）。
    final camera = _camera;
    if ((_stage == _Stage.walkIn || _stage == _Stage.opening) &&
        _cameraStarting &&
        !_cameraReady &&
        camera != null) {
      _stopAndDelete(camera).then((ok) {
        if (!ok) _reopenAfterStopFailure(camera);
      });
    }
    _logTake('cancel');
    _attempt++;
    _cancelTicks();
    _stopVoice();
    _ticker.stop();
    _watch?.cancel();
    _engine?.stop();
    // 停录没成功的：放掉摄像头重新准备（2.5），不然再点"开始"是"已经在录"。
    _abortRecording().then((ok) {
      if (!ok && camera != null) _reopenAfterStopFailure(camera);
    });
    _blockOptionsAfterCancel();
    setState(() => _stage = _Stage.ready);
  }

  /// 停掉当前摄像头上的录像并删掉文件（排在这台摄像头的上一件事后面，最多等 [recordStopTimeout]）。
  /// 返回停没停成：停录报错、或者 [recordStopTimeout] 没停下来的是 false，这台摄像头要放掉、
  /// 重新准备（2.5，[_reopenAfterStopFailure]）。
  Future<bool> _stopAndDelete(CameraController camera) {
    final before = _cameraBusy;
    final ok = Completer<bool>();
    _cameraBusy = () async {
      try {
        await before;
        if (!_stopPending(camera)) {
          ok.complete(true);
          return;
        }
        final f = await _stopWithin(camera);
        deleteRecording(f.path);
        ok.complete(true);
      } catch (e) {
        TestLog.instance.add(TestLog.error, '停录没成功（取消、作废时）：$e');
        if (!ok.isCompleted) ok.complete(false);
      }
    }();
    return ok.future;
  }

  /// 取消、作废、放弃这一条时停录没成功：放掉这台摄像头、重新准备，好了再出"开始"（2.5）。
  /// 直接回到"开始"的话，再点就是"已经在录"。
  void _reopenAfterStopFailure(CameraController camera, [String? notice]) {
    if (!mounted || camera != _camera) return;
    _reopen(
      reason: 'stop-failed',
      notice: notice ?? '刚才的录像没能停下来，已经重新打开摄像头，请再点一次"开始"',
      reopening: '正在重新打开摄像头…',
    );
  }

  /// 原视频的播放器报错了（解码器被系统收走等）：报错以后插件把它当成没初始化，`play`、`seekTo`
  /// 都直接返回，再点多少次"开始"都放不出来。就地重新准备（第四批验收第 4 条）。
  static const String sourceErrorNotice = '原视频刚才停掉了，已经重新打开，请再点一次"开始"';

  void _reopenAfterSourceError([String notice = sourceErrorNotice]) {
    if (!mounted) return;
    _reopen(reason: 'source-error', notice: notice, reopening: '正在重新打开原视频…');
  }

  /// 放掉摄像头和播放器、重新准备；好了以后按钮上面写 [notice]，转圈时下面写 [reopening]。
  void _reopen({
    required String reason,
    required String notice,
    required String reopening,
  }) {
    _logTake(reason);
    _pendingNotice = notice;
    _reopening = reopening;
    _voiding = false;
    _suspend();
    _interrupted = false;
    _interruptedEarly = false;
    final state = WidgetsBinding.instance.lifecycleState;
    if (state == null || state == AppLifecycleState.resumed) {
      _suspended = false;
      _prepare();
    }
  }

  /// 到 B 点了，或者原视频放完了（B 点就是结尾时）。
  bool _reachedEnd(VideoPlayerController video, Duration pos) {
    final d = video.value.duration;
    // B 点就是结尾时，引擎在结尾前一点自己停下（OPT-10：引擎放原视频）。
    if (_engine?.phase == PracticePhase.finished) return true;
    return pos >= widget.b ||
        video.value.isCompleted ||
        (d > Duration.zero && pos >= d - const Duration(milliseconds: 100));
  }

  /// 录制中核对原视频的位置（BUG-04 1.3、2.3）：应该在"开播位置 +（现在 − 开播时刻）× 速度"。
  /// 来电、闹钟时系统会把原视频暂停，铃声停了又自己接着放，录像却一直在录，之后全部错开。
  /// 落后或超前 [stallLimit] 以上、或者播放器报告停了，连续 [offLimit] 次，就到此为止：
  /// 只保留出问题之前的部分。
  Future<void> _checkStall(
    VideoPlayerController video,
    Duration from,
    Stopwatch session,
    Duration startedAt,
  ) async {
    if (_checkingStall || _stage != _Stage.recording) return;
    _checkingStall = true;
    try {
      // 用发出查询之前的时刻算该在哪：回包慢不会被当成落后（验收第 6 条）。
      final asked = session.elapsed;
      final pos = await video.position ?? video.value.position;
      if (!mounted || _stage != _Stage.recording) return;
      // 正常放完（B 点就是结尾）不算中途停住（验收第 8 条）。
      if (_reachedEnd(video, pos)) return;
      // 开播后头 [warmup]：手机最忙，读数可能是旧的、查询来回可能很慢（第三轮验收 R8）。
      // 来回慢的读数不用。
      final warm = asked - startedAt < warmup;
      if (warm && session.elapsed - asked > fastQuery) return;
      final last = _lastAsked;
      _lastAsked = asked;
      final playing = video.value.isPlaying;
      // 位置和上次查到的一样：手机忙时播放器会有 0.15～0.2 秒不更新位置、过后一下补齐，
      // 声音画面其实没停（第三轮验收）。先不下结论，基准也不跟，等它再动了再比；一直不动
      // 超过 [frozenLimit] 才算停住。
      if (playing && pos == _lastPos) {
        final since = _frozenSince ??= last ?? asked;
        _frozenAt ??= pos;
        if (asked - since > frozenLimit) {
          // 播放器一直说在放、只是位置不动：手机太忙（2.4）。
          await _stopAtStall(pos < from ? from : pos, from, interrupted: false);
        }
        return;
      }
      _lastPos = pos;
      _frozenSince = null;
      final expected = from + _scale(asked - startedAt, widget.speed);
      final raw = _scale(pos - expected, 1 / widget.speed);
      if (warm && playing && (!_haveBase || raw > _track)) {
        // 播放器只会晚报位置、不会早报：头 [warmup] 里第一个来回快的读数直接当基准
        // （开播时刻可能估晚或估早，正负都行），之后有更靠前的马上跟到它。往后落的照旧
        // 每秒最多跟 [trackRate] 秒，真停照样查得出。
        _track = raw;
        _haveBase = true;
        _offCount = 0;
        _lastGood = pos;
        _frozenAt = null;
        return;
      }
      final off = raw - _track;
      final behind = off < -stallLimit;
      // 超前也算（例如原视频自己往前跳了），验收第 7 条。
      final ahead = off > stallLimit + _queryAllowance(session, asked);
      if (!behind && !ahead && playing) {
        // 正常：基准慢慢跟着走（每秒最多 [trackRate] 秒）。不正常时不跟，免得真停一次
        // 把对齐带偏（第三轮验收）。
        if (last != null) {
          final step = _scale(asked - last, trackRate);
          final d = raw - _track;
          _track += d > step ? step : (d < -step ? -step : d);
        }
        _offCount = 0;
        _lastGood = pos;
        _frozenAt = null;
        return;
      }
      if (++_offCount < offLimit) return;
      // 落后（停住）：截到停住的地方（停过时就是不动的那个位置）；超前（跳走）：截到
      // 上一次正常的位置。
      final cut = behind ? (_frozenAt ?? pos) : (_lastGood ?? from);
      // 原因要在 App 自己暂停原视频之前看（2.4）：播放器报告停了、又不在缓冲，是被系统停的
      // （来电、闹钟、别的 App 出声）；在缓冲，或者没报停、只是落后、跳走了，是手机太忙。
      final interrupted = !playing && !video.value.isBuffering;
      await _stopAtStall(
        cut < from ? from : cut,
        from,
        interrupted: interrupted,
      );
    } finally {
      _checkingStall = false;
    }
  }

  /// 查询回来得慢时，位置会比"发出时该在的位置"多走一段，这段不算超前。
  Duration _queryAllowance(Stopwatch session, Duration asked) =>
      session.elapsed - asked;

  /// 连续这么多次不对才停（单次回包慢、一下小抖动不算，验收第 6 条）。
  static const int offLimit = 3;

  /// 原视频中途停住了：停在 [stalledAt]（原视频的位置）。保留的长度从 A 点算（提前进入的那一段
  /// 不进成品，OPT-10 2.1 第 5 条）。
  /// [interrupted]：被系统停的（来电、闹钟、别的 App 出声）；否则是手机太忙（2.4）。
  /// [sourceError]：原视频的播放器报错了（第四批验收第 5 条）。
  Future<void> _stopAtStall(
    Duration stalledAt,
    Duration from, {
    bool interrupted = false,
    bool sourceError = false,
  }) async {
    final kept = _scale(stalledAt - widget.a, 1 / widget.speed);
    final secs = (kept.isNegative ? 0 : kept.inMilliseconds / 1000)
        .toStringAsFixed(1);
    // 作废时往下取到 0.1 秒：不到 1 秒的不显示成"1.0 秒"（验收第一批第 11 条）。
    final short = (kept.isNegative ? 0 : kept.inMilliseconds ~/ 100 / 10)
        .toStringAsFixed(1);
    if (sourceError) {
      if (kept >= minKept) {
        await _finish(
          cutAt: stalledAt,
          notice: '原视频放到一半出错了，只保留了前面这一段',
          reason: 'source-error',
        );
      } else {
        await _voidRecording(
          '原视频放到一半出错了，这条作废了。已经重新打开，请再点一次"开始"',
          reason: 'source-error-void',
          reopenAfter: true,
        );
      }
      return;
    }
    if (kept >= minKept) {
      await _finish(
        cutAt: stalledAt,
        notice: interrupted
            ? '录到第 $secs 秒时被打断了（来电、闹钟，或者别的 App 出声），只保留了前面这一段'
            : '手机太忙，原视频卡了一下，只保留了前面这一段。关掉别的 App 再录一次',
        reason: interrupted ? 'interrupted' : 'busy',
      );
      return;
    }
    // 太短（包括还没到 A 点），没有意义：作废，回到可以重新开始，按钮上面写同样的原因。
    await _voidRecording(
      interrupted
          ? '录到第 $short 秒时被打断了（来电、闹钟，或者别的 App 出声），这条作废了，请重新开始'
          : '手机太忙，原视频卡了一下，这条作废了。关掉别的 App 再录一次',
      reason: interrupted ? 'interrupted-void' : 'busy-void',
    );
  }

  /// 正在作废这一条（[_voidRecording]），按钮写"正在停止…"。
  bool _voiding = false;

  /// 作废途中切到后台了：做完以后放掉摄像头，回来重新准备。
  bool _leftWhileVoiding = false;

  /// 作废这一条：停引擎、停录、删文件，原视频回到起播点，留在录制页写明原因（2.1 第 5 条）。
  /// 一进来就当场停音乐、按钮不能再点（阶段改成 finishing），同一条录像只停一次摄像头
  /// （产品经理验收第一批第 1 条：满 1 秒前后各点一下"提前结束"会停两次，camerax 里没等到结束
  /// 事件的那次一直挂着，后面几条都报"保存录像超时"）。
  /// [reopenAfter]：做完以后放掉摄像头和播放器重新准备（原视频的播放器报错了）。
  Future<void> _voidRecording(
    String notice, {
    String reason = 'void',
    bool reopenAfter = false,
  }) async {
    if (_voiding) return;
    _logTake(reason);
    _voiding = true;
    _leftWhileVoiding = false;
    final began = _clock.elapsed;
    _watch?.cancel();
    _ticker.stop();
    _cancelTicks();
    _stopVoice();
    _attempt++;
    final video = _video;
    if (mounted) setState(() => _stage = _Stage.finishing);
    try {
      await video?.pause();
    } catch (_) {}
    final camera = _camera;
    final stopped = await _abortRecording();
    final engine = _engine;
    try {
      await engine?.stop();
      await engine?.seek(_startPoint);
    } catch (_) {}
    // 从点下去算至少 0.5 秒再变回"开始"：双击"提前结束"的第二下不能点在"开始"上又录一条
    // （验收第一批修改的第 2 条）。
    final rest = const Duration(milliseconds: 500) - (_clock.elapsed - began);
    if (rest > Duration.zero) await Future<void>.delayed(rest);
    _voiding = false;
    if (!mounted) return;
    if (!stopped && camera != null && camera == _camera) {
      // 停录没成功：放掉摄像头重新准备，好了再出"开始"，按钮上面写作废的原因（2.5）。
      _reopenAfterStopFailure(camera, notice);
      return;
    }
    if (reopenAfter) {
      _reopenAfterSourceError(notice);
      return;
    }
    setState(() {
      _stage = _Stage.ready;
      // 写在按钮上面，不用会盖住"开始"的提示条（验收第 11 条）。
      _notice = notice;
    });
    if (_leftWhileVoiding) {
      // 作废途中切走过：摄像头可能已经被系统收走，放掉重新准备（不然回来是黑屏）。
      _leftWhileVoiding = false;
      _suspend();
      final state = WidgetsBinding.instance.lifecycleState;
      if (state == null || state == AppLifecycleState.resumed) {
        _suspended = false;
        _prepare();
      }
    }
  }

  static Duration _scale(Duration d, double k) =>
      Duration(microseconds: (d.inMicroseconds * k).round());

  /// 原视频真正动起来的时刻（[clock] 上的时间）。
  ///
  /// `play()` 返回不代表画面已经在走，所以反复查询播放位置，直到它第一次真正前进，
  /// 再用前进了多少倒推出开始的时刻。2 秒还没动返回 null：原视频放不出来（2.4）。
  Future<Duration?> _measureStart(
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
    return null;
  }

  /// 中途失败或切到后台：停掉录像并删掉临时文件。
  /// 返回停没停成（没在录的算成）。
  Future<bool> _abortRecording() async {
    _watch?.cancel();
    final camera = _camera;
    if (!_recordingStarted || camera == null) return true;
    _recordingStarted = false;
    final ok = _stopAndDelete(camera);
    await _cameraBusy;
    return ok;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 来电、切到别的 App：摄像头必须释放。录到一半的作废，回来后重新准备。
    // 准备阶段系统弹权限框也会触发 inactive，所以那时不处理。
    final leaving =
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        (state == AppLifecycleState.inactive &&
            (_stage == _Stage.walkIn ||
                _stage == _Stage.opening ||
                _stage == _Stage.countdown ||
                _stage == _Stage.recording));
    // 正在作废：记下来，做完以后放掉摄像头、回来重新准备（验收第一批第 1 条）。
    if (_voiding && (leaving || state == AppLifecycleState.inactive)) {
      _leftWhileVoiding = true;
    }
    // 正在保存录像时不打断：停录已经在进行，再去停一次会把这条录像丢掉（BUG-04 1.5 d）。
    if (leaving &&
        !_suspended &&
        _stage != _Stage.preparing &&
        _stage != _Stage.finishing) {
      _suspend();
    } else if (state == AppLifecycleState.resumed && _suspended) {
      _suspended = false;
      _prepare();
    } else if (state == AppLifecycleState.resumed && _stage == _Stage.ready) {
      // 去清了空间再回来：不用退出这一页就恢复（BUG-11 2.2）。
      unawaited(_checkSpace());
    }
  }

  /// [busyLimit]：释放时最多等"开始录制"返回多久（摄像头太慢被放弃的已经等过 5 秒，再等 4 秒，
  /// 新的一页等释放链的 10 秒之内一定放完，第四批验收第 2 条）。
  void _suspend({Duration busyLimit = recordStopTimeout}) {
    _logTake('left');
    _suspended = true;
    _attempt++;
    _cancelTicks();
    _stopVoice();
    _ticker.stop();
    _watch?.cancel();
    if (_stage == _Stage.recording) _interrupted = true;
    // 走位、正在打开录像、数拍时被切走、来电盖住整屏：回来写"还没开始录"（2.4）。
    if (_counting) _interruptedEarly = true;
    // 播放命令可能已经提前发出去了：先停下（第 5 条）。播放器要放掉，引擎跟着它走；
    // 回来重新准备时再建。
    _video?.pause().catchError((Object _) {});
    _engine?.dispose();
    _engine = null;
    // 这一套摄像头、播放器交给释放链：先等"开始录制"、停录做完，再释放；很快切回来时
    // _prepare 会等它放完再建新的（BUG-04 1.5 b、验收第 4 条）。
    _release(_camera, _video, _cameraBusy, busyLimit: busyLimit);
    _camera = null;
    _video = null;
    // 等"开始录制"的事已经交给释放链了：这一页不用再等它（不然这时按返回再进来，离开时
    // 又白等一轮 [recordStopTimeout]，第三批验收第 2 条）。
    _cameraBusy = Future<void>.value();
    _recordingStarted = false;
    if (mounted) setState(() => _stage = _Stage.preparing);
  }

  /// 结束录制，进入对比页。[cutAt]：原视频中途停住的位置，只用到这里；
  /// [notice]：进对比页后提示一下；[early]：点了"提前结束"（A 点以后不到 1 秒的作废）。
  Future<void> _finish({
    Duration? cutAt,
    String? notice,
    bool early = false,
    String reason = 'b',
  }) async {
    if (_stage != _Stage.recording) return;
    _watch?.cancel();
    _ticker.stop();
    _stopVoice();
    final video = _video!;
    final camera = _camera!;
    if (early && _recordedFromA < minKept) {
      await _voidRecording(
        'A 点以后还不到 1 秒就结束了，这条作废了，请重新开始',
        reason: 'early-void',
      );
      return;
    }
    setState(() => _stage = _Stage.finishing);
    try {
      // 先停下、记下停在哪、录了多久，再让引擎动（OPT-10：引擎到 B 点会跳到 B 点）。
      await video.pause();
      var end = cutAt ?? await video.position ?? video.value.position;
      if (end > widget.b) end = widget.b;
      // 停录的时刻：录像文件的时长就是从第 0 帧到这里（BUG-04 1.1）。
      final stopAt = _session?.elapsed;
      // 开播时刻按跟到最后的基准修正：最后的位置比刚开播那一下估得准（第二轮验收）。
      // 对比页只看 A 点以后的：用原视频经过 A 点的时刻（2.6）。
      final started = _sourceStartedAt == null
          ? null
          : _passA(_sourceStartedAt! - _track);
      if (started != null) {
        final lead = started - _returnedAt;
        _recordLead = lead < Duration.zero ? Duration.zero : lead;
      }
      // 停录最多等 [recordStopTimeout]，超时进失败页（验收第 3 条）。
      final file = await _stopWithin(camera);
      _recordingStarted = false;
      _logTake(
        early ? 'early' : reason,
        stop: stopAt,
        trim: _recordLead,
        sourceSpan: _scale(end - widget.a, 1 / widget.speed),
        recordingSpan: stopAt != null && started != null
            ? stopAt - started
            : null,
      );
      if (!mounted) {
        deleteRecording(file.path);
        return;
      }
      // 去对比页后马上点"重录"也一样：先占位，新的录制页等这一页放完摄像头再建。
      _reserve();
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
            sourceRunUntilStop: stopAt != null && started != null
                ? stopAt - started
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
              grid: widget.grid,
              soundLead: widget.soundLead,
              metronome: widget.metronome,
              click: widget.click,
              voice: _voice, // 重录保持刚才的选择（2.2）
            ),
          ),
        ),
      );
    } on TimeoutException {
      _recordingStarted = false;
      _logTake('save-timeout');
      _failAndRelease('保存录像超时了，这条没能保存。请点"重试"重新准备。', deletePath: _takePath);
    } catch (e) {
      // 停录报错：和超时一样放掉摄像头、写中文、给"重试"，英文只进日志（第四批验收）。
      _recordingStarted = false;
      debugPrint('DanceCoach record stop failed: $e');
      TestLog.instance.add(TestLog.error, '停录失败：$e');
      _logTake('save-failed');
      final full = await RecordFiles.isNoSpace(e);
      if (!mounted) return;
      _failAndRelease(
        full ? noSpaceRecording : '这条录像没能保存。请点"重试"重新准备。',
        deletePath: _takePath,
      );
    }
  }

  /// 摄像头多半已经不能用了：放掉摄像头和播放器，写 [message]，点"重试"重新准备（2.5），
  /// 不用退出这一页。
  void _failAndRelease(String message, {String? deletePath}) {
    _watch?.cancel();
    _engine?.dispose();
    _engine = null;
    _release(_camera, _video, _cameraBusy);
    // 空间满了没存下来的半截文件：摄像头放掉以后删掉（BUG-11 2.3）。
    if (deletePath != null) {
      _releaseChain = _releaseChain.whenComplete(
        () => deleteRecording(deletePath),
      );
    }
    _camera = null;
    _video = null;
    _cameraBusy = Future<void>.value();
    _recordingStarted = false;
    _fail(message, retry: true);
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
      onPopInvokedWithResult: (didPop, _) {
        // 按返回的那一刻就停掉倒计时：退场动画期间不能再开录（验收第 3 条）。
        if (didPop) {
          _logTake('back');
          _attempt++;
          _cancelTicks();
          _stopVoice();
          _ticker.stop();
          // 按住返回手势很久才松手（Android 16）：别当成中途停住去收尾（第 3 条）。
          _watch?.cancel();
          // 播放命令可能已经提前发出去了：停下，不然回到练习页音乐还会响一会儿（第 5 条）。
          _engine?.stop();
          _video?.pause().catchError((Object _) {});
          // 退场动画放完才 dispose；先在释放链上占位，马上又点进来的新页面会等旧的放完。
          _reserve();
        }
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: darkNavBarStyle, // 黑底，底部三个键用浅色（OPT-14 2.3）
        child: Scaffold(
          backgroundColor: Colors.black,
          body: SafeArea(
            child: Stack(
              children: [
                if (ready)
                  Column(
                    children: [
                      // 走位、正在打开录像、数拍时，数字和按钮都放在上半屏原视频这边，
                      // 预览上什么都不压、也不变暗（2.3、AC-3）。
                      Expanded(
                        child: Stack(
                          children: [
                            Positioned.fill(child: _sourceView(video)),
                            if (_counting)
                              Positioned.fill(child: _countPanel()),
                            if (_stage == _Stage.ready)
                              Positioned.fill(
                                child: IgnorePointer(
                                  ignoring: _optionsBlocked,
                                  child: _readyOptions(),
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 2),
                      Expanded(child: _cameraView(camera)),
                    ],
                  ),
                if (_stage == _Stage.preparing)
                  Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const CircularProgressIndicator(),
                        if (_reopening ?? _waitingOldText case final text?)
                          Padding(
                            padding: const EdgeInsets.only(top: 16),
                            child: Text(
                              text,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 18,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                if (_stage == _Stage.failed) _failedView(),
                // 标题栏底下垫一层渐变的暗色：竖屏、很亮的原视频上白字也看得清（第四批验收）。
                const Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: 64,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          // 先保持 60% 到标题字的下沿再变淡：纯白视频上白字也有 5.7 : 1（OPT-14）。
                          colors: [
                            Color(0x99000000),
                            Color(0x99000000),
                            Color(0x00000000),
                          ],
                          stops: [0, 0.6, 1],
                        ),
                      ),
                    ),
                  ),
                ),
                _topBar(),
                if (ready && !_counting) _bottomBar(skin),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 走位、正在打开录像、数拍：这时底下的按钮条收起来，数字和按钮在上半屏。
  bool get _counting =>
      _stage == _Stage.walkIn ||
      _stage == _Stage.opening ||
      _stage == _Stage.countdown;

  /// 上半屏的大数字和"马上开始""取消"（2.3）。小字四套皮肤都一样：走位写"走到镜头前"，
  /// 数拍写"准备"。
  Widget _countPanel() {
    final (number, caption) = switch (_stage) {
      _Stage.walkIn => (_shownWalk, '走到镜头前'),
      _Stage.countdown => (_countText(), '准备'),
      _ => ('', '正在打开录像…'),
    };
    // 底色铺满整个上半屏，按钮那一条也盖上（竖视频不会露出一条亮的，第三批验收第 6 条）；
    // 字让开顶上的标题栏和底下的按钮。
    return Stack(
      children: [
        Positioned.fill(
          child: CountdownOverlay(
            number: number,
            caption: caption,
            clearTop: 52,
            clearBottom: 64,
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 8,
          child: Wrap(
            spacing: 12,
            alignment: WrapAlignment.center,
            children: [
              // 不走位时"马上开始"不见了，但位置留着：几个阶段里"取消"一直在同一个地方，
              // 连点"马上开始"时第二下不会落在挪过来的"取消"上（产品经理验收 2c9081a）。
              Visibility(
                visible: _stage == _Stage.walkIn,
                maintainSize: true,
                maintainAnimation: true,
                maintainState: true,
                child: FilledButton.icon(
                  key: const ValueKey('record-skip-walk'),
                  onPressed: _stage == _Stage.walkIn ? _skipWalk : null,
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('马上开始'),
                ),
              ),
              FilledButton.tonalIcon(
                key: const ValueKey('record-cancel'),
                onPressed: _cancelCountdown,
                icon: const Icon(Icons.close),
                label: const Text('取消'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 倒计时显示的数：按拍数的是真实拍号（"五六七八"接"一"），按秒数的是剩几秒；
  /// 字要提前念、还在等时不显示（2.1 第 3 条）。
  String _countText() {
    final e = _engine;
    // 引擎已经不在倒计时（按秒数完的那一下）：不显示，不然会闪一下"0"（验收第一批第 4 条）。
    if (e == null || e.countdownWaiting) return '';
    if (e.phase != PracticePhase.countdown) return '';
    if (e.countdownByBeats) return '${e.countdownNumber ?? ''}';
    return '${e.countdownRemaining}';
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
      // 标题占剩下的地方（放不下才省略），"录制中"那块靠右、不参加分配，最宽六成（产品经理验收
      // 259ea48：原来标题和它按 1 : 3 分，411 宽的手机上标题被截成"录制…"）。字号很大、屏幕窄时
      // 宁可标题短，别截"录制中 0:01.9"。
      child: LayoutBuilder(
        builder: (context, box) => Row(
          children: [
            IconButton(
              icon: const Icon(Icons.arrow_back),
              color: Colors.white,
              tooltip: '返回',
              onPressed: recording || _stage == _Stage.finishing
                  ? null
                  : () => Navigator.of(context).maybePop(),
            ),
            const Expanded(
              child: Text(
                '录制对比',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (recording)
              ConstrainedBox(
                key: const ValueKey('record-badge'),
                constraints: BoxConstraints(maxWidth: box.maxWidth * 0.6),
                child: DecoratedBox(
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
                        const Icon(
                          Icons.circle,
                          color: Colors.redAccent,
                          size: 12,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            '录制中 ${formatTime(_recordedFromA)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 还没点"开始"时的"走位""报数"两行：放在上半屏原视频那边的底部，不挡预览（第三批验收第 5 条）。
  Widget _readyOptions() {
    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 走位时间（2.3）：点"开始"后先留这么久走到镜头前，会记住。

            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(12),
              ),
              // 小屏放不下时整行缩小一点，不换行。
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('走位', style: TextStyle(color: Colors.white)),
                    const SizedBox(width: 8),
                    for (final s in const [0, 5, 10, 20])
                      Padding(
                        padding: const EdgeInsets.only(left: 4),
                        child: ChoiceChip(
                          key: ValueKey('record-walk-$s'),
                          label: Text('$s 秒'),
                          selected: _walkInSec == s,
                          onSelected: (_) => _setWalkIn(s),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            // 录制页的"报数"开关（2.2）：进来时和练习页一样，可以关、也可以开；没有网格时不显示。
            // 点"报数"两个字也能切换，读屏念"报数，开关"（第二批验收第 3 条）；声音没载入成功时
            // 开关变灰、写练习页那句提示（第 2 条）。
            if (_canVoice)
              ListenableBuilder(
                listenable: widget.click!,
                builder: (context, _) {
                  final failed = _voiceFailed;
                  void toggle(bool v) => setState(() => _voice = v);
                  return Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.only(left: 14, right: 4),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        MergeSemantics(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: failed ? null : () => toggle(!_voice),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  '报数',
                                  style: TextStyle(
                                    color: failed
                                        ? Colors.white54
                                        : Colors.white,
                                  ),
                                ),
                                // 开着报数的人会担心成品里全是"五六七八"（2.2 最后一条、
                                // 第四批验收第 7 条）。
                                const SizedBox(width: 6),
                                const ExcludeSemantics(
                                  child: Text(
                                    '不会录进成品',
                                    style: TextStyle(
                                      color: Colors.white70,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                                Switch(
                                  key: const ValueKey('record-voice'),
                                  value: _voice && !failed,
                                  onChanged: failed ? null : toggle,
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (failed)
                          const Padding(
                            padding: EdgeInsets.only(right: 10, bottom: 8),
                            child: Text(
                              ClickSound.failedMessage,
                              style: TextStyle(color: Colors.white70),
                            ),
                          ),
                      ],
                    ),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _bottomBar(Skin skin) {
    final (
      String label,
      IconData icon,
      VoidCallback? onPressed,
    ) = switch (_stage) {
      // 走位、打开录像、数拍时这一条收起来，"取消"在上半屏（[_countPanel]）。
      // 连录像都放不下时变灰（BUG-11 2.2），清出空间回来自己恢复。
      _Stage.ready => (
        '开始',
        Icons.fiber_manual_record,
        _spaceBlocked ? null : _start,
      ),
      _Stage.recording => ('提前结束', Icons.stop, () => _finish(early: true)),
      _ => (_voiding ? '正在停止…' : '正在保存录像…', Icons.hourglass_top, null),
    };
    // 空间不够时写在最前面（BUG-11 2.2），够的时候什么都不多写。
    final hint = _stage != _Stage.ready
        ? null
        : [
            ?_spaceText,
            _notice ??
                // 两行以内，不挡预览（第三批验收第 5 条）。
                '站远点，拍到全身。从 ${formatTime(_startPoint)} 播到 '
                    '${formatTime(widget.b)}（${formatSpeed(widget.speed)}）。',
          ].join('\n');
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
            Wrap(
              spacing: 12,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                if (_canRetry)
                  FilledButton(
                    onPressed: _retryPrepare,
                    child: const Text('重试'),
                  ),
                OutlinedButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  child: const Text('返回'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 录一段大约要多少空间（BUG-11 2.2）。
class RecordPageSpace {
  RecordPageSpace._();

  static const int _mb = 1024 * 1024;

  /// 按实际放多久算（起播点 [from] 到 B 点 [to] ÷ [speed]），录像还要加上开录到第一拍之间的
  /// 几秒。录像每秒 2 MB、对比视频每秒 1 MB、存进相册又是每秒 1 MB，最后再留 100 MB。15 秒的
  /// 段落约 170 MB，3 分钟的整首约 830 MB。**这几个数是估的**，真手机上录过以后改准。
  /// [record] 是只算录像那一份。
  static ({int record, int total}) needed({
    required Duration from,
    required Duration to,
    required double speed,
  }) {
    final play = (to - from).inMilliseconds / 1000 / speed;
    const lead = 5.0; // 开录到第一拍：走位最后 3 秒 + 数拍
    final record = ((play + lead) * 2 * _mb).round();
    final total = record + (play * 2 * _mb).round() + 100 * _mb;
    return (record: record, total: total);
  }
}
