// B 站视频解析与下载。
//
// 流程参考 yt-dlp 的 bilibili 提取器（https://github.com/yt-dlp/yt-dlp）：
//   链接 → BV 号 → view 接口拿标题和分 P（cid）
//   → 带 WBI 签名的 playurl 接口拿 DASH 音视频流 → 分别下载 → 由安卓端合并。
// 只用 dart:io，不依赖 Flutter，方便在电脑上直接跑脚本调试。

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:crypto/crypto.dart' show md5;

String md5Hex(List<int> bytes) => md5.convert(bytes).toString();

class BiliException implements Exception {
  BiliException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 下载之前就看出空间不够（BUG-11 2.6）：下载页原样写这一句"还剩多少、要多少"。
class BiliNoSpaceException extends BiliException {
  BiliNoSpaceException(super.message);
}

/// 写下载的文件出错（多半是空间满了）：换备用地址也没用（BUG-11 2.6）。
class BiliWriteError implements Exception {
  BiliWriteError(this.cause);
  final Object cause;
  @override
  String toString() => '$cause';
}

class BiliPage {
  const BiliPage({
    required this.cid,
    required this.page,
    required this.part,
    required this.duration,
  });
  final int cid;
  final int page;
  final String part;
  final Duration duration;
}

class BiliVideoInfo {
  const BiliVideoInfo({
    required this.bvid,
    required this.title,
    required this.owner,
    required this.pages,
  });
  final String bvid;
  final String title;
  final String owner;
  final List<BiliPage> pages;
}

class BiliStream {
  const BiliStream({
    required this.urls,
    required this.id,
    required this.codecId,
    required this.codecs,
    required this.width,
    required this.height,
    required this.bandwidth,
  });

  /// 主地址在前，备用地址在后。
  final List<String> urls;

  /// 视频是清晰度代码（80 = 1080P），音频是音质代码。
  final int id;

  /// 7 = AVC/H.264，12 = HEVC，13 = AV1。音频为 0。
  final int codecId;
  final String codecs;
  final int width;
  final int height;

  /// 码率（比特/秒），用来估算文件大小。
  final int bandwidth;

  bool get isAvc => codecId == 7 || codecs.startsWith('avc');
}

class BiliPlayInfo {
  const BiliPlayInfo({
    required this.videos,
    required this.audios,
    required this.qualityNames,
    required this.duration,
  });

  /// 每个清晰度一条，已经挑好了兼容性最好的编码，按清晰度从高到低排列。
  final List<BiliStream> videos;

  /// 按码率从高到低。
  final List<BiliStream> audios;
  final Map<int, String> qualityNames;
  final Duration duration;

  String nameOf(BiliStream v) =>
      qualityNames[v.id] ?? kBiliQualityNames[v.id] ?? '${v.height}P';

  /// 估算这个清晰度加上最好音轨的下载大小（字节）。
  int estimateBytes(BiliStream v) {
    final audioBw = audios.isEmpty ? 0 : audios.first.bandwidth;
    return ((v.bandwidth + audioBw) / 8 * duration.inMilliseconds / 1000)
        .round();
  }
}

const Map<int, String> kBiliQualityNames = {
  6: '240P',
  16: '360P',
  32: '480P',
  64: '720P',
  74: '720P60',
  80: '1080P',
  112: '1080P+',
  116: '1080P60',
  120: '4K',
  125: 'HDR',
  126: '杜比视界',
  127: '8K',
};

/// 下载可以中途取消。
class BiliCancelToken {
  BiliCancelToken();

  /// 跟着 [parent] 一起取消，也可以单独取消（不影响 parent）。
  BiliCancelToken.linked(BiliCancelToken? parent) {
    if (parent == null) return;
    if (parent.isCancelled) {
      _cancelled = true;
    } else {
      parent._onCancel(cancel);
    }
  }

  bool _cancelled = false;
  final List<void Function()> _listeners = [];
  bool get isCancelled => _cancelled;
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final l in List.of(_listeners)) {
      l();
    }
  }

  /// 注册取消回调，返回用来移除它的函数。
  void Function() _onCancel(void Function() l) {
    _listeners.add(l);
    return () => _listeners.remove(l);
  }
}

class BiliClient {
  /// [http]：测试用，换一个假的连接（例如一直连不上）。
  BiliClient({String? sessdata, @visibleForTesting HttpClient? http})
    : _sessdata = sessdata?.trim(),
      _http = http ?? HttpClient() {
    _http.connectionTimeout = const Duration(seconds: 15);
  }

  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
      'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  final HttpClient _http;
  final String? _sessdata;
  final String _buvid3 = '${_uuid()}infoc';
  String? _wbiKey;
  DateTime _wbiKeyTime = DateTime.fromMillisecondsSinceEpoch(0);

  void close() => _http.close(force: true);

  // -------------------------------------------------------------- 链接解析

  /// 从一段文字（可以是 B 站 App 的分享文案）里找出视频编号或短链。
  /// 返回 BV 号、`av123` 或 b23.tv 短链；找不到返回 null。
  static String? findId(String text) {
    final bv = RegExp(r'BV[0-9A-Za-z]{10}').firstMatch(text);
    if (bv != null) return bv.group(0);
    final short = RegExp(r'https?://(?:b23\.tv|bili2233\.cn)/[0-9A-Za-z]+')
        .firstMatch(text);
    if (short != null) return short.group(0);
    final av = RegExp(
      r'(?:^|[^0-9A-Za-z])av(\d+)',
      caseSensitive: false,
    ).firstMatch(text);
    if (av != null) return 'av${av.group(1)}';
    return null;
  }

  /// 从链接里读出分 P 序号（?p=3），没有就返回 null。
  static int? findPart(String text) {
    final m = RegExp(r'[?&]p=(\d+)').firstMatch(text);
    return m == null ? null : int.tryParse(m.group(1)!);
  }

  /// 把 [findId] 的结果统一成 view 接口要的查询参数。短链会先跟一次跳转。
  Future<({Map<String, String> query, int? part})> resolve(String text) async {
    var id = findId(text);
    var part = findPart(text);
    if (id == null) throw BiliException('没找到 B 站视频链接或 BV 号');
    if (id.startsWith('http')) {
      final target = await _followRedirect(id);
      final real = findId(target);
      if (real == null || real.startsWith('http')) {
        throw BiliException('短链没有指向视频：$target');
      }
      id = real;
      part ??= findPart(target);
    }
    if (id.startsWith('BV')) return (query: {'bvid': id}, part: part);
    return (query: {'aid': id.substring(2)}, part: part);
  }

  Future<String> _followRedirect(String url) async {
    var current = Uri.parse(url);
    for (var i = 0; i < 5; i++) {
      final req = await _http.getUrl(current);
      req.followRedirects = false;
      req.headers.set(HttpHeaders.userAgentHeader, _ua);
      final res = await req.close();
      await res.drain<void>();
      final loc = res.headers.value(HttpHeaders.locationHeader);
      if (res.isRedirect && loc != null) {
        current = current.resolve(loc);
        if (findId(current.toString())?.startsWith('BV') ?? false) break;
        continue;
      }
      break;
    }
    return current.toString();
  }

  // -------------------------------------------------------------- 接口

  Future<BiliVideoInfo> view(Map<String, String> query) async {
    final data = await _getApi(
      'https://api.bilibili.com/x/web-interface/wbi/view',
      query,
      sign: true,
    );
    final pages = <BiliPage>[];
    for (final p in (data['pages'] as List? ?? const [])) {
      final m = p as Map<String, dynamic>;
      pages.add(
        BiliPage(
          cid: (m['cid'] as num).toInt(),
          page: (m['page'] as num?)?.toInt() ?? pages.length + 1,
          part: m['part'] as String? ?? '',
          duration: Duration(seconds: (m['duration'] as num?)?.toInt() ?? 0),
        ),
      );
    }
    if (pages.isEmpty && data['cid'] != null) {
      pages.add(
        BiliPage(
          cid: (data['cid'] as num).toInt(),
          page: 1,
          part: '',
          duration: Duration(seconds: (data['duration'] as num?)?.toInt() ?? 0),
        ),
      );
    }
    if (pages.isEmpty) throw BiliException('这个视频没有可播放的分 P');
    return BiliVideoInfo(
      bvid: data['bvid'] as String? ?? query['bvid'] ?? '',
      title: data['title'] as String? ?? '',
      owner: (data['owner'] as Map?)?['name'] as String? ?? '',
      pages: pages,
    );
  }

  Future<BiliPlayInfo> playUrl(String bvid, int cid) async {
    final data = await _getApi(
      'https://api.bilibili.com/x/player/wbi/playurl',
      {
        'bvid': bvid,
        'cid': '$cid',
        // 4048 = DASH + HDR + 4K + 杜比 + 8K + AV1 全部要。
        'fnval': '4048',
        'fourk': '1',
        // 未登录时也尽量给高清试看流（yt-dlp 同样这么做）。
        if (_sessdata == null || _sessdata.isEmpty) 'try_look': '1',
        ..._dmParams(),
      },
      sign: true,
    );
    final names = <int, String>{};
    final accQ = data['accept_quality'] as List? ?? const [];
    final accD = data['accept_description'] as List? ?? const [];
    for (var i = 0; i < accQ.length && i < accD.length; i++) {
      names[(accQ[i] as num).toInt()] = accD[i] as String;
    }

    final dash = data['dash'] as Map<String, dynamic>?;
    if (dash == null) {
      throw BiliException('这个视频没有提供 DASH 格式，暂不支持下载');
    }
    final all = [
      for (final v in (dash['video'] as List? ?? const []))
        _stream(v as Map<String, dynamic>),
    ];
    final audios = [
      for (final a in (dash['audio'] as List? ?? const []))
        _stream(a as Map<String, dynamic>),
    ]..sort((x, y) => y.bandwidth.compareTo(x.bandwidth));
    if (all.isEmpty || audios.isEmpty) throw BiliException('没拿到音视频流');

    // 同一清晰度通常有 AVC / HEVC / AV1 三种编码。优先 AVC：所有手机都能硬解，
    // 合并和逐帧拖动也最稳。
    final byId = <int, BiliStream>{};
    for (final v in all) {
      final cur = byId[v.id];
      if (cur == null || _codecRank(v) < _codecRank(cur)) byId[v.id] = v;
    }
    final videos = byId.values.toList()..sort((a, b) => b.id.compareTo(a.id));
    final durMs =
        (data['timelength'] as num?)?.toInt() ??
        (((dash['duration'] as num?)?.toInt() ?? 0) * 1000);
    return BiliPlayInfo(
      videos: videos,
      audios: audios,
      qualityNames: names,
      duration: Duration(milliseconds: durMs),
    );
  }

  static int _codecRank(BiliStream s) => switch (s.codecId) {
    7 => 0,
    12 => 1,
    13 => 2,
    _ => s.isAvc ? 0 : 3,
  };

  static BiliStream _stream(Map<String, dynamic> m) {
    String? s(List<String> keys) {
      for (final k in keys) {
        final v = m[k];
        if (v is String && v.isNotEmpty) return v;
      }
      return null;
    }

    final backups = [
      for (final k in ['backupUrl', 'backup_url'])
        for (final u in (m[k] as List? ?? const [])) u as String,
    ];
    final main = s(['baseUrl', 'base_url', 'url']);
    return BiliStream(
      urls: [?main, ...backups.where((u) => u != main)],
      id: (m['id'] as num?)?.toInt() ?? 0,
      codecId: (m['codecid'] as num?)?.toInt() ?? 0,
      codecs: s(['codecs']) ?? '',
      width: (m['width'] as num?)?.toInt() ?? 0,
      height: (m['height'] as num?)?.toInt() ?? 0,
      bandwidth: (m['bandwidth'] as num?)?.toInt() ?? 0,
    );
  }

  Future<Map<String, dynamic>> _getApi(
    String base,
    Map<String, String> query, {
    bool sign = false,
  }) async {
    final qs = sign ? await _signWbi(query) : _encode(query);
    final res = await _getJson(Uri.parse('$base?$qs'));
    final code = (res['code'] as num?)?.toInt() ?? -1;
    if (code != 0) {
      final msg = res['message'] ?? '';
      throw BiliException(switch (code) {
        -404 || 62002 || 62004 => '视频不存在或已被删除',
        -403 || 87007 || 87008 => '这个视频需要登录或充电才能看（$msg）',
        -352 || -412 => 'B 站暂时拦截了请求，过几分钟再试（$code）',
        _ => 'B 站返回错误 $code：$msg',
      });
    }
    final data = res['data'] ?? res['result'];
    if (data is! Map<String, dynamic>) throw BiliException('B 站返回的数据格式不对');
    return data;
  }

  Future<Map<String, dynamic>> _getJson(Uri uri) async {
    final req = await _http.getUrl(uri);
    _setHeaders(req);
    final res = await req.close().timeout(const Duration(seconds: 20));
    final body = await res.transform(utf8.decoder).join();
    if (res.statusCode == 412) {
      throw BiliException('B 站暂时拦截了请求（412），过几分钟再试');
    }
    try {
      return jsonDecode(body) as Map<String, dynamic>;
    } on FormatException {
      throw BiliException(
        'B 站返回了网页而不是数据（HTTP ${res.statusCode}），可能是被风控了，过几分钟再试',
      );
    }
  }

  void _setHeaders(HttpClientRequest req) {
    req.headers
      ..set(HttpHeaders.userAgentHeader, _ua)
      ..set(HttpHeaders.refererHeader, 'https://www.bilibili.com/')
      ..set('Origin', 'https://www.bilibili.com')
      ..set(
        HttpHeaders.cookieHeader,
        [
          'buvid3=$_buvid3',
          if (_sessdata != null && _sessdata.isNotEmpty) 'SESSDATA=$_sessdata',
        ].join('; '),
      );
  }

  // -------------------------------------------------------------- WBI 签名

  static const _mixinTable = [
    46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35, 27, 43, 5, 49,
    33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13, 37, 48, 7, 16, 24, 55, 40,
    61, 26, 17, 0, 1, 60, 51, 30, 4, 22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11,
    36, 20, 34, 44, 52, //
  ];

  Future<String> _wbiMixinKey() async {
    final key = _wbiKey;
    if (key != null &&
        DateTime.now().difference(_wbiKeyTime) < const Duration(minutes: 10)) {
      return key;
    }
    final res = await _getJson(
      Uri.parse('https://api.bilibili.com/x/web-interface/nav'),
    );
    final img = (res['data'] as Map?)?['wbi_img'] as Map?;
    String stem(Object? url) {
      final s = (url as String? ?? '').split('/').last;
      final dot = s.indexOf('.');
      return dot < 0 ? s : s.substring(0, dot);
    }

    final lookup = stem(img?['img_url']) + stem(img?['sub_url']);
    if (lookup.length < 64) throw BiliException('拿不到 B 站签名密钥');
    final mixed = _mixinTable.map((i) => lookup[i]).join().substring(0, 32);
    _wbiKey = mixed;
    _wbiKeyTime = DateTime.now();
    return mixed;
  }

  Future<String> _signWbi(Map<String, String> query) async {
    final key = await _wbiMixinKey();
    final params = {
      ...query,
      'wts': '${DateTime.now().millisecondsSinceEpoch ~/ 1000}',
    };
    final keys = params.keys.toList()..sort();
    final clean = {
      for (final k in keys) k: params[k]!.replaceAll(RegExp(r"[!'()*]"), ''),
    };
    final qs = _encode(clean);
    return '$qs&w_rid=${md5Hex(utf8.encode('$qs$key'))}';
  }

  static String _encode(Map<String, String> q) => q.entries
      .map(
        (e) => '${Uri.encodeComponent(e.key)}=${Uri.encodeComponent(e.value)}',
      )
      .join('&');

  static Map<String, String> _dmParams() {
    final r = Random();
    String randB64(int min, int max) {
      final n = min + r.nextInt(max - min);
      final s = String.fromCharCodes(
        List.generate(n, (_) => 0x21 + r.nextInt(0x7e - 0x21)),
      );
      final b = base64.encode(utf8.encode(s));
      return b.substring(0, b.length - 2);
    }

    return {
      'dm_img_list': '[]',
      'dm_img_str': randB64(16, 64),
      'dm_cover_img_str': randB64(32, 128),
      'dm_img_inter': '{"ds":[],"wh":[0,0,0],"of":[0,0,0]}',
    };
  }

  static String _uuid() {
    final r = Random.secure();
    final b = List<int>.generate(16, (_) => r.nextInt(256));
    String h(int from, int to) => b
        .sublist(from, to)
        .map((x) => x.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
    return '${h(0, 4)}-${h(4, 6)}-${h(6, 8)}-${h(8, 10)}-${h(10, 16)}';
  }

  // -------------------------------------------------------------- 下载

  /// 把一个流下载到 [file]。主地址失败会换备用地址。
  /// [onProgress] 收到（已下载字节，总字节；总字节未知时为 0）。
  Future<void> download(
    BiliStream stream,
    File file, {
    void Function(int received, int total)? onProgress,
    BiliCancelToken? cancel,
  }) async {
    Object? lastError;
    for (final url in stream.urls) {
      if (cancel?.isCancelled ?? false) throw BiliException('已取消');
      try {
        await _downloadUrl(url, file, onProgress: onProgress, cancel: cancel);
        return;
      } on BiliWriteError catch (e) {
        // 写文件出错（多半是空间满了）换地址也没用，原样报出去（BUG-11 2.6）。
        throw e.cause;
      } catch (e) {
        if (cancel?.isCancelled ?? false) throw BiliException('已取消');
        lastError = e;
      }
    }
    throw BiliException('下载失败：$lastError');
  }

  Future<void> _downloadUrl(
    String url,
    File file, {
    void Function(int received, int total)? onProgress,
    BiliCancelToken? cancel,
  }) async {
    // 取消从一开始就要管用（产品经理验收 e22667f：0% 时点"取消"没用，整个视频照样下完）：
    // 连接、等回应时点了就掐断请求，收数据时点了就停。
    bool cancelled() => cancel?.isCancelled ?? false;
    if (cancelled()) throw BiliException('已取消');
    HttpClientRequest? req;
    StreamSubscription<List<int>>? sub;
    final done = Completer<void>();
    // 连接阶段取消时还没人等它：先标成"有人管"，不然算没接住的错。
    unawaited(done.future.catchError((Object _) {}));
    // 每次尝试（包括换备用地址）各注册一个，结束时移除。
    final removeCancel = cancel?._onCancel(() {
      req?.abort(BiliException('已取消'));
      sub?.cancel();
      if (!done.isCompleted) done.completeError(BiliException('已取消'));
    });
    final HttpClientResponse res;
    try {
      // 连接这一步也要能马上停（产品经理验收 a32fbfe：原来要等连接超时 15 秒）：和取消谁先到
      // 算谁；取消以后才连上的那个请求马上掐断。
      final connecting = _http.getUrl(Uri.parse(url));
      unawaited(
        connecting.then((r) {
          if (cancelled()) r.abort(BiliException('已取消'));
        }, onError: (Object _) {}),
      );
      req = await Future.any<HttpClientRequest>([
        connecting,
        done.future.then<HttpClientRequest>((_) => throw BiliException('已取消')),
      ]);
      if (cancelled()) throw BiliException('已取消');
      _setHeaders(req);
      // B 站 CDN 不带 Range 的请求会返回 567（防盗链），必须带上。
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
      res = await req.close().timeout(const Duration(seconds: 30));
    } catch (e) {
      removeCancel?.call();
      if (cancelled()) throw BiliException('已取消');
      rethrow;
    }
    if (cancelled()) {
      removeCancel?.call();
      // 不收剩下的（drain 会把整个视频在后台收完）：开始收马上停，连接跟着断。
      unawaited(res.listen(null).cancel().catchError((Object _) {}));
      throw BiliException('已取消');
    }
    if (res.statusCode != 200 && res.statusCode != 206) {
      removeCancel?.call();
      await res.drain<void>();
      throw BiliException('HTTP ${res.statusCode}');
    }
    final total = res.contentLength > 0 ? res.contentLength : 0;
    await file.parent.create(recursive: true);
    final sink = file.openWrite();
    // 马上写一下：打不开（空间满了、路径不对）的错当场就报出来，不等第一块数据（产品经理验收
    // e22667f：测试偶尔要等到数据来了才报）。
    sink.add(const <int>[]);
    var received = 0;
    // 30 秒没收到数据就算断了。
    Timer? stall;
    void armStall() {
      stall?.cancel();
      stall = Timer(const Duration(seconds: 30), () {
        sub?.cancel();
        if (!done.isCompleted) done.completeError(BiliException('网络卡住了'));
      });
    }

    // 写一出错（空间满了）就停：原来没人听写的错，照样把整个文件收完才报错，再换下一个地址
    // 从头来，流量白跑好几倍（产品经理验收 2477ae9）。
    Object? writeError;
    sink.done.catchError((Object e) {
      writeError ??= e;
      sub?.cancel();
      stall?.cancel();
      if (!done.isCompleted) done.completeError(BiliWriteError(e));
    });
    armStall();
    sub = res.listen(
      (chunk) {
        sink.add(chunk);
        received += chunk.length;
        armStall();
        onProgress?.call(received, total);
      },
      onError: (Object e) {
        if (!done.isCompleted) done.completeError(e);
      },
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
      cancelOnError: true,
    );
    try {
      await done.future;
    } finally {
      removeCancel?.call();
      stall?.cancel();
      // 写错、取消、卡住时都不再收（写错可能发生在开始收之前）。
      unawaited(sub.cancel().catchError((Object _) {}));
      try {
        await sink.close();
      } catch (e) {
        writeError ??= e;
      }
    }
    if (writeError case final e?) throw BiliWriteError(e);
    if (total > 0 && received < total) {
      throw BiliException('下载不完整（$received / $total）');
    }
  }
}
