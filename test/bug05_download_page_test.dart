// BUG-05 下载页：下载完成时"离开会取消下载"的框还开着（1.9）；下载页开着时又分享进来（1.1）；
// 列文件时文件刚好没了（1.3）。
import 'dart:async';
import 'dart:io';

import 'package:dance_coach/bili/bili_client.dart';
import 'package:dance_coach/ui/bili_download_page.dart';
import 'package:dance_coach/video_library.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// 假下载：等 [finish] 完成才"下好"；取消时报错，和真的一样。
class FakeDownload {
  final finish = Completer<String>();
  BiliCancelToken? token;

  Future<String> call(BiliCancelToken cancel) async {
    token = cancel;
    final path = await finish.future;
    if (cancel.isCancelled) throw BiliException('已取消');
    return path;
  }
}

/// 打开下载页，返回页面关掉时带回来的路径。
Future<Future<String?>> openPage(
  WidgetTester tester, {
  FakeDownload? download,
  ValueNotifier<String?>? shares,
}) async {
  final docs = Directory.systemTemp.createTempSync('bili_page_');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => docs.path,
      );
  late Future<String?> result;
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => result = Navigator.of(context).push<String>(
            MaterialPageRoute(
              builder: (_) => BiliDownloadPage(
                fakeDownload: download?.call,
                shares: shares,
              ),
            ),
          ),
          child: const Text('打开'),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开'));
  await tester.pumpAndSettle();
  return Future.value(result);
}

void main() {
  testWidgets('1.9 下载时按返回，确认框还没点就下载完了：框关掉，页面带着文件返回，不卡住', (tester) async {
    final d = FakeDownload();
    final result = await openPage(tester, download: d);
    // 按返回：出"离开会取消下载"。
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('离开会取消下载。'), findsOneWidget);
    // 正好下载完了。
    d.finish.complete('/videos/新的.mp4');
    await tester.pumpAndSettle();
    expect(find.text('离开会取消下载。'), findsNothing);
    expect(find.byType(BiliDownloadPage), findsNothing);
    expect(await result, '/videos/新的.mp4');
  });

  testWidgets('1.1 下载页开着时又分享进来（没在下载）：换成新链接', (tester) async {
    final shares = ValueNotifier<String?>(null);
    await openPage(tester, shares: shares);
    shares.value = '新分享的文字，不是链接';
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '新分享的文字，不是链接',
    );
    expect(shares.value, isNull, reason: '取过的分享要清掉');
  });

  testWidgets('1.1 正在下载时又分享进来：先问；换成新链接就取消下载', (tester) async {
    final d = FakeDownload();
    final shares = ValueNotifier<String?>(null);
    await openPage(tester, download: d, shares: shares);
    shares.value = '第二个分享';
    await tester.pumpAndSettle();
    expect(find.textContaining('换成新分享的链接'), findsOneWidget);
    await tester.tap(find.text('换成新链接'));
    await tester.pumpAndSettle();
    expect(d.token!.isCancelled, isTrue);
    d.finish.complete('/videos/旧的.mp4');
    await tester.pumpAndSettle();
    expect(
      find.byType(BiliDownloadPage),
      findsOneWidget,
      reason: '取消了，不该带着旧文件返回',
    );
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '第二个分享',
    );
  });

  test('1.3 列文件时文件刚好被删：跳过这一条，其余照常（大小一起读好）', () async {
    final dir = Directory.systemTemp.createTempSync('sizes_');
    final a = File('${dir.path}/a.mp4')..writeAsBytesSync(List.filled(10, 0));
    final gone = File('${dir.path}/gone.mp4');
    final b = File('${dir.path}/b.mp4')..writeAsBytesSync(List.filled(20, 0));
    final sized = await VideoLibrary.withSizes([a, gone, b]);
    expect(
      [for (final (f, n) in sized) (f.path, n)],
      [(a.path, 10), (b.path, 20)],
    );
  });
}
