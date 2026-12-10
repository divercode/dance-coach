#!/usr/bin/env bash
# FEAT-02：用 espeak-ng 生成"一"到"八"的报数声音（原始文件），再处理成 assets/voice/。
#
# 需要 espeak-ng 1.52（https://github.com/espeak-ng/espeak-ng/releases）。
# Windows 上解开 msi 后要设 ESPEAK_DATA_PATH 指向含 espeak-ng-data 的目录，否则会崩溃。
# 用法（在仓库根目录）：ESPEAK=/path/to/espeak-ng tool/voice/generate.sh
#
# 参数：-v cmn 普通话；-s 语速（字/分钟，越大越短）；-p 音高；-a 响度。
# n1～n8 是普通拍；a1、a5 是重音版（音调更高、更响）。
set -euo pipefail
ESPEAK="${ESPEAK:-espeak-ng}"
RAW="$(mktemp -d)"
words=(一 二 三 四 五 六 七 八)
for i in "${!words[@]}"; do
  printf '%s' "${words[$i]}" > "$RAW/t$((i + 1)).txt"
  "$ESPEAK" -v cmn -s 230 -p 50 -a 160 -b 1 -f "$RAW/t$((i + 1)).txt" -w "$RAW/n$((i + 1)).wav"
done
"$ESPEAK" -v cmn -s 230 -p 80 -a 200 -b 1 -f "$RAW/t1.txt" -w "$RAW/a1.wav"
"$ESPEAK" -v cmn -s 230 -p 70 -a 190 -b 1 -f "$RAW/t5.txt" -w "$RAW/a5.wav"
dart run tool/voice/process.dart "$RAW"
rm -rf "$RAW"
