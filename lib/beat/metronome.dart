import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../test_log.dart';
import 'beat_grid.dart';

/// 报数素材：10 段声音和每段的听感起点（毫秒），顺序同 [ClickSound.voiceAssets]。
typedef VoiceAssets = ({List<Uint8List> wavs, List<int> onsetMs});

/// 节拍器声音的载入状态。
enum ClickStatus { loading, ready, failed }

/// 节拍器的声音：嗒嗒声（重音、次重音、轻音）和报数（"一"～"八"，FEAT-02）。
///
/// 由原生端 ClickPlayer 发声，有两种方式（BUG-02）：
/// - `pool`：系统 SoundPool，所有声音预先载入，每一拍只发一次播放命令；
/// - `track`：常驻 AudioTrack，自己混音。SoundPool 载不进或放不出声时兜底。
///
/// 都走媒体音量，不抢音频焦点。载入和每一拍的播放结果都会检查：
/// 载入失败会重试并换方式，仍然失败时 [status] 为 [ClickStatus.failed]，界面据此提示用户；
/// 播放连续失败时自动重新载入。
///
/// 嗒嗒声和报数一次全部载入（原生端第 0～2 个是嗒嗒声，后面是报数），切换声音不用重新载入。
class ClickSound extends ChangeNotifier {
  ClickSound({
    MethodChannel? channel,
    Future<VoiceAssets> Function()? voiceLoader,
  }) : _ch = channel ?? const MethodChannel('dance_coach/native'),
       _voiceLoader = voiceLoader ?? _loadVoiceAssets;

  final MethodChannel _ch;
  final Future<VoiceAssets> Function() _voiceLoader;

  /// 给用户看的失败提示（需求 BUG-02 4.1）。
  static const failedMessage = '节拍器声音加载失败，请重启 App；仍不行请反馈手机型号';

  /// 报数素材（assets/voice/）：n1～n8 是普通拍，a1、a5 是"一""五"的重音版。
  /// 由 tool/voice/process.dart 处理生成，每个字的听感起点在 onsets.json。
  static const voiceAssets = [
    'n1', 'n2', 'n3', 'n4', 'n5', 'n6', 'n7', 'n8', 'a1', 'a5', //
  ];

  ClickStatus _status = ClickStatus.loading;
  ClickStatus get status => _status;

  /// 正在用的发声方式：`pool` 或 `track`。
  String? _engine;
  String? get engine => _engine;

  /// 用户想用的发声方式（"兼容发声"开关决定）。
  String get preferredEngine => _compat ? 'track' : 'pool';

  /// 载入时自动换了发声方式（和 [preferredEngine] 不一样），界面要提示重新调提前量（OPT-02 3.4）。
  bool get switchedEngine =>
      _status == ClickStatus.ready &&
      _engine != null &&
      _engine != preferredEngine;

  /// 最近一次失败的原因（写日志、给开发者看）。
  String? _error;
  String? get error => _error;

  MetronomeSound _sound = MetronomeSound.voice;

  /// 用户选的声音（设置里的"声音"）。
  MetronomeSound get sound => _sound;

  bool _hasVoice = false;

  /// 报数素材是否载入了。
  bool get hasVoice => _hasVoice;

  /// 每个报数素材的听感起点，和 [voiceAssets] 一一对应。
  List<Duration> _onsets = const [];

  /// 实际发出的声音：选了报数但素材没载入时退回嗒嗒声。
  MetronomeSound get effectiveSound =>
      _sound == MetronomeSound.voice && _hasVoice
      ? MetronomeSound.voice
      : MetronomeSound.click;

  bool _compat = false;
  bool _disposed = false;
  bool _active = false;
  int _loadSeq = 0;
  int _failStreak = 0;
  Future<void>? _loading;
  List<Uint8List>? _wavs;

  /// 连续这么多拍播放失败就重新载入。
  static const _failLimit = 2;
  static const _loadTimeout = Duration(seconds: 4);

  /// 三档音高明显不同；声音带泛音、比倒计时滴答声更长更响，音乐很吵时也听得清。
  static const _spec = {
    ClickLevel.strong: 1760.0,
    ClickLevel.medium: 1320.0,
    ClickLevel.weak: 1100.0,
  };

  /// 同一个音量设置下三档的相对响度。轻音也不能太轻，否则被音乐盖住。
  static const _gain = {
    ClickLevel.strong: 1.0,
    ClickLevel.medium: 0.9,
    ClickLevel.weak: 0.8,
  };

  /// 报数的相对响度。素材已按响度统一，重音版本身比普通版响 3.5dB（OPT-02 3.2），
  /// 所以普通拍和"一"都是 1.0；"五"（次重音）稍轻一点，和"一"区分开。
  static const _voiceGain = {
    ClickLevel.strong: 1.0,
    ClickLevel.medium: 0.95,
    ClickLevel.weak: 1.0,
  };

  /// 载入声音。[compat] 为 true 时先用 AudioTrack（"兼容发声"开关）。
  /// 每种方式试两次，都不行再换另一种。
  Future<void> init({bool compat = false}) {
    _compat = compat;
    final order = compat ? ['track', 'pool'] : ['pool', 'track'];
    return _loading = _load(order, attempts: 2);
  }

  /// 换发声方式（"兼容发声"开关改了）。
  Future<void> setCompat(bool compat) async {
    if (compat == _compat && _status != ClickStatus.failed) return;
    await init(compat: compat);
  }

  /// 换声音（设置里的"声音"：报数 / 嗒嗒声）。声音都已载入，不用重新载入。
  void setSound(MetronomeSound sound) {
    if (sound == _sound) return;
    _sound = sound;
    if (!_disposed) notifyListeners();
  }

  /// 节拍器是否可能要响（打开、有网格、正在倒计时/播放/休息、App 在前台）。
  /// 不响时让兼容方式停下，不再空写静音（OPT-02 3.3）。标准方式不受影响。
  /// 万一没来得及恢复就要发声，原生端会自动恢复，第一拍不会丢。
  void setActive(bool active) {
    if (active == _active) return;
    _active = active;
    if (_status == ClickStatus.ready) _sendActive();
  }

  void _sendActive() {
    _ch
        .invokeMethod<void>('clickActive', {'active': _active})
        .catchError((Object _) {});
  }

  /// 第 [number] 拍、[level] 档这一声自己要提前多少：报数时是这个字的听感起点，嗒嗒声是 0。
  Duration leadFor(int number, ClickLevel level) {
    if (effectiveSound != MetronomeSound.voice) return Duration.zero;
    final i = indexFor(MetronomeSound.voice, number, level) - 3;
    return i >= 0 && i < _onsets.length ? _onsets[i] : Duration.zero;
  }

  /// 所有声音里最大的 [leadFor]（报数时是听感起点最晚的那个字，嗒嗒声为 0）。
  Duration get maxLead {
    var m = Duration.zero;
    for (var n = 1; n <= 8; n++) {
      for (final level in ClickLevel.values) {
        final d = leadFor(n, level);
        if (d > m) m = d;
      }
    }
    return m;
  }

  static Future<VoiceAssets> _loadVoiceAssets() async {
    final wavs = [
      for (final name in voiceAssets)
        (await rootBundle.load('assets/voice/$name.wav')).buffer.asUint8List(),
    ];
    final json = jsonDecode(
      await rootBundle.loadString('assets/voice/onsets.json'),
    ) as Map;
    final ms = (json['onsetMs'] as Map).cast<String, Object?>();
    return (
      wavs: wavs,
      onsetMs: [
        for (final name in voiceAssets) (ms[name] as num?)?.toInt() ?? 0,
      ],
    );
  }

  /// 要交给原生端的全部声音：先是三种嗒嗒声，然后是报数（统一成 44.1kHz）。
  /// 报数素材载不进时只用嗒嗒声，节拍器照样能响。
  Future<List<Uint8List>> _allWavs() async {
    final cached = _wavs;
    if (cached != null) return cached;
    final clicks = [
      for (final level in ClickLevel.values) clickWav(frequency: _spec[level]!),
    ];
    var voice = const <Uint8List>[];
    try {
      final raw = await _voiceLoader();
      if (raw.wavs.length == voiceAssets.length &&
          raw.onsetMs.length == voiceAssets.length) {
        voice = [for (final w in raw.wavs) resampleWav(w)];
        _onsets = [
          for (final ms in raw.onsetMs)
            Duration(milliseconds: ms.clamp(0, 200)),
        ];
      } else {
        debugPrint(
          'ClickSound: voice assets: expected ${voiceAssets.length}, got ${raw.wavs.length}',
        );
      }
    } catch (e) {
      debugPrint('ClickSound: voice assets failed: $e');
    }
    _hasVoice = voice.isNotEmpty;
    return _wavs = [...clicks, ...voice];
  }

  Future<void> _load(List<String> order, {required int attempts}) async {
    final seq = ++_loadSeq;
    _set(ClickStatus.loading);
    final wavs = await _allWavs();
    final problems = <String>[];
    for (final mode in order) {
      for (var i = 0; i < attempts; i++) {
        if (_disposed || seq != _loadSeq) return;
        try {
          final r = await _ch
              .invokeMapMethod<String, Object?>('clickLoad', {
                'wavs': wavs,
                'mode': mode,
              })
              .timeout(_loadTimeout);
          if (seq != _loadSeq) return;
          if (r?['ok'] == true) {
            _engine = r?['engine'] as String? ?? mode;
            _error = problems.isEmpty ? null : problems.join('；');
            _failStreak = 0;
            if (problems.isNotEmpty) {
              debugPrint('ClickSound: loaded with $_engine after: $_error');
              TestLog.instance.add(
                TestLog.sound,
                '报数声音换成 $_engine 才载入好：$_error',
              );
            }
            _sendActive(); // 新载入的兼容方式先停着，要响时再恢复
            _set(ClickStatus.ready);
            return;
          }
          problems.add('$mode: ${r?['detail'] ?? '未知原因'}');
        } on TimeoutException {
          problems.add('$mode: 超时');
        } catch (e) {
          problems.add('$mode: $e');
        }
      }
    }
    if (seq != _loadSeq) return;
    _engine = null;
    _error = problems.join('；');
    debugPrint('ClickSound: load failed: $_error');
    TestLog.instance.add(TestLog.error, '报数声音载入失败：$_error');
    _set(ClickStatus.failed);
  }

  /// 第 [number] 拍（1 起）、[level] 档该放原生端的第几个声音。
  @visibleForTesting
  static int indexFor(MetronomeSound sound, int number, ClickLevel level) {
    if (sound == MetronomeSound.click) return ClickLevel.values.indexOf(level);
    const base = 3; // 前 3 个是嗒嗒声
    final n = number.clamp(1, 8);
    if (n == 1 && level == ClickLevel.strong) return base + 8; // a1
    if (n == 5 && level != ClickLevel.weak) return base + 9; // a5
    return base + n - 1;
  }

  /// 节拍器每一拍调用：第 [number] 拍（1 起），[level] 是重音档。
  /// 不等结果；失败会计数，连续失败就重新载入。
  void play(ClickLevel level, double volume, int number) {
    if (volume <= 0) return;
    if (_status != ClickStatus.ready) {
      _onPlayFailed('声音没有载入（$_status）');
      return;
    }
    unawaited(_playBeat(number, level, volume));
  }

  Future<bool> _playBeat(int number, ClickLevel level, double volume) {
    final sound = effectiveSound;
    final voice = sound == MetronomeSound.voice;
    final gain = (voice ? _voiceGain : _gain)[level]!;
    return _playNow(
      indexFor(sound, number, level),
      (volume * gain).clamp(0.0, 1.0),
      // 报数：新的一拍开始时截断还没念完的上一个字（FEAT-02 3.5）。
      cut: voice,
    );
  }

  Future<bool> _playNow(int index, double volume, {bool cut = false}) async {
    bool ok;
    String? why;
    try {
      ok =
          await _ch.invokeMethod<bool>('clickPlay', {
            'level': index,
            'volume': volume,
            'cut': cut,
          }) ??
          false;
      if (!ok) why = '系统没有接受播放（$_engine）';
    } catch (e) {
      ok = false;
      why = '$e';
    }
    if (ok) {
      _failStreak = 0;
    } else {
      _onPlayFailed(why!);
    }
    return ok;
  }

  void _onPlayFailed(String why) {
    if (_disposed) return;
    _failStreak++;
    debugPrint('ClickSound: play failed ($_failStreak): $why');
    TestLog.instance.add(TestLog.error, '报数声音放不出来（$_failStreak）：$why');
    if (_failStreak < _failLimit || _status == ClickStatus.loading) return;
    _failStreak = 0;
    // 重新载入一次：原来用 SoundPool 的先再试 SoundPool，再换 AudioTrack。
    final first = _engine ?? (_compat ? 'track' : 'pool');
    final second = first == 'pool' ? 'track' : 'pool';
    _loading = _load([first, second], attempts: 1);
  }

  /// "试听"：不播视频，按 [volume] 响几声。嗒嗒声是重音、次重音、轻音各一声；
  /// 报数是"一、二、三、四"（"一"用重音版）。
  /// 返回是否都播放成功；没载入好时先重新载入一次。
  Future<bool> preview(
    double volume, {
    Duration gap = const Duration(milliseconds: 450),
  }) async {
    if (_status == ClickStatus.loading) await _loading;
    if (_status == ClickStatus.failed) await init(compat: _compat);
    if (_status != ClickStatus.ready) return false;
    final beats = effectiveSound == MetronomeSound.voice
        ? const [
            (1, ClickLevel.strong),
            (2, ClickLevel.weak),
            (3, ClickLevel.weak),
            (4, ClickLevel.weak),
          ]
        : const [
            (1, ClickLevel.strong),
            (5, ClickLevel.medium),
            (2, ClickLevel.weak),
          ];
    var all = true;
    for (var i = 0; i < beats.length; i++) {
      if (i > 0) await Future<void>.delayed(gap);
      final (number, level) = beats[i];
      final ok = await _playBeat(number, level, volume <= 0 ? 0.0 : volume);
      all = all && ok;
    }
    if (!_active) {
      // 试听时兼容方式被自动恢复了；放完（最后一声约 0.25 秒）再停下，不让它空跑。
      await Future<void>.delayed(const Duration(milliseconds: 400));
      if (!_active && !_disposed) _sendActive();
    }
    return all;
  }

  /// 把 16 位单声道 wav 转成 [target] 采样率（线性插值）。
  /// 报数素材是 22050Hz（安装包小一半），原生端统一按 44.1kHz 混音。
  @visibleForTesting
  static Uint8List resampleWav(Uint8List wav, {int target = 44100}) {
    final d = ByteData.sublistView(wav);
    final rate = d.getUint32(24, Endian.little);
    final n = (wav.length - 44) ~/ 2;
    if (rate == target || n <= 0) return wav;
    final m = (n * target / rate).floor();
    final out = ByteData(44 + m * 2)
      ..setUint32(0, 0x46464952, Endian.little) // RIFF
      ..setUint32(4, 36 + m * 2, Endian.little)
      ..setUint32(8, 0x45564157, Endian.little) // WAVE
      ..setUint32(12, 0x20746d66, Endian.little) // 'fmt '
      ..setUint32(16, 16, Endian.little)
      ..setUint16(20, 1, Endian.little)
      ..setUint16(22, 1, Endian.little)
      ..setUint32(24, target, Endian.little)
      ..setUint32(28, target * 2, Endian.little)
      ..setUint16(32, 2, Endian.little)
      ..setUint16(34, 16, Endian.little)
      ..setUint32(36, 0x61746164, Endian.little) // data
      ..setUint32(40, m * 2, Endian.little);
    int sample(int i) => d.getInt16(44 + i * 2, Endian.little);
    for (var j = 0; j < m; j++) {
      final x = j * rate / target;
      final i = x.floor();
      final f = x - i;
      final a = sample(i);
      final b = i + 1 < n ? sample(i + 1) : a;
      out.setInt16(44 + j * 2, (a + (b - a) * f).round(), Endian.little);
    }
    return out.buffer.asUint8List();
  }

  void _set(ClickStatus s) {
    if (_disposed) return;
    _status = s;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _loadSeq++;
    _ch.invokeMethod<void>('clickRelease').catchError((Object _) {});
    super.dispose();
  }

  /// 节拍器的一声：约 80 毫秒，起音很快、衰减较慢，基音加上二、三次泛音，
  /// 接近满幅（像敲木鱼/拍子器），比纯正弦"嘀"更容易从音乐里听出来。
  @visibleForTesting
  static Uint8List clickWav({
    required double frequency,
    int sampleRate = 44100,
    int milliseconds = 80,
  }) {
    final samples = sampleRate * milliseconds ~/ 1000;
    final dataBytes = samples * 2;
    final data = ByteData(44 + dataBytes);

    void ascii(int offset, String s) {
      for (var i = 0; i < s.length; i++) {
        data.setUint8(offset + i, s.codeUnitAt(i));
      }
    }

    ascii(0, 'RIFF');
    data.setUint32(4, 36 + dataBytes, Endian.little);
    ascii(8, 'WAVE');
    ascii(12, 'fmt ');
    data.setUint32(16, 16, Endian.little);
    data.setUint16(20, 1, Endian.little); // PCM
    data.setUint16(22, 1, Endian.little); // 单声道
    data.setUint32(24, sampleRate, Endian.little);
    data.setUint32(28, sampleRate * 2, Endian.little);
    data.setUint16(32, 2, Endian.little);
    data.setUint16(34, 16, Endian.little);
    ascii(36, 'data');
    data.setUint32(40, dataBytes, Endian.little);

    const attack = 0.002; // 2 毫秒起音，避免爆音
    for (var i = 0; i < samples; i++) {
      final t = i / sampleRate;
      final env = (t < attack ? t / attack : 1.0) * math.exp(-t * 28);
      final w = 2 * math.pi * frequency * t;
      final v =
          (0.65 * math.sin(w) +
              0.25 * math.sin(2 * w) +
              0.1 * math.sin(3 * w)) *
          env *
          0.98;
      data.setInt16(
        44 + i * 2,
        (v.clamp(-1.0, 1.0) * 32767).round(),
        Endian.little,
      );
    }
    return data.buffer.asUint8List();
  }
}

/// 节拍网格和节拍器设置。网格按视频保存（存在练习状态里），设置是全局的。
class BeatController extends ChangeNotifier {
  BeatGrid? _grid;
  BeatGrid? get grid => _grid;

  /// 网格是从旧数据推出来的，起拍点可能不准。
  bool _legacy = false;
  bool get legacy => _legacy;

  MetronomeSettings _settings = const MetronomeSettings();
  MetronomeSettings get settings => _settings;

  /// 节拍器真正在响：开着并且有网格。
  bool get active => _settings.enabled && _grid != null;

  // ---- FEAT-04 自动识别

  /// 这个视频识别过的结果（见 `detectOutcome`）；null 表示还没识别过。按视频缓存。
  String? _detected;
  String? get detected => _detected;

  /// 当前网格是自动识别出来、用户还没改过的：可信度 `high` / `medium`，
  /// 或 `oneUnsure`（可信度高但"1"没把握，OPT-09 K2）。否则 null。
  String? _autoConfidence;
  String? get autoConfidence => _autoConfidence;

  /// 可信度中的网格，第一次打开节拍器时已经提示过核对了。
  bool _reviewPrompted = false;
  bool get reviewPrompted => _reviewPrompted;

  /// 正在识别。
  bool _detecting = false;
  bool get detecting => _detecting;

  /// 可信度中（或"1"没把握）、还没提示过核对：第一次打开节拍器时要提示（需求 2.3、OPT-09 K2）。
  bool get needsReviewPrompt =>
      _grid != null &&
      (_autoConfidence == 'medium' || _autoConfidence == 'oneUnsure') &&
      !_reviewPrompted;

  /// 连续解码出错的次数（OPT-09 K3）。
  int _detectErrors = 0;
  int get detectErrors => _detectErrors;

  /// 换视频时调用。新视频没有网格时自动关掉节拍器。
  void load(
    BeatGrid? grid, {
    bool legacy = false,
    String? detected,
    String? autoConfidence,
    bool reviewPrompted = false,
    int detectErrors = 0,
  }) {
    _grid = grid;
    _legacy = grid != null && legacy;
    _detected = detected;
    _autoConfidence = grid == null ? null : autoConfidence;
    _reviewPrompted = reviewPrompted;
    _detectErrors = detectErrors;
    _detecting = false;
    _detectPending = false;
    if (grid == null && _settings.enabled) {
      _settings = _settings.copyWith(enabled: false);
    }
    notifyListeners();
  }

  /// 用户设的网格（跟拍、挪"1"、微调、清除……）。自动识别的网格改过以后就当作已核对。
  void setGrid(BeatGrid? grid) {
    _grid = grid;
    _legacy = false;
    _autoConfidence = null;
    notifyListeners();
  }

  /// 识别进度 0～100（修订 V7）。单独通知（OPT-06）：进度变了只刷新进度条和百分比，
  /// 不通知 [BeatController] 的监听者，免得设置面板整个重建。
  final ValueNotifier<int> _detectProgress = ValueNotifier(0);
  int get detectProgress => _detectProgress.value;
  ValueListenable<int> get detectProgressListenable => _detectProgress;

  /// 识别已经超过 5 秒：显示进度和"取消"（修订 V7）。
  bool _detectSlow = false;
  bool get detectSlow => _detectSlow;

  /// 识别完了，但正在练，等这一遍结束或暂停后再用（修订 V4）。
  bool _detectPending = false;
  bool get detectPending => _detectPending;

  void setDetecting(bool v) {
    if (_detecting == v) return;
    _detecting = v;
    _detectProgress.value = 0;
    _detectSlow = false;
    notifyListeners();
  }

  void setDetectProgress(int percent) {
    if (!_detecting) return;
    _detectProgress.value = percent;
  }

  void setDetectSlow() {
    if (!_detecting || _detectSlow) return;
    _detectSlow = true;
    notifyListeners();
  }

  void setDetectPending(bool v) {
    if (_detectPending == v) return;
    _detectPending = v;
    if (v) _detecting = false;
    notifyListeners();
  }

  /// 记下识别结果 [outcome]；[grid] 不为 null 时（可信度高 / 中）换成自动识别的网格。
  /// [oneUnsure]："1"猜得没把握，可信度高也按"建议核对"提示（OPT-09 K2）。
  void setDetected(String outcome, {BeatGrid? grid, bool oneUnsure = false}) {
    _detected = outcome;
    _detecting = false;
    _detectPending = false;
    if (outcome != 'error') _detectErrors = 0;
    if (grid != null) {
      _grid = grid;
      _legacy = false;
      _autoConfidence = outcome == 'high' && oneUnsure ? 'oneUnsure' : outcome;
      _reviewPrompted = false;
    }
    notifyListeners();
  }

  /// 解码出错一次（OPT-09 K3）：不记成"识别过"，返回连续出错的次数。
  /// 到 [kDetectMaxErrors] 次时调用方再用 [setDetected] 记下 `error`，以后不再自动识别。
  int recordDetectError() {
    _detectErrors++;
    _detecting = false;
    _detectPending = false;
    notifyListeners();
    return _detectErrors;
  }

  void markReviewPrompted() {
    _reviewPrompted = true;
    notifyListeners();
  }

  void loadSettings(MetronomeSettings s) {
    // 启动时视频可能还没载入（还没有网格），不能因此把用户打开的节拍器关掉；
    // 没有网格时 [active] 本来就是 false，不会响。
    _settings = s;
    notifyListeners();
  }

  void updateSettings(MetronomeSettings s) {
    _settings = s;
    notifyListeners();
  }

  @override
  void dispose() {
    _detectProgress.dispose();
    super.dispose();
  }
}

/// 按视频位置打拍子：视频播到每一拍的位置时响一声。
///
/// 不另外起计时器单独打拍子，而是每帧看视频位置：离下一拍不到一帧时，
/// 用短定时器精确到那一刻发声。慢放快放、拖动、AB 跳回、暂停继续都自动对齐。
class MetronomeDriver {
  MetronomeDriver(this.play, {this.soundLead});

  /// 发出一声（ClickSound.play）：重音档、音量、这一拍是第几拍（报数用）。测试时可以换成记录。
  final void Function(ClickLevel level, double volume, int number) play;

  /// 这一声自己要提前多少（真实时间）：报数时是这个字的听感起点（OPT-02 3.1），
  /// 嗒嗒声是 0。和"声音提前量"叠加。
  final Duration Function(int number, ClickLevel level)? soundLead;

  int? _lastFired;

  // 最近念过的一拍和念的时刻（OPT-04 3.5）。reset 不清掉。
  int? _recentIndex;
  BeatGrid? _recentGrid;
  Duration _recentWall = Duration.zero;
  // 念它时已经开始过几次（提前安排好的开始，计划时刻过去了几次）。跳回 A 点后上一遍念的拍子不算"刚念过"（OPT-08 Y1）。
  int _recentStart = 0;
  int _startsFired = 0;
  // 提前安排好、计划时刻还没到的开始。下一次开始的计划可能在这一次开始之前就排上了（提前量大、
  // 段短），所以记一串。
  final List<(int, Duration)> _startAts = [];
  static const Duration _recentFor = Duration(milliseconds: 400);

  /// 刚念过的那一拍是给第几次开始（[onFrame] 的 startSerial）排的（BUG-09 第三版 2.7 第 1、2 条）：
  /// 这一次开始已经念过的照样不再念，上一次的不算；提前排好的"一"也要是这一次的才算排好了。
  int? _recentOwner;

  /// 记下刚念过第 [index] 拍。[serial] 是它所属的那次开始（第一拍和跟着排的几拍）：它们常常在那次
  /// 开始的计划时刻之前就念出来了（声音提前量、字的起点），要记成"那次开始之后"的，否则计划时刻
  /// 一过就不算刚念过，跳转后又念一遍（合并 v0.4.0 时发现，FEAT-07"1"只念一次）。[owner]：给第几次
  /// 开始排的。[said]：真正念的时刻，排的时候就算好（现在 + 还要等多久）。不用上一帧的时刻：暂停
  /// 再继续以后第一帧还没来，上一帧是暂停之前的，"刚念过"会被当成很久以前（BUG-09 2.7 第 9 条）。
  void _remember(
    BeatGrid grid,
    int index, {
    int? serial,
    int? owner,
    required Duration said,
  }) {
    _recentOwner = owner ?? serial;
    _recentIndex = index;
    _recentGrid = grid;
    _recentWall = said;
    var start = _startsFired;
    if (serial != null) {
      Duration? own;
      for (final e in _startAts) {
        if (e.$1 == serial) own = e.$2;
      }
      if (own != null) {
        start += _startAts.where((e) => e.$2 <= own!).length;
      }
    }
    _recentStart = start;
  }

  Duration? _lastPos;
  Duration _lastWall = Duration.zero;

  /// 已经安排好、还没响的拍子（下标 → 定时器）。平时最多一个；马上要跳回时，B 点前
  /// 截掉段里的几拍可能一起排好（OPT-08 J1）。
  final Map<int, Timer> _pending = {};

  /// 发声提前安排的窗口：比一帧稍长，保证每一拍都能在前一帧安排好。
  static const Duration _window = Duration(milliseconds: 40);

  /// 位置和预期差这么多就当作跳转了（拖动、AB 跳回）。
  static const Duration _jump = Duration(milliseconds: 150);

  /// 跳转后，刚刚过去这么一点的拍子仍然要响（例如 A 点正好在拍子上）。
  static const Duration _catchUp = Duration(milliseconds: 25);

  /// 拍子本身已经过去这么久（卡顿）就不补了（OPT-03 3.2：按拍子的时刻算，不按提前后的发声时刻算）。
  static const Duration _missLimit = Duration(milliseconds: 60);

  /// 声音提前量的上限（OPT-02 3.4 是 200ms，OPT-07 3.2 蓝牙放宽到 500ms）。
  static const Duration maxSoundLead = Duration(milliseconds: 500);

  /// 点播放时"按下到视频真正走起来"最多等多久（OPT-05 E1、O1）：
  /// 声音提前量上限 + 最长的听感起点 + 起播延迟。原来固定 200ms，提前量大时第一拍会被截晚。
  Duration maxStartWait(Duration latency) {
    var onset = Duration.zero;
    final lead = soundLead;
    if (lead != null) {
      for (var n = 1; n <= 8; n++) {
        for (final level in ClickLevel.values) {
          final d = lead(n, level);
          if (d > onset) onset = d;
        }
      }
    }
    return maxSoundLead + onset + latency;
  }

  // 提前安排好的"开始播放后的第一拍"（OPT-03 3.1）。
  Timer? _primeTimer;
  int? _primeIndex;

  /// 第一拍后面跟着提前排好的几拍（提前量超过一拍时，OPT-08）和其中最后一拍的下标。
  final List<(int, Timer)> _followTimers = [];

  /// 第一拍已经响过的那次开始（[prime] 的 serial）。它跟着排的几拍属于正在播的这一遍，
  /// 为下一次开始重新排计划时不取消（OPT-08 Y2）。
  int? _firedSerial;
  int? _followLast;

  /// 出声时刻在视频开始后这么久以内的后续拍子，和第一拍一起提前排：这段时间里视频可能还没确认
  /// 走起来（OPT-04 的 holding），[onFrame] 不排新拍子。
  static const Duration _followFor = Duration(milliseconds: 100);
  int? _primeSerial;
  Duration? _primeAt;
  BeatGrid? _primeGrid;
  bool _primeFired = false;
  Duration _primeFiredWall = Duration.zero;

  /// 正在等的那一拍已经安排了，还没响。
  bool get primed => _primeTimer != null;

  void reset() {
    _cancelPending();
    _lastFired = null;
    _lastPos = null;
  }

  /// 用户要跳到别处接着练（FEAT-07）：排好的都不要了，刚念过的那一拍也忘掉。
  /// 不忘的话，往回跳一两拍时会把跳到的那几拍当成刚念过的，漏掉不念。
  void jumped() {
    reset();
    cancelPrime();
    _recentIndex = null;
  }

  /// 不再开始了（暂停、取消、停下）：提前安排的第一拍也取消。
  void cancelPrime() {
    _primeTimer?.cancel();
    _primeTimer = null;
    _startAts.clear();
    _cancelFollow();
    _primeIndex = null;
    _primeSerial = null;
    _primeAt = null;
    _primeGrid = null;
    _primeFired = false;
  }

  void _cancelFollow() {
    for (final (_, t) in _followTimers) {
      t.cancel();
    }
    _followTimers.clear();
    _followLast = null;
  }

  /// 第 [serial] 次开始的第一拍已经提前安排了、还没响（OPT-08 2.1）。
  /// 这时引擎不排下一次跳回，免得下一遍的计划把这一遍开头的"一"顶掉。
  bool primePendingFor(int serial) =>
      _primeSerial == serial && _primeTimer != null && !_primeFired;

  /// 编号 [startedSerial] 之后的那次开始还没发生、计划又没了（例如快到 B 点时用户拖走了）：取消。
  void dropUnstarted(int startedSerial) {
    final s = _primeSerial;
    if (s != null && s > startedSerial && !_primeFired) cancelPrime();
  }

  (BeatInfo, ClickLevel, Duration) _firstBeat(
    BeatGrid grid,
    MetronomeSettings settings,
    Duration from,
    double speed,
    int? soundLeadMs,
  ) {
    final index = grid.beatIndexAt(from - _catchUp * speed).ceil();
    final beat = grid.beat(index);
    final level = clickLevelFor(beat.number, settings.accent, grid.beatsPerBar);
    final untilBeat = Duration(
      microseconds: ((beat.time - from).inMicroseconds / speed).round(),
    );
    // 第一拍的字要比"开始播放"早多少开始念（负数表示晚多少）。
    final early =
        Duration(milliseconds: soundLeadMs ?? settings.soundLeadMs) +
        (soundLead?.call(beat.number, level) ?? Duration.zero) -
        untilBeat;
    return (beat, level, early);
  }

  /// 直接循环的段太短时节拍器能用的声音提前量（毫秒，OPT-08 Y2）：[leadMs] 加上从 [from] 开始的
  /// 第一拍那个字的起点，不能超过引擎给的 [limit]（[PracticeEngine.loopLeadLimit]）。
  /// [limit] 为 null（不直接循环）时原样返回。
  int loopLeadMs({
    required int leadMs,
    required Duration? limit,
    required BeatGrid? grid,
    required MetronomeSettings settings,
    required Duration from,
    required double speed,
  }) {
    if (limit == null || grid == null || speed <= 0) return leadMs;
    final index = grid.beatIndexAt(from - _catchUp * speed).ceil();
    final beat = grid.beat(index);
    final level = clickLevelFor(beat.number, settings.accent, grid.beatsPerBar);
    final onset = soundLead?.call(beat.number, level) ?? Duration.zero;
    final cap = (limit - onset).inMilliseconds;
    return leadMs < cap ? leadMs : cap;
  }

  /// 点播放时为了让第一拍的字来得及提前念，要等多久再发播放命令。
  ///
  /// [latency] 是起播延迟的估计（OPT-05）：视频在"发命令 + latency"时才真正走起来，
  /// 这段时间本身就能用来提前念，所以只需要再等 `字要提前的量 − latency`（不小于 0）。
  /// 总等待（返回值 + latency）不超过 [maxStartWait]。
  Duration startDelay({
    required BeatGrid? grid,
    required MetronomeSettings settings,
    required Duration from,
    required double speed,
    int? soundLeadMs,
    Duration latency = Duration.zero,
  }) {
    if (grid == null || !settings.enabled || speed <= 0) return Duration.zero;
    final (_, _, early) = _firstBeat(grid, settings, from, speed, soundLeadMs);
    final wait = early - latency;
    if (wait <= Duration.zero) return Duration.zero;
    final cap = maxStartWait(latency) - latency;
    return wait > cap ? cap : wait;
  }

  /// 已经知道视频将在 [at]（和 [now] 同一个时钟）从 [from] 开始播（倒计时、休息结束、AB 跳回、
  /// 点播放），提前把第一拍安排好：发声时刻 = 开始时刻 + 到这一拍的时间 − 声音提前量 − 字的听感起点。
  /// 同一次开始（[serial] 相同）重复调用时只在计划时刻变了时重新安排。
  void prime({
    required BeatGrid? grid,
    required MetronomeSettings settings,
    required Duration from,
    required Duration at,
    required double speed,
    required int serial,
    required Duration now,
    int? soundLeadMs,
    Duration? until,
  }) {
    if (grid == null || !settings.enabled || speed <= 0) {
      cancelPrime();
      return;
    }
    if (_primeSerial == serial && _primeGrid == grid) {
      if (_primeFired) return;
      final last = _primeAt;
      if (last != null && (at - last).abs() < const Duration(milliseconds: 3)) {
        return;
      }
    }
    _primeTimer?.cancel();
    final (beat, level, early) = _firstBeat(
      grid,
      settings,
      from,
      speed,
      soundLeadMs,
    );
    final delay = at - early - now;
    _primeIndex = beat.index;
    _primeSerial = serial;
    _primeAt = at;
    _startAts
      ..removeWhere((e) => e.$1 == serial)
      ..add((serial, at));
    _primeGrid = grid;
    _primeFired = false;
    final volume = settings.volume;
    _primeTimer = Timer(delay.isNegative ? Duration.zero : delay, () {
      _primeTimer = null;
      _primeFired = true;
      _primeFiredWall = _lastWall;
      // 记下念过了，后面不再念一次。分解练习换到下一步时起点就是上一步的 B，位置是连着的，
      // 不会当成跳转，要在这里接上。
      if (_lastFired == beat.index - 1) _lastFired = beat.index;
      _remember(
        grid,
        beat.index,
        serial: serial,
        said: now + (delay.isNegative ? Duration.zero : delay),
      );
      _firedSerial = serial;
      play(level, volume, beat.number);
    });

    // 提前量超过一拍时，"二"甚至"三"的出声时刻也在视频确认走起来之前（那时 onFrame 不排新拍子），
    // 和第一拍一起排好，不然会晚约"提前量 − 一拍"（OPT-08）。不越过 [until]（B 点，下一遍的"一"
    // 由跳回后的第一拍代替）。
    _followTimers.removeWhere((e) {
      final drop = e.$1 != _firedSerial;
      if (drop) e.$2.cancel();
      return drop;
    });
    for (var k = beat.index + 1; k <= beat.index + 4; k++) {
      final b = grid.beat(k);
      if (until != null && b.time >= until - const Duration(milliseconds: 1)) {
        break;
      }
      final lv = clickLevelFor(b.number, settings.accent, grid.beatsPerBar);
      final untilB = Duration(
        microseconds: ((b.time - from).inMicroseconds / speed).round(),
      );
      final e =
          Duration(milliseconds: soundLeadMs ?? settings.soundLeadMs) +
          (soundLead?.call(b.number, lv) ?? Duration.zero) -
          untilB;
      final soundAt = at - e;
      if (soundAt > at + _followFor) break;
      final d = soundAt - now;
      _followLast = k;
      _followTimers.add((
        serial,
        Timer(d.isNegative ? Duration.zero : d, () {
          final last = _lastFired;
          if (last == null || k > last) _lastFired = k;
          _remember(
            grid,
            k,
            serial: serial,
            said: now + (d.isNegative ? Duration.zero : d),
          );
          play(lv, volume, b.number);
        }),
      ));
    }
  }

  /// 每帧调用。[playing] 为 false（暂停、倒计时、休息）时不响。
  /// [soundLeadMs] 是当前发声方式的"声音提前量"（OPT-02 3.4），不传就用 [settings] 里的。
  /// [cutAt]：马上要从这里跳回去（OPT-03 3.3），这个位置及以后的拍子不念，由跳回后的第一拍代替。
  void onFrame({
    required BeatGrid? grid,
    required MetronomeSettings settings,
    required Duration position,
    required double speed,
    required bool playing,
    required Duration wall,
    Duration? notBefore,
    int? startSerial,
    int? soundLeadMs,
    Duration? cutAt,
    bool holding = false,
    Duration cutLead = Duration.zero,
  }) {
    // 起播、跳转后还没确认走起来（OPT-04 3.5）：不按位置排新的拍子，但已经排好、马上要响的那一声
    // 照常响。提前跳回时（OPT-07 3.1），B 点前最后那一拍可能就在发跳转命令之后才到时刻。
    // 提前安排好的这次开始（AB 跳回、起播）的计划时刻过去了：新的一遍开始，上一遍念过的拍子
    // 不再算"刚念过"。按计划时刻、不按第一拍响的时刻算：A 点不在拍子上时，第一拍在开始以后才响
    // （OPT-08 Y1）。
    if (_startAts.isNotEmpty) {
      final before = _startAts.length;
      _startAts.removeWhere((e) => wall >= e.$2);
      if (_startAts.length != before) _startsFired++;
    }
    if (holding && grid != null && settings.enabled && speed > 0) return;
    if (!playing || grid == null || !settings.enabled || speed <= 0) {
      reset();
      return;
    }
    if (_primeGrid != null && _primeGrid != grid) cancelPrime();
    final last = _lastPos;
    if (last != null) {
      final expected =
          last +
          Duration(
            microseconds: ((wall - _lastWall).inMicroseconds * speed).round(),
          );
      if ((position - expected).abs() > _jump) reset();
    }
    _lastPos = position;
    _lastWall = wall;

    // 提前安排的那一拍响过一会儿了、视频也播过去了：不用再记着。
    // 只看位置不够：AB 跳回时那一拍是 A 点的拍子，跳回之前视频还在 B 点附近。
    // 还要这次开始本身（视频从 A 点走起来的计划时刻）已经过去：提前量很大时，下一遍的"一"
    // 比下一遍开始早 500ms 以上就响了，这时这一遍的视频也早过了那一拍，只看位置会把下一遍的
    // 计划忘掉、重新排一次，念两次（OPT-08 Y2）。
    final p = _primeIndex;
    final pAt = _primeAt;
    if (p != null &&
        _primeFired &&
        wall - _primeFiredWall > const Duration(milliseconds: 500) &&
        (pAt == null || wall - pAt > const Duration(milliseconds: 300)) &&
        position - grid.beatTime(p) > const Duration(milliseconds: 300)) {
      cancelPrime();
    }

    final lead = Duration(
      microseconds: ((soundLeadMs ?? settings.soundLeadMs) * 1000 * speed)
          .round(),
    );
    final effective = position + lead;
    if (_lastFired == null) {
      // 按视频真实位置算（不加声音提前量）：还没播到的拍子都要念，否则提前量大于 0 时
      // 正好从拍子上开始会把这一拍当成过去了（测试评审 R1）。
      var init = grid.beatIndexAt(position - _catchUp * speed).ceil() - 1;
      // 刚走起来、位置按估计推算还在起点之前（BUG-09 2.2）：起点之前的拍子视频不会放到，不念。
      if (notBefore != null) {
        final f =
            grid
                .beatIndexAt(notBefore - const Duration(milliseconds: 1))
                .ceil() -
            1;
        if (f > init) init = f;
      }
      // 开始播放后的第一拍已经提前安排了，不再安排一次。
      // 跟着第一拍提前排好的几拍也算（OPT-08）。
      final pi = _followLast ?? _primeIndex;
      if (pi != null && pi > init && pi - init <= 4) init = pi;
      // 刚念过的拍子不再念（OPT-04 3.5）：推算位置被真实位置校正、差得多被当成跳转时，
      // 位置会往回退一点，不记着就会把刚念过的那一拍再念一次。
      // 有 [notBefore] 时是刚从起点走起来（BUG-09 2.2，比计划时刻早确认），上一遍念过的不算。
      final mine = startSerial != null && _recentOwner == startSerial;
      final ri = notBefore == null || mine ? _recentIndex : null;
      if (ri != null &&
          _recentGrid == grid &&
          ((notBefore != null && mine) ||
              (_recentStart == _startsFired &&
                  wall - _recentWall < _recentFor)) &&
          ri > init &&
          ri - init <= 2) {
        init = ri;
      }
      _lastFired = init;
    }

    // 跳回前已经安排好的 B 点及以后的拍子取消。
    if (cutAt != null) {
      _pending.removeWhere((i, t) {
        final drop =
            grid.beatTime(i) >= cutAt - const Duration(milliseconds: 1);
        if (drop) t.cancel();
        return drop;
      });
    }

    // 平时一次只排下一拍；马上要跳回时把 B 点前截掉段里的拍子都排好，提前量超过一拍、
    // 跳转命令发出后不再安排时也不丢拍（OPT-08 J1）。
    var next = _lastFired! + 1;
    while (true) {
      // 提前排好、正在等的那一拍（[prime]）也算排好了（BUG-09：分解练习换步时下一步起点就是
      // 这一步的 B，位置连着不算跳转；先确认走起来时，不能再排一个，"一"会同时响两声）。
      if (_pending.containsKey(next) ||
          (_primeTimer != null &&
              !_primeFired &&
              next == _primeIndex &&
              (startSerial == null || startSerial == _primeSerial))) {
        if (cutAt == null) return;
        next++;
        continue;
      }
      final beat = grid.beat(next);
      if (cutAt != null &&
          beat.time >= cutAt - const Duration(milliseconds: 1)) {
        return;
      }
      final number = beat.number;
      final level = clickLevelFor(number, settings.accent, grid.beatsPerBar);
      final gapVideo = grid.beatTime(next) - effective;
      final untilBeat = Duration(
        microseconds: (gapVideo.inMicroseconds / speed).round(),
      );
      // 拍子本身（视频播到它）的时刻，不含声音提前量和字的起点。
      final beatDue = Duration(
        microseconds: ((beat.time - position).inMicroseconds / speed).round(),
      );
      final delay =
          untilBeat - (soundLead?.call(number, level) ?? Duration.zero);
      // 拍子本身和该出声的时刻都错过太久（卡顿），不补响，直接跳到下一拍。提前量为负（字比
      // 拍子晚念）时出声时刻在拍子之后，只看拍子本身会把还没到时刻的字当成错过（OPT-08 J1）。
      if (beatDue < -_missLimit && delay < -_missLimit) {
        if (_pending.isEmpty) _lastFired = next;
        if (cutAt == null) return;
        next++;
        continue;
      }
      // 马上要跳回（[cutAt]）时，跳转命令比视频到 B 点早 [cutLead] 发出：B 点前这段里的拍子
      // 要在发命令之前就排好（OPT-07 3.1）。
      if (delay > _window + (cutAt != null ? cutLead : Duration.zero)) return;
      final volume = settings.volume;
      final idx = next;
      if (cutAt == null) _cancelPending();
      _pending[idx] = Timer(delay.isNegative ? Duration.zero : delay, () {
        _pending.remove(idx);
        final last = _lastFired;
        if (last == null || idx > last) _lastFired = idx;
        _remember(
          grid,
          idx,
          owner: startSerial,
          said: wall + (delay.isNegative ? Duration.zero : delay),
        );
        play(level, volume, number);
      });
      if (cutAt == null) return;
      next++;
    }
  }

  void _cancelPending() {
    for (final t in _pending.values) {
      t.cancel();
    }
    _pending.clear();
  }

  void dispose() {
    reset();
    cancelPrime();
  }
}
