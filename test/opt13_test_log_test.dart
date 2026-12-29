// OPT-13：看得到版本号，测试记录一点就能复制出来（UT-01～UT-08）。
import 'dart:convert';
import 'dart:io';

import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/skin/skin.dart';
import 'package:dance_coach/test_log.dart';
import 'package:dance_coach/ui/settings_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/player_harness.dart';

const _native = MethodChannel('dance_coach/native');

/// 原生端报的版本号；[fail] 时报错。
void mockAppInfo(WidgetTester tester, {bool fail = false}) {
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_native, (
    call,
  ) async {
    if (call.method != 'appInfo') return null;
    if (fail) throw PlatformException(code: 'x');
    return {
      'versionName': '0.4.1-test.2',
      'versionCode': 2006,
      'model': 'Google Pixel 7',
      'android': '16',
    };
  });
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _native,
      null,
    ),
  );
}

/// 剪贴板收下来看。
String? mockClipboard(WidgetTester tester, void Function(String) onCopy) {
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'Clipboard.setData') {
        onCopy((call.arguments as Map)['text'] as String);
      }
      return null;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
  return null;
}

Widget row({Skin skin = Skin.classic, Map<String, String>? info}) =>
    MaterialApp(
      theme: skin.toTheme(),
      home: SkinScope(
        controller: SkinController()..value = skin,
        child: Scaffold(
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Align(
              alignment: Alignment.bottomCenter,
              child: TestRecordRow(testInfo: info == null ? null : () => info),
            ),
          ),
        ),
      ),
    );

Directory tempDir() {
  final d = Directory.systemTemp.createTempSync('opt13_');
  addTearDown(() {
    try {
      d.deleteSync(recursive: true);
    } catch (_) {}
  });
  return d;
}

void main() {
  setUp(TestRecordRow.resetInfo);
  tearDown(() => TestLog.reset());

  group('UT-01 / AC-1 版本号', () {
    testWidgets('原生端报 0.4.1-test.2 / 2006：写"版本 0.4.1-test.2（2006）"', (
      tester,
    ) async {
      mockAppInfo(tester);
      await tester.pumpWidget(row());
      await tester.pump();
      expect(find.text('版本 0.4.1-test.2（2006）'), findsOneWidget);
      expect(find.text('复制测试记录'), findsOneWidget);
      expect(find.text('粘贴到聊天里发给开发者。里面没有视频名字、链接和账号'), findsOneWidget);
    });

    testWidgets('原生端报错：写"版本 未知"，按钮照样能用', (tester) async {
      mockAppInfo(tester, fail: true);
      String? copied;
      mockClipboard(tester, (t) => copied = t);
      TestLog.reset();
      await tester.pumpWidget(row());
      await tester.pump();
      expect(find.text('版本 未知'), findsOneWidget);
      await tester.tap(find.text('复制测试记录'));
      await tester.pump();
      expect(copied, startsWith('舞蹈跟练 未知，安卓 未知，型号未知'));
      await tester.pump(const Duration(seconds: 3));
    });
  });

  testWidgets('UT-02 / AC-2 跳回 5 次、录 1 条、校准 1 次：各部分都有；"已复制"2 秒；连点 3 次', (
    tester,
  ) async {
    mockAppInfo(tester);
    final copies = <String>[];
    mockClipboard(tester, copies.add);
    final log = TestLog.reset();
    for (var i = 0; i < 5; i++) {
      log.add(
        TestLog.latency,
        '练习 kind=seek measured=${150 + i}ms estimate=150ms next=151ms output=speaker',
      );
    }
    log.add(
      TestLog.take,
      'record take reason=b walk=10s camStart=7000 camReady=7500 lastTick=11500 '
      'play=11850 started=12000 passA=12000 stop=14058 trim=4500 source=2000 recording=2058',
    );
    log.add(TestLog.calibrate, '自动校准 output=speaker lead=86ms ok');
    log.add(TestLog.calibrate, '用这个值 86ms（pool，speaker）');
    await tester.pumpWidget(
      row(
        info: const {'声音': '输出 speaker，提前量 86ms（外放的值）', '现在的视频': '1080×1920'},
      ),
    );
    await tester.pump();
    await tester.tap(find.text('复制测试记录'));
    await tester.pump();
    final text = copies.single;
    expect(
      text,
      startsWith('舞蹈跟练 0.4.1-test.2（2006），安卓 16，Google Pixel 7，复制于 '),
    );
    expect(text, contains('【声音】输出 speaker，提前量 86ms'));
    expect(text, contains('【现在的视频】1080×1920'));
    // 起播每种一行（OPT-13 2.2 产品经理补的写法）。
    expect(text, contains('跳回（外放）：150 151 152 153 154 ms，现在估计 151'));
    expect(text, contains('reason=b walk=10s'));
    expect(text, contains('lead=86ms'));
    expect(text, contains('用这个值 86ms'));
    expect(find.text('已复制'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 2100));
    expect(find.text('复制测试记录'), findsOneWidget);
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byKey(const ValueKey('copy-test-record')));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(copies, hasLength(4));
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('UT-03 / AC-3 加 3000 行：文件不超过 64KB，留最新的；复制的不超过 4000 字', (
    tester,
  ) async {
    final f = File('${tempDir().path}/test_log.txt');
    final log = TestLog.reset(file: () async => f);
    await log.init();
    for (var i = 0; i < 3000; i++) {
      log.add(
        i.isEven ? TestLog.take : TestLog.error,
        '第 $i 行 record take reason=b 一些中文让它长一点',
      );
    }
    await log.flush();
    expect(f.lengthSync(), lessThanOrEqualTo(TestLog.maxBytes));
    final saved = f.readAsStringSync();
    expect(saved, contains('第 2999 行'));
    expect(saved, isNot(contains('第 0 行 ')));
    final text = log.report(header: '头');
    expect(text.length, lessThanOrEqualTo(TestLog.maxCopy));
    expect(text, contains('第 2998 行'), reason: '最新的录制在');
    expect(text, contains('第 2999 行'), reason: '最新的出错在');
  });

  testWidgets('UT-04 / AC-3 重新建一个记录对象（当作重开 App）：旧的还在，接着往后加', (tester) async {
    final f = File('${tempDir().path}/test_log.txt');
    var log = TestLog.reset(file: () async => f);
    await log.init();
    log.add(TestLog.take, '第一条');
    await log.flush();
    log = TestLog.reset(file: () async => f);
    log.add(TestLog.take, '启动以后马上记的');
    await log.init();
    log.add(TestLog.take, '第二条');
    await log.flush();
    final lines = log.lines;
    expect(lines.indexWhere((l) => l.contains('第一条')), 0);
    expect(lines.last, contains('第二条'));
    expect(lines.any((l) => l.contains('启动以后马上记的')), isTrue);
    expect(f.readAsStringSync(), contains('第一条'));
  });

  testWidgets('UT-05 / AC-4 视频标题、路径、链接、BV 号、蓝牙名字：复制的和存的都没有', (tester) async {
    final f = File('${tempDir().path}/test_log.txt');
    mockAppInfo(tester); // 换成蓝牙时会问原生端系统报的延迟
    final log = TestLog.reset(file: () async => f);
    await log.init();
    // 下载的文件名一定带空格、括号（`标题 [1080P 高清] BV….mp4`），导入的也可能有空格。
    const title = "【翻跳】APT，副歌（镜面）'慢速'、练习室 [1080P 高清]";
    const buds = 'MyBudsXYZ';
    log.add(
      TestLog.error,
      'B 站：下载失败：https://www.bilibili.com/video/BV1xx411c7mD?p=1',
    );
    log.add(TestLog.error, 'B 站：短链没有指向视频：https://b23.tv/AbCd12');
    log.add(
      TestLog.error,
      '视频打不开：PathNotFoundException: /data/user/0/com.dancecoach.dance_coach/app_flutter/bili/$title.mp4',
    );
    log.add(
      TestLog.error,
      '合成失败：open failed: ENOENT /storage/emulated/0/Movies/舞蹈跟练/$title.mp4',
    );
    log.add(TestLog.error, '识别节拍失败：file:///data/user/0/x/$title.mp4');
    log.add(TestLog.error, '摄像头打不开：CameraAccess 别的 av170001');
    log.add(TestLog.detect, 'BV1Ab4y1C7dE 这一行里带着 BV 号');
    log.add(
      TestLog.error,
      '视频打不开：/data/user/0/com.dancecoach.dance_coach/files/bilibili/'
      '$title BV1xx411c7mD.mp4: open failed: ENOENT',
    );
    log.add(
      TestLog.error,
      '视频打不开：/data/user/0/com.dancecoach.dance_coach/files/imported/'
      '小明 生日 跳舞.mp4，后面还有字',
    );
    log.add(TestLog.error, '找不到 /storage/emulated/0/Download/$title');
    log.add(
      TestLog.error,
      'B 站：下载失败：/data/user/0/com.dancecoach.dance_coach/files/bilibili/'
      '$title.m4s.part 写不进去',
    );
    // 换了输出：测试记录只写种类（输出键里带着蓝牙设备）。
    StartLatencyTracker.instance.setOutput(AudioOutput.speaker);
    await StartLatencyTracker.instance.setOutput('bluetooth:$buds');
    StartLatencyTracker.instance.setOutput(AudioOutput.speaker);
    await log.flush();
    final text = log.report(header: '头');
    for (final where in [text, f.readAsStringSync()]) {
      for (final bad in [
        title,
        buds,
        '/data/',
        '/storage/',
        'BV1',
        'bilibili.com',
        'b23.tv',
        'av170001',
        'APT',
        '副歌',
        '镜面',
        '慢速',
        '练习室',
        '1080P',
        '小明',
        '生日',
      ]) {
        expect(where, isNot(contains(bad)), reason: bad);
      }
    }
    expect(text, contains('<链接>'));
    expect(text, contains('<文件>: open failed: ENOENT'), reason: '路径后面的原因留着');
    expect(text, contains('<文件>，后面还有字'));
    expect(text, contains('输出 speaker → bluetooth'));
  });

  group('UT-06 / AC-5 写不进去、攒着写', () {
    testWidgets('写文件一直报错：加记录、复制都不出错', (tester) async {
      // 父目录不存在：每次写都报错。
      final f = File('${tempDir().path}/没有这个目录/test_log.txt');
      final log = TestLog.reset(file: () async => f);
      await log.init();
      for (var i = 0; i < 10; i++) {
        log.add(TestLog.take, '第 $i 条');
      }
      await tester.pump(const Duration(seconds: 3));
      await log.flush();
      expect(log.report(header: '头'), contains('第 9 条'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('空间满了临时文件写不进去：原文件一个字不少；能写了以后补上', (tester) async {
      final f = File('${tempDir().path}/test_log.txt');
      final log = TestLog.reset(file: () async => f);
      await log.init();
      log.add(TestLog.take, '以前的一条');
      await log.flush();
      final before = f.readAsStringSync();
      final old = TestLog.writeFile;
      addTearDown(() => TestLog.writeFile = old);
      TestLog.writeFile = (file, text) {
        file.writeAsStringSync(text.substring(0, 3)); // 写了一半
        throw const FileSystemException('No space left on device');
      };
      log.add(TestLog.take, '满了以后的一条');
      await log.flush();
      expect(f.readAsStringSync(), before, reason: '原文件一个字不少');
      expect(File('${f.path}.tmp').existsSync(), isFalse, reason: '半截的临时文件删了');
      TestLog.writeFile = old;
      await log.flush(); // 没有新的行也再试一次
      expect(f.readAsStringSync(), contains('满了以后的一条'));
      expect(f.readAsStringSync(), contains('以前的一条'));
    });

    testWidgets('同一个 2 秒里加 50 行只写一次；切到后台马上写', (tester) async {
      final f = File('${tempDir().path}/test_log.txt');
      final log = TestLog.reset(file: () async => f);
      await tester.runAsync(log.init);
      for (var i = 0; i < 50; i++) {
        log.add(TestLog.take, '第 $i 条');
        await tester.pump(const Duration(milliseconds: 30));
      }
      expect(log.writes, 0, reason: '还没到 2 秒');
      await tester.pump(const Duration(seconds: 1));
      expect(log.writes, 1);
      log.add(TestLog.take, '切到后台之前的最后一条');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(log.writes, 2, reason: '切到后台马上写');
      expect(f.readAsStringSync(), contains('切到后台之前的最后一条'));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
  });

  test('UT-07 没接住的错误：留第一行和本 App 的调用（最多 5 层）', () {
    final log = TestLog.reset();
    final stack = StackTrace.fromString(
      [
        '#0 _f (package:flutter/src/widgets/framework.dart:1:1)',
        for (var i = 1; i <= 7; i++)
          '#$i Foo.bar$i (package:dance_coach/compare/record_page.dart:$i:1)',
      ].join('\n'),
    );
    log.addError(StateError('坏了\n第二行不要'), stack);
    final line = log.recent(TestLog.error, 1).single;
    expect(line, contains('坏了'));
    expect(line, isNot(contains('第二行不要')));
    expect(line, contains('bar1'));
    // 调用栈的文件和行号留着（产品经理读代码时发现原来被当成路径洗掉了）。
    expect(line, contains('package:dance_coach/compare/record_page.dart:1:1'));
    expect(line, contains('bar5'));
    expect(line, isNot(contains('bar6')));
    expect(line, isNot(contains('framework.dart')));
  });

  test('放不下时：起播每种都还在，其他每组至少留最近 3 条，先丢字数最多那组旧的', () {
    final log = TestLog.reset();
    // 接着放量到的可以是负数（产品经理验收时发现原来写成"?"）。
    log.add(
      TestLog.latency,
      '练习 kind=cont measured=-12ms estimate=0ms next=-3ms output=wired',
    );
    for (var i = 0; i < 12; i++) {
      for (final k in ['resume', 'seek', 'cont']) {
        log.add(
          TestLog.latency,
          '练习 kind=$k measured=${100 + i}ms estimate=100ms next=101ms output=speaker',
        );
      }
      log.add(
        TestLog.latency,
        '练习 probe seek-ready=${50 + i}ms output=speaker',
      );
      log.add(
        TestLog.latency,
        '录制页 measured=${120 + i}ms next=121ms output=speaker',
      );
    }
    for (var i = 0; i < 20; i++) {
      log.add(TestLog.take, 'record take 第 $i 条 ${'很长的一段' * 30}');
      log.add(TestLog.error, '第 $i 个错');
    }
    final text = log.report(header: '头');
    expect(text.length, lessThanOrEqualTo(TestLog.maxCopy));
    for (final name in ['停着开始', '跳回', '接着放', '跳好', '录制页']) {
      expect(text, contains('$name（外放）：'), reason: name);
    }
    expect(text, contains('接着放（有线）：-12 ms，现在估计 -3'));
    expect(text, isNot(contains('?')));
    expect(text, contains('record take 第 19 条'));
    expect(text, contains('record take 第 17 条'), reason: '至少留 3 条');
    expect(text, contains('第 19 个错'));
    expect(text, contains('第 0 个错'), reason: '先丢字数最多的录制，短的出错还在');
  });

  test('每种自己有上限：循环练很久，录制、校准、出错、启动都还在（产品经理验收 259ea48）', () {
    final log = TestLog.reset();
    log.add(TestLog.launch, '0.4.1-test.2（2006）');
    log.add(TestLog.take, 'record take 第一条');
    log.add(TestLog.calibrate, '自动校准 lead=86ms');
    log.add(TestLog.error, '一个错');
    for (var i = 0; i < 2000; i++) {
      log.add(
        TestLog.latency,
        '练习 kind=seek measured=${100 + i % 50}ms estimate=100ms next=101ms output=speaker',
      );
    }
    final seeks = log.lines.where((l) => l.contains('kind=seek')).length;
    expect(seeks, TestLog.caps[TestLog.latency]);
    for (final s in ['record take 第一条', 'lead=86ms', '一个错', '0.4.1-test.2']) {
      expect(log.lines.any((l) => l.contains(s)), isTrue, reason: s);
    }
    for (var i = 0; i < 100; i++) {
      log.add(TestLog.take, 'record take 第 $i 条');
    }
    expect(
      log.lines.where((l) => l.contains(' ${TestLog.take} ')).length,
      TestLog.caps[TestLog.take],
    );
  });

  test('起播只汇总最近一次换了版本以后的；校准取最近 12 行；路径里有两个扩展名也洗干净', () {
    final log = TestLog.reset();
    log.add(TestLog.launch, '0.4.1-test.1（2005）');
    log.add(
      TestLog.latency,
      '练习 kind=seek measured=999ms next=999ms output=speaker',
    );
    log.add(TestLog.launch, '0.4.1-test.2（2006）');
    log.add(
      TestLog.latency,
      '练习 kind=seek measured=88ms next=88ms output=speaker',
    );
    log.add(TestLog.launch, '0.4.1-test.2（2006）'); // 同一个版本又打开一次：不算换
    log.add(
      TestLog.latency,
      '练习 kind=seek measured=90ms next=89ms output=speaker',
    );
    for (var i = 0; i < 14; i++) {
      log.add(TestLog.calibrate, '校准第 $i 行');
    }
    log.add(
      TestLog.error,
      '打不开：/data/user/0/x/files/bilibili/猫猫跳舞.mp4 副歌教学（小明） '
      '[1080P 高清] BV1xx411c7mD.mp4.part 写不进去',
    );
    final text = log.report(header: '头');
    expect(text, contains('跳回（外放）：88 90 ms，现在估计 89'));
    expect(text, isNot(contains('999')));
    expect(text, contains('校准第 13 行'));
    expect(text, contains('校准第 2 行'));
    expect(text, isNot(contains('校准第 1 行')));
    for (final bad in ['副歌', '小明', '1080P', 'BV1']) {
      expect(text, isNot(contains(bad)), reason: bad);
    }
    expect(text, contains('<文件> 写不进去'));
  });

  testWidgets('连着蓝牙时"系统报的蓝牙延迟"和上次一样就不再写', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _native,
      (call) async => call.method == 'outputLatency' ? 173 : null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _native,
        null,
      ),
    );
    final log = TestLog.reset();
    final t = StartLatencyTracker.instance;
    for (var i = 0; i < 3; i++) {
      await t.setOutput(AudioOutput.speaker);
      await t.setOutput('bluetooth:耳机');
    }
    await t.setOutput(AudioOutput.speaker);
    expect(log.lines.where((l) => l.contains('系统报的蓝牙延迟')).length, 1);
  });

  test('按真的字节数算 64KB：录制、出错、校准、启动各留满也不丢（原来每个字按 3 字节算）', () {
    final log = TestLog.reset();
    final pad = 'x' * 250;
    log.add(TestLog.launch, '0.4.1-test.2（2006） 第一次启动');
    for (var i = 0; i < 40; i++) {
      log.add(TestLog.take, 'record take n=$i $pad');
      log.add(TestLog.error, 'error n=$i $pad');
    }
    for (var i = 0; i < 19; i++) {
      log.add(TestLog.calibrate, 'calib n=$i $pad');
    }
    // 真的约 25KB；按每个字 3 字节算约 75KB，原来会把最早的启动、校准丢掉。
    final bytes = log.lines.fold<int>(
      0,
      (n, l) => n + utf8.encode(l).length + 1,
    );
    expect(bytes, lessThan(TestLog.maxBytes));
    expect(log.lines.first, contains('第一次启动'));
    expect(log.lines.where((l) => l.contains(' 录制 ')).length, 40);
  });

  test('手动调网格：上一行也是手动的就盖掉，识别结果还在', () {
    final log = TestLog.reset();
    log.add(TestLog.detect, 'DanceCoach beat detect: 识别结果 120 BPM');
    bool manual(String l) =>
        l.contains('DanceCoach grid') && l.contains('auto=manual');
    for (var i = 0; i < 20; i++) {
      log.addOrReplace(
        TestLog.detect,
        'DanceCoach grid: bpm=${120 + i} auto=manual',
        replaces: manual,
      );
    }
    final text = log.report(header: '头');
    expect(text, contains('识别结果 120 BPM'));
    expect('auto=manual'.allMatches(text).length, 1);
    expect(text, contains('bpm=139'));
  });

  testWidgets('系统报的蓝牙延迟差不到 20ms 不再写', (tester) async {
    var value = 3001;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _native,
      (call) async => call.method == 'outputLatency' ? value : null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _native,
        null,
      ),
    );
    final log = TestLog.reset();
    final t = StartLatencyTracker.instance;
    for (final v in [3001, 3002, 3015, 3040]) {
      value = v;
      await t.setOutput(AudioOutput.speaker);
      await t.setOutput('bluetooth:耳机');
    }
    await t.setOutput(AudioOutput.speaker);
    final lines = log.lines.where((l) => l.contains('系统报的蓝牙延迟')).toList();
    expect(lines.length, 2, reason: '$lines');
    expect(lines.last, contains('3040ms'));
  });

  test('起播那几行写上当时的速度（BUG-12 顺带）', () {
    final log = TestLog.reset();
    StartLatencyTracker.instance.record(
      StartKind.seek,
      const Duration(milliseconds: 125),
      speed: 0.55,
    );
    final line = log.recent(TestLog.latency, 1).single;
    expect(line, contains('kind=seek speed=0.55 measured=125ms'));
    expect(log.latencySummary().join(), contains('125'));
  });

  test('汇总行只在速度变了的地方标一下', () {
    final log = TestLog.reset();
    void seek(double speed, int ms, {bool skip = false}) => log.add(
      TestLog.latency,
      '练习 kind=seek speed=${speed.toStringAsFixed(2)} measured=${ms}ms '
      'estimate=88ms next=88ms output=speaker${skip ? ' (不计入)' : ''}',
    );
    seek(1, 88);
    seek(1, 90);
    seek(1, 87, skip: true);
    seek(1, 91);
    seek(0.5, 52);
    seek(0.5, 54);
    expect(
      log.latencySummary().single,
      '跳回（外放）：1× 88 90 87* 91，0.5× 52 54 ms，现在估计 88',
    );
  });

  test('跨年不排反：照记下来的顺序取"声音和识别"', () {
    var now = DateTime(2026, 12, 31, 23, 59, 58);
    final log = TestLog.reset(now: () => now);
    log.add(TestLog.sound, '旧的一行');
    now = DateTime(2027, 1, 1, 0, 0, 2);
    log.add(TestLog.detect, '新的一行');
    final text = log.report(header: '头');
    expect(text.indexOf('旧的一行'), lessThan(text.indexOf('新的一行')));
    // 放不下时丢的是 12 月的（UT-09）。
    now = DateTime(2026, 12, 31, 23, 59, 59);
    final big = TestLog.reset(now: () => now);
    for (var i = 0; i < 40; i++) {
      big.add(TestLog.sound, '十二月 $i ${'长' * 100}');
    }
    now = DateTime(2027, 1, 1, 0, 0, 1);
    for (var i = 0; i < 40; i++) {
      big.add(TestLog.sound, '一月 $i ${'长' * 100}');
    }
    final t2 = big.report(header: '头');
    expect(t2.length, lessThanOrEqualTo(TestLog.maxCopy));
    expect(t2, contains('一月 39'));
    expect(t2, isNot(contains('十二月 39')));
  });

  test('启动：复制时写最近 3 次', () {
    final log = TestLog.reset();
    for (var i = 1; i <= 5; i++) {
      log.add(TestLog.launch, '0.4.1-test.$i（200$i）');
    }
    final text = log.report(header: '头');
    expect(text, contains('【启动（最近 3 次）】'));
    expect(text, isNot(contains('test.2（')));
    for (var i = 3; i <= 5; i++) {
      expect(text, contains('启动 0.4.1-test.$i'));
    }
  });

  testWidgets('首页（没有打开视频）最下面也有版本号和"复制测试记录"', (tester) async {
    final p = await pumpPlayer(tester, withVideo: false);
    await p.settle();
    await tester.scrollUntilVisible(
      find.byType(TestRecordRow),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.byType(TestRecordRow), findsOneWidget);
    expect(find.text('复制测试记录'), findsOneWidget);
    await p.advance(const Duration(seconds: 2));
  });

  group('UT-08 / AC-7 360×640、字放大 1.3 倍、四套皮肤', () {
    for (final skin in Skin.all) {
      testWidgets(skin.id.name, (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(360, 640);
        addTearDown(tester.view.reset);
        mockAppInfo(tester);
        final semantics = tester.ensureSemantics();
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 640),
              textScaler: TextScaler.linear(1.3),
            ),
            child: row(skin: skin),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull, reason: '不溢出');
        final version = tester.getRect(
          find.byKey(const ValueKey('app-version')),
        );
        final button = tester.getRect(
          find.byKey(const ValueKey('copy-test-record')),
        );
        expect(version.overlaps(button), isFalse, reason: '不重叠');
        expect(
          tester.getSemantics(find.byKey(const ValueKey('copy-test-record'))),
          isSemantics(label: '复制测试记录', isButton: true),
        );
        expect(
          find.bySemanticsLabel(RegExp('版本 0.4.1-test.2')),
          findsOneWidget,
        );
        semantics.dispose();
      });
    }
  });
}
