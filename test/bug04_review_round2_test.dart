// BUG-04 第二轮验收补的几种情况（产品经理写的复现，收进来做回归）：正在保存时连按返回、保存中改微调、存了录像后重试。
import 'dart:io';

import 'package:dance_coach/compare/compare_page.dart';
import 'package:dance_coach/compare/record_page.dart';
import 'package:dance_coach/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_media.dart';

const _a = Duration(seconds: 10);

ComparePage _comparePage({Widget Function()? retake}) {
  final file = File(
    '${Directory.systemTemp.path}/fake_cmp_${DateTime.now().microsecondsSinceEpoch}.mp4',
  )..writeAsBytesSync([0]);
  fakeFileDurations[file.absolute.path.replaceAll('\\', '/').toLowerCase()] =
      const Duration(seconds: 5);
  return ComparePage(
    sourcePath: 'source.mp4',
    sourceStart: _a,
    sourceEnd: _a + const Duration(milliseconds: 4700),
    speed: 1,
    sourceMirrored: false,
    recordingPath: file.path,
    recordingLead: const Duration(milliseconds: 300),
    sourceRunUntilStop: const Duration(milliseconds: 4700),
    retake: retake ?? () => const SizedBox(),
  );
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() done, {
  Duration limit = const Duration(seconds: 40),
  Duration step = const Duration(milliseconds: 20),
}) async {
  var t = Duration.zero;
  while (!done()) {
    if (t > limit) fail('等了 $limit 还没到');
    await tester.pump(step);
    t += step;
  }
}

Future<void> _frames(WidgetTester tester, [int n = 20]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// 首页 → 练习页 → 对比页，三层，用来看有没有多退一页。
Future<GlobalKey<NavigatorState>> _threeDeep(
  WidgetTester tester, {
  Widget Function()? retake,
}) async {
  final nav = GlobalKey<NavigatorState>();
  await tester.pumpWidget(
    MaterialApp(
      navigatorKey: nav,
      home: const Scaffold(body: Text('首页')),
    ),
  );
  nav.currentState!.push(
    MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('练习页'))),
  );
  await _frames(tester, 6);
  nav.currentState!.push(
    MaterialPageRoute<void>(builder: (_) => _comparePage(retake: retake)),
  );
  await _pumpUntil(tester, () => find.text('保存到相册').evaluate().isNotEmpty);
  await _frames(tester, 6);
  return nav;
}

void main() {
  testWidgets('R1 正在保存时连按两下返回：只退一页', (tester) async {
    final f = installFakes(tester);
    f.native.saveDelay = const Duration(seconds: 1);
    await _threeDeep(tester);
    await tester.tap(find.text('保存到相册'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.binding.handlePopRoute();
    await _frames(tester, 30);
    // ignore: avoid_print
    print(
      'R1 练习页还在：${find.text('练习页').evaluate().isNotEmpty}；'
      '退到了首页：${find.text('首页').evaluate().isNotEmpty}',
    );
    expect(find.text('练习页'), findsOneWidget);
  });

  testWidgets('R1b 正在保存时先点"重录"再按返回：不会乱跳', (tester) async {
    final f = installFakes(tester);
    f.native.saveDelay = const Duration(seconds: 1);
    await _threeDeep(tester, retake: () => const Scaffold(body: Text('重录页')));
    await tester.tap(find.text('保存到相册'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('重录'));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.text('重录'));
    await _frames(tester, 30);
    // ignore: avoid_print
    print(
      'R1b 重录页个数：${find.text('重录页', skipOffstage: false).evaluate().length}；'
      '练习页：${find.text('练习页', skipOffstage: false).evaluate().length}',
    );
    expect(find.text('重录页', skipOffstage: false), findsOneWidget);
    expect(find.text('练习页', skipOffstage: false), findsOneWidget);
  });

  testWidgets('R2 保存进行中改了微调：新的一版不能算"已保存"', (tester) async {
    final f = installFakes(tester);
    f.native.saveDelay = const Duration(milliseconds: 500);
    await _threeDeep(tester);
    await tester.tap(find.text('保存到相册'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byTooltip('录像往前挪 0.04 秒'));
    await _frames(tester, 40);
    // ignore: avoid_print
    print(
      'R2 存了 ${f.native.saved.length} 份，合成了 ${f.native.exports.length} 次；'
      '页面说"就是上面播放的这个"：${find.text('保存的视频就是上面播放的这个').evaluate().isNotEmpty}',
    );
    expect(f.native.exports, hasLength(2));
    expect(f.native.saved, hasLength(1));
    expect(find.text('保存的视频就是上面播放的这个'), findsNothing);
  });

  testWidgets('R3 合成失败先存了自己的录像，重试成功后：不能说对比视频已经存了', (tester) async {
    final f = installFakes(tester);
    f.native.exportError = 'Codec failure';
    await tester.pumpWidget(MaterialApp(home: _comparePage()));
    await _pumpUntil(tester, () => find.text('没能生成对比视频').evaluate().isNotEmpty);
    await tester.tap(find.text('保存我的录像'));
    await _frames(tester);
    expect(f.native.saved, hasLength(1));
    f.native.exportError = null;
    await tester.tap(find.text('重试'));
    await _pumpUntil(tester, () => find.text('保存到相册').evaluate().isNotEmpty);
    await _frames(tester);
    // ignore: avoid_print
    print(
      'R3 页面说"保存的视频就是上面播放的这个"：'
      '${find.text('保存的视频就是上面播放的这个').evaluate().isNotEmpty}（实际存的是 ${f.native.saved}）',
    );
    expect(find.text('保存的视频就是上面播放的这个'), findsNothing);
  });

  for (final speed in [0.5, 1.5]) {
    testWidgets('R4 A 点就是 0:00、$speed×：开头也要对准', (tester) async {
      final f = installFakes(tester);
      f.camera.returnDelay = const Duration(milliseconds: 100);
      final b = Duration(milliseconds: (4000 * speed).round());
      await tester.pumpWidget(
        MaterialApp(
          home: RecordPage(
            videoPath: 'source.mp4',
            a: Duration.zero,
            b: b,
            speed: speed,
            mirrored: false,
            config: const PracticeConfig(
              countdownSeconds: 3,
              countdownSound: false,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('开始'));
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      final source = f.video.source!;
      final samples = <(DateTime, Duration)>[];
      final clock = tester.binding.clock;
      await _pumpUntil(tester, () {
        samples.add((clock.now(), source.position));
        return f.native.exports.isNotEmpty ||
            find.textContaining('作废').evaluate().isNotEmpty;
      });
      if (f.native.exports.isEmpty) {
        // ignore: avoid_print
        print('R4 $speed×：第一条作废了');
        fail('第一条作废');
      }
      final e = f.native.exports.first;
      Duration actualAt(int recMs) {
        final t = f.camera.frame0!.add(Duration(milliseconds: recMs));
        var best = samples.first;
        for (final x in samples) {
          if (!x.$1.isAfter(t)) best = x;
        }
        return best.$2;
      }

      final err =
          (((e['sourceStartMs']! as int) -
                      actualAt(e['recordingStartMs']! as int).inMilliseconds) /
                  speed)
              .round();
      final endErr =
          (((e['sourceEndMs']! as int) -
                      actualAt(e['recordingEndMs']! as int).inMilliseconds) /
                  speed)
              .round();
      // ignore: avoid_print
      print('R4 $speed×：开头差 ${err}ms，结尾差 ${endErr}ms');
      expect(err.abs(), lessThanOrEqualTo(33));
      expect(endErr.abs(), lessThanOrEqualTo(33));
      await tester.pumpWidget(const SizedBox());
    });
  }
  for (final ms in [-60, -120, -200, 60, 120, 200]) {
    testWidgets('R5 刚开播时位置估得不准、之后慢慢修正 ${ms}ms：不能当成中途停过', (tester) async {
      final f = installFakes(tester);
      f.video.correction = Duration(milliseconds: ms);
      await tester.pumpWidget(
        const MaterialApp(
          home: RecordPage(
            videoPath: 'source.mp4',
            a: _a,
            b: Duration(seconds: 16),
            speed: 1,
            mirrored: false,
            config: PracticeConfig(countdownSeconds: 3, countdownSound: false),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('开始'));
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      await _pumpUntil(
        tester,
        () =>
            f.native.exports.isNotEmpty ||
            find.textContaining('作废').evaluate().isNotEmpty,
      );
      final e = f.native.exports.isEmpty ? null : f.native.exports.first;
      final cut = e == null ? '第一条作废' : '录到 ${e['sourceEndMs']}（应到 16000）';
      // ignore: avoid_print
      print(
        'R5 ${ms}ms：$cut，提示停过：${find.textContaining('只保留了前面这一段').evaluate().isNotEmpty}',
      );
      expect(e?['sourceEndMs'] as int? ?? 0, greaterThan(15800));
      await tester.pumpWidget(const SizedBox());
    });
  }
}
