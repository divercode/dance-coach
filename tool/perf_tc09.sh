#!/usr/bin/env bash
# OPT-06 TC-09 性能测试：播放时识别节拍的帧和用时，"只播放"和"播放 + 识别"交替跑 N 轮。
# 说明见 README"性能测试"一节。会覆盖安装 profile 包，只在模拟器或测试机上跑。
#
# 用法（在仓库根目录，Windows 用 Git Bash；flutter、adb 要在 PATH 里）：
#   tool/perf_tc09.sh <视频> [轮数，默认 5] [设备号，默认 ANDROID_SERIAL 或唯一的设备]
#   <视频>：电脑上的 mp4 文件，或设备上的路径（/sdcard/...）
# 结果：终端打印汇总表，并写到 build/perf/tc-09-<时间>.json 和 .md。
set -euo pipefail
export MSYS_NO_PATHCONV=1 # Git Bash 别把 /data/... 改成 Windows 路径

VIDEO=${1:?用法：tool/perf_tc09.sh <视频> [轮数] [设备号]}
RUNS=${2:-5}
DEV=${3:-${ANDROID_SERIAL:-}}
ADB="adb ${DEV:+-s $DEV}"
PKG=com.dancecoach.dance_coach
DEST=/data/user/0/$PKG/files/perf_video.mp4
REMOTE_TMP=/data/local/tmp/perf_video.mp4
APK=build/app/outputs/flutter-apk/app-profile.apk
TARGET=integration_test/perf_tc09_test.dart

echo "== 1/3 构建 profile 测试包（$RUNS 轮）"
flutter build apk --profile --target $TARGET \
  --dart-define=PERF_RUNS="$RUNS" --dart-define=PERF_VIDEO=$DEST
$ADB install -r $APK

echo "== 2/3 把视频放进 App 自己的目录（App 没有读存储卡的权限）"
case "$VIDEO" in
  /sdcard/* | /storage/*) $ADB shell cp "$VIDEO" $REMOTE_TMP ;;
  *) $ADB push "$VIDEO" $REMOTE_TMP ;;
esac
$ADB shell chmod 644 $REMOTE_TMP
$ADB shell run-as $PKG mkdir -p files
$ADB shell run-as $PKG cp $REMOTE_TMP files/perf_video.mp4
$ADB shell rm -f $REMOTE_TMP

echo "== 3/3 跑测试（每轮约 1 分钟）"
# --keep-app-running：不然跑完会卸载 App，下次又要重新放视频、重新识别。
flutter drive --profile ${DEV:+-d $DEV} --use-application-binary $APK --keep-app-running \
  --driver=test_driver/integration_test.dart --target=$TARGET
