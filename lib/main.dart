import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'skin/skin.dart';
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
          home: const PlayerScreen(),
        ),
      ),
    );
  }
}
