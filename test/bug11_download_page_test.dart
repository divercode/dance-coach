// BUG-11 2.6、OPT-13（产品经理验收 e22667f）：下载页出错时写的话、测试记录里记的那一行。
import 'dart:async';
import 'dart:io';

import 'package:dance_coach/bili/bili_client.dart';
import 'package:dance_coach/test_log.dart';
import 'package:dance_coach/ui/bili_download_page.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// 打开下载页，它一打开就用 [download] 开始"下载"。剩余空间是 [freeMb] MB。
Future<GlobalKey<NavigatorState>> openPage(
  WidgetTester tester,
  Future<String> Function(BiliCancelToken) download, {
  int freeMb = 30,
}) async {
  final docs = Directory.systemTemp.createTempSync('bili_page_');
  addTearDown(() => docs.deleteSync(recursive: true));
  final m = tester.binding.defaultBinaryMessenger;
  m.setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    (call) async => docs.path,
  );
  m.setMockMethodCallHandler(
    const MethodChannel('dance_coach/native'),
    (call) async => call.method == 'freeBytes' ? freeMb * 1024 * 1024 : null,
  );
  addTearDown(() {
    m.setMockMethodCallHandler(const MethodChannel('dance_coach/native'), null);
  });
  final nav = GlobalKey<NavigatorState>();
  await tester.pumpWidget(
    MaterialApp(navigatorKey: nav, home: const Text('首页')),
  );
  nav.currentState!.push(
    MaterialPageRoute<void>(
      builder: (_) => BiliDownloadPage(fakeDownload: download),
    ),
  );
  await tester.pump();
  await tester.pump();
  return nav;
}

List<String> errorLines() => TestLog.instance.lines
    .where((l) => l.contains(' ${TestLog.error} '))
    .toList();

void main() {
  setUp(TestLog.reset);

  testWidgets('下载前就看出空间不够：剩不到 50 MB 也原样写"还剩多少、要多少"，只记一行', (tester) async {
    const msg = '手机空间不够，还剩 30 MB，下这个视频大约要 260 MB。先清出一些再下';
    await openPage(tester, (_) async => throw BiliNoSpaceException(msg));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text(msg), findsOneWidget);
    expect(find.textContaining('没下完'), findsNothing);
    expect(errorLines(), hasLength(1));
    expect(errorLines().single, contains(msg));
  });

  testWidgets('连不上网：写中文，中文和英文原因合成一行', (tester) async {
    await openPage(
      tester,
      (_) async => throw const SocketException("Failed host lookup: 'x'"),
      freeMb: 5000,
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('连不上网络，检查一下再点一次'), findsOneWidget);
    expect(errorLines(), hasLength(1));
    expect(errorLines().single, contains('连不上网络'));
    expect(errorLines().single, contains('Failed host lookup'));
  });

  testWidgets('写文件报空间满了：写"没下完"；别的 B 站提示原样写、不按剩余空间猜', (tester) async {
    await openPage(
      tester,
      (_) async => throw const FileSystemException(
        'writeFrom failed',
        'x',
        OSError('No space left on device', 28),
      ),
      freeMb: 5000,
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('手机空间不够，没下完。清出一些空间再点一次'), findsOneWidget);
  });

  testWidgets('B 站自己的提示（剩 30 MB）：原样写，不说成空间满了', (tester) async {
    await openPage(tester, (_) async => throw BiliException('这个视频正在下载'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('这个视频正在下载'), findsOneWidget);
  });

  testWidgets('UT-20 只剩 3 MB 又没网：写"连不上网络"；只剩 3 MB、写到一半报 ENOSPC：写"没下完"', (
    tester,
  ) async {
    await openPage(
      tester,
      (_) async => throw const SocketException('Network is unreachable'),
      freeMb: 3,
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('连不上网络，检查一下再点一次'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    TestLog.reset();
    await openPage(
      tester,
      (_) async => throw const FileSystemException(
        'writeFrom failed',
        'x',
        OSError('No space left on device', 28),
      ),
      freeMb: 3,
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('手机空间不够，没下完。清出一些空间再点一次'), findsOneWidget);
    expect(errorLines(), hasLength(1));
    expect(errorLines().single, contains('No space left'));
  });

  testWidgets('合并画面和声音失败：写一句中文，没有路径；英文只进测试记录（一行）', (tester) async {
    await openPage(
      tester,
      (_) async => throw Exception(
        '合并音视频失败：/data/user/0/com.dancecoach.dance_coach/files/bilibili/'
        '很长的标题.mp4: open failed: ENAMETOOLONG',
      ),
      freeMb: 5000,
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('画面和声音没能合在一起，请再点一次'), findsOneWidget);
    expect(find.textContaining('ENAMETOOLONG'), findsNothing);
    expect(errorLines(), hasLength(1));
    expect(errorLines().single, contains('ENAMETOOLONG'));
    expect(errorLines().single, isNot(contains('很长的标题')));
  });

  testWidgets('已经离开下载页才报的错（连接被掐断）：不记假的出错', (tester) async {
    final fail = Completer<String>();
    final nav = await openPage(tester, (_) => fail.future, freeMb: 5000);
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    fail.completeError(const SocketException('Connection closed: cancelled'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(errorLines(), isEmpty);
  });
}
