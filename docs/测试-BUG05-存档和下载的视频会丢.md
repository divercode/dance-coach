# BUG-05 测试：段落、节拍和下载好的视频会丢

| 项 | 内容 |
|---|---|
| 需求 | [需求-BUG05-存档和下载的视频会丢.md](需求-BUG05-存档和下载的视频会丢.md) |
| 状态 | 1.1～1.4、1.9 的单元测试和界面测试已写、全部通过；TC-01、TC-03（相册部分）、TC-04 在模拟器（Android 15）上测过，见 3.1、3.2，其余待真机 |

## 1. 单元测试和界面测试（假相册、假播放器、假网络、假原生通道）

| 编号 | 内容 | 对应 |
|---|---|---|
| UT-01 | 旧视频有 3 个段落，弹着"保存段落"时换了视频再点保存：旧视频 4 个，新视频 0 个 | AC-2 |
| UT-02 | 段落数据：3 条里第 2 条坏了 → 读出 2 条；再存 1 条 → 3 条；原始数据有备份 | AC-3 |
| UT-03 | 选相册后插件 3 秒才返回：0.5 秒内看到"正在导入"，"换一个视频"不能再点；取消后恢复 | 2.2 |
| UT-04 | 已有视频 Y，重新下载时合并失败：Y 还在、大小不变；没有 `.part`；页面有失败原因，没有异常 | AC-4 |
| UT-05 | 已有视频 Y，重新下载成功：只有一份，是新的 | 2.3 |
| UT-06 | 列文件时文件刚好被删：跳过这一条，页面不变灰 | 2.3 |
| UT-07 | 点段落垃圾桶 → 撤销：名字、A/B、设置都一样；不撤销：几秒后真正删掉；面板直接关掉也会真正删掉 | AC-5 |
| UT-08 | （改到 [FEAT-09](测试-FEAT09-我的视频.md) UT-12） | — |
| UT-09 | P2 取地址报错：没有可点的"下载 P2"，有"重试"；重试成功后下载用的是 P2 的编号；切回 P1 能正常下载 | AC-6 |
| UT-10 | 文件名：80 个汉字标题加长分 P 名 ≤ 255 字节（含 `.part`）；80 个字符标题的 12 个分 P 得到 12 个不同的名字；普通标题和现在一样 | AC-7 |
| UT-11 | 启动清理：放好 `.part`（`bilibili`、`imported` 里各一个）、`.m4s`、`compare_*.mp4`、相册选择器的残留目录 → 都没了，正常视频一个不少 | AC-8 |
| UT-12 | （改到 [FEAT-09](测试-FEAT09-我的视频.md) UT-19） | — |
| UT-13 | 下载页开着时又收到一个分享：换成新链接；正在下载时先问 | 2.1 |
| UT-14 | 下载时按返回，"离开会取消下载"还没点就下载完成：框关掉，页面带着文件返回（1.9） | AC-9 |

## 2. 功能测试（真机，Android 10 和 15，最好小米、华为、OPPO、vivo 各一台）

| 编号 | 场景 | 步骤 | 预期 | 对应 |
|---|---|---|---|---|
| TC-01 | 分享不多开 | App 开着，在 B 站用系统分享面板连续分享 3 次 | 最近任务里只有一张卡片；`dumpsys activity` 里只有一个 MainActivity；每次都解析新链接 | AC-1 |
| TC-02 | 存档还在 | 分享进来下载后跟拍、设 A/B、存段落，切走再切回来 | 都在 | AC-1 |
| TC-03 | 中途切走 | 选相册、申请权限时按 Home，再点图标回来 | 流程没断 | 2.1 |
| TC-04 | 冷启动分享 | App 没开时分享进来；再从最近任务划掉重开 | 第一次解析新链接；重开后不再解析旧链接 | 2.1 |
| TC-05 | 空间不足 | 手机快满时重新下载一个已有的视频 | 有中文提示，原来的视频还在 | AC-4 |

## 3. 结果（2026-12-28，分支 `fix/bug05-data-loss`）

| 用例 | 结果 | 文件 |
|---|---|---|
| UT-01 | 通过（改前旧视频只剩 1 个） | `test/bug05_screen_test.dart` |
| UT-02 | 通过（改前读出 0 个） | `test/bug05_data_loss_test.dart` |
| UT-03 | 通过（改前看不到"正在导入"） | `test/bug05_screen_test.dart` |
| UT-04、UT-05 | **没有单元测试**：删文件、改名都在原生合并里（`MainActivity.kt` 的 `mux`），只做了代码检查和编译 | — |
| UT-06 | 通过 | `test/bug05_download_page_test.dart` |
| UT-13 | 通过：没在下载时换成新链接；正在下载时先问，换就取消下载，停下后解析新链接 | `test/bug05_download_page_test.dart` |
| UT-14 | 通过（改前确认框一直关不掉） | `test/bug05_download_page_test.dart` |
| UT-07～UT-12 | 1.5～1.8 这次不做 | — |

全部 1805 个测试通过，`flutter analyze` 无问题，`flutter build apk --debug` 通过。

### 3.1 模拟器：系统分享面板（Android 15，`dance_pixel8`）

步骤：从桌面图标打开 App；用 `am start -a android.intent.action.SEND -t text/plain --es android.intent.extra.TEXT '<B 站链接>'` 调出系统的分享面板（"Share"），在面板里点"舞蹈跟练"→"Just once"；连续分享 3 次，每次的链接不同。

- 每次都到下载页，输入框换成了这一次的链接；
- `dumpsys activity activities` 里始终只有一个 `MainActivity`，在同一个任务里：

```
* Task{aa4f63c #199 type=standard I=com.dancecoach.dance_coach/.MainActivity U=0 visible=true visibleRequested=true mode=fullscreen translucent=false sz=1}
* Hist  #0: ActivityRecord{6f1e02f u0 com.dancecoach.dance_coach/.MainActivity t199}
Intent { flg=0x10000000 cmp=com.dancecoach.dance_coach/.MainActivity }
```

- `dumpsys activity recents` 里本 App 只有一个活着的任务（另有一条 `type=undefined` 的旧记录 #197，是这次测试前留下的，没有 Activity）；
- TC-04 的后半：按 Home、`am kill` 杀掉进程、从最近任务点回来：新进程，停在播放页，没有再打开下载页、没有再解析上次分享的链接。

没测：厂商改过的分享面板（小米、华为、OPPO、vivo）、Android 10；TC-02、TC-05 要真机。

### 3.2 产品经理补测（2026-12-28，Android 15 模拟器，`dd5ac28` 的调试包）

断开网络，用系统分享面板同样的启动标志（`0x18080000`，新任务、可以多开）直接分享：

| 场景 | 结果 |
|---|---|
| App 没开时分享 | 到下载页，输入框是这次的链接 |
| App 开着时再分享 | 换成新链接，还是一个 `MainActivity` |
| 回桌面，系统把 App 进程清掉（`am kill`），再分享 | 新进程，到下载页，输入框是新链接，还是一个 `MainActivity` |
| 再清掉进程，点图标打开 | 停在首页，没有再解析旧链接 |
| TC-03：选相册时按 Home，再点图标 | 不会卡住，也没有一直显示“正在导入…”；但相册被关掉了，要重新点一次“从相册选择视频”。这是改成 `singleTask` 的代价，可以接受。从最近任务切回来时相册还在。申请权限时按 Home 没测 |
