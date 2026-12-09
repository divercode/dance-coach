// FEAT-02：把 espeak-ng 生成的报数声音处理成 App 用的素材。
//
// 用法（在仓库根目录）：dart run tool/voice/process.dart <原始 wav 目录>
// 原始文件见 tool/voice/generate.sh。输出到 assets/voice/。
//
// 处理：去掉开头静音（让字的起音就是文件开头，拍子对得准）、去掉结尾静音、
// 超过上限的截断并淡出、峰值归一化。输出 22050Hz 单声道 16 位 wav。
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

const names = ['n1', 'n2', 'n3', 'n4', 'n5', 'n6', 'n7', 'n8', 'a1', 'a5'];

/// 每个字最长多少毫秒（需求 3.5：目标不超过 250ms，这里留一点余量给尾音）。
const maxMs = 260;

/// 起音前保留多少毫秒（太硬会有爆音）。
const preMs = 3;

/// 结尾淡出毫秒数。
const fadeMs = 25;

/// 低于峰值的这个比例算静音。
const silence = 0.04;

void main(List<String> args) {
  if (args.length != 1) {
    stderr.writeln('用法：dart run tool/voice/process.dart <原始 wav 目录>');
    exit(64);
  }
  final out = Directory('assets/voice')..createSync(recursive: true);
  var total = 0;
  for (final name in names) {
    final (rate, pcm) = readWav(File('${args[0]}/$name.wav').readAsBytesSync());
    final clip = process(pcm, rate);
    final bytes = writeWav(clip, rate);
    File('${out.path}/$name.wav').writeAsBytesSync(bytes);
    total += bytes.length;
    stdout.writeln('$name: ${(clip.length * 1000 / rate).round()} ms, ${bytes.length} 字节');
  }
  stdout.writeln('合计 ${(total / 1024).toStringAsFixed(1)} KB');
}

Float64List process(Float64List pcm, int rate) {
  var peak = 0.0;
  for (final v in pcm) {
    peak = math.max(peak, v.abs());
  }
  if (peak == 0) throw StateError('全是静音');
  final th = peak * silence;
  var start = pcm.indexWhere((v) => v.abs() > th);
  var end = pcm.lastIndexWhere((v) => v.abs() > th) + 1;
  start = math.max(0, start - rate * preMs ~/ 1000);
  end = math.min(end, start + rate * maxMs ~/ 1000);
  final clip = Float64List.fromList(pcm.sublist(start, end));
  final fade = rate * fadeMs ~/ 1000;
  final pre = rate * preMs ~/ 1000;
  for (var i = 0; i < clip.length; i++) {
    var g = 0.95 / peak;
    if (i < pre) g *= i / pre;
    final left = clip.length - 1 - i;
    if (left < fade) g *= left / fade;
    clip[i] *= g;
  }
  return clip;
}

(int, Float64List) readWav(Uint8List bytes) {
  final d = ByteData.sublistView(bytes);
  var p = 12;
  int? rate;
  while (p + 8 <= bytes.length) {
    final id = String.fromCharCodes(bytes.sublist(p, p + 4));
    final size = d.getUint32(p + 4, Endian.little);
    if (id == 'fmt ') {
      final channels = d.getUint16(p + 10, Endian.little);
      final bits = d.getUint16(p + 22, Endian.little);
      if (channels != 1 || bits != 16) throw StateError('只支持单声道 16 位');
      rate = d.getUint32(p + 12, Endian.little);
    } else if (id == 'data') {
      // espeak 写到文件时 data 长度可能是 0 或不准，按文件实际长度算。
      final n = (bytes.length - p - 8) ~/ 2;
      final pcm = Float64List(n);
      for (var i = 0; i < n; i++) {
        pcm[i] = d.getInt16(p + 8 + i * 2, Endian.little) / 32768;
      }
      return (rate!, pcm);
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
    data.setInt16(44 + i * 2, (pcm[i].clamp(-1.0, 1.0) * 32767).round(), Endian.little);
  }
  return data.buffer.asUint8List();
}
