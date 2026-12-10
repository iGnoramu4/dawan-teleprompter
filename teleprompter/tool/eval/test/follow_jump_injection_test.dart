import 'package:core_alignment/core_alignment.dart';
import 'package:test/test.dart';

import '../lib/follow_sim.dart';
import '../lib/metrics.dart';

/// P4-2「跳读注入」回归：不依赖真实音频，直接向 `FollowSimulator.onAsr`
/// 喂构造好的 partial/final 文本流。
///
/// 台本刻意包含**重复短语**（预算执行情况 / 项目进度 / 时间安排）与
/// **同音短语**（做 / 作），用于制造「分句起点之后较远处才出现 3–8 音节
/// 短匹配」的情形：真机上这类短匹配会拿到 0.8–1.0 的置信度（R1），
/// 评测器必须能真实复现并守住红线。
const _lines = <String>[
  '今天上午我们开会讨论季度计划。',
  '财务部门先汇报预算执行情况。',
  '研发部门接着说明项目进度。',
  '最后请大家确认下周时间安排。',
  '预算执行情况需要重新核对一遍。',
  '项目进度也要同步给所有成员。',
  '时间安排确定之后就不再调整。',
  '如有变化请各部门做好准备。',
  '我们会在群里同步最新的通知。',
  '各部门作好准备之后请回复确认。',
];

/// 一条注入/朗读事件。
class _Step {
  const _Step(
    this.ms,
    this.text, {
    required this.spoken,
    this.isFinal = false,
  });

  final int ms;
  final String text;

  /// 该时刻朗读者**真实**读到的行（注入的短匹配不改变真实位置）。
  final int spoken;
  final bool isFinal;
}

/// 任意 10 秒窗口内「跳行」（一次前进 >1 行）的行数总和最大值。
///
/// 窗口口径与 `AutoAdvanceBudget` 一致：间隔 ≥10 s 的两条跳行不共享窗口。
int _maxLeapPer10s(List<ScrollEvent> events) {
  final jumps = <({int ms, int lines})>[
    for (final e in events)
      if (e.rows > 1) (ms: e.audioMs, lines: e.rows),
  ];
  var max = 0;
  for (var i = 0; i < jumps.length; i++) {
    var sum = 0;
    for (var j = i; j < jumps.length; j++) {
      if (jumps[j].ms - jumps[i].ms >= 10000) break;
      sum += jumps[j].lines;
    }
    if (sum > max) max = sum;
  }
  return max;
}

void main() {
  test('远处短匹配注入：锚点不得越过已读位置 +3 行，单次 ≤3 行，10 秒跳行 ≤3 行', () {
    final sim = FollowSimulator(lines: _lines);
    // 真实朗读 0→2 行；5000 ms 与 9000 ms 两条为注入的短分句（只命中远处
    // 的重复/同音短语，朗读者真实位置不变）。
    final steps = <_Step>[
      _Step(1000, _lines[0], spoken: 0, isFinal: true),
      _Step(2000, _lines[1], spoken: 1, isFinal: true),
      _Step(3000, _lines[2], spoken: 2, isFinal: true),
      // 端点后回填锚点，让下一条注入的窗口起点落在第 2 行。
      _Step(4000, _lines[2], spoken: 2, isFinal: true),
      const _Step(5000, '预算执行情况', spoken: 2),
      _Step(6000, _lines[3], spoken: 3, isFinal: true),
      _Step(7000, _lines[4], spoken: 4, isFinal: true),
      _Step(8000, _lines[5], spoken: 5, isFinal: true),
      const _Step(9000, '请各部门做好准备', spoken: 5),
      _Step(10000, _lines[6], spoken: 6, isFinal: true),
    ];

    for (final step in steps) {
      sim.onAsr(audioMs: step.ms, text: step.text, isFinal: step.isFinal);
      expect(
        sim.line,
        lessThanOrEqualTo(step.spoken + 3),
        reason: '${step.ms}ms「${step.text}」后锚点越过已读位置 +3 行',
      );
    }

    // 红线一：任何通道单次推进都不得超过 3 行。
    for (final e in sim.events) {
      expect(
        e.rows,
        lessThanOrEqualTo(3),
        reason: '${e.audioMs}ms 通道 ${e.channel} 单次推进 ${e.rows} 行',
      );
    }
    // 红线二：任意 10 秒窗口内跳行总和 ≤3 行。
    expect(_maxLeapPer10s(sim.events), lessThanOrEqualTo(3));
    // 注入确实被观测到（否则上面的红线断言是空的）。
    expect(
      sim.events.where((e) => e.rows > 1),
      isNotEmpty,
      reason: '注入的远处短匹配应当产生可观测的跨行推进',
    );
    // 预算夹取必须真的生效：第二条注入与第一条同处一个 10 秒窗口。
    expect(
      sim.events.any((e) => e.clamped),
      isTrue,
      reason: '10 秒跳行预算应当把第二条注入夹回逐行',
    );
  });

  test('行内远处短匹配不再让锚点一次前跳几十个字（真机取证场景）', () {
    // 真机 run2：端点后的 4 个音节噪声文本命中窗口起点后 23 个音节，旧实现
    // cost=0 / confidence=0.97，页面在行内一次前跳 30 个字符。
    final sim = FollowSimulator(lines: ['零' * 23 + '数据接口稳定' + '零' * 20]);
    sim.onAsr(audioMs: 1000, text: '数据接口', isFinal: false);

    expect(sim.line, 0);
    expect(sim.charOffset, 0, reason: '行内锚点不得被远处短匹配推走');
    expect(sim.events, isEmpty);
  });

  test('跨行重复短语注入：锚点不得越过能解释该文本的行，且不得跳行', () {
    final sim = FollowSimulator(lines: _lines);
    // 短语位于第 1 行内部、距窗口起点 21 个音节（带宽 40 之内）：旧实现靠台本
    // 前缀免费跳过拿到 cost=0 / confidence=1.0。现在前缀跳过按删除代价计费，
    // 锚点窗口判为未命中，只剩预筛的整行级证据（+1 行，不得跳行）。
    sim.onAsr(audioMs: 1000, text: '预算执行情况', isFinal: false);

    expect(sim.line, lessThanOrEqualTo(1), reason: '锚点不得越过能解释该文本的行');
    expect(sim.events.where((e) => e.rows > 1), isEmpty);
    for (final e in sim.events) {
      expect(e.confidence, lessThan(1.0), reason: '远处命中不再拿到满分置信度');
    }
  });

  test('对照：评测器仍能观测到多行跳读（红线断言不是永真）', () {
    final sim = FollowSimulator(lines: _lines);
    // 整条文本命中第 3 行行首：预筛接管后仍可一次 +3 行（红线允许的最大值）。
    sim.onAsr(audioMs: 1000, text: '最后请大家确认', isFinal: false);

    final leaps = sim.events.where((e) => e.rows > 1).toList();
    expect(leaps, isNotEmpty, reason: '评测器必须能复现多行跳读，否则回归集是永真断言');
    expect(leaps.single.rows, 3);
    expect(leaps.single.channel, 'gate');
    expect(leaps.single.spanLength, greaterThanOrEqualTo(6));
    expect(leaps.single.confidence, greaterThanOrEqualTo(0.8));
    expect(sim.line, lessThanOrEqualTo(0 + 3));

    // 口径对照：同一份证据在修复前（调用方根本不传 spanLength）只能 +1 行——
    // 证明上面的多行跳读只有在对齐真机口径后才会出现。
    final legacyTracker = AlignTracker.fromProfile(
      MatchProfile.standardProfile,
      lineCount: _lines.length,
    );
    final legacyCandidate = legacyTracker
        .update(
          candidateLine: 3,
          rawConfidence: 1.0,
        )
        .line;
    final legacyGate =
        LineStepGate.fromProfile(MatchProfile.standardProfile).evaluate(
      currentLine: 0,
      candidateLine: legacyCandidate,
      confidence: 1.0,
    );
    expect(legacyCandidate, 1, reason: '修复前跟踪器跨行上限恒为 1 行');
    expect(legacyGate.line, 1, reason: '修复前闸门跨行上限恒为 1 行');
  });
}
