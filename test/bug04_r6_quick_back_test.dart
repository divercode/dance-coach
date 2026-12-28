// BUG-04 第三轮（产品经理的复现，收进来做回归）：录制页还在准备摄像头时就按返回，马上又点进来。
import 'package:dance_coach/compare/record_page.dart';
import 'package:dance_coach/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_media.dart';

const _a = Duration(seconds: 10);

RecordPage _page() => RecordPage(
  videoPath: 'source.mp4',
  a: _a,
  b: _a + const Duration(seconds: 1),
  speed: 1,
  mirrored: false,
  config: const PracticeConfig(countdownSeconds: 3, countdownSound: false),
);

void main() {
  for (final init in [300, 600, 1000]) {
    for (final stay in [0, 100, 300]) {
      testWidgets('R6 摄像头要 ${init}ms 才打开，进页 ${stay}ms 按返回，隔 0～900ms 再进', (
        tester,
      ) async {
        final f = installFakes(tester);
        f.camera.initDelay = Duration(milliseconds: init);
        final nav = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(navigatorKey: nav, home: const Text('首页')),
        );
        final bad = <int>[];
        for (var gap = 0; gap <= 900; gap += 100) {
          nav.currentState!.push(
            MaterialPageRoute<void>(builder: (_) => _page()),
          );
          await tester.pump();
          for (var t = 0; t < stay; t += 20) {
            await tester.pump(const Duration(milliseconds: 20));
          }
          await tester.binding.handlePopRoute();
          for (var t = 0; t < gap; t += 20) {
            await tester.pump(const Duration(milliseconds: 20));
          }
          nav.currentState!.push(
            MaterialPageRoute<void>(builder: (_) => _page()),
          );
          for (var i = 0; i < 250; i++) {
            await tester.pump(const Duration(milliseconds: 20));
          }
          final black = find.text('黑屏').evaluate().isNotEmpty;
          final ready = find.text('开始').evaluate().isNotEmpty;
          if (black || !ready || f.camera.alive.length != 1) bad.add(gap);
          nav.currentState!.popUntil((r) => r.isFirst);
          for (var i = 0; i < 150; i++) {
            await tester.pump(const Duration(milliseconds: 20));
          }
        }
        // ignore: avoid_print
        print('R6 打开 ${init}ms、停留 ${stay}ms：出问题的间隔 $bad');
        expect(bad, isEmpty);
      });
    }
  }
}
