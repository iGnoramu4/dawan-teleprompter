import 'package:test/test.dart';

import '../lib/follow_sim.dart';

/// 「台本含英文术语且被漏读」在页面层的回归：漏读不会让页面卡死，
/// 也不会触发重锚；页面跃迁之后下一条分句仍能对齐。
///
/// 对齐层边界见 `packages/core_alignment/test/aligner_latin_skip_test.dart`。

const _lines = <String>[
  '本季度提交SEC报告的说明已经提交给交易所',
  '审核通过API接口完成全部流程',
  '结果写入JSON文件里供后续查询',
  '如有问题请及时联系财务部门处理',
];

void _feed(
  FollowSimulator sim, {
  required int startMs,
  required String text,
  int stepMs = 300,
  int chunk = 6,
}) {
  for (var i = chunk; i < text.length; i += chunk) {
    sim.onAsr(
      audioMs: startMs + (i ~/ chunk) * stepMs,
      text: text.substring(0, i),
      isFinal: false,
    );
  }
  sim.onAsr(
    audioMs: startMs + (text.length ~/ chunk) * stepMs,
    text: text,
    isFinal: true,
  );
}

void main() {
  group('漏读英文术语', () {
    test('尾巴足够长：页面推进到尾巴末尾', () {
      final sim = FollowSimulator(lines: _lines);
      _feed(sim, startMs: 1000, text: '本季度提交报告的说明已经提交给交易所');

      expect(sim.line, 0);
      expect(sim.charOffset, greaterThan(10), reason: '尾巴成段，锚点应推进');
      expect(sim.events, isNotEmpty);
    });

    test('尾巴只有 2 音节：页面停在术语之前，下一条分句仍能接上', () {
      final sim = FollowSimulator(lines: _lines);
      _feed(sim, startMs: 1000, text: '本季度提交');
      final afterFirst = sim.charOffset;
      expect(afterFirst, greaterThan(0));

      // 漏读 SEC 且尾巴 2 音节：长文本下被锚点游程门槛拒掉，页面不动。
      _feed(sim, startMs: 4000, text: '报告猫狗鸟马牛');
      expect(sim.charOffset, afterFirst, reason: '被拒的更新不得推进');

      // 下一条分句从同一页面锚点继续，必须能推进（不累积卡死）。
      _feed(sim, startMs: 8000, text: '报告的说明已经提交给交易所');
      expect(sim.charOffset, greaterThan(afterFirst), reason: '不能卡死');
    });

    test('连续多条分句都漏读术语：位置单调前进', () {
      final sim = FollowSimulator(lines: _lines);
      final spoken = <String>[
        '本季度提交报告的说明已经提交给交易所',
        '审核通过接口完成全部流程',
        '结果写入文件里供后续查询',
      ];
      var ms = 1000;
      var previousLine = 0;
      var previousChar = 0;
      for (final text in spoken) {
        _feed(sim, startMs: ms, text: text);
        ms += 4000;
        final advanced = sim.line > previousLine ||
            (sim.line == previousLine && sim.charOffset > previousChar);
        expect(advanced, isTrue, reason: '「$text」必须让位置前进');
        previousLine = sim.line;
        previousChar = sim.charOffset;
      }
      expect(sim.line, greaterThanOrEqualTo(2));
    });

    test('漏读术语不得触发重锚', () {
      final sim = FollowSimulator(lines: _lines);
      _feed(sim, startMs: 1000, text: '本季度提交报告的说明已经提交给交易所');
      _feed(sim, startMs: 5000, text: '审核通过接口完成全部流程');
      expect(sim.events.where((e) => e.channel == 'reanchor'), isEmpty);
    });

    test('术语读成中文近音仍能推进', () {
      final sim = FollowSimulator(lines: _lines);
      _feed(sim, startMs: 1000, text: '本季度提交赛克报告的说明已经提交给交易所');
      expect(sim.charOffset, greaterThan(10));
      expect(sim.events, isNotEmpty);
    });
  });

  group('页面跃迁后窗口起点过期', () {
    test('整行命中触发跨行后，下一条分句仍能对齐', () {
      // 每行都很短：整行命中时闸门可以一次跨行；跃迁后旧分句起点过期，
      // 硬上限会把下一条文本判成未命中，重试必须把它救回来。
      const lines = <String>[
        '甲乙丙丁戊己',
        '庚辛壬癸子丑',
        '寅卯辰巳午未',
        '申酉戌亥天地',
      ];
      final sim = FollowSimulator(lines: lines);
      // 第一条：整行命中第 2 行（跨行）。
      sim.onAsr(audioMs: 1000, text: '庚辛壬癸子丑', isFinal: true);
      expect(sim.line, 1, reason: '前置：必须真的发生跨行');

      // 第二条：页面已在第 1 行，文本说的是第 2 行；旧分句起点已过期。
      sim.onAsr(audioMs: 4000, text: '寅卯辰巳午未', isFinal: true);
      expect(sim.line, 2, reason: '过期起点不得造成永久卡死');
    });

    test('跃迁后紧跟的短分句也能对齐', () {
      const lines = <String>[
        '甲乙丙丁戊己',
        '庚辛壬癸子丑',
        '寅卯辰巳午未',
      ];
      final sim = FollowSimulator(lines: lines);
      sim.onAsr(audioMs: 1000, text: '庚辛壬癸子丑', isFinal: true);
      expect(sim.line, 1);

      // 短分句（4 音节）在跃迁之后：前缀跳过在免费额度内，仍应命中。
      sim.onAsr(audioMs: 4000, text: '寅卯辰巳', isFinal: true);
      expect(sim.line, 2);
      expect(sim.charOffset, greaterThan(0));
    });
  });

  group('对照：正常朗读', () {
    test('不漏读术语时照常推进', () {
      final sim = FollowSimulator(lines: _lines);
      _feed(sim, startMs: 1000, text: '本季度提交SEC报告的说明已经提交给交易所');
      expect(sim.line, 0);
      expect(sim.charOffset, greaterThan(10));
    });

    test('整篇读完：位置单调前进到篇尾', () {
      final sim = FollowSimulator(lines: _lines);
      var ms = 1000;
      for (final line in _lines) {
        _feed(sim, startMs: ms, text: line);
        ms += 4000;
      }
      expect(sim.line, _lines.length - 1);
    });
  });
}
