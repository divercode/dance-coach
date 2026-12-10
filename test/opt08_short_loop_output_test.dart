// OPT-08：短段循环不乱拍（Q1、J3）、截掉段里的拍子和渐快（J1、J2）、输出设备（J4～J6）。
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import 'opt03_first_beat_test.dart' as o3;

Duration ms(int v) => Duration(milliseconds: v);
Duration sec(num v) => Duration(microseconds: (v * 1e6).round());

/// 120 BPM（一拍 0.5 秒），A 在 8 秒的"一"，B = A + [seg]，不休息不倒计时直接循环 [loops] 遍。
/// 跳回延迟 [seekMs]，估计值准。
o3.Sim shortSim(
  FakeAsync async, {
  required double seg,
  required int seekMs,
  double speed = 1.0,
  int loops = 6,
}) {
  final s = o3.Sim(
    async,
    config: PracticeConfig(
      countdownType: CountdownType.off,
      repeatCount: loops,
      speed: speed,
    ),
  );
  s.player.seekLatency = ms(seekMs);
  s.engine.startLatency = (k) => k.name == 'seek' ? ms(seekMs) : Duration.zero;
  s.engine
    ..setA(sec(8))
    ..setB(sec(8 + seg));
  return s;
}

List<Duration> ones(o3.Sim s) => [
  for (final (t, n) in s.heard)
    if (n == 1) t,
];

void main() {
  outputTests();
  group('UT-01 / UT-02 短段直接循环：每遍只念一次"一"，间隔正确', () {
    // 段最短 0.5 秒（kMinSegment）、速度最快 1.5×，真实时间最短 0.33 秒；需求写的 0.2 秒做不出来。
    // 0.33 秒 × 跳回延迟 350ms：段比跳回延迟短，不提前跳（UT-02、J3）。
    for (final (seg, speed, seeks) in [
      (0.5, 1.5, [50, 300, 350]),
      (0.5, 1.0, [50, 300]),
      (1.0, 1.0, [50, 300]),
      (1.5, 1.0, [50, 300]),
    ]) {
      for (final seek in seeks) {
        test('段长 $seg 秒、$speed×、跳回延迟 ${seek}ms', () {
          fakeAsync((async) {
            const loops = 6;
            final s = shortSim(
              async,
              seg: seg,
              speed: speed,
              seekMs: seek,
              loops: loops,
            );
            s.engine.togglePlay();
            s.run(sec((seg / speed + 0.4) * loops + 2));
            expect(s.engine.phase, PracticePhase.finished, reason: '没死循环');
            final o = ones(s);
            expect(o.length, loops, reason: '${s.heard}');
            // 段长不到"跳回延迟 + 一点"时不提前跳，到 B 点再跳，每遍多出跳回延迟（UT-02、J3）。
            final real = (seg / speed * 1000).round();
            final early =
                real >= seek + PracticeEngine.jumpSlack.inMilliseconds;
            final period = real + (early ? 0 : seek);
            for (var i = 0; i + 1 < o.length; i++) {
              final gap = (o[i + 1] - o[i]).inMilliseconds;
              expect(
                (gap - period).abs(),
                lessThanOrEqualTo(15),
                reason: '第 $i 个"一"间隔 $gap，应为 $period：${s.heard}',
              );
            }
            // 每遍听到的数就是这一段里的拍子，按顺序，不重复：1 拍"1"，2 拍"1 2"，3 拍"1 2 3"。
            final perLoop = (seg / 0.5).ceil();
            final numbers = [for (final (_, n) in s.heard) n];
            for (var l = 0; l < loops - 1; l++) {
              expect(numbers.sublist(l * perLoop, (l + 1) * perLoop), [
                for (var k = 1; k <= perLoop; k++) k,
              ], reason: '$numbers');
            }
          });
        });
      }
    }
  });

  group('UT-03 / J1 提前量超过一拍：截掉段里的拍子照常念', () {
    // 170 BPM、1.25× 一拍 282ms；跳回延迟 300 / 400ms 都超过一拍。提前量 −200ms 时
    // 字比拍子晚念，"七""八"都要在跳转命令发出前排好（OPT-08 2.2）。
    for (final (seek, lead) in [(300, 0), (400, 0), (400, -200), (300, 300)]) {
      test('170 BPM、1.25×、跳回延迟 ${seek}ms、提前量 ${lead}ms，B 吸附在"1"', () {
        fakeAsync((async) {
          const bpm = 170.0;
          const grid = BeatGrid(bpm: bpm);
          final s = o3.Sim(
            async,
            config: const PracticeConfig(
              countdownType: CountdownType.off,
              repeatCount: 4,
              speed: 1.25,
            ),
            grid: grid,
            leadMs: lead,
          );
          s.player.seekLatency = ms(seek);
          s.engine.startLatency = (k) =>
              k.name == 'seek' ? ms(seek) : Duration.zero;
          // A、B 在八拍的"1"上：第 2 个和第 3 个八拍的开头。
          s.engine
            ..setA(grid.beatTime(8))
            ..setB(grid.beatTime(16));
          s.engine.togglePlay();
          s.run(sec(12));
          expect(s.engine.phase, PracticePhase.finished);
          final numbers = [for (final (_, n) in s.heard) n];
          // 每遍 1～8 都念到（"八"不丢），最后停在 B 点念"1"。
          for (var l = 0; l < 4; l++) {
            expect(numbers.sublist(l * 8, l * 8 + 8), [
              1,
              2,
              3,
              4,
              5,
              6,
              7,
              8,
            ], reason: '$numbers');
          }
          final beat = 60000 / bpm / 1.25;
          // 每个字按这一遍"一"之后的拍子网格算该在什么时候，接缝（"八"→"一"）也按一拍。
          for (var i = 1; i < s.heard.length; i++) {
            final (t, n) = s.heard[i];
            final one = n == 1 ? i - 8 : i - (n - 1);
            final want = n == 1 ? 8 * beat : (n - 1) * beat;
            final got = (t - s.heard[one].$1).inMicroseconds / 1000;
            // 已知限制：提前量超过一拍时，每遍开头"二"该出声的时刻视频还没走起来（还在确认），
            // "二"会晚一点（约 = 提前量 − 一拍），放宽到 40ms。
            final late2 = n == 2 && lead > beat;
            expect(
              (got - want).abs(),
              lessThanOrEqualTo(late2 ? 40 : 15),
              reason: '第 $i 个（$n）离"一" $got，应为 $want：${s.heard}',
            );
          }
        });
      });
    }
  });

  group('UT-04 / J2 渐快练习', () {
    test('0.75→1.0 直接跳回：每遍 B→A 间隔 ≤ 15ms，A 点之后按新速度', () {
      fakeAsync((async) {
        final s = o3.Sim(
          async,
          config: const PracticeConfig(
            countdownType: CountdownType.off,
            repeatCount: 4,
            trainerEnabled: true,
            trainerStart: 0.75,
            trainerTarget: 1.0,
            trainerEveryLoops: 1,
            trainerStep: 0.1,
          ),
        );
        s.player.seekLatency = ms(150);
        s.engine.startLatency = (k) =>
            k.name == 'seek' ? ms(150) : Duration.zero;
        s.engine
          ..setA(sec(8))
          ..setB(sec(10));
        s.engine.togglePlay();
        s.run(sec(16));
        expect(s.engine.phase, PracticePhase.finished);
        final speeds = [
          for (var l = 1; l <= 4; l++) s.engine.config.trainerSpeedFor(l),
        ];
        // 每遍 4 拍，间隔按这一遍的速度；接缝（上一遍最后一拍 → 这一遍"一"）按上一遍的速度。
        final heard = s.heard;
        expect(heard.length, greaterThanOrEqualTo(16), reason: '$heard');
        for (var l = 0; l < 4; l++) {
          for (var k = 1; k < 4; k++) {
            final i = l * 4 + k;
            final gap = (heard[i].$1 - heard[i - 1].$1).inMilliseconds;
            final want = 500 / speeds[l];
            expect(
              (gap - want).abs(),
              lessThanOrEqualTo(15),
              reason: '第 ${l + 1} 遍第 $k 个间隔 $gap，应为 $want：$heard',
            );
          }
          if (l > 0) {
            final i = l * 4;
            final gap = (heard[i].$1 - heard[i - 1].$1).inMilliseconds;
            final want = 500 / speeds[l - 1];
            expect(
              (gap - want).abs(),
              lessThanOrEqualTo(15),
              reason: '第 ${l + 1} 遍接缝 $gap，应为 $want：$heard',
            );
          }
        }
      });
    });
  });
}

void outputTests() {
  const bt = AudioOutput.bluetooth;

  group('UT-05 输出方式判断（J4）', () {
    test('只有 SCO（通话蓝牙）→ 外放', () {
      expect(
        classifyOutput(const [
          OutputDevice('speaker'),
          OutputDevice('sco', '车载电话'),
        ]),
        AudioOutput.speaker,
      );
    });
    test('有线 + A2DP → 有线', () {
      expect(
        classifyOutput(const [
          OutputDevice('bluetooth', 'AirPods'),
          OutputDevice('wired'),
          OutputDevice('speaker'),
        ]),
        AudioOutput.wired,
      );
    });
    test('只有 A2DP → 蓝牙，带设备名', () {
      final o = classifyOutput(const [
        OutputDevice('speaker'),
        OutputDevice('bluetooth', 'AirPods'),
      ]);
      expect(o, 'bluetooth:AirPods');
      expect(AudioOutput.kindOf(o), bt);
      expect(AudioOutput.label(o), 'AirPods');
    });
    test('蓝牙没有设备名 → bluetooth，显示"蓝牙"；名字里的冒号去掉', () {
      expect(classifyOutput(const [OutputDevice('bluetooth')]), bt);
      expect(AudioOutput.label(bt), '蓝牙');
      expect(AudioOutput.key(bt, ' a:b '), 'bluetooth:a b');
    });
    test('原生端结果：设备列表、旧版字符串、坏数据', () {
      expect(
        parseOutput({
          'routed': true,
          'devices': [
            {'kind': 'bluetooth', 'name': 'Buds'},
          ],
        }),
        'bluetooth:Buds',
      );
      expect(parseOutput('wired'), AudioOutput.wired);
      expect(parseOutput('xx'), isNull);
      expect(parseOutput({'devices': 1}), isNull);
      expect(parseOutput({'devices': <Object>[]}), AudioOutput.speaker);
    });
  });

  group('UT-06 蓝牙按设备记（J5）', () {
    const a = 'bluetooth:AirPods';
    const b = 'bluetooth:音箱';
    test('两个设备各自记，互不影响；没校准过用默认值', () {
      final s = const MetronomeSettings().withLeadFor('pool', 60, output: a);
      expect(s.leadMsFor('pool', output: a), 60);
      expect(s.hasLeadFor('pool', a), isTrue);
      expect(s.hasLeadFor('pool', b), isFalse);
      expect(s.leadMsFor('pool', output: b), 200);
      expect(s.leadMsFor('pool', output: b, bluetoothDefaultMs: 260), 260);
      final s2 = s.withLeadFor('pool', 320, output: b);
      expect(s2.leadMsFor('pool', output: a), 60);
      expect(s2.leadMsFor('pool', output: b), 320);
      // 蓝牙上限 500ms 按种类算。
      expect(
        s2.withLeadFor('pool', 900, output: b).leadMsFor('pool', output: b),
        500,
      );
    });
    test('旧版不分设备的值只在不知道设备名时用', () {
      final old = MetronomeSettings.fromJson({
        'outputLeads': {'pool:bluetooth': 150},
      });
      expect(old.leadMsFor('pool', output: bt), 150);
      expect(old.hasLeadFor('pool', a), isFalse);
      expect(old.leadMsFor('pool', output: a), 200);
    });
    test('每个蓝牙设备各自记"提示过""校准过"，存档后还记得（和 FEAT-05 的提示合并）', () {
      var s = const MetronomeSettings();
      s = s.copyWith(promptedOutputs: {...s.promptedOutputs, a});
      expect(s.promptedOutputs.contains(a), isTrue);
      expect(s.promptedOutputs.contains(b), isFalse);
      expect(s.btPromptShown, isFalse); // 不知道设备名的蓝牙还没提示过
      s = s.withLeadFor('pool', 480, output: b);
      expect(s.isCalibrated('pool', b), isTrue);
      expect(s.isCalibrated('pool', a), isFalse);
      expect(s.isCalibrated('track', b), isFalse);
      final back = MetronomeSettings.fromJson(s.toJson());
      expect(back.promptedOutputs, {a});
      expect(back.isCalibrated('pool', b), isTrue);
      // 存档里的设备键按蓝牙的上限（500）收，不按 200。
      expect(back.leadMsFor('pool', output: b), 480);
    });
    test('起播延迟按设备分开记', () {
      final m = StartLatencyModel();
      m.record(a, StartKind.seek, 120);
      expect(m.estimateMs(a, StartKind.seek), 120);
      expect(m.count(b, StartKind.seek), 0);
      final back = StartLatencyModel.fromJson(m.toJson());
      expect(back.estimateMs(a, StartKind.seek), 120);
    });
  });

  group('UT-07 系统延迟的取法（J6）', () {
    test('时间戳推算的优先，其次反射，都没有 → null（用 200ms）', () {
      expect(pickSystemLatency({'track': 180, 'hidden': 250}), 180);
      expect(pickSystemLatency({'track': null, 'hidden': 250}), 250);
      expect(pickSystemLatency({'track': 0, 'hidden': -1}), isNull);
      expect(pickSystemLatency(const <String, Object?>{}), isNull);
      expect(pickSystemLatency(240), 240); // 旧版原生端
      expect(pickSystemLatency(null), isNull);
      expect(
        const MetronomeSettings().leadMsFor(
          'pool',
          output: 'bluetooth:X',
          bluetoothDefaultMs: pickSystemLatency(const {'track': null}),
        ),
        MetronomeSettings.bluetoothFallbackMs,
      );
    });
  });
}
