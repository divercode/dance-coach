// 假摄像头、假播放器、假原生通道（BUG-04 录制对比的测试用）。
//
// 时间全部用 widget 测试的假时钟（`tester.binding.clock`），`tester.pump(时长)` 往前走。
import 'dart:async';
import 'dart:io';

import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:clock/clock.dart';
import 'package:dance_coach/compare/record_page.dart';
import 'package:dance_coach/tick_sound.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

String _norm(String p) => p.replaceAll('\\', '/').toLowerCase();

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

  /// 停录后收尾（写完文件）要多久才返回。
  Duration stopDelay = Duration.zero;

  /// 录像的第 0 帧、停录的时刻。
  DateTime? frame0;
  DateTime? stoppedAt;
  bool recording = false;
  int starts = 0;
  int stops = 0;
  int disposed = 0;
  final List<String> files = [];
  int _nextId = 1;
  final _init = StreamController<CameraInitializedEvent>.broadcast();

  @override
  Future<List<CameraDescription>> availableCameras() async => [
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
  ) async => _nextId++;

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
    scheduleMicrotask(
      () => _init.add(
        CameraInitializedEvent(
          cameraId,
          1080,
          1920,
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
  Widget buildPreview(int cameraId) => const SizedBox(width: 90, height: 160);

  @override
  Future<void> startVideoCapturing(VideoCaptureOptions options) async {
    if (recording) {
      throw PlatformException(code: 'busy', message: '已经在录了');
    }
    starts++;
    await Future<void>.delayed(firstFrameDelay);
    frame0 = clock.now();
    recording = true;
    await Future<void>.delayed(returnDelay);
  }

  @override
  Future<XFile> stopVideoRecording(int cameraId) async {
    stops++;
    final stop = clock.now();
    stoppedAt = stop;
    recording = false;
    await Future<void>.delayed(stopDelay);
    final f = File(
      '${Directory.systemTemp.path}/fake_rec_${starts}_${stop.microsecondsSinceEpoch}.mp4',
    )..writeAsBytesSync([0, 0, 0, 0]);
    fakeFileDurations[_norm(f.absolute.path)] = stop.difference(frame0!);
    files.add(f.path);
    return XFile(f.path);
  }

  @override
  Future<void> dispose(int cameraId) async => disposed++;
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

  final Map<int, FakePlayer> _players = {};
  int _nextId = 1;

  /// 最近一个打开的原视频（不是录像文件）。
  FakePlayer? get source =>
      _players.values.where((p) => !p.isRecording).lastOrNull;

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = _nextId++;
    final uri = options.dataSource.uri ?? '';
    final path = uri.startsWith('file:') ? Uri.parse(uri).toFilePath() : uri;
    final rec = fakeFileDurations[_norm(File(path).absolute.path)];
    _players[id] = FakePlayer(this, rec ?? sourceDuration, rec != null);
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) {
    final p = _players[playerId]!;
    late final StreamController<VideoEvent> c;
    c = StreamController<VideoEvent>(
      // 返回当前 zone 里的 Future：默认的取消结果属于根 zone，假时钟里 await 不到。
      onCancel: () => Future<void>.value(),
      onListen: () => scheduleMicrotask(
        () => c.add(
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

  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}
  @override
  Future<void> setPreventsDisplaySleepDuringVideoPlayback(
    int playerId,
    bool preventsDisplaySleepDuringVideoPlayback,
  ) async {}
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {}
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async =>
      _players[playerId]!.speed = speed;
  @override
  Future<void> seekTo(int playerId, Duration position) async =>
      _players[playerId]!.seek(position);
  @override
  Future<void> play(int playerId) async => _players[playerId]!.play();
  @override
  Future<void> pause(int playerId) async => _players[playerId]!.pause();
  @override
  Future<Duration> getPosition(int playerId) async =>
      _players[playerId]!.position;
  @override
  Future<void> dispose(int playerId) async {
    _players.remove(playerId);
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
  double speed = 1;
  Duration _base = Duration.zero;
  DateTime? _playAt;

  /// 原视频真正开始走的时刻（play + 延迟）。
  DateTime? startedAt;

  void seek(Duration p) {
    _base = p;
    if (_playAt != null) _playAt = v.clock.now();
  }

  void play() {
    _playAt = v.clock.now().add(isRecording ? Duration.zero : v.playLatency);
    startedAt = _playAt;
  }

  void pause() {
    _base = position;
    _playAt = null;
  }

  Duration get position {
    final at = _playAt;
    if (at == null) return _base;
    var run = v.clock.now().difference(at);
    if (run.isNegative) return _base;
    var pos = _base + run * speed;
    final s = v.stallAt;
    if (!isRecording && s != null && pos > s) {
      final over = pos - s;
      final stall = v.stallFor * speed;
      pos = over < stall ? s : pos - stall;
    }
    return pos > duration ? duration : pos;
  }
}

/// 假原生通道：合成、存相册、编码能力；path_provider、音效。
class FakeNative {
  final List<Map<Object?, Object?>> exports = [];
  final List<String> saved = [];

  /// 合成要报错时设成错误信息。
  String? exportError;
  int cancels = 0;

  void install(WidgetTester tester) {
    final m = tester.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('dance_coach/native'), (
      call,
    ) async {
      switch (call.method) {
        case 'canEncode':
          return true;
        case 'stackExport':
          final args = call.arguments as Map<Object?, Object?>;
          exports.add(args);
          if (exportError != null) {
            throw PlatformException(code: 'export', message: exportError);
          }
          File(args['out']! as String).writeAsBytesSync([0, 0, 0, 0]);
          fakeFileDurations[_norm(File(args['out']! as String).absolute.path)] =
              const Duration(seconds: 5);
          return null;
        case 'cancelStackExport':
          cancels++;
          return null;
        case 'saveToGallery':
          saved.add((call.arguments as Map)['path'] as String);
          return '相册/舞蹈跟练';
      }
      return null;
    });
    m.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => Directory.systemTemp.path,
    );
  }
}

/// 不出声的倒计时音效（不碰 audioplayers）。
class SilentTick extends TickSound {
  @override
  Future<void> init() async {}
  @override
  void tick({required bool last}) {}
  @override
  Future<void> dispose() async {}
}

/// 装好假摄像头、假播放器、假通道，返回它们。
({FakeCamera camera, FakeVideo video, FakeNative native}) installFakes(
  WidgetTester tester, {
  bool frontCamera = true,
}) {
  final clock = tester.binding.clock;
  final camera = FakeCamera(clock, frontCamera: frontCamera);
  final video = FakeVideo(clock);
  final native = FakeNative()..install(tester);
  CameraPlatform.instance = camera;
  VideoPlayerPlatform.instance = video;
  SharedPreferences.setMockInitialValues({});
  recordStopwatch = () => clock.stopwatch();
  recordTickSound = SilentTick.new;
  fakeFileDurations.clear();
  return (camera: camera, video: video, native: native);
}

/// 永远不出事件、也不结束的流（`.first` 会一直等，不报错）。
Stream<T> _never<T>() => StreamController<T>.broadcast().stream;
