节拍器报数声音（FEAT-02）

n1.wav ～ n8.wav：普通话"一"～"八"
a1.wav、a5.wav：  "一""五"的重音版（音调更高、更响）

来源：用开源语音合成引擎 eSpeak NG 1.52.0（https://github.com/espeak-ng/espeak-ng，
普通话声音 cmn）合成，再去掉首尾静音、归一化。生成脚本：tool/voice/generate.sh、
tool/voice/process.dart。

授权：eSpeak NG 程序本身是 GPL-3.0-or-later，本 App 没有包含或链接它，只打包了它合成出来的
音频。按 GPL 的规定，程序的输出不受 GPL 约束（GPL FAQ "Is there some way that I can GPL the
output people get from use of my program?"），这些音频可以随 App 分发、商用。
