import 'dart:io' show sleep;
import 'dart:ui' as ui;

import 'package:dance_coach/remote/remote_controller.dart';
import 'package:dance_coach/remote/remote_flash.dart';
import 'package:dance_coach/remote/remote_keys.dart';
import 'package:dance_coach/remote/remote_panel.dart';
import 'package:dance_coach/remote/remote_settings.dart';
import 'package:dance_coach/skin/skin.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// FEAT-08：用一个小页面代替播放页，测按键怎么接收、什么时候不响应、动作提示、“按一下试试”、
/// 音量键开关（UT-05～UT-09 里不依赖播放页的部分）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dance_coach/remote');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  /// 发给安卓端的拦截状态，按顺序。
  late List<({bool active, bool volumeKeys})> intercepts;
  late Duration now;

  /// [externalSupported]：模拟 Android 10 及以上（true）或以下（false）。
  void mock({
    bool externalSupported = true,
    Map<String, Object> prefs = const {},
  }) {
    SharedPreferences.setMockInitialValues(prefs);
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
  }

  setUp(() {
    intercepts = [];
    now = Duration.zero;
    RemoteController.debugClock = () => now;
    mock();
  });

  tearDown(() {
    RemoteController.debugClock = null;
    messenger.setMockMethodCallHandler(channel, null);
  });

  /// 安卓端拦下音量键、拍照键后发来的通知，返回 Dart 端的答复。
  /// [uptimeMs]：安卓记的按下时间，开机后的毫秒数。
  Future<Object?> nativeKey(
    int keyCode, {
    bool? external = true,
    int? uptimeMs,
  }) async {
    const codec = StandardMethodCodec();
    Object? reply;
    await messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(
        MethodCall('key', {
          'keyCode': keyCode,
          'external': external,
          'time': uptimeMs,
        }),
      ),
      (data) => reply = codec.decodeEnvelope(data!),
    );
    return reply;
  }

  /// 照安卓引擎的样子按一下回车，带上按下的时间：引擎把毫秒数填进单位是微秒的字段里。
  /// sendKeyEvent 发的时间固定是 0，测不了这个。
  Future<void> enterAt(WidgetTester tester, int uptimeMs) async {
    for (final down in [true, false]) {
      tester.binding.platformDispatcher.onKeyData!(
        ui.KeyData(
          type: down ? ui.KeyEventType.down : ui.KeyEventType.up,
          physical: PhysicalKeyboardKey.enter.usbHidUsage,
          logical: LogicalKeyboardKey.enter.keyId,
          timeStamp: Duration(microseconds: uptimeMs),
          character: null,
          synthesized: false,
        ),
      );
      // 引擎还会发一份旧格式的，框架收到它才把按键派发出去。
      await messenger.handlePlatformMessage(
        SystemChannels.keyEvent.name,
        SystemChannels.keyEvent.codec.encodeMessage({
          'type': down ? 'keydown' : 'keyup',
          'keymap': 'android',
          'keyCode': 66,
          'scanCode': 28,
        }),
        (_) {},
      );
    }
  }

  Future<_PageState> open(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: _Page()));
    await tester.pumpAndSettle();
    return tester.state<_PageState>(find.byType(_Page));
  }

  /// 按一下，和前一下隔 1 秒，不算连按。
  /// [physicalKey]：测试框架查不到位置的键（拍照键）要自己给一个，用不到它。
  Future<void> press(
    WidgetTester tester,
    LogicalKeyboardKey key, {
    PhysicalKeyboardKey? physicalKey,
  }) async {
    now += const Duration(seconds: 1);
    await tester.sendKeyEvent(key, physicalKey: physicalKey);
    await tester.pump();
  }

  group('UT-06 按一次只触发一次', () {
    testWidgets('回车、空格不会再按下有焦点的按钮', (tester) async {
      final page = await open(tester);
      expect(page.buttonFocus.hasPrimaryFocus, isTrue);
      await press(tester, LogicalKeyboardKey.enter);
      expect(page.actions, [RemoteAction.playPause]);
      await press(tester, LogicalKeyboardKey.space);
      expect(page.actions, [RemoteAction.playPause, RemoteAction.playPause]);
      expect(page.taps, 0);
    });

    testWidgets('遥控器收起后，回车照常按下有焦点的按钮', (tester) async {
      final page = await open(tester);
      page.remote.detach();
      await press(tester, LogicalKeyboardKey.enter);
      expect(page.taps, 1);
      expect(page.actions, isEmpty);
    });

    testWidgets('方向键不会把焦点移走', (tester) async {
      final page = await open(tester);
      await press(tester, LogicalKeyboardKey.arrowDown);
      expect(page.actions, [RemoteAction.next]);
      expect(page.buttonFocus.hasPrimaryFocus, isTrue);
    });

    testWidgets('长按只触发一次，按下、重复、抬起都吃掉', (tester) async {
      final page = await open(tester);
      const key = LogicalKeyboardKey.enter;
      expect(await tester.sendKeyDownEvent(key), isTrue);
      expect(await tester.sendKeyRepeatEvent(key), isTrue);
      expect(await tester.sendKeyRepeatEvent(key), isTrue);
      expect(await tester.sendKeyUpEvent(key), isTrue);
      expect(page.actions, [RemoteAction.playPause]);
      expect(page.taps, 0);
    });

    testWidgets('连按两下：播放 / 暂停，然后从头再来', (tester) async {
      final page = await open(tester);
      await press(tester, LogicalKeyboardKey.enter);
      now += const Duration(milliseconds: 300);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(page.actions, [RemoteAction.playPause, RemoteAction.restart]);
    });

    testWidgets('外接音量键从安卓端来，触发一次；机身音量键不触发、不吃掉', (tester) async {
      final page = await open(tester);
      expect(await nativeKey(24), isTrue);
      expect(page.actions, [RemoteAction.playPause]);
      now += const Duration(seconds: 1);
      expect(
        await tester.sendKeyEvent(LogicalKeyboardKey.audioVolumeUp),
        isFalse,
      );
      expect(page.actions, hasLength(1));
    });

    testWidgets('返回键、不认识的键放行', (tester) async {
      final page = await open(tester);
      expect(
        await tester.sendKeyEvent(
          LogicalKeyboardKey.goBack,
          // 测试框架要一个它认识的物理键，用哪个不影响。
          physicalKey: PhysicalKeyboardKey.escape,
        ),
        isFalse,
      );
      expect(await tester.sendKeyEvent(LogicalKeyboardKey.keyA), isFalse);
      expect(page.actions, isEmpty);
    });
  });

  group('界面卡住、按键晚处理时，按真正按下的时间算', () {
    setUp(() => RemoteController.debugClock = null);

    testWidgets('按一下发两个键码，做第一个的动作卡了 120ms：仍然只算一次', (tester) async {
      final page = await open(tester);
      page.stall = const Duration(milliseconds: 120);
      await nativeKey(24, uptimeMs: 100000);
      await enterAt(tester, 100005);
      expect(page.actions, [RemoteAction.playPause]);
      // 先收到回车、后收到音量加也一样。
      page.actions.clear();
      await enterAt(tester, 200000);
      await nativeKey(24, uptimeMs: 200005);
      expect(page.actions, [RemoteAction.playPause]);
    });

    testWidgets('隔 400ms 连按两下，第二下晚处理 100ms：仍然是从头再来', (tester) async {
      final page = await open(tester);
      page.stall = const Duration(milliseconds: 500);
      await nativeKey(24, uptimeMs: 100000);
      await nativeKey(24, uptimeMs: 100400);
      expect(page.actions, [RemoteAction.playPause, RemoteAction.restart]);
    });

    testWidgets('隔 600ms 按两下，挤在一起处理：是两次播放 / 暂停', (tester) async {
      final page = await open(tester);
      await enterAt(tester, 100000);
      await enterAt(tester, 100600);
      expect(page.actions, [RemoteAction.playPause, RemoteAction.playPause]);
      await enterAt(tester, 100900);
      expect(page.actions.last, RemoteAction.restart);
    });

    testWidgets('没带时间的按键用收到的时间', (tester) async {
      final page = await open(tester);
      await nativeKey(24);
      await nativeKey(24);
      expect(page.actions, [RemoteAction.playPause, RemoteAction.restart]);
      sleep(const Duration(milliseconds: 460));
      await nativeKey(24);
      expect(page.actions.last, RemoteAction.playPause);
    });
  });

  group('UT-05 什么时候不响应', () {
    const on = (active: true, volumeKeys: true);
    const off = (active: false, volumeKeys: false);

    testWidgets('对话框打开时不响应，回车按的是对话框里的按钮；关掉后恢复', (tester) async {
      final page = await open(tester);
      expect(intercepts, [on]);
      var ok = 0;
      showDialog<void>(
        context: page.context,
        builder: (context) => AlertDialog(
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () {
                ok++;
                Navigator.pop(context);
              },
              child: const Text('好'),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(intercepts, [on, off]);
      await press(tester, LogicalKeyboardKey.pageDown);
      expect(page.actions, isEmpty);
      await press(tester, LogicalKeyboardKey.enter);
      expect(ok, 1);
      expect(page.actions, isEmpty);
      await tester.pumpAndSettle();
      expect(intercepts, [on, off, on]);
      await press(tester, LogicalKeyboardKey.enter);
      expect(page.actions, [RemoteAction.playPause]);
    });

    testWidgets('按住回车关掉对话框，手还没松：重复事件不会点到页面上的按钮', (tester) async {
      final page = await open(tester);
      showDialog<void>(
        context: page.context,
        builder: (context) => TextButton(
          autofocus: true,
          onPressed: () => Navigator.pop(context),
          child: const Text('好'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('好'), findsNothing);
      expect(page.buttonFocus.hasPrimaryFocus, isTrue);
      expect(await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter), isTrue);
      expect(page.taps, 0);
      expect(page.actions, isEmpty);
      // 按下不是我们吃掉的，抬起要放行。
      expect(await tester.sendKeyUpEvent(LogicalKeyboardKey.enter), isFalse);
      await press(tester, LogicalKeyboardKey.enter);
      expect(page.actions, [RemoteAction.playPause]);
      expect(page.taps, 0);
    });

    testWidgets('底部面板打开时不响应', (tester) async {
      final page = await open(tester);
      showModalBottomSheet<void>(
        context: page.context,
        builder: (context) => const SizedBox(height: 200, child: Text('设置')),
      );
      await tester.pumpAndSettle();
      expect(intercepts.last, off);
      await press(tester, LogicalKeyboardKey.enter);
      expect(page.actions, isEmpty);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(intercepts.last, on);
      await press(tester, LogicalKeyboardKey.enter);
      expect(page.actions, [RemoteAction.playPause]);
    });

    testWidgets('正在输入文字时不响应，收起后恢复', (tester) async {
      final page = await open(tester);
      await tester.tap(find.byType(TextField));
      await tester.pumpAndSettle();
      expect(isTextInputFocused(), isTrue);
      expect(intercepts.last, off);
      await press(tester, LogicalKeyboardKey.space);
      await press(tester, LogicalKeyboardKey.period);
      expect(page.actions, isEmpty);
      page.buttonFocus.requestFocus();
      await tester.pumpAndSettle();
      expect(intercepts.last, on);
      await press(tester, LogicalKeyboardKey.space);
      expect(page.actions, [RemoteAction.playPause]);
    });

    testWidgets('页面自己说不响应（跟拍面板）：调 sync 后停止拦截，按键放行', (tester) async {
      final page = await open(tester);
      page.busy = true;
      page.remote.sync();
      expect(intercepts.last, off);
      await press(tester, LogicalKeyboardKey.enter);
      expect(page.actions, isEmpty);
      expect(page.taps, 1);
      page.busy = false;
      page.remote.sync();
      expect(intercepts.last, on);
    });

    testWidgets('离开页面后停止拦截，晚到的按键告诉安卓端没人要', (tester) async {
      await open(tester);
      expect(await nativeKey(24), isTrue);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pumpAndSettle();
      expect(intercepts.last, off);
      expect(await nativeKey(24), isFalse);
    });

    testWidgets('换成另一个同样的页面，旧页面收尾时不会关掉新页面的拦截', (tester) async {
      final old = await open(tester);
      Navigator.of(
        old.context,
      ).pushReplacement(MaterialPageRoute<void>(builder: (_) => const _Page()));
      await tester.pumpAndSettle();
      final page = tester.state<_PageState>(find.byType(_Page));
      expect(page, isNot(same(old)));
      expect(intercepts.last, on);
      await nativeKey(24);
      expect(page.actions, [RemoteAction.playPause]);
      expect(old.actions, isEmpty);
    });
  });

  group('两个播放页叠着', () {
    const on = (active: true, volumeKeys: true);
    const off = (active: false, volumeKeys: false);

    /// 在 [below] 上面再打开一页。
    Future<_PageState> pushAbove(WidgetTester tester, _PageState below) async {
      Navigator.of(
        below.context,
      ).push(MaterialPageRoute<void>(builder: (_) => const _Page()));
      await tester.pumpAndSettle();
      final above = tester.state<_PageState>(find.byType(_Page));
      expect(above, isNot(same(below)));
      return above;
    }

    testWidgets('上面那页收遥控，返回后还给下面那页', (tester) async {
      final below = await open(tester);
      final above = await pushAbove(tester, below);
      expect(intercepts.last, on);
      await nativeKey(24);
      expect(above.actions, [RemoteAction.playPause]);

      // 上面那页开关弹窗，被盖住的那页不来抢。
      showDialog<void>(
        context: above.context,
        builder: (_) => const AlertDialog(),
      );
      await tester.pumpAndSettle();
      expect(intercepts.last, off);
      Navigator.pop(above.context);
      await tester.pumpAndSettle();
      expect(intercepts.last, on);

      Navigator.pop(above.context);
      await tester.pumpAndSettle();
      expect(tester.state<_PageState>(find.byType(_Page)), same(below));
      expect(intercepts.last, on);
      now += const Duration(seconds: 1);
      expect(await nativeKey(24), isTrue);
      expect(below.actions, [RemoteAction.playPause]);
      expect(above.actions, hasLength(1));
    });

    testWidgets('两页一起关掉：停止拦截', (tester) async {
      await pushAbove(tester, await open(tester));
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(intercepts.last, off);
      expect(await nativeKey(24), isFalse);
    });
  });

  group('UT-07 动作提示', () {
    testWidgets('0.6 秒后消失，期间不拦点击', (tester) async {
      final page = await open(tester);
      page.flash.show(RemoteAction.next, label: '下一段');
      await tester.pump();
      expect(find.text('下一段'), findsOneWidget);
      // 提示正好盖在按钮上。
      expect(
        tester
            .getRect(find.text('下一段'))
            .overlaps(tester.getRect(find.byType(FilledButton))),
        isTrue,
      );
      await tester.tap(find.byType(FilledButton), warnIfMissed: false);
      expect(page.taps, 1);
      await tester.pump(const Duration(milliseconds: 590));
      expect(find.text('下一段'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.text('下一段'), findsNothing);
      expect(page.flash.visible, isFalse);
    });

    testWidgets('连着触发：换成新的，重新计 0.6 秒', (tester) async {
      final page = await open(tester);
      page.flash.show(RemoteAction.playPause);
      await tester.pump(const Duration(milliseconds: 400));
      page.flash.show(RemoteAction.restart);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('播放 / 暂停'), findsNothing);
      expect(find.text('从头再来'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 210));
      expect(find.text('从头再来'), findsNothing);
    });

    testWidgets('提示还没消失就离开页面，不出错', (tester) async {
      final page = await open(tester);
      page.flash.show(RemoteAction.next);
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('四种皮肤、竖屏小视频框、大字体都放得下，字够大', (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      for (final skin in Skin.all) {
        final skins = SkinController()..value = skin;
        final flash = RemoteFlashController();
        await tester.pumpWidget(
          SkinScope(
            controller: skins,
            child: MaterialApp(
              theme: skin.toTheme(),
              home: Center(
                child: SizedBox(
                  width: 360,
                  height: 202,
                  child: RemoteFlash(controller: flash),
                ),
              ),
            ),
          ),
        );
        flash.show(RemoteAction.playPause);
        await tester.pump();
        final box = tester.getRect(find.byType(RemoteFlash));
        final text = tester.getRect(find.text('播放 / 暂停'));
        expect(box.contains(text.topLeft), isTrue, reason: '${skin.id}');
        expect(box.contains(text.bottomRight), isTrue, reason: '${skin.id}');
        expect(text.height, greaterThan(40), reason: '${skin.id}');
        await tester.pump(RemoteFlashController.duration);
        await tester.pumpWidget(const SizedBox());
        flash.dispose();
        skins.dispose();
      }
    });
  });

  group('UT-07 首次提示', () {
    testWidgets('第一次收到外接按键提示一次，换页面、重开都不再提示', (tester) async {
      final page = await open(tester);
      await press(tester, LogicalKeyboardKey.enter);
      expect(page.hints, 1);
      expect(page.actions, [RemoteAction.playPause]);
      await press(tester, LogicalKeyboardKey.enter);
      expect(page.hints, 1);

      await tester.pumpWidget(const SizedBox());
      final again = await open(tester);
      expect(again, isNot(same(page)));
      await press(tester, LogicalKeyboardKey.enter);
      expect(again.actions, hasLength(1));
      expect(again.hints, 0);
    });

    testWidgets('没触发动作的键、机身音量键不提示', (tester) async {
      final page = await open(tester);
      await press(tester, LogicalKeyboardKey.keyA);
      await press(tester, LogicalKeyboardKey.audioVolumeUp);
      expect(page.hints, 0);
      await nativeKey(24);
      expect(page.hints, 1);
    });

    testWidgets('分不清是不是外接的音量键（Android 10 以下）能用，但不提示', (tester) async {
      mock(externalSupported: false, prefs: {'remote.volumeKeys': true});
      final page = await open(tester);
      await nativeKey(24, external: null);
      expect(page.actions, [RemoteAction.playPause]);
      expect(page.hints, 0);
    });
  });

  group('UT-08 按一下试试', () {
    Future<_PageState> openPanel(WidgetTester tester) async {
      final page = await open(tester);
      showRemotePanel(page.context, page.remote);
      await tester.pumpAndSettle();
      expect(find.text('按一下遥控器上的键'), findsOneWidget);
      return page;
    }

    testWidgets('显示键名和动作，不影响播放，也不算首次提示', (tester) async {
      final page = await openPanel(tester);
      await press(tester, LogicalKeyboardKey.pageDown);
      expect(find.text('收到：翻页（Page Down）'), findsOneWidget);
      expect(_trialText('下一个'), findsOneWidget);
      expect(find.text('第 1 次'), findsOneWidget);

      await press(tester, LogicalKeyboardKey.enter);
      expect(find.text('收到：回车'), findsOneWidget);
      expect(_trialText('播放 / 暂停'), findsOneWidget);
      now += const Duration(milliseconds: 200);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(_trialText('从头再来'), findsOneWidget);
      now += const Duration(milliseconds: 200);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(find.textContaining('多按的不算'), findsOneWidget);
      expect(find.text('第 4 次'), findsOneWidget);

      expect(page.actions, isEmpty);
      expect(page.taps, 0);
      expect(page.hints, 0);
    });

    testWidgets('不认识的键显示键名和“没有对应的动作”，Esc 也不会关掉面板', (tester) async {
      await openPanel(tester);
      await press(tester, LogicalKeyboardKey.keyA);
      expect(find.text('收到：A'), findsOneWidget);
      expect(find.text('这个键没有对应的动作'), findsOneWidget);
      await press(tester, LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('收到：Esc'), findsOneWidget);
    });

    testWidgets('试键时仍然拦外接音量键；关掉面板后回到正常', (tester) async {
      final page = await openPanel(tester);
      expect(intercepts.last, (active: true, volumeKeys: true));
      await nativeKey(24);
      await tester.pump();
      expect(find.text('收到：音量加'), findsOneWidget);
      expect(_trialText('播放 / 暂停'), findsOneWidget);
      expect(page.actions, isEmpty);

      Navigator.pop(page.context);
      await tester.pumpAndSettle();
      expect(find.byType(RemotePanel), findsNothing);
      await press(tester, LogicalKeyboardKey.enter);
      expect(page.actions, [RemoteAction.playPause]);
      expect(intercepts.last, (active: true, volumeKeys: true));
    });

    testWidgets('没拦下来的音量键：说明只调音量，按开关给不同的话', (tester) async {
      final page = await openPanel(tester);
      await press(tester, LogicalKeyboardKey.audioVolumeDown);
      expect(find.text('收到：音量减'), findsOneWidget);
      expect(find.text('手机或耳机上的音量键，只调音量'), findsOneWidget);
      await page.remote.settings.setVolumeKeys(false);
      await tester.pump();
      expect(find.textContaining('打开下面的开关'), findsOneWidget);
    });

    testWidgets('没拦下来的拍照键：分不清来源又没开开关时，说要打开开关', (tester) async {
      const closed = '拍照键现在不当遥控，打开下面的开关才能用';
      const own = '手机自带的拍照键，不当遥控';

      // Android 9 及以下，开关默认关着：外接自拍器的拍照键也到这里。
      mock(externalSupported: false);
      var page = await openPanel(tester);
      expect(page.remote.settings.volumeKeys, isFalse);
      for (final key in [
        LogicalKeyboardKey.camera,
        LogicalKeyboardKey.cameraFocus,
      ]) {
        await press(tester, key, physicalKey: PhysicalKeyboardKey.f12);
        expect(find.text(closed), findsOneWidget);
        expect(find.text(own), findsNothing);
      }
      // 按它说的打开开关，就能用了。
      await page.remote.settings.setVolumeKeys(true);
      await tester.pump();
      expect(find.text(closed), findsNothing);
      await nativeKey(27, external: null);
      await tester.pump();
      expect(_trialText('播放 / 暂停'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());

      // Android 10 及以上分得清，拍照键不看开关。
      mock();
      page = await openPanel(tester);
      await press(
        tester,
        LogicalKeyboardKey.camera,
        physicalKey: PhysicalKeyboardKey.f12,
      );
      expect(find.text(own), findsOneWidget);
      await page.remote.settings.setVolumeKeys(false);
      await tester.pump();
      expect(find.text(own), findsOneWidget);
    });

    testWidgets('横屏、字体 1.3 倍：不滚动就能看到键名和动作', (tester) async {
      tester.view.physicalSize = const Size(640, 360);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      for (final skin in Skin.all) {
        final skins = SkinController()..value = skin;
        await tester.pumpWidget(
          SkinScope(
            controller: skins,
            child: MaterialApp(theme: skin.toTheme(), home: const _Page()),
          ),
        );
        await tester.pumpAndSettle();
        final page = tester.state<_PageState>(find.byType(_Page));
        showRemotePanel(page.context, page.remote);
        await tester.pumpAndSettle();
        await press(tester, LogicalKeyboardKey.enter);
        expect(
          tester.getRect(_trialText('播放 / 暂停')).bottom,
          lessThan(360),
          reason: '${skin.id}',
        );
        await tester.pumpWidget(const SizedBox());
        skins.dispose();
      }
    });

    testWidgets('360 宽、字体 1.3 倍，四种皮肤都不溢出，能滚到底', (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      for (final skin in Skin.all) {
        final skins = SkinController()..value = skin;
        await tester.pumpWidget(
          SkinScope(
            controller: skins,
            child: MaterialApp(theme: skin.toTheme(), home: const _Page()),
          ),
        );
        await tester.pumpAndSettle();
        final page = tester.state<_PageState>(find.byType(_Page));
        showRemotePanel(page.context, page.remote);
        await tester.pumpAndSettle();
        await press(tester, LogicalKeyboardKey.pageDown);
        // 不滚动就能看到试键的结果。
        expect(
          tester.getRect(find.text('收到：翻页（Page Down）')).bottom,
          lessThan(640),
          reason: '${skin.id}',
        );
        final last = find.textContaining('只在播放页有效');
        await tester.dragUntilVisible(
          last,
          find.byType(SingleChildScrollView),
          const Offset(0, -200),
        );
        await tester.pumpAndSettle();
        expect(
          tester.getRect(last).bottom,
          lessThanOrEqualTo(640),
          reason: '${skin.id}',
        );
        await tester.pumpWidget(const SizedBox());
        skins.dispose();
      }
    });
  });

  group('UT-09 音量键开关', () {
    test('Android 10 及以上默认开，以下默认关；默认值不存', () async {
      final modern = RemoteSettings();
      expect(modern.loaded, isFalse);
      expect(modern.volumeKeys, isFalse);
      await modern.load();
      expect(modern.externalSupported, isTrue);
      expect(modern.volumeKeys, isTrue);
      final p = await SharedPreferences.getInstance();
      expect(p.containsKey('remote.volumeKeys'), isFalse);

      mock(externalSupported: false);
      final old = RemoteSettings();
      await old.load();
      expect(old.externalSupported, isFalse);
      expect(old.volumeKeys, isFalse);
    });

    test('改过就按改的来', () async {
      final a = RemoteSettings();
      await a.setVolumeKeys(false);
      final b = RemoteSettings();
      await b.load();
      expect(b.volumeKeys, isFalse);

      mock(externalSupported: false);
      final c = RemoteSettings();
      await c.setVolumeKeys(true);
      final d = RemoteSettings();
      await d.load();
      expect(d.volumeKeys, isTrue);
    });

    test('没有安卓端（测试、其他平台）时当作分不清，不出错', () async {
      messenger.setMockMethodCallHandler(channel, null);
      final s = RemoteSettings();
      await s.load();
      expect(s.volumeKeys, isFalse);
    });

    testWidgets('面板里关掉开关：存下来，安卓端不再拦音量键', (tester) async {
      final page = await open(tester);
      showRemotePanel(page.context, page.remote);
      await tester.pumpAndSettle();
      expect(find.textContaining('只认外接设备'), findsOneWidget);
      final toggle = find.byType(SwitchListTile);
      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      expect(intercepts.last, (active: true, volumeKeys: false));
      final p = await SharedPreferences.getInstance();
      expect(p.getBool('remote.volumeKeys'), isFalse);
    });

    testWidgets('Android 10 以下说明机身音量键也会当遥控', (tester) async {
      mock(externalSupported: false);
      final page = await open(tester);
      expect(intercepts, [(active: true, volumeKeys: false)]);
      showRemotePanel(page.context, page.remote);
      await tester.pumpAndSettle();
      expect(find.textContaining('按手机自己的音量键也会'), findsOneWidget);
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse,
      );
    });
  });
}

/// 试键结果里的动作名（下面“每个键做什么”里有同样的字）。
Finder _trialText(String text) => find.descendant(
  of: find.ancestor(
    of: find.textContaining('收到：'),
    matching: find.byType(Column),
  ).first,
  matching: find.text(text),
);

/// 代替播放页：一个有焦点的按钮、一个输入框、动作提示盖在上面。
class _Page extends StatefulWidget {
  const _Page();

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> {
  late final RemoteController remote = RemoteController(
    canRespond: () =>
        mounted && !busy && (ModalRoute.of(context)?.isCurrent ?? true),
    onAction: (action) {
      actions.add(action);
      sleep(stall);
    },
    onFirstKey: () => hints++,
  );
  final flash = RemoteFlashController();
  final buttonFocus = FocusNode();
  final actions = <RemoteAction>[];
  int taps = 0;
  int hints = 0;

  /// 做动作时界面卡住多久。
  Duration stall = Duration.zero;

  /// 相当于跟拍面板开着：不是弹窗，焦点也不变。
  bool busy = false;

  @override
  void initState() {
    super.initState();
    remote.attach();
  }

  @override
  void dispose() {
    remote.detach();
    flash.dispose();
    buttonFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Stack(
      children: [
        const Align(alignment: Alignment.topCenter, child: TextField()),
        Center(
          child: FilledButton(
            autofocus: true,
            focusNode: buttonFocus,
            onPressed: () => taps++,
            child: const Text('按钮'),
          ),
        ),
        Positioned.fill(child: RemoteFlash(controller: flash)),
      ],
    ),
  );
}
