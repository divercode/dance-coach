import 'dart:async';

import 'package:camera_android_camerax/camera_android_camerax.dart';
import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'compare/record_files.dart';
import 'native_bridge.dart';
import 'skin/skin.dart';
import 'skin/skin_widgets.dart';
import 'test_log.dart';
import 'ui/player_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    final text = await rootBundle.loadString('assets/fonts/OFL.txt');
    yield LicenseEntryWithLineBreaks([
      'ZCOOL KuaiLe',
      'ZCOOL QingKe HuangYou',
    ], text);
  });
  // 测试记录（OPT-13）：读回上次存的；没接住的错误也收一份，原来的处理照旧走。
  unawaited(TestLog.instance.init());
  unawaited(
    NativeBridge.appInfo().then(
      (i) => TestLog.instance.add(TestLog.launch, i?.version ?? '未知'),
    ),
  );
  final flutterError = FlutterError.onError;
  FlutterError.onError = (details) {
    TestLog.instance.addError(details.exception, details.stack);
    flutterError?.call(details);
  };
  final platformError = PlatformDispatcher.instance.onError;
  PlatformDispatcher.instance.onError = (error, stack) {
    TestLog.instance.addError(error, stack);
    return platformError?.call(error, stack) ?? false;
  };
  // BUG-11 2.1：录像写进 App 自己的目录，不放缓存；打开时清掉上次没来得及删的。
  if (CameraPlatform.instance case final AndroidCameraCameraX old) {
    // 旧对象的录制事件队列从来没人读，每一帧的事件都攒在里面，到关 App 才放：先掐掉。
    // ignore: invalid_use_of_visible_for_testing_member
    unawaited(old.videoRecordingEventStreamQueue.cancel(immediate: true));
    CameraPlatform.instance = RecordingCameraX();
  }
  await RecordFiles.clearLeftovers();
  final skins = SkinController();
  await skins.load();
  runApp(DanceCoachApp(skins: skins));
}

class DanceCoachApp extends StatelessWidget {
  const DanceCoachApp({super.key, required this.skins});

  final SkinController skins;

  @override
  Widget build(BuildContext context) {
    return SkinScope(
      controller: skins,
      child: ValueListenableBuilder<Skin>(
        valueListenable: skins,
        builder: (context, skin, _) => MaterialApp(
          title: '舞蹈跟练',
          debugShowCheckedModeBanner: false,
          theme: skin.toTheme(),
          // 底部导航栏跟着皮肤走（OPT-14 2.3）；录制页、对比页自己再盖一层黑的。
          builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
            value: navBarStyle(skin),
            child: child!,
          ),
          home: const PlayerScreen(),
        ),
      ),
    );
  }
}
