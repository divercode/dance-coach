import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../bili/bili_client.dart';
import '../bili/bili_downloads.dart';
import '../compare/record_files.dart';
import '../skin/skin_widgets.dart';
import '../store.dart';
import '../test_log.dart';
import '../video_library.dart';

/// 从 B 站下载视频。下载完成或在“我的视频”里点一个视频，会把文件路径返回给播放页。
class BiliDownloadPage extends StatefulWidget {
  const BiliDownloadPage({
    super.key,
    this.initialText,
    this.shares,
    @visibleForTesting this.fakeDownload,
  });

  /// 从别的 App 分享过来的文字，打开后自动解析。
  final String? initialText;

  /// 页面开着时又分享进来的文字（BUG-05 1.1）。页面取走后把它设回 null。
  final ValueNotifier<String?>? shares;

  /// 测试用：给了就不连网，打开页面马上当成点了"下载"，用它代替真的下载，返回文件路径。
  final Future<String> Function(BiliCancelToken cancel)? fakeDownload;

  @override
  State<BiliDownloadPage> createState() => _BiliDownloadPageState();
}

enum _Busy { none, parsing, loadingPart, downloading }

class _BiliDownloadPageState extends State<BiliDownloadPage> {
  final _input = TextEditingController();
  final _client = BiliClient();

  _Busy _busy = _Busy.none;
  String? _error;

  BiliVideoInfo? _info;
  int _pageIndex = 0;
  BiliPlayInfo? _play;
  int? _qualityId;

  BiliCancelToken? _cancel;

  /// 正在下载时分享进来新链接、用户选了换：等这次下载停下来再解析新链接（BUG-05 1.1）。
  bool _parseWhenStopped = false;
  BiliStage _stage = BiliStage.video;
  double _fraction = 0;
  int _received = 0;
  int _total = 0;
  DateTime _lastProgressPaint = DateTime(0);

  /// 我的视频和它们的大小，列文件时一起读好（BUG-05 1.3）。
  List<(File, int)> _downloaded = [];

  @override
  void initState() {
    super.initState();
    widget.shares?.addListener(_onShared);
    _refreshDownloaded();
    if (widget.fakeDownload != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _download());
    }
    final text = widget.initialText;
    if (text != null && text.trim().isNotEmpty) {
      _input.text = text.trim();
      WidgetsBinding.instance.addPostFrameCallback((_) => _parse());
    }
  }

  @override
  void dispose() {
    widget.shares?.removeListener(_onShared);
    _cancel?.cancel();
    _client.close();
    _input.dispose();
    super.dispose();
  }

  Future<void> _refreshDownloaded() async {
    final list = await VideoLibrary.withSizes(await VideoLibrary.list());
    if (mounted) setState(() => _downloaded = list);
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    final text = data?.text?.trim();
    if (text == null || text.isEmpty) {
      _setError('剪贴板是空的');
      return;
    }
    _input.text = text;
    await _parse();
  }

  static const String _noSpace = '手机空间不够，没下完。清出一些空间再点一次';

  /// 出错时页面上写的（BUG-11）：
  /// - 下载前就看出空间不够（[BiliNoSpaceException]）：原样写它那句"还剩多少、要多少"；
  /// - 连不上网、超时、连接断了：写"连不上网络……"；
  /// - 报的就是空间满了（ENOSPC 等）：写"手机空间不够，没下完……"；
  /// - 别的：B 站自己的提示（[BiliException]）原样写；不是它、又不是网络的错，剩不到 50 MB 才算满。
  Future<String> _describe(Object e) async {
    if (e is BiliNoSpaceException) return e.message;
    if (biliNetworkError(e)) return '连不上网络，检查一下再点一次';
    final m = '$e';
    if (m.contains('ENOSPC') || m.contains('No space left')) return _noSpace;
    if (e is! BiliException && await RecordFiles.isNoSpace(e)) return _noSpace;
    // 合并画面和声音失败：原来是一整串英文加文件路径，写一句中文（英文进测试记录）。标题太长
    // 合并不了本身（BUG-05 1.7）这次不修。
    if (m.contains('合并音视频失败')) return '画面和声音没能合在一起，请再点一次';
    return m;
  }

  /// 出错了：等原因查完、确认还在这一页（解析时按了返回会掐断连接，那是假错）以后，写在页面上，
  /// 测试记录里记一行（中文和英文原因合成一行，产品经理验收 e22667f）。
  Future<void> _fail(Object e) async {
    final shown = await _describe(e);
    if (!mounted) return;
    final raw = '$e';
    TestLog.instance.add(
      TestLog.error,
      shown == raw ? 'B 站：$raw' : 'B 站：$shown（$raw）',
    );
    setState(() => _error = shown);
  }

  void _setError(String? e) {
    // 已经离开了（解析时按了返回）：不记，那是连接被掐断的假错（产品经理验收 259ea48）。
    if (!mounted) return;
    // 测试记录里链接、路径会洗掉（OPT-13）；只记出错的那句，不记输入的分享文字。
    if (e != null) TestLog.instance.add(TestLog.error, 'B 站：$e');
    setState(() => _error = e);
  }

  Future<void> _parse() async {
    FocusScope.of(context).unfocus();
    final text = _input.text.trim();
    if (text.isEmpty) {
      _setError('先粘贴 B 站视频链接');
      return;
    }
    setState(() {
      _busy = _Busy.parsing;
      _error = null;
      _info = null;
      _play = null;
    });
    try {
      final r = await _client.resolve(text);
      final info = await _client.view(r.query);
      var index = (r.part ?? 1) - 1;
      if (index < 0 || index >= info.pages.length) index = 0;
      final play = await _client.playUrl(info.bvid, info.pages[index].cid);
      if (!mounted) return;
      setState(() {
        _info = info;
        _pageIndex = index;
        _play = play;
        _qualityId = _defaultQuality(play);
      });
    } catch (e) {
      await _fail(e);
    } finally {
      if (mounted) setState(() => _busy = _Busy.none);
    }
  }

  /// 默认选 1080P；没有就选能拿到的最高清晰度。
  int _defaultQuality(BiliPlayInfo play) {
    for (final v in play.videos) {
      if (v.id <= 80) return v.id;
    }
    return play.videos.first.id;
  }

  Future<void> _selectPart(int index) async {
    final info = _info;
    if (info == null || index == _pageIndex) return;
    final previous = _pageIndex;
    setState(() {
      _pageIndex = index;
      _busy = _Busy.loadingPart;
      _error = null;
    });
    try {
      final play = await _client.playUrl(info.bvid, info.pages[index].cid);
      if (!mounted) return;
      setState(() {
        _play = play;
        _qualityId = _defaultQuality(play);
      });
    } catch (e) {
      // 切到这一 P 失败：退回原来那一 P，不然点"下载"会把原来那一 P 存成这一 P 的名字，
      // 可能盖掉对的那个文件（产品经理验收 e22667f，以前就有）。
      if (mounted) setState(() => _pageIndex = previous);
      await _fail(e);
    } finally {
      if (mounted) setState(() => _busy = _Busy.none);
    }
  }

  Future<void> _download() async {
    final fake = widget.fakeDownload;
    final info = _info;
    final play = _play;
    if (fake == null && (info == null || play == null)) return;
    final cancel = BiliCancelToken();
    setState(() {
      _busy = _Busy.downloading;
      _cancel = cancel;
      _error = null;
      _fraction = 0;
      _received = 0;
      _total = 0;
      _stage = BiliStage.video;
    });
    try {
      final String path;
      if (fake != null) {
        path = await fake(cancel);
      } else {
        path = (await _realDownload(info!, play!, cancel)).path;
      }
      if (!mounted) return;
      _leaveWith(path);
    } catch (e) {
      if (!mounted) return;
      if (cancel.isCancelled) {
        _setError(null);
      } else {
        await _fail(e);
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = _Busy.none;
          _cancel = null;
        });
        if (_parseWhenStopped) {
          _parseWhenStopped = false;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _parse();
          });
        }
      }
    }
  }

  Future<File> _realDownload(
    BiliVideoInfo info,
    BiliPlayInfo play,
    BiliCancelToken cancel,
  ) {
    final video = play.videos.firstWhere(
      (v) => v.id == _qualityId,
      orElse: () => play.videos.first,
    );
    return BiliDownloads.download(
      client: _client,
      info: info,
      page: info.pages[_pageIndex],
      play: play,
      video: video,
      cancel: cancel,
      onProgress: (stage, fraction, received, total) {
        if (!mounted) return;
        // 每收到一块数据都会回调，界面最多每 0.1 秒刷新一次；换阶段时立即刷新。
        final now = DateTime.now();
        if (stage == _stage &&
            now.difference(_lastProgressPaint) <
                const Duration(milliseconds: 100)) {
          return;
        }
        _lastProgressPaint = now;
        setState(() {
          _stage = stage;
          _fraction = fraction;
          _received = received;
          _total = total;
        });
      },
    );
  }

  /// 带着 [path] 关掉这一页。上面还开着对话框（"离开会取消下载"、"换成新链接"）时先把它们关掉：
  /// 原来直接 pop，关掉的是对话框，页面留着，对话框再也关不掉，App 卡住（BUG-05 1.9）。
  void _leaveWith(String path) {
    final nav = Navigator.of(context);
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) nav.popUntil((r) => r == route);
    nav.pop(path);
  }

  /// 页面开着时又分享进来（BUG-05 1.1）：换成新链接。正在下载时先问一句，换就取消这次下载。
  Future<void> _onShared() async {
    final shares = widget.shares;
    final text = shares?.value?.trim();
    if (shares == null || text == null || !mounted) return;
    if (text.isEmpty) {
      shares.value = null;
      return;
    }
    if (_busy == _Busy.downloading) {
      final replace = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('正在下载'),
          content: const Text('换成新分享的链接会取消这次下载。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('继续下载'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('换成新链接'),
            ),
          ],
        ),
      );
      // 问的时候下载完了、页面已经关掉：分享留着，播放页会再打开下载页用它。
      if (!mounted) return;
      if (shares.value?.trim() != text) return; // 又来了新的分享，由那一次处理
      shares.value = null; // 取过就清掉
      if (replace != true) return;
      _input.text = text;
      _parseWhenStopped = true;
      _cancel?.cancel();
      return;
    }
    shares.value = null; // 取过就清掉
    _input.text = text;
    if (_busy == _Busy.none) await _parse();
  }

  Future<void> _delete(File f) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除这个视频？'),
        content: Text(_displayName(f)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await f.delete();
    } catch (_) {}
    // 段落和练习状态也一起清掉。
    await Store.forgetVideo(f.path);
    await _refreshDownloaded();
  }

  static String _displayName(File f) {
    var name = f.uri.pathSegments.last;
    name = name.replaceFirst(RegExp(r'\.mp4$', caseSensitive: false), '');
    // 去掉末尾的 BV 号。
    return name.replaceFirst(RegExp(r'\s*BV[0-9A-Za-z]{10}$'), '');
  }

  static String _mb(int bytes) =>
      '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';

  // ------------------------------------------------------------------ 界面

  @override
  Widget build(BuildContext context) {
    final downloading = _busy == _Busy.downloading;
    return PopScope(
      canPop: !downloading,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && downloading) _confirmLeave();
      },
      child: Scaffold(
        extendBodyBehindAppBar: true,
        appBar: AppBar(
          title: const Text('从 B 站下载'),
          backgroundColor: Colors.transparent,
        ),
        body: SkinBackdrop(
          child: ListView(
            padding: EdgeInsets.fromLTRB(
              16,
              MediaQuery.paddingOf(context).top + kToolbarHeight + 4,
              16,
              MediaQuery.paddingOf(context).bottom + 24,
            ),
            children: [
              _inputCard(),
              if (_error != null) ...[
                const SizedBox(height: 12),
                _errorBox(_error!),
              ],
              if (_info != null && _play != null) ...[
                const SizedBox(height: 16),
                _videoCard(_info!, _play!),
              ],
              const SizedBox(height: 24),
              _downloadedSection(),
              const SizedBox(height: 24),
              Text(
                '下载的视频只保存在本 App 里，仅供个人学习，请尊重原作者版权，不要二次上传。'
                '未登录时最高 1080P。',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _confirmLeave() async {
    final leave = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('正在下载'),
        content: const Text('离开会取消下载。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('继续下载'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('取消并离开'),
          ),
        ],
      ),
    );
    if (leave == true && mounted) {
      _cancel?.cancel();
      Navigator.of(context).pop();
    }
  }

  Widget _inputCard() {
    final busy = _busy != _Busy.none;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _input,
          enabled: !busy,
          minLines: 1,
          maxLines: 3,
          textInputAction: TextInputAction.go,
          onSubmitted: (_) => _parse(),
          decoration: InputDecoration(
            labelText: '视频链接',
            hintText: '粘贴 B 站链接、分享文案或 BV 号',
            border: const OutlineInputBorder(),
            suffixIcon: _input.text.isEmpty
                ? null
                : IconButton(
                    tooltip: '清空',
                    icon: const Icon(Icons.clear),
                    onPressed: busy
                        ? null
                        : () => setState(() {
                            _input.clear();
                            _info = null;
                            _play = null;
                            _error = null;
                          }),
                  ),
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: busy ? null : _paste,
                icon: const Icon(Icons.content_paste),
                label: const Text('粘贴并解析'),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton.icon(
                onPressed: busy ? null : _parse,
                icon: _busy == _Busy.parsing
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.search),
                label: const Text('解析'),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          '也可以在 B 站 App 里点“分享”→ 选“舞蹈跟练”。',
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }

  Widget _errorBox(String message) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline, color: scheme.onErrorContainer),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: scheme.onErrorContainer),
            ),
          ),
        ],
      ),
    );
  }

  Widget _videoCard(BiliVideoInfo info, BiliPlayInfo play) {
    final theme = Theme.of(context);
    final downloading = _busy == _Busy.downloading;
    final page = info.pages[_pageIndex];
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              info.title,
              style: theme.textTheme.titleMedium,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 4),
            Text(
              [
                if (info.owner.isNotEmpty) 'UP 主：${info.owner}',
                _fmtDuration(play.duration),
              ].join('  ·  '),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (info.pages.length > 1) ...[
              const SizedBox(height: 16),
              Text(
                '分 P（共 ${info.pages.length} 个）',
                style: theme.textTheme.labelLarge,
              ),
              const SizedBox(height: 6),
              DropdownButtonFormField<int>(
                initialValue: _pageIndex,
                isExpanded: true,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: [
                  for (var i = 0; i < info.pages.length; i++)
                    DropdownMenuItem(
                      value: i,
                      child: Text(
                        'P${info.pages[i].page}  ${info.pages[i].part}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: _busy != _Busy.none
                    ? null
                    : (i) => i == null ? null : _selectPart(i),
              ),
            ],
            const SizedBox(height: 16),
            Text('清晰度', style: theme.textTheme.labelLarge),
            const SizedBox(height: 6),
            if (_busy == _Busy.loadingPart)
              const Padding(
                padding: EdgeInsets.all(8),
                child: LinearProgressIndicator(),
              )
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final v in play.videos)
                    ChoiceChip(
                      label: Text(
                        '${play.nameOf(v)}  约${_mb(play.estimateBytes(v))}',
                      ),
                      selected: v.id == _qualityId,
                      onSelected: downloading
                          ? null
                          : (_) => setState(() => _qualityId = v.id),
                    ),
                ],
              ),
            if (_lockedQualities(play).isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                '${_lockedQualities(play).join('、')} 需要登录 B 站账号，暂不支持',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 20),
            if (downloading)
              _progress()
            else
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _busy == _Busy.none ? _download : null,
                  icon: const Icon(Icons.download),
                  label: Text(
                    info.pages.length > 1 ? '下载 P${page.page}' : '下载',
                  ),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  List<String> _lockedQualities(BiliPlayInfo play) {
    final have = play.videos.map((v) => v.id).toSet();
    return [
      for (final e in play.qualityNames.entries)
        if (!have.contains(e.key)) e.value,
    ];
  }

  Widget _progress() {
    final theme = Theme.of(context);
    final label = switch (_stage) {
      BiliStage.video => '下载画面和声音',
      BiliStage.audio => '画面已下完，下载声音',
      BiliStage.merging => '合并音视频',
    };
    final detail = _stage == BiliStage.merging || _total == 0
        ? ''
        : '  ${_mb(_received)} / ${_mb(_total)}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LinearProgressIndicator(
          value: _stage == BiliStage.merging ? null : _fraction,
          minHeight: 8,
          borderRadius: BorderRadius.circular(4),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: Text(
                '$label  ${(_fraction * 100).toStringAsFixed(0)}%$detail',
                style: theme.textTheme.bodyMedium,
              ),
            ),
            TextButton(
              onPressed: _stage == BiliStage.merging
                  ? null
                  : () => _cancel?.cancel(),
              child: const Text('取消'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _downloadedSection() {
    final theme = Theme.of(context);
    final busy = _busy == _Busy.downloading;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('我的视频', style: theme.textTheme.titleSmall),
        const SizedBox(height: 4),
        if (_downloaded.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(
              '还没有视频。下载的和从相册导入的都会出现在这里',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          )
        else
          for (final (f, bytes) in _downloaded)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.movie_outlined),
              title: Text(
                _displayName(f),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(_mb(bytes)),
              enabled: !busy,
              onTap: () => Navigator.of(context).pop(f.path),
              trailing: IconButton(
                tooltip: '删除',
                icon: const Icon(Icons.delete_outline),
                onPressed: busy ? null : () => _delete(f),
              ),
            ),
      ],
    );
  }

  static String _fmtDuration(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }
}

/// 是不是连不上网、超时、连接断了（下载页写"连不上网络，检查一下再点一次"）。
bool biliNetworkError(Object e) {
  if (e is SocketException ||
      e is HandshakeException ||
      e is HttpException ||
      e is TimeoutException) {
    return true;
  }
  final m = '$e';
  return const [
    'SocketException',
    'Failed host lookup',
    'HandshakeException',
    'HttpException',
    'TimeoutException',
    'Connection closed',
    'Connection reset',
    'Connection refused',
    'Connection timed out',
    'Network is unreachable',
  ].any(m.contains);
}
