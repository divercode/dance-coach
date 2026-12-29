import 'dart:async';
import 'dart:io';

import 'package:dance_coach/bili/bili_client.dart';
import 'package:dance_coach/ui/bili_download_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  downloadWriteErrorTests();
  cancelEarlyTests();
  cancelWhileConnectingTests();

  test('连不上网、超时、连接断了：下载页写中文', () {
    expect(
      biliNetworkError(
        const SocketException("Failed host lookup: 'api.bilibili.com'"),
      ),
      isTrue,
    );
    expect(
      biliNetworkError(BiliException('下载失败：HttpException: Connection closed')),
      isTrue,
    );
    expect(biliNetworkError(BiliException('这个视频正在下载')), isFalse);
  });

  group('从文字里找视频', () {
    test('普通链接', () {
      expect(
        BiliClient.findId(
          'https://www.bilibili.com/video/BV1ZNfwYWEvZ/?spm_id_from=333',
        ),
        'BV1ZNfwYWEvZ',
      );
    });

    test('手机 App 的分享文案（短链）', () {
      expect(
        BiliClient.findId('【让日本观众惊掉下巴的“水之呼吸”！-哔哩哔哩】 https://b23.tv/AbCd123'),
        'https://b23.tv/AbCd123',
      );
    });

    test('只有 BV 号', () {
      expect(BiliClient.findId('BV1xx411c7mD'), 'BV1xx411c7mD');
    });

    test('av 号', () {
      expect(BiliClient.findId('av170001'), 'av170001');
      expect(
        BiliClient.findId('https://www.bilibili.com/video/av170001'),
        'av170001',
      );
    });

    test('不是 B 站链接', () {
      expect(BiliClient.findId('https://example.com/video'), isNull);
      expect(BiliClient.findId('今天学了一支舞'), isNull);
    });

    test('分 P 序号', () {
      expect(
        BiliClient.findPart('https://www.bilibili.com/video/BV17x411w7KC?p=3'),
        3,
      );
      expect(
        BiliClient.findPart(
          'https://www.bilibili.com/video/BV17x411w7KC?spm=1&p=12',
        ),
        12,
      );
      expect(BiliClient.findPart('BV17x411w7KC'), isNull);
    });
  });
}

// BUG-11 2.6（产品经理验收 2477ae9）：写文件出错（空间满了）就当场停，不把整个文件收完、
// 也不换备用地址从头再来。用一个本地的服务器慢慢给数据；写的地方是一个目录，一写就报错。
void downloadWriteErrorTests() {
  test('写不进去就当场停，不换备用地址', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var requests = 0;
    server.listen((req) async {
      requests++;
      req.response.headers.contentLength = 4 * 1024 * 1024;
      try {
        for (var i = 0; i < 64; i++) {
          req.response.add(List.filled(64 * 1024, 0));
          await req.response.flush();
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        await req.response.close();
      } catch (_) {}
    });
    addTearDown(() => server.close(force: true));
    final dir = Directory.systemTemp.createTempSync('bili_write_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final url = 'http://127.0.0.1:${server.port}/v.m4s';
    final stream = BiliStream(
      urls: [url, '$url?backup=1', '$url?backup=2'],
      id: 80,
      codecId: 7,
      codecs: 'avc1',
      width: 1920,
      height: 1080,
      bandwidth: 1000,
    );
    final sw = Stopwatch()..start();
    Object? error;
    try {
      // 写到一个目录上：一打开就报错（和空间满了一样是写文件的错）。
      await BiliClient().download(stream, File(dir.path));
    } catch (e) {
      error = e;
    }
    expect(error, isA<FileSystemException>(), reason: '$error');
    expect(requests, 1, reason: '写文件的错不换地址');
    expect(sw.elapsed, lessThan(const Duration(seconds: 2)), reason: '当场停');
  });
}

// 产品经理验收 e22667f：0% 时点"取消"没用，整个视频照样下完。服务器 3 秒以后才回，
// 0.1 秒时取消：马上报"已取消"。
void cancelEarlyTests() {
  test('连接、等回应时点取消：马上停', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      await Future<void>.delayed(const Duration(seconds: 3));
      try {
        req.response.add(List.filled(1024, 0));
        await req.response.close();
      } catch (_) {}
    });
    addTearDown(() => server.close(force: true));
    final dir = Directory.systemTemp.createTempSync('bili_cancel_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final url = 'http://127.0.0.1:${server.port}/v.m4s';
    final stream = BiliStream(
      urls: [url, '$url?backup=1'],
      id: 80,
      codecId: 7,
      codecs: 'avc1',
      width: 1920,
      height: 1080,
      bandwidth: 1000,
    );
    final token = BiliCancelToken();
    Timer(const Duration(milliseconds: 100), token.cancel);
    final sw = Stopwatch()..start();
    Object? error;
    try {
      await BiliClient().download(
        stream,
        File('${dir.path}/v.m4s'),
        cancel: token,
      );
    } catch (e) {
      error = e;
    }
    expect('$error', '已取消');
    expect(sw.elapsed, lessThan(const Duration(seconds: 1)));
    expect(File('${dir.path}/v.m4s').existsSync(), isFalse, reason: '没开始写');
  });
}

// 卡在"连接"这一步时点取消（产品经理验收 a32fbfe）：原来要等连接超时 15 秒。
void cancelWhileConnectingTests() {
  test('连接一直连不上时点取消：2 秒内停', () async {
    final http = HttpClient()
      ..connectionFactory = (uri, proxyHost, proxyPort) async =>
          ConnectionTask.fromSocket(Completer<Socket>().future, () {});
    final dir = Directory.systemTemp.createTempSync('bili_connect_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final stream = BiliStream(
      urls: ['http://example.invalid/v.m4s', 'http://example.invalid/b.m4s'],
      id: 80,
      codecId: 7,
      codecs: 'avc1',
      width: 1920,
      height: 1080,
      bandwidth: 1000,
    );
    final token = BiliCancelToken();
    Timer(const Duration(milliseconds: 100), token.cancel);
    final sw = Stopwatch()..start();
    Object? error;
    try {
      await BiliClient(http: http)
          .download(stream, File('${dir.path}/v.m4s'), cancel: token);
    } catch (e) {
      error = e;
    }
    expect('$error', '已取消');
    expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
    expect(File('${dir.path}/v.m4s').existsSync(), isFalse);
  });
}
