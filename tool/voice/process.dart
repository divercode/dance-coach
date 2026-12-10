// FEAT-02 / OPT-02：把报数的原始录音（或合成声）处理成 App 用的素材。
//
// 用法（在仓库根目录）：dart run tool/voice/process.dart <原始 wav 目录>
// 原始目录里要有 n1.wav～n8.wav（"一"～"八"）、a1.wav、a5.wav（"一""五"重音版）。
// 合成声用 tool/voice/generate.sh 生成；真人录音按 assets/voice/README.txt 的规范录。
// 输出到 assets/voice/：10 个 wav 和 onsets.json。
//
// 支持的输入：PCM 16 位或 24 位、32 位浮点，单声道或立体声（混成单声道），任意采样率。
//
// 处理：
// 1. 转成 22050Hz 单声道；
// 2. 去掉开头静音（保留 3ms 渐入）、结尾静音，超过上限的截断，结尾淡出；
// 3. 按响度统一（OPT-02 3.2、OPT-03 3.4）：普通版整段 RMS 统一到 [normalDb]，
//    重音版再响 [accentDb]；放大后超过峰值上限的地方用前瞻限幅压下去，不削波。
//    限幅会让 RMS 变小，所以反复调放大倍数，直到限幅后的 RMS 达标；
// 4. 测"听感起点"（OPT-02 3.1）：每 5ms 一段算 RMS，第一次达到最响那段一半的时刻。
//    App 发声时把每个字提前这么多，让听感起点落在拍子上。写到 onsets.json。
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

const normals = ['n1', 'n2', 'n3', 'n4', 'n5', 'n6', 'n7', 'n8'];
const accents = ['a1', 'a5'];

/// 输出采样率（App 载入时再转成 44.1kHz）。
const outRate = 22050;

/// 每个字最长多少毫秒（FEAT-02 3.5：目标不超过 250ms）。
const maxMs = 250;

/// 起音前保留多少毫秒（太硬会有爆音）。
const preMs = 3;

/// 结尾淡出毫秒数。
const fadeMs = 25;

/// 低于峰值的这个比例算静音（−28dB）。
const silence = 0.04;

/// 重音版比普通版响多少 dB（OPT-02 要求 3～4dB）。取 3.2：合成的"五"限幅后最多约 −8dB，
/// 普通版 −11.8dB 再加 3.5dB 就够不着了。
const accentDb = 3.2;

/// 普通版的目标响度（整段 RMS，dBFS）。OPT-03 3.4 要求不低于 −12dB，留 0.2dB 余量。
const normalDb = -11.8;

/// 峰值上限（−0.2dB），留一点余量。
const peakLimit = 0.977;

/// 限幅器前瞻、平滑的半宽（毫秒）：增益提前这么多开始降，过后这么多恢复。
const limiterMs = 5;

/// 听感起点：每段多长、达到最响那段的多少算"响起来"。
const onsetWindowMs = 5;
const onsetRatio = 0.5;

void main(List<String> args) {
  if (args.length != 1) {
    stderr.writeln('用法：dart run tool/voice/process.dart <原始 wav 目录>');
    exit(64);
  }
  final clips = <String, Float64List>{};
  for (final name in [...normals, ...accents]) {
    final (rate, pcm) = readWav(File('${args[0]}/$name.wav').readAsBytesSync());
    clips[name] = trim(resample(pcm, rate, outRate), outRate);
  }

  final target = math.pow(10, normalDb / 20).toDouble(); // 普通版的目标 RMS
  final accentGain = math.pow(10, accentDb / 20).toDouble();

  final out = Directory('assets/voice')..createSync(recursive: true);
  final onsets = <String, int>{};
  var total = 0;
  stdout.writeln('文件  时长   响度(RMS)  峰值    不限幅时的峰值  听感起点');
  for (final name in [...normals, ...accents]) {
    final want = accents.contains(name) ? target * accentGain : target;
    final raw = clips[name]!;
    final unlimitedPeak = peak(raw) * want / rms(raw);
    final c = clips[name] = louden(raw, want, outRate);
    final bytes = writeWav(c, outRate);
    File('${out.path}/$name.wav').writeAsBytesSync(bytes);
    total += bytes.length;
    final onset = onsetMs(c, outRate);
    onsets[name] = onset;
    stdout.writeln(
      '$name  ${(c.length * 1000 / outRate).round().toString().padLeft(3)}ms  '
      '${db(rms(c)).toStringAsFixed(1).padLeft(6)}dB  '
      '${db(peak(c)).toStringAsFixed(1).padLeft(5)}dB  '
      '${db(unlimitedPeak).toStringAsFixed(1).padLeft(6)}dB       ${onset}ms',
    );
  }
  File('${out.path}/onsets.json').writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert({'说明': '每个字的听感起点（毫秒）：每 ${onsetWindowMs}ms 一段算 RMS，第一次达到最响那段 '
        '${(onsetRatio * 100).round()}% 的时刻。App 发声时提前这么多。由 tool/voice/process.dart 生成', 'onsetMs': onsets})}\n',
  );
  stdout.writeln('合计 ${(total / 1024).toStringAsFixed(1)} KB');
}

/// 把 [c] 放大到整段 RMS 等于 [want]，超过 [peakLimit] 的地方用前瞻限幅压下去。
///
/// 限幅会让 RMS 变小，所以二分查找放大倍数，直到限幅后的 RMS 达到 [want]。
Float64List louden(Float64List c, double want, int rate) {
  var lo = want / rms(c); // 不限幅时正好达标的倍数，限幅后只会更轻
  var hi = lo * 8;
  if (rms(limit(c, hi, rate)) < want) throw StateError('限幅到 18dB 也达不到目标响度');
  for (var k = 0; k < 30; k++) {
    final mid = (lo + hi) / 2;
    if (rms(limit(c, mid, rate)) < want) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return limit(c, hi, rate);
}

/// 放大 [gain] 倍，再用前瞻限幅保证峰值不超过 [peakLimit]。
///
/// 每个样本需要的增益 need = min(1, 上限 / |x|)；先在 ±[limiterMs] 内取最小值，
/// 再在同样宽的窗口里取平均。平均窗口里每个值都 ≤ 窗口中心的 need，
/// 所以结果不会超过上限；增益又是平滑变化的，不会有咔哒声。
Float64List limit(Float64List c, double gain, int rate) {
  final n = c.length;
  final h = rate * limiterMs ~/ 1000;
  final need = Float64List(n);
  for (var i = 0; i < n; i++) {
    final a = c[i].abs() * gain;
    need[i] = a > peakLimit ? peakLimit / a : 1.0;
  }
  final low = Float64List(n);
  for (var i = 0; i < n; i++) {
    var m = 1.0;
    for (var j = math.max(0, i - h); j <= math.min(n - 1, i + h); j++) {
      if (need[j] < m) m = need[j];
    }
    low[i] = m;
  }
  final out = Float64List(n);
  for (var i = 0; i < n; i++) {
    var s = 0.0;
    for (var j = i - h; j <= i + h; j++) {
      s += j >= 0 && j < n ? low[j] : 1.0;
    }
    out[i] = (c[i] * gain * s / (2 * h + 1)).clamp(-peakLimit, peakLimit);
  }
  return out;
}

double peak(Float64List c) => c.fold(0.0, (m, v) => math.max(m, v.abs()));

double rms(Float64List c) {
  var s = 0.0;
  for (final v in c) {
    s += v * v;
  }
  return math.sqrt(s / c.length);
}

double db(double v) => 20 * math.log(v) / math.ln10;

/// 听感起点：每 [onsetWindowMs] 一段算 RMS，第一次达到最响那段 [onsetRatio] 的那一段的开始时刻。
int onsetMs(Float64List c, int rate) {
  final w = rate * onsetWindowMs ~/ 1000;
  final levels = <double>[
    for (var s = 0; s + w <= c.length; s += w)
      rms(Float64List.sublistView(c, s, s + w)),
  ];
  final top = levels.reduce(math.max);
  final i = levels.indexWhere((l) => l >= top * onsetRatio);
  return i * onsetWindowMs;
}

/// 去掉首尾静音，超长截断，开头渐入、结尾淡出。
Float64List trim(Float64List pcm, int rate) {
  final p = peak(pcm);
  if (p == 0) throw StateError('全是静音');
  final th = p * silence;
  var start = pcm.indexWhere((v) => v.abs() > th);
  var end = pcm.lastIndexWhere((v) => v.abs() > th) + 1;
  start = math.max(0, start - rate * preMs ~/ 1000);
  end = math.min(end, start + rate * maxMs ~/ 1000);
  final clip = Float64List.fromList(pcm.sublist(start, end));
  final fade = rate * fadeMs ~/ 1000;
  final pre = rate * preMs ~/ 1000;
  for (var i = 0; i < clip.length; i++) {
    var g = 1.0;
    if (i < pre) g *= i / pre;
    final left = clip.length - 1 - i;
    if (left < fade) g *= left / fade;
    clip[i] *= g;
  }
  return clip;
}

/// 线性插值换采样率。降采样前先做简单的平均滤波，减少混叠。
Float64List resample(Float64List pcm, int from, int to) {
  if (from == to) return pcm;
  var src = pcm;
  if (to < from) {
    final k = (from / to).ceil();
    src = Float64List(pcm.length);
    for (var i = 0; i < pcm.length; i++) {
      var s = 0.0;
      var n = 0;
      for (var j = i - k ~/ 2; j <= i + k ~/ 2; j++) {
        if (j >= 0 && j < pcm.length) {
          s += pcm[j];
          n++;
        }
      }
      src[i] = s / n;
    }
  }
  final m = (src.length * to / from).floor();
  final out = Float64List(m);
  for (var j = 0; j < m; j++) {
    final x = j * from / to;
    final i = x.floor();
    final f = x - i;
    final a = src[i];
    final b = i + 1 < src.length ? src[i + 1] : a;
    out[j] = a + (b - a) * f;
  }
  return out;
}

(int, Float64List) readWav(Uint8List bytes) {
  final d = ByteData.sublistView(bytes);
  if (String.fromCharCodes(bytes.sublist(0, 4)) != 'RIFF') {
    throw StateError('不是 wav 文件');
  }
  var p = 12;
  int? rate, channels, bits, format;
  while (p + 8 <= bytes.length) {
    final id = String.fromCharCodes(bytes.sublist(p, p + 4));
    final size = d.getUint32(p + 4, Endian.little);
    if (id == 'fmt ') {
      format = d.getUint16(p + 8, Endian.little);
      channels = d.getUint16(p + 10, Endian.little);
      rate = d.getUint32(p + 12, Endian.little);
      bits = d.getUint16(p + 22, Endian.little);
      if (format == 0xFFFE && size >= 26) {
        format = d.getUint16(
          p + 32,
          Endian.little,
        ); // WAVE_FORMAT_EXTENSIBLE 的子格式
      }
    } else if (id == 'data') {
      if (rate == null) throw StateError('fmt 段在 data 段后面');
      final bps = bits! ~/ 8;
      final frame = bps * channels!;
      // espeak 写到文件时 data 长度可能是 0 或不准，按文件实际长度算。
      final avail = bytes.length - p - 8;
      final len = (size == 0 || size > avail) ? avail : size;
      final n = len ~/ frame;
      final pcm = Float64List(n);
      for (var i = 0; i < n; i++) {
        var s = 0.0;
        for (var ch = 0; ch < channels; ch++) {
          final o = p + 8 + i * frame + ch * bps;
          s += switch ((format, bits)) {
            (1, 16) => d.getInt16(o, Endian.little) / 32768,
            (1, 24) =>
              ((d.getUint8(o) |
                      d.getUint8(o + 1) << 8 |
                      d.getInt8(o + 2) << 16)) /
                  8388608,
            (1, 32) => d.getInt32(o, Endian.little) / 2147483648,
            (3, 32) => d.getFloat32(o, Endian.little),
            _ => throw StateError('不支持的格式：format=$format bits=$bits'),
          };
        }
        pcm[i] = s / channels;
      }
      return (rate, pcm);
    }
    p += 8 + size + (size & 1);
  }
  throw StateError('没有 data 段');
}

Uint8List writeWav(Float64List pcm, int rate) {
  final data = ByteData(44 + pcm.length * 2);
  void ascii(int o, String s) {
    for (var i = 0; i < s.length; i++) {
      data.setUint8(o + i, s.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  data.setUint32(4, 36 + pcm.length * 2, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, rate, Endian.little);
  data.setUint32(28, rate * 2, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  data.setUint32(40, pcm.length * 2, Endian.little);
  for (var i = 0; i < pcm.length; i++) {
    data.setInt16(
      44 + i * 2,
      (pcm[i].clamp(-1.0, 1.0) * 32767).round(),
      Endian.little,
    );
  }
  return data.buffer.asUint8List();
}
