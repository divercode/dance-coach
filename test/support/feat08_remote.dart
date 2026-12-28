// FEAT-08 播放页测试共用的：打开播放页、按遥控器、看动作提示和安卓端的拦截状态。

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/remote/remote_controller.dart';
import 'package:dance_coach/remote/remote_flash.dart';
import 'package:dance_coach/skin/skin.dart';
import 'package:dance_coach/store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'feat07_play.dart';
import 'player_harness.dart';

/// 告诉安卓端拦不拦。
typedef Intercept = ({bool active, bool volumeKeys});

const Intercept interceptOn = (active: true, volumeKeys: true);
const Intercept interceptOff = (active: false, volumeKeys: false);

/// 打开播放页，A、B 是 [a]、[b] 秒。
///
/// - [hintShown]：以前提示过“遥控器已连上”，默认是，免得占着提示条。
/// - [externalSupported]：Android 10 及以上（能分清外接设备）。
/// - 命令默认像真机一样要 45ms 才做完。
Future<Remote> openRemote(
  WidgetTester tester, {
  num? a,
  num? b,
  PracticeConfig config = noCountdown,
  BeatGrid? grid = grid120,
  Duration duration = const Duration(seconds: 60),
  MetronomeSettings metronome = quiet,
  Size size = PhoneSize.normal,
  double textScale = 1,
  Duration latency = slow,
  Skin skin = Skin.classic,
  bool bigBoard = false,
  bool withVideo = true,
  bool hintShown = true,
  bool externalSupported = true,
}) async {
  const channel = MethodChannel('dance_coach/remote');
  final messenger = tester.binding.defaultBinaryMessenger;
  final intercepts = <Intercept>[];
  messenger.setMockMethodCallHandler(channel, (call) async {
    if (call.method == 'externalSupported') return externalSupported;
    if (call.method == 'intercept') {
      final args = call.arguments as Map;
      intercepts.add((
        active: args['active'] as bool,
        volumeKeys: args['volumeKeys'] as bool,
      ));
    }
    return null;
  });
  addTearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    RemoteController.debugClock = null;
  });
  final p = await pumpPlayer(
    tester,
    size: size,
    textScale: textScale,
    duration: duration,
    metronome: metronome,
    skin: skin,
    bigBoard: bigBoard,
    withVideo: withVideo,
    prefs: {if (hintShown) 'remote.hintShown': true},
    state: PracticeState(
      a: a == null ? null : sec(a),
      b: b == null ? null : sec(b),
      config: config,
      beatGrid: grid,
      beatDetected: grid == null ? 'silent' : null,
    ),
  );
  p.video.commandLatency = latency;
  // 连按、去重按假时钟算。
  RemoteController.debugClock = () => p.now;
  return Remote(p, intercepts);
}

/// 一个接在播放页上的遥控器。
class Remote {
  Remote(this.p, this.intercepts);

  final PlayerHarness p;

  /// 发给安卓端的拦截状态，按先后顺序。
  final List<Intercept> intercepts;

  WidgetTester get tester => p.tester;

  /// 按一下键盘、翻页笔，和前一下隔 1 秒，不算连按。返回有没有被遥控吃掉。
  Future<bool> press(LogicalKeyboardKey key) async {
    await p.advance(ms(1000));
    final handled = await tester.sendKeyEvent(key);
    await tester.pump();
    return handled;
  }

  /// 安卓端拦下外接设备的音量键（24 加、25 减）、拍照键（27）后发来的通知，返回 Dart 端收没收。
  Future<Object?> native(int keyCode, {bool? external = true}) async {
    const codec = StandardMethodCodec();
    Object? reply;
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'dance_coach/remote',
      codec.encodeMethodCall(
        MethodCall('key', {
          'keyCode': keyCode,
          'external': external,
          'time': null,
        }),
      ),
      (data) => reply = codec.decodeEnvelope(data!),
    );
    await tester.pump();
    return reply;
  }

  /// 单键自拍器连按两下，中间隔 [gap]。
  Future<void> doubleTap({
    Duration gap = const Duration(milliseconds: 300),
  }) async {
    await native(24);
    await p.advance(gap);
    await native(24);
  }

  /// 画面中间闪着的动作名，没有时为 null。
  String? get flash => _flashText.evaluate().isEmpty
      ? null
      : tester.widget<Text>(_flashText).data;

  Rect get flashRect => tester.getRect(
    find.descendant(
      of: find.byType(RemoteFlash),
      matching: find.byType(FittedBox),
    ),
  );

  static final _flashText = find.descendant(
    of: find.byType(RemoteFlash),
    matching: find.byType(Text),
  );
}
