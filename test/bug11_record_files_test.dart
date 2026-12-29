// BUG-11 第一批：录像不放缓存（2.1）、录之前先看空间（2.2）、中途满了说清楚（2.3）。
//
// 假的缓存目录是 [fakeCacheDir]，"清缓存"就是 [clearFakeCache]（系统空间少时每分钟一次，
// 正在用的也清）。假摄像头照真插件的样子：写到录制页给的路径（RecordFiles.nextRecordingPath）。
import 'dart:io';

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/compare/compare_page.dart';
import 'package:dance_coach/compare/record_files.dart';
import 'package:dance_coach/compare/record_page.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/test_log.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_media.dart';

Duration ms(num v) => Duration(microseconds: (v * 1000).round());
Duration sec(num v) => Duration(microseconds: (v * 1e6).round());
const mb = 1024 * 1024;

const beats4 = PracticeConfig(
  countdownType: CountdownType.beats,
  countdownBeats: 4,
);

void seedRecordLatency(int playMs) => resetRecordStartLatency(
  StartLatencyModel()
    ..record(AudioOutput.speaker, StartKind.resume, playMs)
    ..record(AudioOutput.speaker, StartKind.resume, playMs),
);

/// A = 10 秒，B = 10 秒 + [seconds]。
RecordPage recordPage({double seconds = 4, double speed = 1}) => RecordPage(
  videoPath: 'source.mp4',
  a: sec(10),
  b: sec(10 + seconds),
  speed: speed,
  mirrored: false,
  config: beats4,
  bpm: 120,
  grid: const BeatGrid(bpm: 120),
);

Widget page({double seconds = 4, double speed = 1}) => MaterialApp(
  home: recordPage(seconds: seconds, speed: speed),
);

bool shows(String text) => find.textContaining(text).evaluate().isNotEmpty;

Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() done, {
  Duration limit = const Duration(seconds: 60),
}) async {
  var t = Duration.zero;
  while (!done()) {
    if (t > limit) fail('等了 $limit 还没到');
    await tester.pump(ms(10));
    t += ms(10);
  }
}

Future<void> waitReady(WidgetTester tester) =>
    pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);

Future<void> tapStart(WidgetTester tester) async {
  await waitReady(tester);
  await tester.tap(find.text('开始'));
  await tester.pump();
}

Future<void> finishUp(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(sec(15));
}

Future<Directory> recDir() => RecordFiles.recordingsDir();

bool inCache(String path) =>
    File(path).absolute.path.startsWith(fakeCacheDir.absolute.path);

bool startEnabled(WidgetTester tester) {
  final b = tester.widget<ButtonStyleButton>(
    find.ancestor(
      of: find.text('开始'),
      matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
    ),
  );
  return b.onPressed != null;
}

void main() {
  group('2.1 录像不放缓存', () {
    testWidgets('UT-01 走位、数拍、录到一半各清一次缓存：照样进对比页，录像、对比视频都不在缓存里', (tester) async {
      final f = installFakes(tester, walkInSec: 5);
      seedRecordLatency(120);
      await tester.pumpWidget(page());
      await tapStart(tester);
      await tester.pump(sec(2.5));
      clearFakeCache(); // 走位剩 3 秒左右
      await pumpUntil(tester, () => fakeTicks.length >= 2);
      clearFakeCache(); // 数拍
      await pumpUntil(tester, () => find.text('提前结束').evaluate().isNotEmpty);
      await tester.pump(sec(1));
      clearFakeCache(); // 录到一半
      await pumpUntil(tester, () => f.native.exports.isNotEmpty);
      final e = f.native.exports.first;
      final rec = e['recording']! as String;
      final out = e['out']! as String;
      expect(inCache(rec), isFalse, reason: rec);
      expect(inCache(out), isFalse, reason: out);
      expect(rec.contains('recordings'), isTrue);
      clearFakeCache();
      expect(File(rec).existsSync(), isTrue);
      await finishUp(tester);
    });

    testWidgets('UT-02 对比页上清缓存，再改微调、存相册、存录像：文件都在', (tester) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      await tester.pumpWidget(page());
      await tapStart(tester);
      await pumpUntil(tester, () => f.native.exports.isNotEmpty);
      await tester.pump(sec(1));
      final cmp = tester.widget<ComparePage>(find.byType(ComparePage));
      clearFakeCache();
      await tester.tap(find.byTooltip('录像往后挪 0.04 秒'));
      await tester.pump(sec(1));
      await pumpUntil(tester, () => f.native.exports.length >= 2);
      expect(File(cmp.recordingPath).existsSync(), isTrue);
      clearFakeCache();
      await tester.tap(find.text('保存到相册'));
      await pumpUntil(tester, () => f.native.saved.isNotEmpty);
      expect(File(f.native.saved.last).existsSync(), isTrue);
      await finishUp(tester);
    });

    testWidgets('UT-03 取消、作废、离开对比页：目录里没留下这一条的文件', (tester) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: nav, home: const Text('练习页')),
      );
      nav.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => recordPage()),
      );
      // 数拍时取消
      await tapStart(tester);
      await pumpUntil(tester, () => fakeTicks.length >= 2);
      await tester.tap(find.text('取消'));
      await tester.pump(sec(1));
      // 不到 1 秒点"提前结束"：作废
      await tapStart(tester);
      await pumpUntil(tester, () => find.text('提前结束').evaluate().isNotEmpty);
      await tester.pump(ms(300));
      await tester.tap(find.text('提前结束'));
      await waitReady(tester);
      expect((await recDir()).listSync(), isEmpty, reason: '取消、作废的都删了');
      // 录完进对比页，选"不要了"离开
      await tapStart(tester);
      await pumpUntil(tester, () => f.native.exports.isNotEmpty);
      await tester.pump(sec(2));
      expect((await recDir()).listSync(), isNotEmpty, reason: '对比页上时还在');
      nav.currentState!.maybePop();
      for (var i = 0; i < 50; i++) {
        await tester.pump(ms(20));
        if (find.text('不要了').evaluate().isNotEmpty) {
          await tester.tap(find.text('不要了'));
          break;
        }
      }
      await pumpUntil(tester, () => find.text('练习页').evaluate().isNotEmpty);
      await tester.pump(sec(1));
      expect((await recDir()).listSync(), isEmpty, reason: '离开对比页都删了');
      await finishUp(tester);
    });

    testWidgets('没存成的录像文件当场删掉：保存时停录一直不回（产品经理验收 2477ae9；开始录就报错的见 UT-09）', (
      tester,
    ) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      await tester.pumpWidget(page());
      await tapStart(tester);
      await pumpUntil(tester, () => find.text('提前结束').evaluate().isNotEmpty);
      f.camera.stopDelay = const Duration(hours: 1);
      await pumpUntil(tester, () => shows('保存录像超时了'));
      await tester.pump(sec(10)); // 摄像头放掉
      expect((await recDir()).listSync(), isEmpty, reason: '超时没存成的文件删了');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(hours: 1));
    });

    // 产品经理验收 e22667f：放掉摄像头以后按路径删的那几行没有用例看守。停录报错时，文件只能
    // 靠它删（停录没成功，就没有"停好了再删"那一步）。
    for (final (name, during) in [
      ('录到一半切走', 'recording'),
      ('数拍时取消', 'counting'),
    ]) {
      testWidgets('$name、停录报错：摄像头放完以后目录是空的', (tester) async {
        final f = installFakes(tester);
        seedRecordLatency(120);
        await tester.pumpWidget(page());
        await tapStart(tester);
        if (during == 'recording') {
          await pumpUntil(
            tester,
            () => find.text('提前结束').evaluate().isNotEmpty,
          );
          await tester.pump(sec(1));
        } else {
          await pumpUntil(tester, () => fakeTicks.length >= 2);
        }
        expect((await recDir()).listSync(), isNotEmpty, reason: '正在录，文件已经有了');
        f.camera.stopFails = true;
        if (during == 'recording') {
          final b = tester.binding;
          b.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          b.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
          b.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        } else {
          await tester.tap(find.text('取消'));
        }
        await tester.pump(sec(15)); // 摄像头放完
        await tester.pump(sec(1));
        final left = (await recDir()).listSync();
        expect(left, isEmpty, reason: '$left');
        await tester.pumpWidget(const SizedBox());
        await tester.pump(sec(15));
      });
    }

    test('UT-04 打开 App 时清掉上次留下的录像、对比视频、没下完的临时文件，不碰别的', () async {
      final base = Directory.systemTemp.createTempSync('bug11_');
      addTearDown(() => base.deleteSync(recursive: true));
      final old = RecordFiles.base;
      RecordFiles.base = () async => base;
      addTearDown(() => RecordFiles.base = old);
      final rec = await RecordFiles.recordingsDir();
      final tmp = await RecordFiles.downloadTempDir();
      final files = [
        File('${rec.path}/REC_1.mp4'),
        File('${rec.path}/REC_2.mp4'),
        File('${rec.path}/compare_3.mp4'),
        File('${tmp.path}/abc.video.m4s'),
      ];
      final keep = [
        File('${base.path}/imported/我的视频.mp4'),
        File('${base.path}/bilibili/下载的.mp4'),
        File('${base.path}/test_log.txt'),
      ];
      for (final x in [...files, ...keep]) {
        x
          ..createSync(recursive: true)
          ..writeAsStringSync('x');
      }
      // 从旧包升级上来的：缓存里以前的录像、对比视频也删；别的不动。
      final cache = Directory.systemTemp.createTempSync('bug11_cache_');
      addTearDown(() => cache.deleteSync(recursive: true));
      final oldCache = RecordFiles.cacheBase;
      RecordFiles.cacheBase = () async => cache;
      addTearDown(() => RecordFiles.cacheBase = oldCache);
      final oldOnes = [
        File('${cache.path}/REC1234.mp4'),
        File('${cache.path}/compare_99.mp4'),
      ];
      final cacheKeep = [
        File('${cache.path}/tick_low.wav'),
        File('${cache.path}/image_picker_123.mp4'),
      ];
      for (final x in [...oldOnes, ...cacheKeep]) {
        x.writeAsStringSync('x');
      }
      files.addAll(oldOnes);
      keep.addAll(cacheKeep);
      await RecordFiles.clearLeftovers();
      for (final x in files) {
        expect(x.existsSync(), isFalse, reason: x.path);
      }
      for (final x in keep) {
        expect(x.existsSync(), isTrue, reason: x.path);
      }
    });
  });

  group('2.2 录之前先看空间', () {
    testWidgets('UT-05、UT-06 15 秒的段落：5 GB 不写；150 MB 写要多少、能点；60 MB 灰着，清完回来恢复', (
      tester,
    ) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      f.native.freeBytes = 5 * 1024 * mb;
      await tester.pumpWidget(page(seconds: 15));
      await waitReady(tester);
      await tester.pump();
      expect(shows('手机空间'), isFalse, reason: '够的时候什么都不写');
      expect(startEnabled(tester), isTrue);
      // 150 MB：写还剩多少、大约要多少，"开始"能点
      f.native.freeBytes = 150 * mb;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      expect(shows('手机空间不多了，还剩 150 MB，录这一段大约要 170 MB'), isTrue);
      expect(startEnabled(tester), isTrue);
      // 60 MB：连录像都放不下，"开始"灰着，写还差多少
      f.native.freeBytes = 60 * mb;
      final b = tester.binding;
      b.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      b.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      expect(shows('手机空间不够，录不了。清出大约 110 MB 再回来。'), isTrue);
      expect(startEnabled(tester), isFalse);
      // 切出去清了空间再回来：字没了，能点，能录完
      f.native.freeBytes = 5 * 1024 * mb;
      b.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      b.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      expect(shows('手机空间'), isFalse);
      expect(startEnabled(tester), isTrue);
      await tester.tap(find.text('开始'));
      await pumpUntil(tester, () => f.native.exports.isNotEmpty);
      await finishUp(tester);
    });

    testWidgets('有空间提示时每 2 秒再看一次：不离开这一页腾出空间也自己恢复', (tester) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      f.native.freeBytes = 60 * mb;
      await tester.pumpWidget(page(seconds: 15));
      await waitReady(tester);
      await tester.pump();
      expect(startEnabled(tester), isFalse);
      f.native.freeBytes = 5 * 1024 * mb; // 旧对比页这时才删完旧文件
      await tester.pump(sec(2));
      await tester.pump();
      expect(shows('手机空间'), isFalse);
      expect(startEnabled(tester), isTrue);
      // 没有提示以后不再一直查（UT-18）。
      final calls = f.native.freeBytesCalls;
      await tester.pump(sec(10));
      expect(f.native.freeBytesCalls, calls);
      await finishUp(tester);
    });

    test('UT-07 3 分钟的整首、0.5×：按实际放 6 分钟算', () {
      final full = RecordPageSpace.needed(
        from: Duration.zero,
        to: const Duration(minutes: 3),
        speed: 1,
      );
      final slow = RecordPageSpace.needed(
        from: Duration.zero,
        to: const Duration(minutes: 3),
        speed: 0.5,
      );
      expect((full.total / mb).round(), 830);
      expect((slow.total / mb).round(), 1550); // 360 秒：730 + 720 + 100
    });

    for (final (name, fails, never) in [
      ('报错', true, false),
      ('一直不回', false, true),
    ]) {
      testWidgets('UT-08 查剩余空间$name：当作够用，照常能录', (tester) async {
        final f = installFakes(tester);
        seedRecordLatency(120);
        f.native
          ..freeBytesFails = fails
          ..freeBytesNever = never;
        await tester.pumpWidget(page());
        await tapStart(tester);
        await pumpUntil(tester, () => f.native.exports.isNotEmpty);
        expect(shows('手机空间'), isFalse);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(sec(15));
      });
    }
  });

  group('2.3 中途满了，说清楚，不丢', () {
    for (final (name, atStart) in [
      ('开始录时 error code 3', true),
      ('结束时 finalized with error: 3', false),
    ]) {
      testWidgets('UT-09 $name：写"手机空间满了"，没有英文，半截文件删掉，点"重试"能录完', (tester) async {
        final f = installFakes(tester);
        seedRecordLatency(120);
        await tester.pumpWidget(page());
        if (atStart) {
          f.camera.startError = 'Video recording finalized before recording started with error code 3.';
        } else {
          f.camera
            ..stopFails = true
            ..stopErrorMessage = 'Video recording finalized with error: 3';
        }
        await tapStart(tester);
        await pumpUntil(tester, () => shows('手机空间满了'));
        expect(find.text('手机空间满了，这条没能存下来。清出一些空间，再点"重试"。'), findsOneWidget);
        expect(
          find.textContaining(RegExp('[A-Za-z]{3,}')),
          findsNothing,
          reason: '没有英文',
        );
        await tester.pump(sec(15));
        expect((await recDir()).listSync(), isEmpty, reason: '半截文件删掉了');
        f.camera
          ..startError = null
          ..stopFails = false;
        await tester.tap(find.text('重试'));
        await tapStart(tester);
        await pumpUntil(tester, () => f.native.exports.isNotEmpty);
        await finishUp(tester);
      });
    }

    testWidgets('UT-10 合成报错、剩 10 MB：写空间不够、录像还在；剩余改大后点"重试"能合成', (tester) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      await tester.pumpWidget(page());
      await tapStart(tester);
      await pumpUntil(tester, () => find.text('提前结束').evaluate().isNotEmpty);
      f.native
        ..exportError = 'ERROR_CODE_MUXING_FAILED: Muxer error'
        ..freeBytes = 10 * mb;
      await pumpUntil(tester, () => shows('手机空间不够，没能生成对比视频'));
      expect(shows('你的录像还在'), isTrue);
      final cmp = tester.widget<ComparePage>(find.byType(ComparePage));
      expect(File(cmp.recordingPath).existsSync(), isTrue);
      f.native
        ..exportError = null
        ..freeBytes = 5 * 1024 * mb;
      await tester.tap(find.text('重试'));
      await pumpUntil(tester, () => find.text('保存到相册').evaluate().isNotEmpty);
      await finishUp(tester);
    });

    testWidgets('合成时空间满了：不降到 720p 再试；腾出空间点"重试"还是 1080', (tester) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      await tester.pumpWidget(page());
      await tapStart(tester);
      await pumpUntil(tester, () => find.text('提前结束').evaluate().isNotEmpty);
      f.native.exportError =
          'ERROR_CODE_MUXING_FAILED ← No space left on device';
      await pumpUntil(tester, () => shows('手机空间不够，没能生成对比视频'));
      expect(f.native.exports, hasLength(1), reason: '满了不降到 720p 再试一次');
      expect(f.native.exports.single['width'], 1080);
      f.native.exportError = null;
      await tester.tap(find.text('重试'));
      await pumpUntil(tester, () => f.native.exports.length >= 2);
      expect(f.native.exports.last['width'], 1080);
      await finishUp(tester);
    });

    testWidgets('UT-17 报别的错照样退到 720 再试；失败页"重试"、更新画面失败的"重试"都先按 1080', (
      tester,
    ) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      await tester.pumpWidget(page());
      await tapStart(tester);
      await pumpUntil(tester, () => find.text('提前结束').evaluate().isNotEmpty);
      f.native.exportError = 'Codec failure';
      await pumpUntil(tester, () => shows('这台手机合成时出错了'));
      expect(
        [for (final e in f.native.exports) e['width']],
        [1080, 720],
        reason: '不是空间的错，照样退到 720 再试一次',
      );
      f.native.exportError = null;
      await tester.tap(find.text('重试'));
      await pumpUntil(tester, () => f.native.exports.length >= 3);
      expect(f.native.exports.last['width'], 1080, reason: '失败页的"重试"先按 1080');
      await pumpUntil(tester, () => find.text('保存到相册').evaluate().isNotEmpty);
      // 改微调重新合成又失败（1080、720 都失败）：横条上的"重试"也先按 1080。
      f.native.exportError = 'Codec failure';
      // 这一页在测试的 800×600 里，微调按钮被挤到右边外面：直接按它的处理。
      tester
          .widget<IconButton>(
            find.ancestor(
              of: find.byTooltip('录像往后挪 0.04 秒'),
              matching: find.byType(IconButton),
            ),
          )
          .onPressed!();
      await tester.pump();
      await pumpUntil(tester, () => shows('按新设置更新画面失败'));
      f.native.exportError = null;
      final n = f.native.exports.length;
      await tester.tap(find.text('重试'));
      await pumpUntil(tester, () => f.native.exports.length > n);
      expect(f.native.exports.last['width'], 1080, reason: '横条上的"重试"也先按 1080');
      await finishUp(tester);
    });

    testWidgets('UT-11 存相册报错、剩 10 MB：写空间不够；改大后再点一次存成', (tester) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      await tester.pumpWidget(page());
      await tapStart(tester);
      await pumpUntil(tester, () => find.text('保存到相册').evaluate().isNotEmpty);
      f.native
        ..saveError = 'open failed: ENOSPC (No space left on device)'
        ..freeBytes = 10 * mb;
      await tester.tap(find.text('保存到相册'));
      await pumpUntil(tester, () => shows('手机空间不够，没存进相册'));
      expect(shows('ENOSPC'), isFalse);
      // 等提示条收起来（它盖在按钮上）。
      await pumpUntil(tester, () => !shows('没存进相册'));
      await tester.pump(sec(1));
      f.native
        ..saveError = null
        ..freeBytes = 5 * 1024 * mb;
      await tester.tap(find.text('保存到相册'));
      await pumpUntil(tester, () => f.native.saved.isNotEmpty);
      await finishUp(tester);
    });

    testWidgets('UT-12 存相册报别的错（剩 5 GB）：写别的中文，没有英文；英文原因在测试记录里', (tester) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      TestLog.reset();
      await tester.pumpWidget(page());
      await tapStart(tester);
      await pumpUntil(tester, () => find.text('保存到相册').evaluate().isNotEmpty);
      f.native.saveError = 'IllegalStateException: something odd';
      await tester.tap(find.text('保存到相册'));
      await pumpUntil(tester, () => shows('没存进相册'));
      expect(shows('手机空间不够'), isFalse);
      expect(shows('IllegalStateException'), isFalse);
      expect(
        TestLog.instance.recent(TestLog.error, 5).join(),
        contains('something odd'),
      );
      await finishUp(tester);
    });
  });
}
