// BUG-06：播放页的提示条、全屏底栏、控件自动隐藏、在 B 之后设 A、渐进加速说明（UT-12～UT-16）。
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/beat_widgets.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:dance_coach/skin/skin.dart';
import 'package:dance_coach/store.dart';
import 'package:dance_coach/ui/notice_bar.dart';
import 'package:dance_coach/ui/settings_sheet.dart';
import 'package:dance_coach/ui/timeline_bar.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/player_harness.dart';

Duration ms(int v) => Duration(milliseconds: v);
Duration s(int v) => Duration(seconds: v);

const noCountdown = PracticeConfig(countdownType: CountdownType.off);

/// 每种输出方式都提示过校准了，免得和要测的提示混在一起。
const metronomeOff = MetronomeSettings(promptedOutputs: {'speaker'});

/// 自动识别的网格、可信度中，还没提示过核对：打开节拍器时会出一条最长的、带"去设置"的提示。
const toReview = PracticeState(
  config: noCountdown,
  beatGrid: BeatGrid(bpm: 120),
  beatDetected: 'medium',
  beatAuto: 'medium',
);

void main() {
  group('UT-12 提示条', () {
    testWidgets('提示显示时点播放键正中间，引擎有反应；4 秒后自己消失', (tester) async {
      final p = await pumpPlayer(
        tester,
        state: const PracticeState(config: noCountdown, beatDetected: 'silent'),
      );
      await p.tapTooltip('保存当前段落');
      expect(find.text('先设置 A 点或 B 点'), findsOneWidget);
      await p.advance(ms(500));

      await p.tapTooltip('播放');
      expect(p.engine.phase, PracticePhase.playing);
      await p.tapTooltip('暂停');
      expect(p.engine.phase, PracticePhase.paused);

      await p.advance(ms(3300));
      expect(find.text('先设置 A 点或 B 点'), findsOneWidget);
      await p.advance(ms(400));
      expect(find.text('先设置 A 点或 B 点'), findsNothing);
    });

    testWidgets('没有按钮的提示点上去等于点下面的画面', (tester) async {
      final p = await pumpPlayer(
        tester,
        state: const PracticeState(config: noCountdown, beatDetected: 'silent'),
      );
      await p.tapTooltip('保存当前段落');
      await tester.tapAt(tester.getCenter(find.text('先设置 A 点或 B 点')));
      await tester.pump();
      expect(p.engine.phase, PracticePhase.playing);
    });

    testWidgets('带按钮的 8 秒后消失；只有按钮能点，文字上点的是画面', (tester) async {
      final p = await pumpPlayer(
        tester,
        state: toReview,
        metronome: metronomeOff,
      );
      await p.tapTooltip('打开节拍器');
      final notice = find.textContaining('节拍是自动识别的');
      expect(notice, findsOneWidget);
      expect(find.text('去设置'), findsOneWidget);

      await tester.tapAt(tester.getCenter(notice));
      await tester.pump();
      expect(p.engine.phase, PracticePhase.playing);

      await p.advance(ms(7800));
      expect(notice, findsOneWidget);
      await p.advance(ms(400));
      expect(notice, findsNothing);
    });

    testWidgets('点提示上的按钮：马上消失，做该做的事', (tester) async {
      final p = await pumpPlayer(
        tester,
        state: toReview,
        metronome: metronomeOff,
      );
      await p.tapTooltip('打开节拍器');
      await p.tapText('去设置');
      expect(find.textContaining('节拍是自动识别的'), findsNothing);
      await tester.pump(ms(500));
      expect(find.byType(SettingsSheet), findsOneWidget);
    });

    testWidgets('连着两条只剩后一条，时间从后一条算起', (tester) async {
      final p = await pumpPlayer(
        tester,
        state: toReview.copyWithReviewed(),
        metronome: metronomeOff,
      );
      await p.tapTooltip('保存当前段落');
      await p.advance(s(3));
      await p.tapTooltip('打开节拍器');
      expect(find.text('先设置 A 点或 B 点'), findsNothing);
      expect(find.text('节拍器已开'), findsOneWidget);
      await p.advance(ms(3800));
      expect(find.text('节拍器已开'), findsOneWidget);
      await p.advance(ms(400));
      expect(find.text('节拍器已开'), findsNothing);
    });

    testWidgets('第一次开节拍器的校准提示也走提示条，8 秒后消失', (tester) async {
      final p = await pumpPlayer(
        tester,
        state: toReview.copyWithReviewed(),
        metronome: const MetronomeSettings(),
      );
      await p.tapTooltip('打开节拍器');
      await tester.pump();
      // 只提示一次，不能马上被"节拍器已开"换掉。
      final notice = find.textContaining('自动校准一次，报数会更准');
      expect(notice, findsOneWidget);
      expect(find.text('校准'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      await p.advance(ms(7800));
      expect(notice, findsOneWidget);
      await p.advance(ms(400));
      expect(notice, findsNothing);
    });

    testWidgets('别的东西能知道提示条占到多高', (tester) async {
      // FEAT-06 的大字板照着 extent 往下让
      final notice = NoticeController();
      addTearDown(notice.dispose);
      await tester.pumpWidget(
        SkinScope(
          controller: SkinController(),
          child: MaterialApp(
            home: Stack(
              fit: StackFit.expand,
              children: [NoticeBar(controller: notice, top: 72)],
            ),
          ),
        ),
      );
      expect(notice.extent.value, 0);
      notice.show('一条提示');
      await tester.pump();
      final one = _noticeRect(tester)!;
      expect(one.top, 72);
      expect(notice.extent.value, one.bottom);

      notice.show('很长的提示，' * 20);
      await tester.pump();
      expect(notice.extent.value, _noticeRect(tester)!.bottom);
      expect(notice.extent.value, greaterThan(one.bottom));

      await tester.pump(NoticeController.shortTime);
      expect(notice.current, isNull);
      expect(notice.extent.value, 0);
    });

    testWidgets('读屏软件能读到', (tester) async {
      final handle = tester.ensureSemantics();
      final p = await pumpPlayer(tester);
      await p.tapTooltip('保存当前段落');
      expect(
        tester.getSemantics(find.text('先设置 A 点或 B 点')),
        isSemantics(label: '先设置 A 点或 B 点', isLiveRegion: true),
      );
      handle.dispose();
    });

    // 画面在左、控制区在右的横屏，和竖屏一样都不能盖住按钮和拍号。
    for (final size in [
      PhoneSize.small,
      PhoneSize.narrow,
      PhoneSize.normal,
      PhoneSize.small.flipped,
      PhoneSize.normal.flipped,
    ]) {
      for (final scale in [1.0, 1.3]) {
        testWidgets('最长的提示不挡别的东西：${_name(size, scale)}', (tester) async {
          final p = await pumpPlayer(
            tester,
            size: size,
            textScale: scale,
            state: toReview,
            metronome: metronomeOff,
          );
          await p.tapTooltip('打开节拍器');
          final card = _noticeRect(tester);
          expect(card, isNotNull);
          for (final tip in [
            // 默认的"练习.mp4"会自动镜像
            '换一个视频', '从 B 站下载', '取消镜像', '恢复原始大小', //
            '关闭节拍器', '录制对比', '全屏', '播放', '练习设置',
          ]) {
            _expectApart(tester, card!, find.byTooltip(tip), tip);
          }
          _expectApart(tester, card!, find.byType(BeatBadge), '拍号');
          _expectApart(tester, card, find.byType(TimelineBar), '进度条');
          expect(
            (Offset.zero & size).contains(card.bottomRight),
            isTrue,
            reason: '提示条出了屏幕：$card',
          );
        });

        testWidgets('全屏时不挡顶栏、底栏、拍号：${_name(size, scale)}', (tester) async {
          final p = await pumpPlayer(
            tester,
            size: size,
            textScale: scale,
            state: toReview,
            metronome: metronomeOff,
          );
          await p.enterFullscreen();
          await p.tapTooltip('打开节拍器');
          await p.advance(ms(300));
          final card = _noticeRect(tester)!;
          for (final tip in ['退出全屏', '关闭节拍器', '取消镜像', ..._bottomTips]) {
            _expectApart(tester, card, find.byTooltip(tip), tip);
          }
          _expectApart(tester, card, find.byType(TimelineBar), '进度条');
          // 全屏的拍号在大字板里（FEAT-06 2.1）。
          expect(card.overlaps(p.boardRect!), isFalse, reason: '提示条盖住了拍号');

          // 控件藏起来以后，提示条、大字板都往上挪，还是不能盖住它。
          await p.tapTooltip('播放');
          await p.advance(ms(3700));
          expect(p.chromeVisible, isFalse);
          expect(
            _noticeRect(tester)!.overlaps(p.boardRect!),
            isFalse,
            reason: '控件藏起来后提示条盖住了拍号',
          );
        });
      }
    }

    testWidgets('空状态页也能看到提示', (tester) async {
      final p = await pumpPlayer(tester, withVideo: false);
      // 测试里没有相册插件，点了就会报错
      await p.tapText('从相册选择视频');
      await p.settle();
      expect(find.textContaining('无法打开相册'), findsOneWidget);
      await p.advance(ms(4100));
      expect(find.textContaining('无法打开相册'), findsNothing);
    });
  });

  group('UT-13 全屏底栏', () {
    for (final size in [
      PhoneSize.small,
      PhoneSize.narrow,
      PhoneSize.normal,
      PhoneSize.small.flipped,
      PhoneSize.narrow.flipped,
      PhoneSize.normal.flipped,
    ]) {
      for (final scale in [1.0, 1.3]) {
        for (final ab in [false, true]) {
          testWidgets('不溢出，每个按钮至少 44dp：${_name(size, scale)}'
              '${ab ? '，设了 A、B' : ''}', (tester) async {
            final p = await pumpPlayer(
              tester,
              size: size,
              textScale: scale,
              // 分钟是两位数时时间最长
              duration: const Duration(minutes: 12, seconds: 34),
              state: PracticeState(
                a: ab ? const Duration(minutes: 10, seconds: 58) : null,
                b: ab ? const Duration(minutes: 11, seconds: 30) : null,
                config: noCountdown,
                beatDetected: 'silent',
              ),
            );
            // 溢出会被测试框架当成错误报出来
            await p.enterFullscreen();
            expect(tester.takeException(), isNull);

            for (final f in [
              for (final tip in _bottomTips) find.byTooltip(tip),
              find.widgetWithText(TextButton, ab ? 'A 10:58.0' : '设 A'),
              find.widgetWithText(TextButton, ab ? 'B 11:30.0' : '设 B'),
            ]) {
              final c = tester.getCenter(f);
              for (final d in const [
                Offset.zero,
                Offset(21.5, 0),
                Offset(-21.5, 0),
                Offset(0, 21.5),
                Offset(0, -21.5),
              ]) {
                expect(p.canHit(f, at: c + d), isTrue, reason: '$f 偏 $d 点不到');
              }
            }

            final rows = {
              for (final tip in ['播放', '慢一点'])
                tester.getCenter(find.byTooltip(tip)).dy.round(),
            };
            expect(rows, hasLength(size.width < 600 ? 2 : 1));
          });
        }
      }
    }

    testWidgets('360×640、字体 1.3 倍：每个按钮点了都有反应', (tester) async {
      final p = await pumpPlayer(
        tester,
        size: PhoneSize.small,
        textScale: 1.3,
        state: const PracticeState(config: noCountdown, beatDetected: 'silent'),
      );
      await p.enterFullscreen();
      await p.tapTooltip('播放');
      await p.advance(s(1));
      expect(p.engine.phase, PracticePhase.playing);
      await p.tapText('设 A');
      expect(p.engine.a, isNotNull);
      await p.tapTooltip('关闭循环');
      expect(p.engine.loopEnabled, isFalse);
      await p.advance(s(1));
      await p.tapText('设 B');
      expect(p.engine.b, isNotNull);
      await p.tapTooltip('慢一点');
      expect(p.engine.config.speed, lessThan(1));
      await p.tapTooltip('快一点');
      expect(p.engine.config.speed, 1);
      await p.tapTooltip('从头播放');
      await p.advance(ms(200));
      expect(p.position, lessThan(s(1)));
    });

    for (final skin in Skin.all) {
      testWidgets('${skin.name}皮肤：窄屏全屏练分解练习也不溢出', (tester) async {
        final p = await pumpPlayer(
          tester,
          size: PhoneSize.small,
          textScale: 1.3,
          skin: skin,
          state: PracticeState(
            a: Duration.zero,
            b: s(16),
            config: noCountdown.copyWith(drillMode: DrillMode.each),
            beatGrid: const BeatGrid(bpm: 120),
          ),
          metronome: metronomeOff,
        );
        await p.enterFullscreen();
        await p.tapTooltip('播放');
        await p.advance(s(1));
        expect(p.engine.drilling, isTrue);
        expect(tester.takeException(), isNull);
        await p.tapTooltip('下一步');
        expect(p.engine.drillStepIndex, 1);
        expect(p.canHit(find.byTooltip('取消镜像')), isTrue);
      });
    }
  });

  group('UT-14 全屏控件自动隐藏', () {
    Future<PlayerHarness> open(
      WidgetTester tester,
      PracticeConfig config,
    ) async {
      final p = await pumpPlayer(
        tester,
        state: PracticeState(
          a: s(10),
          b: s(14),
          config: config,
          beatDetected: 'silent',
        ),
      );
      await p.enterFullscreen();
      return p;
    }

    /// 从进入播放起，3 秒内一直显示，过了 3 秒就藏起来。
    Future<void> expectHidesAfter3s(PlayerHarness p) async {
      expect(p.engine.phase, PracticePhase.playing);
      await p.advance(ms(2800));
      expect(p.chromeVisible, isTrue, reason: '还没到 3 秒');
      await p.advance(ms(300));
      expect(p.chromeVisible, isFalse, reason: '过了 3 秒');
    }

    testWidgets('直接播放', (tester) async {
      final p = await open(tester, noCountdown);
      await p.tapTooltip('播放');
      await expectHidesAfter3s(p);
    });

    testWidgets('倒计时 5 秒期间不藏，进入播放 3 秒后藏；点出来再过 3 秒又藏', (tester) async {
      final p = await open(tester, const PracticeConfig());
      await p.tapTooltip('播放');
      expect(p.engine.phase, PracticePhase.countdown);
      await p.advanceUntil(() {
        expect(p.chromeVisible, isTrue);
        return p.engine.phase == PracticePhase.playing;
      });
      await expectHidesAfter3s(p);

      // 点画面就是点播放键（FEAT-06 2.2）：第一下暂停、控件出来，再点一下继续。
      await p.tapVideo();
      expect(p.chromeVisible, isTrue);
      await p.tapVideo();
      expect(p.engine.phase, PracticePhase.playing);
      // 这一遍还没练完（A→B 只有 4 秒），下一遍的倒计时里一直显示，播放后再藏。
      await p.advanceUntil(() => p.engine.phase == PracticePhase.countdown);
      await p.advance(s(4));
      expect(p.engine.phase, PracticePhase.countdown);
      expect(p.chromeVisible, isTrue);
      await p.advanceUntil(() => p.engine.phase == PracticePhase.playing);
      await expectHidesAfter3s(p);
    });

    testWidgets('休息前点出来的控件，休息完进入播放 3 秒后藏', (tester) async {
      final p = await open(tester, noCountdown.copyWith(restSeconds: 6));
      await p.tapTooltip('播放');
      await p.advance(ms(3500));
      expect(p.chromeVisible, isFalse);
      // 休息时点画面会取消休息（FEAT-06 2.2），所以在进入休息前点两下：暂停、继续。
      await p.tapVideo();
      await p.tapVideo();
      await p.advanceUntil(() => p.engine.phase == PracticePhase.resting);
      await p.advance(s(4));
      expect(p.engine.phase, PracticePhase.resting);
      expect(p.chromeVisible, isTrue, reason: '休息中不自动藏');
      await p.advanceUntil(() => p.engine.phase == PracticePhase.playing);
      await expectHidesAfter3s(p);
    });

    testWidgets('暂停时一直显示，继续后 3 秒藏', (tester) async {
      final p = await open(tester, noCountdown);
      await p.tapTooltip('播放');
      await p.advance(ms(500));
      await p.tapTooltip('暂停');
      await p.advance(s(10));
      expect(p.chromeVisible, isTrue);
      await p.tapTooltip('播放');
      await expectHidesAfter3s(p);
    });

    testWidgets('播放中按着进度条不放，不会藏', (tester) async {
      final p = await open(tester, noCountdown);
      await p.tapTooltip('播放');
      await p.advance(s(1));
      final bar = tester.getRect(find.byType(TimelineBar));
      final g = await tester.startGesture(bar.center);
      for (var i = 0; i < 40; i++) {
        await g.moveBy(Offset(i.isEven ? 4 : -4, 0));
        await p.advance(ms(100));
      }
      expect(p.chromeVisible, isTrue);
      await g.up();
      await tester.pump();
    });

    testWidgets('退出全屏后计时取消，再进来重新算', (tester) async {
      final p = await open(tester, noCountdown);
      await p.tapTooltip('播放');
      await p.advance(s(2));
      await p.exitFullscreen();
      await p.advance(ms(100));
      await p.enterFullscreen();
      await p.advance(ms(2500));
      expect(p.chromeVisible, isTrue);
      await p.advance(ms(400));
      expect(p.chromeVisible, isFalse);
    });
  });

  group('UT-15 在 B 之后设 A', () {
    for (final fullscreen in [false, true]) {
      testWidgets('旧 B 去掉、继续播放、提示下一步${fullscreen ? '（全屏）' : ''}', (
        tester,
      ) async {
        final p = await pumpPlayer(
          tester,
          state: PracticeState(
            a: s(2),
            b: s(4),
            config: noCountdown,
            loopEnabled: false, // 循环关着才能播过 B
            beatDetected: 'silent',
          ),
        );
        if (fullscreen) await p.enterFullscreen();
        await p.tapTooltip('播放');
        await p.advanceUntil(() => p.position > s(6));
        if (fullscreen) {
          // 播了 3 秒多，控件已经藏起来了；点一下暂停、控件出来，再点一下继续（FEAT-06 2.2）
          await p.tapVideo();
          await p.tapVideo();
          expect(p.chromeVisible, isTrue);
        }
        final at = p.position;
        await p.tapText('A 0:02.0');

        expect(p.engine.b, isNull);
        expect((p.engine.a! - at).abs(), lessThan(ms(60)));
        expect(p.engine.phase, PracticePhase.playing);
        expect(find.text('A 已设好，听到结尾再点设 B'), findsOneWidget);
        await p.advance(s(1));
        expect(p.position, greaterThan(at + ms(800)), reason: '画面没停');

        // 听到结尾设 B：循环新的一段
        if (!p.engine.loopEnabled) await p.tapTooltip('开启循环');
        await p.advance(s(1));
        await p.tapText('设 B');
        await p.advance(s(1));
        expect(p.engine.b, isNotNull);
        expect(p.engine.practiceMode, isTrue);
        expect(p.position, lessThan(p.engine.b! + ms(300)));
      });
    }

    testWidgets('对齐以后正好落在旧 B 上，也算重新选', (tester) async {
      // 120 BPM：每个八拍 4 秒。B 在 8 秒（第三个"一"），停在 7.9 秒设 A 会吸到 8 秒。
      final p = await pumpPlayer(
        tester,
        state: PracticeState(
          a: s(4),
          b: s(8),
          config: noCountdown,
          beatGrid: const BeatGrid(bpm: 120),
        ),
        metronome: metronomeOff,
      );
      p.engine.seek(ms(7900));
      await p.advance(ms(100));
      await p.tapText('A 0:04.0');
      expect((p.engine.a, p.engine.b), (s(8), null));
      expect(find.text('A 已设好，听到结尾再点设 B'), findsOneWidget);
    });

    testWidgets('在 B 之前设 A、在 A 之前设 B：和原来一样', (tester) async {
      final p = await pumpPlayer(
        tester,
        state: PracticeState(
          a: s(4),
          b: s(8),
          config: noCountdown,
          beatDetected: 'silent',
        ),
      );
      p.engine.seek(s(5));
      await p.advance(ms(100));
      await p.tapText('A 0:04.0');
      expect((p.engine.a, p.engine.b), (s(5), s(8)));

      p.engine.seek(s(1));
      await p.advance(ms(100));
      await p.tapText('B 0:08.0');
      expect((p.engine.a, p.engine.b), (s(1), s(5)), reason: '按原来的规则交换');
      expect(find.text('A 已设好，听到结尾再点设 B'), findsNothing);
    });
  });

  group('UT-16 渐进加速的说明', () {
    const trainer = PracticeConfig(
      countdownType: CountdownType.off,
      trainerEnabled: true,
    );

    for (final scale in [1.0, 1.3]) {
      testWidgets('速度行写明原因，点一下打开设置：字体 $scale', (tester) async {
        final p = await pumpPlayer(
          tester,
          size: PhoneSize.small,
          textScale: scale,
          state: const PracticeState(config: trainer, beatDetected: 'silent'),
        );
        await p.tapText('渐进加速中 0.6×→1.0×，每 2 遍加 0.1×');
        await tester.pump(ms(500));
        expect(find.byType(SettingsSheet), findsOneWidget);
      });
    }

    testWidgets('按实际设置写；从快到慢写"减"；关掉就回到档位', (tester) async {
      final p = await pumpPlayer(
        tester,
        state: PracticeState(
          config: trainer.copyWith(
            trainerStart: 1.0,
            trainerTarget: 0.75,
            trainerStep: 0.05,
            trainerEveryLoops: 3,
          ),
          beatDetected: 'silent',
        ),
      );
      expect(find.text('渐进加速中 1.0×→0.75×，每 3 遍减 0.05×'), findsOneWidget);
      // 档位是 OPT-14 改成的四个平分的方块（不再是 ChoiceChip）。
      expect(find.byKey(const ValueKey('speed-1.0')), findsNothing);
      await p.engine.updateConfig(
        p.engine.config.copyWith(trainerEnabled: false),
      );
      await tester.pump();
      expect(find.textContaining('渐进加速中'), findsNothing);
      expect(find.byKey(const ValueKey('speed-1.0')), findsOneWidget);
    });

    testWidgets('全屏时点慢一点、快一点：速度不变，提示原因', (tester) async {
      final p = await pumpPlayer(
        tester,
        state: PracticeState(
          a: s(10),
          b: s(50),
          config: trainer,
          beatDetected: 'silent',
        ),
      );
      await p.enterFullscreen();
      await p.tapTooltip('播放');
      await p.advance(ms(200));
      expect(p.engine.currentSpeed, 0.6);
      await p.tapTooltip('暂停');
      for (final tip in ['慢一点', '快一点']) {
        await p.tapTooltip(tip);
        expect(p.engine.currentSpeed, 0.6);
        expect(p.engine.config.speed, 1.0);
        expect(find.text('渐进加速中 0.6×→1.0×，每 2 遍加 0.1×'), findsOneWidget);
        await p.advance(ms(8100));
        expect(find.textContaining('渐进加速中'), findsNothing);
      }
      await p.tapTooltip('慢一点');
      await p.tapText('去设置');
      await tester.pump(ms(500));
      expect(find.byType(SettingsSheet), findsOneWidget);
    });
  });
}

const _bottomTips = ['播放', '关闭循环', '慢一点', '快一点'];

String _name(Size size, double scale) =>
    '${size.width.toInt()}×${size.height.toInt()}，字体 $scale';

/// 提示条整块的位置；没有显示时为 null。
Rect? _noticeRect(WidgetTester tester) {
  final f = find.byKey(const ValueKey('notice-card'));
  return f.evaluate().isEmpty ? null : tester.getRect(f);
}

void _expectApart(WidgetTester tester, Rect card, Finder other, String name) {
  final r = tester.getRect(other);
  expect(card.overlaps(r), isFalse, reason: '提示条 $card 盖住了$name $r');
}

extension on PracticeState {
  /// 已经提示过"建议核对"的同一个视频。
  PracticeState copyWithReviewed() => PracticeState(
    config: config,
    beatGrid: beatGrid,
    beatDetected: beatDetected,
    beatAuto: beatAuto,
    beatReviewPrompted: true,
  );
}
