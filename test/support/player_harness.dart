// 播放页的测试底座（BUG-06 2.9）：在 widget 测试里跑真正的 PlayerScreen 和练习引擎。
//
// 换掉的只有手机上才有的东西：播放器（[HarnessVideo]，按假时钟推算播放位置）、发声、
// 原生通道、系统栏。界面、引擎、保存都是真的，所以能查"点了这个按钮引擎有没有反应""字会不会挤出去"。
//
// 用法：
//
//     testWidgets('…', (tester) async {
//       final p = await pumpPlayer(
//         tester,
//         size: PhoneSize.small,           // 360×640
//         textScale: 1.3,
//         state: const PracticeState(a: …, b: …),
//       );
//       await p.enterFullscreen();
//       await p.tapTooltip('播放');
//       await p.advance(const Duration(seconds: 3));
//       expect(p.engine.phase, PracticePhase.playing);
//     });
//
// 时间全部是假时钟，只有 [PlayerHarness.advance]（和 `tester.pump(时长)`）会往前走。
// 不要用 `pumpAndSettle`：播放时每一帧都会再要下一帧，它停不下来。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:dance_coach/skin/skin.dart';
import 'package:dance_coach/store.dart';
import 'package:dance_coach/tick_sound.dart';
import 'package:dance_coach/ui/big_board.dart';
import 'package:dance_coach/ui/player_screen.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// 常用的屏幕大小（逻辑像素，竖屏；横屏用 `PhoneSize.normal.flipped`）。
abstract final class PhoneSize {
  static const small = Size(360, 640);
  static const narrow = Size(360, 800);
  static const normal = Size(411, 914);
}

/// "打开过、没设 A、B、没有节拍网格、也不用再自动识别"的视频，[pumpPlayer] 默认用它。
const PracticeState kOpenedBefore = PracticeState(beatDetected: 'silent');

/// 打开播放页并载入一个假视频，等引擎建好才返回。
///
/// - [size]、[textScale]、[padding]：屏幕大小（逻辑像素）、字体倍率、状态栏等占掉的边。
/// - [videoSize]、[duration]、[fps]、[fileName]：视频的宽高、时长、帧率、文件名
///   （文件名带"镜面""镜像"时默认不镜像）。
/// - [state]：这个视频上次保存的练习状态（A、B、节拍网格、设置……）。传 null 就是**第一次打开的新视频**：
///   用默认设置，1.5 秒后会自动识别节拍，识别到的声音由 [decodeAudio] 给（默认没有声音轨道）。
///   测试结束前先 `advance` 2 秒让它跑完，不然会报"还有没到点的 Timer"。
///   给了 [state] 又没写 `beatDetected`、`beatGrid` 的，也会自动识别；不想要就从 [kOpenedBefore] 那样写。
/// - [defaults]：上次用过的练习设置（新视频沿用）；null 表示还没有存过。
/// - [metronome]：节拍器设置（开着、念数等）。
/// - [bigBoard]：设置里打开过“全屏大字”。
/// - [prefs]：另外存过的设置，原样写进去。
/// - [withVideo] 为 false：没有上次的视频，停在"选择一个视频"的空状态。
Future<PlayerHarness> pumpPlayer(
  WidgetTester tester, {
  Size size = PhoneSize.normal,
  double textScale = 1.0,
  EdgeInsets padding = EdgeInsets.zero,
  Size videoSize = const Size(1080, 1920),
  Duration duration = const Duration(seconds: 60),
  double fps = 30,
  String fileName = '练习.mp4',
  PracticeState? state = kOpenedBefore,
  PracticeConfig? defaults,
  MetronomeSettings? metronome,
  bool bigBoard = false,
  Map<String, Object> prefs = const {},
  Skin skin = Skin.classic,
  Color videoColor = const Color(0xFF888888),
  bool withVideo = true,
  Future<Uint8List?> Function()? decodeAudio,
  bool realFonts = true,
}) async {
  final p = PlayerHarness._(tester, fps, decodeAudio);
  final oldTick = playerTickSound;
  playerTickSound = () => _RecordingTick(p);
  addTearDown(() => playerTickSound = oldTick);
  p.resize(size, padding: padding);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;

  // 缓存目录和文档目录分开：视频在缓存目录里的话，播放页会以为是相册的拷贝，搬走它。
  final root = Directory.systemTemp.createTempSync('dance_player_');
  p._cacheDir = Directory('${root.path}/cache')..createSync();
  p._docsDir = Directory('${root.path}/docs')..createSync();
  final file = File('${p._docsDir.path}/$fileName')
    ..writeAsBytesSync(List.filled(16, 0));
  p.videoPath = file.path;
  p.videoKey = Store.videoKey(16, duration);

  SharedPreferences.setMockInitialValues({
    if (withVideo) 'lastVideoPath': file.path,
    if (withVideo && state != null)
      'state:${p.videoKey}': jsonEncode(state.toJson()),
    if (defaults != null) 'defaultConfig': jsonEncode(defaults.toJson()),
    if (metronome != null) 'metronome': jsonEncode(metronome.toJson()),
    if (bigBoard) 'bigBoard': true,
    ...prefs,
  });

  p.video = HarnessVideo(
    tester.binding.clock,
    duration: duration,
    size: videoSize,
    color: videoColor,
  );
  final oldPlatform = VideoPlayerPlatform.instance;
  VideoPlayerPlatform.instance = p.video;
  p._mockChannels();
  _resetStartLatency();
  // 缓存着的素材是上一个测试的 Future，在这个测试的假时钟里永远等不到。
  rootBundle.clear();
  if (realFonts) await tester.runAsync(loadAppFonts);

  addTearDown(() {
    VideoPlayerPlatform.instance = oldPlatform;
    tester.view.reset();
    tester.platformDispatcher.clearAllTestValues();
    _resetStartLatency();
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 上文件偶尔还占着，留给系统清
    }
  });

  await tester.pumpWidget(
    SkinScope(
      controller: SkinController()..value = skin,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: realFonts ? _withHanzi(skin.toTheme()) : skin.toTheme(),
        home: PlayerScreen(stopwatch: tester.binding.clock.stopwatch),
      ),
    ),
  );
  // 载入视频、写节拍器的声音都要读写真的文件，只有 runAsync 里才会完成，两边交替着等。
  if (withVideo) {
    await p.settleUntil(() => p.engineOrNull != null, '视频没有载入');
  }
  await p.settleUntil(
    () => p.nativeCalls.any((c) => c.method == 'clickLoad'),
    '节拍器的声音没有载入',
  );
  await p.settle();
  return p;
}

/// 起播延迟的记录是全 App 共用的单例，每个测试从头开始。
void _resetStartLatency() {
  final t = StartLatencyTracker.instance;
  t.save = null;
  t.load(StartLatencyModel());
  t.output = AudioOutput.speaker;
}

/// 播放页测试的把手：点按钮、推进时间、看引擎和假播放器。
class PlayerHarness {
  PlayerHarness._(this.tester, this.fps, this._decodeAudio);

  final WidgetTester tester;
  final double fps;
  final Future<Uint8List?> Function()? _decodeAudio;

  /// 假播放器平台；当前视频用 [player]。
  late final HarnessVideo video;
  late final String videoPath;
  late final String videoKey;
  late final Directory _cacheDir;
  late final Directory _docsDir;

  /// 发给原生端 `dance_coach/native` 的调用。
  final List<MethodCall> nativeCalls = [];

  /// 系统说声音从哪里出，见 [AudioOutput]。
  String audioOutput = AudioOutput.speaker;

  /// 发给系统的调用（全屏时的系统栏、屏幕方向，震动等）。
  final List<MethodCall> systemCalls = [];

  /// 节拍器（念数、嗒嗒声）响过的每一声：时刻（从测试开始算）和第几个声音，
  /// 序号含义见 `ClickSound.indexFor`。
  final List<({Duration at, int sound})> clicks = [];
  late final DateTime _start = tester.binding.clock.now();

  /// 倒计时的滴答声响过的每一声（节拍器关着、按秒数时用它，BUG-10）：时刻和是不是最后一声。
  final List<({Duration at, bool last})> ticks = [];

  /// 从打开播放页到现在过了多久（假时钟）。
  Duration get now => tester.binding.clock.now().difference(_start);

  // ------------------------------------------------------------ 引擎和播放器

  /// 播放页现在用的引擎；视频还没载入时为 null。
  PracticeEngine? get engineOrNull {
    final f = find.byType(PlayerScreen);
    if (f.evaluate().isEmpty) return null;
    return (tester.state(f) as dynamic).debugEngine as PracticeEngine?;
  }

  PracticeEngine get engine => engineOrNull!;

  /// 当前视频的假播放器。
  HarnessPlayer get player => video.current!;

  /// 假播放器真正播到哪里了（不是它报给 App 的，BUG-09 [HarnessVideo.earlyReport]）。
  Duration get position => player.truePosition;

  // ------------------------------------------------------------ 时间

  /// 往前走 [total]，每 [step] 一帧。引擎和节拍器逐帧驱动，不能一步跨过去。
  Future<void> advance(
    Duration total, {
    Duration step = const Duration(milliseconds: 20),
  }) async {
    var left = total;
    while (left > Duration.zero) {
      final d = left < step ? left : step;
      await tester.pump(d);
      left -= d;
    }
  }

  /// 一帧一帧往前走，直到 [done]；超过 [timeout] 还没到就报错。
  Future<void> advanceUntil(
    bool Function() done, {
    Duration timeout = const Duration(seconds: 30),
    Duration step = const Duration(milliseconds: 20),
    String reason = '等的情况没有出现',
  }) async {
    var left = timeout;
    while (!done()) {
      if (left <= Duration.zero) fail('$reason（等了 $timeout，${_describe()}）');
      await tester.pump(step);
      left -= step;
    }
  }

  /// 让真的文件读写完成（不走假时钟）。
  Future<void> settle({int rounds = 5}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1)),
      );
      await tester.pump();
    }
  }

  Future<void> settleUntil(bool Function() done, String reason) async {
    for (var i = 0; i < 400 && !done(); i++) {
      await settle(rounds: 1);
    }
    if (!done()) fail(reason);
    await tester.pump();
  }

  // ------------------------------------------------------------ 点按钮

  /// 点说明文字（长按提示）是 [tooltip] 的按钮。点不到（被别的东西盖住、拦住）就报错。
  Future<void> tapTooltip(String tooltip) => tap(find.byTooltip(tooltip));

  /// 点文字正好是 [text] 的按钮。
  Future<void> tapText(String text) => tap(find.text(text));

  /// 点 [finder] 的正中间。点不到就报错。
  Future<void> tap(Finder finder) async {
    expect(finder, findsOneWidget);
    expect(canHit(finder), isTrue, reason: '点不到：$finder');
    await tester.tapAt(tester.getCenter(finder));
    await tester.pump();
  }

  /// 点在 [at]（默认 [finder] 的正中间）时，[finder] 能不能收到。
  bool canHit(Finder finder, {Offset? at}) {
    final box = tester.renderObject(finder);
    final r = tester.hitTestOnBinding(at ?? tester.getCenter(finder));
    return r.path.any((e) => e.target == box);
  }

  /// 进入全屏（真机上横屏视频会转成横屏，这里要的话自己 [resize]）。
  Future<void> enterFullscreen() async {
    await tapTooltip('全屏');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byTooltip('退出全屏'), findsOneWidget);
  }

  Future<void> exitFullscreen() async {
    await tapTooltip('退出全屏');
    await tester.pump(const Duration(milliseconds: 300));
  }

  /// 全屏的控件（顶栏、底栏）现在是不是显示着。
  bool get chromeVisible => canHit(find.byTooltip('退出全屏'));

  /// 全屏大字板的底块在屏幕上的位置；没有显示时为 null。
  Rect? get boardRect {
    final f = find.descendant(
      of: find.byType(BigBoard),
      matching: find.byWidgetPredicate((w) => w.runtimeType == Flex),
    );
    return f.evaluate().isEmpty ? null : tester.getRect(f);
  }

  /// 点一下全屏画面的正中间。
  Future<void> tapVideo() async {
    await tester.tapAt(tester.getCenter(find.byType(PlayerScreen)));
    await tester.pump();
  }

  /// 换屏幕大小（转屏）。之后要 `pump` 一次才会重新排版。
  void resize(Size size, {EdgeInsets padding = EdgeInsets.zero}) {
    final edges = FakeViewPadding(
      left: padding.left,
      top: padding.top,
      right: padding.right,
      bottom: padding.bottom,
    );
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = size
      ..padding = edges
      ..viewPadding = edges;
  }

  // ------------------------------------------------------------ 存下来的东西

  /// 这个视频存下来的练习状态（改动 1 秒后才保存）。
  Future<PracticeState?> savedState() => Store.loadState(videoKey);

  /// 存下来的默认设置，没存过为 null。
  Future<PracticeConfig?> savedDefaults() async {
    final raw = (await SharedPreferences.getInstance()).getString(
      'defaultConfig',
    );
    return raw == null
        ? null
        : PracticeConfig.fromJson(
            (jsonDecode(raw) as Map).cast<String, Object?>(),
          );
  }

  String _describe() {
    final e = engineOrNull;
    return e == null
        ? '没有引擎'
        : '状态 ${e.phase.name}，播到 $position，A ${e.a}，B ${e.b}';
  }

  // ------------------------------------------------------------ 假的原生端

  void _mockChannels() {
    _start; // 时刻从这里算起
    final m = tester.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      systemCalls.add(call);
      return null;
    });
    m.setMockMethodCallHandler(const MethodChannel('dance_coach/native'), (
      call,
    ) async {
      nativeCalls.add(call);
      switch (call.method) {
        case 'frameRate':
          return fps;
        case 'audioOutput':
          return audioOutput;
        case 'clickLoad':
          return {'ok': true, 'engine': (call.arguments as Map)['mode']};
        case 'clickPlay':
          clicks.add((at: now, sound: (call.arguments as Map)['level'] as int));
          return true;
        case 'decodeAudio':
          return await _decodeAudio?.call();
        default:
          return null; // 没有分享过来的文字、没有要取消的识别……
      }
    });
    m.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => switch (call.method) {
        'getTemporaryDirectory' => _cacheDir.path,
        'getApplicationDocumentsDirectory' => _docsDir.path,
        _ => null,
      },
    );
    // 滴答声（audioplayers）当作用不了：TickSound 会静默降级，不会留下等播放器准备好的计时器。
    for (final name in [
      'xyz.luan/audioplayers',
      'xyz.luan/audioplayers.global',
    ]) {
      m.setMockMethodCallHandler(MethodChannel(name), (call) async {
        if (call.method == 'create') _mockPlayerEvents(call);
        if (call.method == 'setAudioContext') {
          throw PlatformException(code: 'unavailable', message: '测试里不出声');
        }
        return null;
      });
    }
    m.setMockStreamHandler(
      const EventChannel('xyz.luan/audioplayers.global/events'),
      _NoEvents(),
    );
  }

  void _mockPlayerEvents(MethodCall call) {
    final id = (call.arguments as Map)['playerId'];
    tester.binding.defaultBinaryMessenger.setMockStreamHandler(
      EventChannel('xyz.luan/audioplayers/events/$id'),
      _NoEvents(),
    );
  }
}

class _NoEvents extends MockStreamHandler {
  @override
  void onListen(Object? arguments, MockStreamHandlerEventSink events) {}
  @override
  void onCancel(Object? arguments) {}
}

/// 假的视频播放器平台：不解码，画面是一块 [color] 色。
class HarnessVideo extends VideoPlayerPlatform {
  HarnessVideo(
    this.clock, {
    required this.duration,
    required this.size,
    required this.color,
  });

  final Clock clock;

  /// 下一个打开的视频的时长、宽高。
  Duration duration;
  Size size;
  Color color;

  /// 发"播放"后过多久才真正走起来。
  Duration playLatency = const Duration(milliseconds: 100);

  /// 播放中跳转后过多久才接着走。
  Duration seekLatency = const Duration(milliseconds: 60);

  /// 播放、暂停、跳转的命令过多久才做完，默认马上。真机上要几十毫秒，做完之前报的还是旧位置。
  Duration commandLatency = Duration.zero;

  /// 跳转后要从前一个关键帧解码到目标，过这么久才能接着放（BUG-07 2.6；默认不花时间）。
  /// 这期间 `isBuffering` 是 true（BUG-08：插件在跳转命令返回时已经报 bufferingStart）。
  Duration seekDecode = Duration.zero;

  /// 按跳去的位置算解码要多久（BUG-08：落点离前一个关键帧越远越久）；给了时优先用它。
  Duration Function(Duration target)? seekDecodeFor;

  /// 换速度时，已经按旧速度缓冲好的声音（视频里的时长）还按旧速度放完，真插件约 0.5 秒；
  /// 跳转会清掉。插件没在播时不把速度发过来（BUG-07 1.3，AC-5）。设成 0 就是"马上生效"。
  Duration speedBuffer = const Duration(milliseconds: 500);

  /// 播放中跳转：解码完以后还要再过 [playLatency] 才出声（BUG-09 2.3，模拟器上量到的：停着量
  /// "跳好"210ms，加起播 64ms ≈ 真正跳回 256ms）。默认 false：解码和 [seekLatency] 取长的。
  bool seekThenStart = false;

  /// 走起来（起播、播放中跳转）以后头 [earlyFor] 报给 App 的位置比真正的偏前这么多（视频里的
  /// 时长），之后变准（BUG-09 1.2）。偏前的那一段从真正走起来之前就开始报了（它以为声音已经出来了）。
  /// 默认 0：报的就是真的。
  Duration earlyReport = Duration.zero;

  /// 偏前持续多久（真实时间）。
  Duration earlyFor = const Duration(milliseconds: 100);

  /// true：在 [earlyFor] 里慢慢变准；false：到点一下子变准（报的位置停住，等真正的追上来）。
  bool earlyGradual = false;

  /// 暂停以后，已经交给系统的声音还会放完这么多（真实时间）；报的位置停在暂停那一刻，再播时从放完的地方接着走。
  Duration pauseDrain = Duration.zero;

  Future<void> _command(void Function() run) async {
    if (commandLatency > Duration.zero) {
      await Future<void>.delayed(commandLatency);
    }
    run();
  }

  final Map<int, HarnessPlayer> _players = {};
  int _nextId = 1;

  /// 最近打开的视频。
  HarnessPlayer? get current => _players.values.lastOrNull;

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = _nextId++;
    _players[id] = HarnessPlayer._(this, duration, size);
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) {
    final p = _players[playerId]!;
    late final StreamController<VideoEvent> c;
    // 同步送出：插件在跳转命令返回时 isBuffering 已经是 true（BUG-08）。
    c = p._events = StreamController<VideoEvent>(
      sync: true,
      // 要返回当前 zone 里的 Future：默认的取消结果属于根 zone，假时钟里 await 不到。
      onCancel: () => Future<void>.value(),
      onListen: () => scheduleMicrotask(
        () => c.add(
          VideoEvent(
            eventType: VideoEventType.initialized,
            duration: p.duration,
            size: p.size,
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
  Future<void> setVolume(int playerId, double volume) async =>
      _players[playerId]?.volume = volume;
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async =>
      _players[playerId]?._setSpeed(speed);
  @override
  Future<void> seekTo(int playerId, Duration position) =>
      _command(() => _players[playerId]?._seek(position));
  @override
  Future<void> play(int playerId) =>
      _command(() => _players[playerId]?._play());
  @override
  Future<void> pause(int playerId) =>
      _command(() => _players[playerId]?._pause());
  @override
  Future<Duration> getPosition(int playerId) async =>
      _players[playerId]?.position ?? Duration.zero;
  @override
  Future<void> dispose(int playerId) async => _players.remove(playerId);
  @override
  Widget buildViewWithOptions(VideoViewOptions options) =>
      ColoredBox(color: color);
}

/// 一个假播放器：位置按假时钟和速度推算，播到结尾就停在结尾。
///
/// 照真插件（BUG-07 1.3）：换速度时已经缓冲的 [HarnessVideo.speedBuffer] 还按旧速度放；
/// 跳转清掉缓冲，但跳到和当前位置同一毫秒时什么都不做；跳转后要过
/// [HarnessVideo.seekDecode] 才能接着放。
class HarnessPlayer {
  HarnessPlayer._(this._v, this.duration, this.size);

  final HarnessVideo _v;
  final Duration duration;
  final Size size;

  /// 现在真正按什么速度放（缓冲完以后才换成新的）。
  double speed = 1;
  double volume = 1;

  /// 收到过的跳转，按先后顺序（包括跳到当前位置、其实没动的）。
  final List<Duration> seeks = [];

  /// 收到过的速度，按先后顺序。
  final List<double> speeds = [];

  Duration _base = Duration.zero;
  DateTime? _from; // 从这个时刻起画面在走；null 是停着

  /// 放到 [_switchAt] 以后换成 [_pending] 的速度（之前是缓冲里的旧速度）。
  double? _pending;
  Duration _switchAt = Duration.zero;

  /// 跳转以后，这个时刻之前不能走（还在解码）。
  DateTime? _readyAt;

  /// 发给插件的事件（缓冲开始、结束）。
  StreamController<VideoEvent>? _events;
  Timer? _bufferTimer;

  /// 正在解码跳转（插件报的 isBuffering）。
  bool buffering = false;

  void _setBuffering(bool v) {
    if (buffering == v) return;
    buffering = v;
    final e = _events;
    if (e == null || e.isClosed) return;
    e.add(
      VideoEvent(
        eventType: v
            ? VideoEventType.bufferingStart
            : VideoEventType.bufferingEnd,
      ),
    );
  }

  bool get playing => _from != null;

  Duration _media(Duration run) {
    final p = _pending;
    if (p == null) return _base + run * speed;
    final tSwitch = Duration(
      microseconds: ((_switchAt - _base).inMicroseconds / speed).round(),
    );
    if (run <= tSwitch) return _base + run * speed;
    return _switchAt + (run - tSwitch) * p;
  }

  /// 真正播到哪里（声音、画面）。
  Duration get truePosition {
    final from = _from;
    if (from == null) return _base;
    final run = _v.clock.now().difference(from);
    if (run.isNegative) return _base;
    final p = _media(run);
    // 真的播放器只报到毫秒（报的位置也是这样算的）。
    return p > duration ? duration : Duration(milliseconds: p.inMilliseconds);
  }

  /// 这一次走起来的时刻、位置（[HarnessVideo.earlyReport] 用）。暂停、跳转后重新算。
  DateTime? _movedAt;
  Duration _movedFrom = Duration.zero;

  /// 这一次真正走起来的时刻（假时钟）、从哪里走起来；停着时是 null（BUG-09 的测试量拍子用）。
  DateTime? get movedAt => _from == null ? null : _movedAt;
  Duration get movedFrom => _movedFrom;

  /// 报给 App 的位置：走起来以后头一会儿偏前（BUG-09），只报到毫秒。
  Duration get position {
    final held = _held;
    if (held != null) {
      // 停着、或者发了播放命令还没走起来：报暂停时的；走起来以后报真的，头一会儿不偏前（模拟器上量到的）。
      final from = _from;
      if (from == null || _v.clock.now().isBefore(from)) return held;
      return truePosition;
    }
    var p = truePosition;
    final early = _v.earlyReport;
    final at = _movedAt;
    if (early > Duration.zero && at != null && _from != null) {
      final run = _v.clock.now().difference(at);
      final lead = Duration(
        microseconds: (early.inMicroseconds / speed).round(),
      );
      final span = _v.earlyFor;
      if (run >= -lead && run < Duration.zero) {
        // 还没真正走起来，就报"已经走了"。
        p = _movedFrom + early + run * speed;
      } else if (run >= Duration.zero && run < span) {
        final left = _v.earlyGradual
            ? Duration(
                microseconds:
                    (early.inMicroseconds *
                            (1 - run.inMicroseconds / span.inMicroseconds))
                        .round(),
              )
            : early;
        p += left;
      } else if (run >= span && !_v.earlyGradual) {
        // 到点变准：报的停住，等真正的追上来。
        final held = _movedFrom + span * speed + early;
        if (held > p) p = held;
      }
      if (p > duration) p = duration;
    }
    return Duration(milliseconds: p.inMilliseconds);
  }

  /// 走到这一刻：把基点挪到现在（换速度、暂停前用），放过了换速度的地方就换掉。
  void _rebase() {
    final from = _from;
    final now = _v.clock.now();
    if (from != null && !now.isBefore(from)) {
      _base = _media(now.difference(from));
      _from = now;
    }
    final p = _pending;
    if (p != null && _base >= _switchAt) {
      speed = p;
      _pending = null;
    }
  }

  void _play() {
    if (_from != null) return;
    var at = _v.clock.now().add(_v.playLatency);
    final ready = _readyAt;
    if (ready != null && ready.isAfter(at)) at = ready;
    _from = at;
    _movedAt = at;
    _movedFrom = _base;
  }

  /// 暂停时报的位置（真正的已经往前多放了 [HarnessVideo.pauseDrain]）；走起来以后就报真的。
  Duration? _held;

  void _pause() {
    final moving = _from != null && !_v.clock.now().isBefore(_from!);
    _rebase();
    _from = null;
    _movedAt = null;
    if (moving && _v.pauseDrain > Duration.zero) {
      _held = _base;
      _base += _v.pauseDrain * speed;
    }
  }

  void _seek(Duration to) {
    seeks.add(to);
    final target = to < Duration.zero
        ? Duration.zero
        : (to > duration ? duration : to);
    // 跳到同一毫秒：什么都不做，也不清缓冲（Media3 1.11.1 seekToInternal）；真插件的 isBuffering
    // 还是会闪一下（1～3ms，BUG-08 第一次验收）。
    if (_v.speedBuffer > Duration.zero &&
        target.inMilliseconds == position.inMilliseconds) {
      // 上一次跳转还在解码：照旧等它解完，这一下什么都不改。没设解码时间的测试不闪（不留计时器）。
      if (buffering ||
          (_v.seekDecode <= Duration.zero && _v.seekDecodeFor == null)) {
        return;
      }
      _bufferTimer?.cancel();
      _setBuffering(true);
      _bufferTimer = Timer(
        const Duration(milliseconds: 2),
        () => _setBuffering(false),
      );
      return;
    }
    // 跳转清掉缓冲：新速度马上生效。
    final p = _pending;
    if (p != null) {
      speed = p;
      _pending = null;
    }
    _held = null;
    _base = target;
    final now = _v.clock.now();
    final decode = _v.seekDecodeFor?.call(target) ?? _v.seekDecode;
    _readyAt = now.add(decode);
    if (_from != null) {
      final wait = _v.seekThenStart
          ? decode + _v.playLatency
          : (decode > _v.seekLatency ? decode : _v.seekLatency);
      _from = now.add(wait);
      _movedAt = _from;
      _movedFrom = target;
    }
    // 解码期间报"在缓冲"，跳好报"缓冲完了"（停着也会报）。
    _bufferTimer?.cancel();
    if (decode > Duration.zero) {
      _setBuffering(true);
      _bufferTimer = Timer(decode, () => _setBuffering(false));
    } else {
      _setBuffering(false);
    }
  }

  void _setSpeed(double s) {
    speeds.add(s);
    _rebase();
    if (s == (_pending ?? speed)) return;
    if (_v.speedBuffer <= Duration.zero) {
      speed = s;
      _pending = null;
      return;
    }
    // 已经缓冲的一段还按原来的速度放完。
    _pending = s;
    _switchAt = _base + _v.speedBuffer;
  }
}

bool _fontsLoaded = false;

/// 载入真字体，量出来的字宽才和手机上接近（测试默认的字体每个字母、数字都是一个方块，宽得多）。
/// 西文用 Flutter 自带的 Roboto，两套皮肤字体用 assets 里的；系统中文字体没有，
/// 用宽度接近（0.92 个字）的站酷快乐体代替（见 [_withHanzi]）。
///
/// 想换别的字体（例如把界面画成图片自己看），先自己用 [FontLoader] 载入，再传 `realFonts: false`。
Future<void> loadAppFonts() async {
  if (_fontsLoaded) return;
  _fontsLoaded = true;
  Future<void> load(String family, List<File> files) async {
    final found = files.where((f) => f.existsSync());
    if (found.isEmpty) return;
    final loader = FontLoader(family);
    for (final f in found) {
      loader.addFont(f.readAsBytes().then((b) => ByteData.sublistView(b)));
    }
    await loader.load();
  }

  final sdk = _materialFonts();
  if (sdk != null) {
    await load('Roboto', [
      for (final w in ['regular', 'medium', 'bold']) File('$sdk/roboto-$w.ttf'),
    ]);
    await load('MaterialIcons', [File('$sdk/materialicons-regular.otf')]);
  }
  await load(kFontKuaiLe, [File('assets/fonts/ZCOOLKuaiLe-Regular.ttf')]);
  await load(kFontHuangYou, [
    File('assets/fonts/ZCOOLQingKeHuangYou-Regular.ttf'),
  ]);
}

/// 手机上 Roboto 没有的汉字由系统字体补，测试里没有系统字体，会画成半个字宽的缺字框，
/// 量出来窄一半，换行、溢出就测不出来。
ThemeData _withHanzi(ThemeData theme) => theme.copyWith(
  textTheme: theme.textTheme.apply(fontFamilyFallback: const [kFontKuaiLe]),
);

/// Flutter 自带的字体目录：从正在跑的 flutter_tester 往上找。
String? _materialFonts() {
  final starts = [
    File(Platform.resolvedExecutable).parent,
    if (Platform.environment['FLUTTER_ROOT'] case final String root)
      Directory(root),
  ];
  for (var d in starts) {
    while (true) {
      for (final sub in [
        'material_fonts',
        'bin/cache/artifacts/material_fonts',
      ]) {
        final dir = Directory('${d.path}/$sub');
        if (dir.existsSync()) return dir.path;
      }
      if (d.parent.path == d.path) break;
      d = d.parent;
    }
  }
  return null;
}

/// 不出声、记下每一声的滴答声（BUG-10：练习页按拍、节拍器关着时也要按提前量提前发）。
class _RecordingTick extends TickSound {
  _RecordingTick(this._p);
  final PlayerHarness _p;
  @override
  Future<void> init() async {}
  @override
  void tick({required bool last}) => _p.ticks.add((at: _p.now, last: last));
  @override
  Future<void> dispose() async {}
}
