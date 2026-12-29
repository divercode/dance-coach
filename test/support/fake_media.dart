// 假摄像头、假播放器、假原生通道（BUG-04 录制对比的测试用）。
//
// 时间全部用 widget 测试的假时钟（`tester.binding.clock`），`tester.pump(时长)` 往前走。
import 'dart:async';
import 'dart:io';

import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:clock/clock.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/compare/record_files.dart';
import 'package:dance_coach/compare/record_page.dart';
import 'package:dance_coach/tick_sound.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

String _norm(String p) => p.replaceAll('\\', '/').toLowerCase();

/// 这个测试进程自己的临时目录：并行跑的测试文件、假时钟时间相同时，录像文件不会重名互删。
/// 假的缓存目录（BUG-11）。
final Directory fakeCacheDir = Directory.systemTemp.createTempSync(
  'dance_cache_',
);

/// 清缓存：把缓存目录里的文件全删掉（系统空间少时每分钟一次）。
void clearFakeCache() {
  for (final f in fakeCacheDir.listSync()) {
    try {
      f.deleteSync(recursive: true);
    } catch (_) {}
  }
}

final Directory fakeTempDir = Directory.systemTemp.createTempSync(
  'dance_fake_',
);

/// 录像文件的时长（假摄像头写，假播放器读）。
final Map<String, Duration> fakeFileDurations = {};

/// 假摄像头：`startVideoCapturing` 先等 [firstFrameDelay] 拍到第一帧（录像的第 0 秒），
/// 再等 [returnDelay] 才返回——真机上插件要等第一帧写进文件才返回（BUG-04 1.1）。
class FakeCamera extends CameraPlatform {
  FakeCamera(this.clock, {this.frontCamera = true});

  final Clock clock;
  final bool frontCamera;
  Duration firstFrameDelay = const Duration(milliseconds: 60);
  Duration returnDelay = Duration.zero;

  /// 打开摄像头时报错（真机上见过 IllegalStateException）。
  bool failInit = false;
  Duration initDelay = Duration.zero;

  /// 初始化一直不返回（OPT-10 2.5、AC-8）。
  bool initNever = false;

  /// 释放要多久（真插件关摄像头要一会儿）。
  Duration disposeDelay = Duration.zero;

  /// 停录后收尾（写完文件）要多久才返回。
  Duration stopDelay = Duration.zero;

  /// 停录报错（OPT-10 2.5），报的话是 [stopErrorMessage]。
  bool stopFails = false;
  String stopErrorMessage = '停录失败';

  /// 开始录制时报这个错（BUG-11 UT-09，例如 error code 3）。
  String? startError;

  /// 同一条录像被叫停了两次的次数（第二次永远不返回）。
  int doubleStops = 0;
  int _stoppedRecording = -1;
  String? _outPath;

  /// 录像的第 0 帧、停录的时刻。
  DateTime? frame0;
  DateTime? stoppedAt;
  bool recording = false;
  int starts = 0;

  /// "开始录制"一直不返回（OPT-10 AC-5）。
  bool hangStart = false;

  /// 最近一次让摄像头开始录的时刻（OPT-10 2.3：走位剩 3 秒时）。
  DateTime? startCalledAt;
  int stops = 0;
  int disposed = 0;
  final List<String> files = [];
  int _nextId = 1;
  final _init = StreamController<CameraInitializedEvent>.broadcast();

  /// 摄像头列表要多久才回来。
  Duration listDelay = Duration.zero;

  /// 建好、还没被拆掉的摄像头编号。
  final Set<int> alive = {};
  int created = 0;

  @override
  Future<List<CameraDescription>> availableCameras() async {
    await Future<void>.delayed(listDelay);
    return _list();
  }

  List<CameraDescription> _list() => [
    CameraDescription(
      name: frontCamera ? 'front' : 'back',
      lensDirection: frontCamera
          ? CameraLensDirection.front
          : CameraLensDirection.back,
      sensorOrientation: 270,
    ),
  ];

  @override
  Future<int> createCameraWithSettings(
    CameraDescription cameraDescription,
    MediaSettings? mediaSettings,
  ) async {
    created++;
    final id = _nextId++;
    alive.add(id);
    return id;
  }

  @override
  Stream<CameraInitializedEvent> onCameraInitialized(int cameraId) =>
      _init.stream.where((e) => e.cameraId == cameraId);

  @override
  Stream<CameraErrorEvent> onCameraError(int cameraId) =>
      _never<CameraErrorEvent>();

  @override
  Stream<CameraClosingEvent> onCameraClosing(int cameraId) => _never();

  @override
  Stream<DeviceOrientationChangedEvent> onDeviceOrientationChanged() =>
      _never();

  @override
  Future<void> initializeCamera(
    int cameraId, {
    ImageFormatGroup imageFormatGroup = ImageFormatGroup.unknown,
  }) async {
    if (failInit) {
      throw CameraException(
        'IllegalStateException',
        'java.lang.IllegalStateException: surfaceProducerHandlesCropAndRotation() cannot be called',
      );
    }
    if (initDelay > Duration.zero) await Future<void>.delayed(initDelay);
    if (initNever) return; // 不报"初始化好了"：CameraController.initialize 一直不返回
    scheduleMicrotask(
      () => _init.add(
        CameraInitializedEvent(
          cameraId,
          // 和真的摄像头一样报横着的 1280×720（第三批验收第 7 条：报 1080×1920 时预览在
          // 测试里矮一大截，按钮压在预览上也查不出来）。
          1280,
          720,
          ExposureMode.auto,
          false,
          FocusMode.auto,
          false,
        ),
      ),
    );
  }

  @override
  Future<void> lockCaptureOrientation(
    int cameraId,
    DeviceOrientation orientation,
  ) async {}

  @override
  Widget buildPreview(int cameraId) => alive.contains(cameraId)
      ? SizedBox(key: ValueKey('preview-$cameraId'), width: 90, height: 160)
      : const Text('黑屏');

  @override
  Future<void> startVideoCapturing(VideoCaptureOptions options) async {
    if (recording) {
      throw PlatformException(code: 'busy', message: '已经在录了');
    }
    if (!alive.contains(options.cameraId)) {
      throw PlatformException(code: 'closed', message: '摄像头已经关了');
    }
    if (startError case final e?) {
      throw PlatformException(code: 'videoRecordingFailed', message: e);
    }
    starts++;
    startCalledAt = clock.now();
    // 和 RecordingCameraX 一样，写到录制页说的地方（BUG-11 2.1）。
    _outPath = RecordFiles.nextRecordingPath;
    // 真的 CameraX 一开始录就往这个文件里写（停不下来的，文件也已经有了）。
    if (_outPath case final p?) File(p).writeAsBytesSync([0]);
    if (hangStart) await Completer<void>().future;
    await Future<void>.delayed(firstFrameDelay);
    frame0 = clock.now();
    recording = true;
    await Future<void>.delayed(returnDelay);
  }

  @override
  Future<XFile> stopVideoRecording(int cameraId) async {
    stops++;
    // 和 android_camera_camerax 一样：一条录像只有一个结束事件，同一条停第二次的那次永远等不到
    // （OPT-10 第四批验收第 1 条）。
    if (_stoppedRecording == starts) {
      doubleStops++;
      await Completer<void>().future;
    }
    _stoppedRecording = starts;
    if (stopFails) {
      recording = false;
      throw PlatformException(code: 'stop', message: stopErrorMessage);
    }
    final stop = clock.now();
    stoppedAt = stop;
    recording = false;
    await Future<void>.delayed(stopDelay);
    final f = File(
      _outPath ??
          '${fakeTempDir.path}/fake_rec_${starts}_${stop.microsecondsSinceEpoch}.mp4',
    )..writeAsBytesSync([0, 0, 0, 0]);
    fakeFileDurations[_norm(f.absolute.path)] = stop.difference(frame0!);
    files.add(f.path);
    return XFile(f.path);
  }

  @override
  /// 和真插件一样不看编号：拆掉当前所有摄像头（BUG-04 验收第 4 条）。
  Future<void> dispose(int cameraId) async {
    disposed++;
    if (disposeDelay > Duration.zero) {
      await Future<void>.delayed(disposeDelay);
    }
    alive.clear();
  }
}

/// 假播放器。原视频：`play` 后过 [playLatency] 才真正动起来，然后按速度走；
/// [stallAt] 处停 [stallFor]（模拟来电时原视频被系统暂停又自己接着放，BUG-04 1.3）。
/// 录像文件的时长从 [fakeFileDurations] 里读。
class FakeVideo extends VideoPlayerPlatform {
  FakeVideo(this.clock);

  final Clock clock;
  Duration sourceDuration = const Duration(minutes: 3);
  Duration playLatency = const Duration(milliseconds: 120);
  Duration? stallAt;
  Duration stallFor = Duration.zero;

  /// 停住的那一段播放器报什么（OPT-10 2.4）：'none' 只是位置不动、照样说在放（手机太忙）；
  /// 'paused' 报停了（被系统停的：来电、闹钟、别的 App 出声）；'buffering' 报缓冲、同时报停。
  String stallReports = 'none';

  /// 放到 [jumpAt] 时自己往前跳 [jumpBy]（验收第 7 条）。
  Duration? jumpAt;
  Duration jumpBy = Duration.zero;

  /// 路径里有这段文字的文件打不开（验收第 14 条）。
  String? failOpen;

  /// 打开时一直不返回（OPT-10 2.5、AC-8）。
  bool openNever = false;

  /// 刚开播时报的位置差这么多（正数报得靠前），之后每秒最多修正 10%·经过的时间，直到对上：
  /// Media3 1.11.1 的 AudioTrackPositionTracker 先用手机报的声音延迟估位置，拿到准确时间后
  /// 慢慢改过来（MAX_POSITION_SMOOTHING_SPEED_CHANGE_PERCENT = 10，第二轮验收）。
  Duration correction = Duration.zero;

  /// 播放器忙：开播 [staleFrom] 之后的 [staleFor] 里，报的位置一直是老的，过后一下补齐；
  /// 声音和画面其实没停（模拟器上实测，第三轮验收）。
  Duration? staleFrom;
  Duration staleFor = Duration.zero;
  Duration? _stale;

  /// 刚开播手机最忙：开播后 [startLagFor] 里，报的位置是 [startLag] 之前的（模拟器满负载时实测，
  /// 第三轮验收 R8）；过后就准了。
  Duration startLag = Duration.zero;
  Duration startLagFor = Duration.zero;

  /// 开播 [slowAt] 之后的第一次查询要 [slowFor] 才回来；[slowLate]：位置是快回来时才取的。
  Duration? slowAt;
  Duration slowFor = Duration.zero;
  bool slowLate = false;
  bool _slowDone = false;

  /// 查位置的回包要多久（验收第 6 条）。
  Duration positionDelay = Duration.zero;

  /// 换速度时已经按原来的速度缓冲好的声音（原视频的时长）。真实播放器（ExoPlayer）
  /// 里大约 0.5 秒；`seekTo` 会清掉（BUG-04 验收第 1 条）。
  Duration speedBuffer = const Duration(milliseconds: 500);

  final Map<int, FakePlayer> _players = {};
  int _nextId = 1;

  /// 最近一个打开的原视频（不是录像文件）。
  FakePlayer? get source =>
      _players.values.where((p) => !p.isRecording).lastOrNull;

  /// 原视频的播放器报错（解码器被系统收走，OPT-10 第四批验收第 4、5 条）：从事件流报错，
  /// `VideoPlayerController.value.hasError` 变成 true，之后不再走。
  void failSource() {
    final p = source!;
    p.pause();
    p.events?.addError(PlatformException(code: 'decoder', message: '解码器没了'));
  }

  /// 播放器放掉了几个（OPT-10 2.5：建了一半的原视频播放器也要放掉）。
  int disposedPlayers = 0;

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = _nextId++;
    final uri = options.dataSource.uri ?? '';
    final path = uri.startsWith('file:') ? Uri.parse(uri).toFilePath() : uri;
    final rec = fakeFileDurations[_norm(File(path).absolute.path)];
    _players[id] = FakePlayer(this, rec ?? sourceDuration, rec != null)
      ..failOpen = failOpen != null && uri.contains(failOpen!);
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) {
    final p = _players[playerId]!;
    late final StreamController<VideoEvent> c;
    p.events = c = StreamController<VideoEvent>(
      // 返回当前 zone 里的 Future：默认的取消结果属于根 zone，假时钟里 await 不到。
      onCancel: () => Future<void>.value(),
      onListen: () => scheduleMicrotask(
        // 打不开：和真的播放器一样，建好以后从事件流报错。
        () => openNever
            ? null // 一直不报"打开了"：VideoPlayerController.initialize 一直不返回
            : p.failOpen
            ? c.addError(PlatformException(code: 'open', message: '打不开'))
            : c.add(
                VideoEvent(
                  eventType: VideoEventType.initialized,
                  duration: p.duration,
                  size: const Size(1080, 1920),
                ),
              ),
      ),
    );
    return c.stream;
  }

  /// 最近一次设的"和别的声音混放"（OPT-10 2.4：录制页要写明 false）。
  bool? mixWithOthers;

  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async =>
      this.mixWithOthers = mixWithOthers;
  @override
  Future<void> setPreventsDisplaySleepDuringVideoPlayback(
    int playerId,
    bool preventsDisplaySleepDuringVideoPlayback,
  ) async {}
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async =>
      volumes[playerId] = volume;

  /// 每个播放器最后设的音量（OPT-10 2.2：报数开着时原视频按"音乐音量"）。
  final Map<int, double> volumes = {};

  /// [p] 最后设的音量，没设过是 null。
  double? volumeOf(FakePlayer p) {
    for (final e in _players.entries) {
      if (identical(e.value, p)) return volumes[e.key];
    }
    return null;
  }
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async =>
      _players[playerId]!.setSpeed(speed);
  @override
  Future<void> seekTo(int playerId, Duration position) async {
    seekCalls++;
    _players[playerId]!.seek(position);
  }

  /// 发到"安卓端"的跳转次数（BUG-07 AC-4：速度没变时不多跳）。
  int seekCalls = 0;
  @override
  Future<void> play(int playerId) async => _players[playerId]!.play();
  @override
  Future<void> pause(int playerId) async => _players[playerId]!.pause();
  @override
  Future<Duration> getPosition(int playerId) async {
    final p = _players[playerId]!;
    var pos = p.position;
    final at = p.startedAt;
    if (!p.isRecording &&
        p.playing &&
        at != null &&
        correction != Duration.zero) {
      final run = clock.now().difference(at);
      if (!run.isNegative) {
        final fixed = (run.inMicroseconds * 0.1).round();
        final left = correction.inMicroseconds.abs() - fixed;
        if (left > 0) {
          pos += Duration(microseconds: correction.isNegative ? -left : left);
        }
      }
    }
    if (!p.isRecording && p.playing && at != null) {
      final run = clock.now().difference(at);
      if (!run.isNegative && run < startLagFor) {
        final r = run - startLag;
        pos = p._anchorPos + (r.isNegative ? Duration.zero : r * p.rate);
      }
      final sa = slowAt;
      if (sa != null && run >= sa && !_slowDone) {
        _slowDone = true;
        await Future<void>.delayed(slowFor);
        return slowLate ? p.position : pos;
      }
    }
    final sf = staleFrom;
    if (!p.isRecording && p.playing && at != null && sf != null) {
      final run = clock.now().difference(at);
      if (run >= sf && run < sf + staleFor) {
        pos = _stale ??= pos;
      }
    }
    if (positionDelay > Duration.zero) {
      await Future<void>.delayed(positionDelay);
    }
    return pos;
  }

  @override
  Future<void> dispose(int playerId) async {
    if (_players.remove(playerId) != null) disposedPlayers++;
  }

  @override
  Widget buildViewWithOptions(VideoViewOptions options) =>
      const SizedBox(width: 90, height: 160);
}

class FakePlayer {
  FakePlayer(this.v, this.duration, this.isRecording);
  final FakeVideo v;
  final Duration duration;
  final bool isRecording;

  /// 打开时报错（验收第 14 条）。
  bool failOpen = false;

  /// 现在按什么速度放。
  double rate = 1;

  /// 新速度要等已经缓冲的声音放完才生效（[FakeVideo.speedBuffer]）：放到 [_switchPos] 后换成 [_pending]。
  double? _pending;
  Duration _switchPos = Duration.zero;

  Duration _base = Duration.zero;

  /// 正在放：从 [_anchorTime] 起、从 [_anchorPos] 开始走（[_anchorTime] 可能在将来：起播延迟）。
  DateTime? _anchorTime;
  Duration _anchorPos = Duration.zero;

  /// 原视频真正开始走的时刻（play + 延迟）。
  DateTime? startedAt;

  bool get playing => _anchorTime != null;

  static Duration _us(double us) => Duration(microseconds: us.round());

  /// 从锚点起走了 [run]（真实时间）后的位置（不算中途停住）。
  Duration _media(Duration run) {
    final p = _pending;
    if (p == null) return _anchorPos + run * rate;
    final tSwitch = _us((_switchPos - _anchorPos).inMicroseconds / rate);
    if (run <= tSwitch) return _anchorPos + run * rate;
    return _switchPos + (run - tSwitch) * p;
  }

  /// 走到 [pos] 要多久（[_media] 的反函数）。
  Duration _timeTo(Duration pos) {
    final p = _pending;
    if (p == null || pos <= _switchPos) {
      return _us((pos - _anchorPos).inMicroseconds / rate);
    }
    final tSwitch = _us((_switchPos - _anchorPos).inMicroseconds / rate);
    return tSwitch + _us((pos - _switchPos).inMicroseconds / p);
  }

  Duration get position {
    final at = _anchorTime;
    if (at == null) return _base;
    var run = v.clock.now().difference(at);
    if (run.isNegative) return _anchorPos;
    final s = v.stallAt;
    if (!isRecording && s != null && _anchorPos < s) {
      final ts = _timeTo(s);
      if (run > ts) {
        final after = run - v.stallFor;
        run = after > ts ? after : ts;
      }
    }
    var pos = _media(run);
    final j = v.jumpAt;
    if (!isRecording && j != null && _anchorPos < j && pos >= j) {
      pos += v.jumpBy;
    }
    return pos > duration ? duration : pos;
  }

  /// 放过了换速度的位置，就把新速度当成现在的速度。
  void _commitIfPassed(Duration pos) {
    if (_pending != null && pos >= _switchPos) {
      rate = _pending!;
      _pending = null;
    }
  }

  void setSpeed(double speed) {
    final now = v.clock.now();
    final at = _anchorTime;
    final pos = position;
    _commitIfPassed(pos);
    if (at != null && !now.isBefore(at)) {
      _anchorTime = now;
      _anchorPos = pos;
    }
    if (speed == (_pending ?? rate)) return;
    if (isRecording) {
      rate = speed;
      return;
    }
    // 已经缓冲的一段声音还按原来的速度放完。
    _pending = speed;
    _switchPos = (at == null ? _base : pos) + v.speedBuffer;
  }

  void seek(Duration p) {
    // Media3 1.11.1：跳到和当前位置同一毫秒时什么都不做，不清缓冲（产品经理反编译看过）。
    if (p.inMilliseconds == position.inMilliseconds) return;
    // 跳转会清掉缓冲，新速度马上生效。
    if (_pending != null) {
      rate = _pending!;
      _pending = null;
    }
    _base = p;
    if (_anchorTime != null) {
      _anchorTime = v.clock.now();
      _anchorPos = p;
    }
  }

  /// 事件流（报停、报缓冲用）。
  StreamController<VideoEvent>? events;
  final List<Timer> _stallTimers = [];

  void play() {
    _anchorTime = v.clock.now().add(
      isRecording ? Duration.zero : v.playLatency,
    );
    _anchorPos = _base;
    startedAt = _anchorTime;
    _scheduleStallEvents();
  }

  /// 停住那一段的开头、结尾按 [FakeVideo.stallReports] 报事件。
  void _scheduleStallEvents() {
    final s = v.stallAt;
    final kind = v.stallReports;
    final at = _anchorTime;
    if (isRecording || s == null || at == null || kind == 'none') return;
    if (_anchorPos >= s) return;
    void send(VideoEvent e) {
      final c = events;
      if (c != null && !c.isClosed) c.add(e);
    }

    final begin = at.add(_timeTo(s)).difference(v.clock.now());
    _stallTimers.add(
      Timer(begin, () {
        if (kind == 'buffering') {
          send(VideoEvent(eventType: VideoEventType.bufferingStart));
        }
        send(
          VideoEvent(
            eventType: VideoEventType.isPlayingStateUpdate,
            isPlaying: false,
          ),
        );
      }),
    );
    _stallTimers.add(
      Timer(begin + v.stallFor, () {
        if (kind == 'buffering') {
          send(VideoEvent(eventType: VideoEventType.bufferingEnd));
        }
        send(
          VideoEvent(
            eventType: VideoEventType.isPlayingStateUpdate,
            isPlaying: true,
          ),
        );
      }),
    );
  }

  void pause() {
    for (final t in _stallTimers) {
      t.cancel();
    }
    _stallTimers.clear();
    _base = position;
    _commitIfPassed(_base);
    _anchorTime = null;
  }
}

/// 假原生通道：合成、存相册、编码能力；path_provider、音效。
class FakeNative {
  final List<Map<Object?, Object?>> exports = [];
  final List<String> saved = [];

  /// 报数（OPT-10 2.2）：载入、释放了几次；每一声的时刻和第几个声音（`ClickSound.indexFor`）。
  int clickLoads = 0;
  int clickReleases = 0;
  final List<({DateTime at, int sound})> clickPlays = [];

  /// 手机还剩多少字节（BUG-11 2.2）；默认 32 GB。
  int? freeBytes = 32 * 1024 * 1024 * 1024;

  /// 查了几次剩余空间（BUG-11 UT-18：没有提示时不一直查）。
  int freeBytesCalls = 0;

  /// 查剩余空间报错、一直不回（BUG-11 UT-08）。
  bool freeBytesFails = false;
  bool freeBytesNever = false;

  /// 存相册报这个错（BUG-11 2.3）。
  String? saveError;

  /// 报数声音载入都失败（OPT-10 第二批验收第 2 条）。
  bool clickLoadFails = false;

  /// 发声通道开、关的每一次（`clickActive`，第二批验收第 1 条）。
  final List<bool> clickActives = [];
  Clock? clock;

  /// 合成要报错时设成错误信息。
  String? exportError;

  /// 合成、存相册要多久。
  Duration exportDelay = Duration.zero;
  Duration saveDelay = Duration.zero;
  int cancels = 0;

  /// 每次合成回了几次结果（真的原生端只能回一次，验收第 5 条）。
  final List<int> replies = [];

  /// 正在进行的合成：取消时让它回 CANCELLED。
  Completer<void>? _running;
  Timer? _timer;

  void install(WidgetTester tester) {
    final m = tester.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('dance_coach/native'), (
      call,
    ) async {
      switch (call.method) {
        case 'clickLoad':
          clickLoads++;
          if (clickLoadFails) {
            return {
              'ok': false,
              'engine': (call.arguments as Map)['mode'],
              'detail': '假的载入失败',
            };
          }
          return {'ok': true, 'engine': (call.arguments as Map)['mode']};
        case 'clickActive':
          clickActives.add((call.arguments as Map)['active'] as bool);
          return null;
        case 'clickPlay':
          clickPlays.add((
            at: clock?.now() ?? DateTime.now(),
            sound: (call.arguments as Map)['level'] as int,
          ));
          return true;
        case 'clickRelease':
          clickReleases++;
          return null;
        case 'canEncode':
          return true;
        case 'stackExport':
          final args = call.arguments as Map<Object?, Object?>;
          exports.add(args);
          final index = replies.length;
          replies.add(0);
          final running = Completer<void>();
          _running = running;
          if (exportDelay > Duration.zero) {
            _timer = Timer(exportDelay, () {
              if (!running.isCompleted) running.complete();
            });
          } else {
            running.complete();
          }
          try {
            await running.future;
          } catch (_) {
            replies[index]++;
            throw PlatformException(code: 'EXPORT', message: 'CANCELLED');
          }
          replies[index]++;
          if (identical(_running, running)) _running = null;
          if (exportError != null) {
            throw PlatformException(code: 'EXPORT', message: exportError);
          }
          File(args['out']! as String).writeAsBytesSync([0, 0, 0, 0]);
          fakeFileDurations[_norm(File(args['out']! as String).absolute.path)] =
              const Duration(seconds: 5);
          return null;
        case 'stackCancel':
          cancels++;
          final r = _running;
          _running = null;
          _timer?.cancel();
          if (r != null && !r.isCompleted) r.completeError('cancelled');
          return null;
        case 'freeBytes':
          freeBytesCalls++;
          if (freeBytesFails) throw PlatformException(code: 'statfs');
          if (freeBytesNever) await Completer<void>().future;
          return freeBytes;
        case 'saveToGallery':
          await Future<void>.delayed(saveDelay);
          if (saveError case final e?) {
            throw PlatformException(code: 'save', message: e);
          }
          saved.add((call.arguments as Map)['path'] as String);
          return '相册/舞蹈跟练';
      }
      return null;
    });
    // 缓存目录单独一个（BUG-11："清缓存"就是把它里面的全删掉）。
    m.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => call.method == 'getTemporaryDirectory'
          ? fakeCacheDir.path
          : Directory.systemTemp.path,
    );
  }
}

/// 不出声的倒计时音效（不碰 audioplayers），每一声记下时刻（OPT-10：滴答声要会记录）。
class SilentTick extends TickSound {
  @override
  Future<void> init() async {}
  @override
  void tick({required bool last}) =>
      fakeTicks.add((at: _tickClock?.now() ?? DateTime.now(), last: last));
  @override
  void cue() => fakeCues.add(_tickClock?.now() ?? DateTime.now());
  @override
  Future<void> dispose() async {}
}

/// [SilentTick] 记下的每一声：什么时候、是不是最后一下。[installFakes] 时清空。
final List<({DateTime at, bool last})> fakeTicks = [];

/// [SilentTick] 记下的走位提示音（OPT-10 2.3）的时刻。
final List<DateTime> fakeCues = [];
Clock? _tickClock;

/// 装好假摄像头、假播放器、假通道，返回它们。
({FakeCamera camera, FakeVideo video, FakeNative native}) installFakes(
  WidgetTester tester, {
  bool frontCamera = true,
  int? walkInSec = 0,
}) {
  final clock = tester.binding.clock;
  final camera = FakeCamera(clock, frontCamera: frontCamera);
  final video = FakeVideo(clock);
  final native = FakeNative()
    ..clock = clock
    ..install(tester);
  CameraPlatform.instance = camera;
  VideoPlayerPlatform.instance = video;
  // 录制页的走位时间（OPT-10 2.3）：之前的用例都是按点"开始"马上让摄像头录写的，默认 0 秒；
  // 测走位的传 10 之类，传 null 是没存过（用默认的 10 秒）。
  SharedPreferences.setMockInitialValues({'recordWalkInSec': ?walkInSec});
  recordStopwatch = () => clock.stopwatch();
  // 录像、对比视频放的地方（BUG-11）：每个用例一个新的目录。
  final base = Directory.systemTemp.createTempSync('dance_rec_');
  RecordFiles.base = () async => base;
  RecordFiles.nextRecordingPath = null;
  recordTickSound = SilentTick.new;
  fakeTicks.clear();
  fakeCues.clear();
  _tickClock = clock;
  resetRecordReleaseChain();
  // 录制页、练习页的起播延迟样本都从空的开始（OPT-10：录制页自己记一份）。
  resetRecordStartLatency();
  StartLatencyTracker.instance.load(StartLatencyModel());
  fakeFileDurations.clear();
  return (camera: camera, video: video, native: native);
}

/// 永远不出事件、也不结束的流（`.first` 会一直等，不报错）。
Stream<T> _never<T>() => StreamController<T>.broadcast().stream;
