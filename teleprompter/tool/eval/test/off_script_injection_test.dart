import 'package:core_alignment/core_alignment.dart';
import 'package:test/test.dart';

import '../lib/follow_sim.dart';

/// 「别人说话误触发」在**页面层**的回归：直接向 `FollowSimulator.onAsr`
/// 喂构造好的识别文本流，验证无关语音（以及真读与无关语音的混合分句）
/// 不会推动阅读位置，也不会污染闸门 / 预算 / 重锚状态。
///
/// 对齐层门槛见 `packages/core_alignment/test/aligner_off_script_test.dart`；
/// 这里验证的是「门槛拒掉之后，页面层不会用别的方式推进」。

/// 真实台本（测试语料1，11 段）。
const _script = <String>[
  '连日来，中国厨师梁杰财在纽约遇袭身亡案引发广泛关注。',
  '据当地警方通报，梁杰财于11月25日深夜下班后乘坐纽约地铁回家途中，'
      '遭到多名青少年围殴致重伤，经多日抢救后于12月4日不治身亡。',
  '12月8日，谷爱凌就此事发布长文悼念，称这是“令人发指的暴力事件”。',
  '网友涌入评论区质疑其“发声太迟”，因为同期她曾转发自己入选《纽约时报》'
      '年度最时尚人物的“泡泡裙”帖文，被批“把光鲜放在同胞苦难之前”。',
  '谷爱凌将催促发声的行为描述为“在亚裔社群遭遇悲剧时霸凌、骚扰和指责其他华人”，'
      '并回复个别网友“希望你也能进步”“感觉你可能没读懂”，呼吁社区团结而非内部攻讦。',
  '随后公开她为受害者家属捐款111111美元的记录。',
  '当地时间12月9日，英伟达补交季度报告，同时披露的还有一则重大事项公告。',
  '公告显示，黄仁勋辞职时放弃了价值1.89亿美元的未归属股权奖励。',
  '重新获任后，公司薪酬委员会决定，在截至2028财年期间，'
      '黄仁勋年度基本薪酬降至1美元，且不会获得现金激励或新的股权奖励。',
  '英伟达12月4日表示，由于内部控制存在重大缺陷，'
      '推迟向美国证券交易委员会提交季度SEC报告。',
  '在这一消息爆出当日，英伟达股价暴跌近8%，市值一夜蒸发约2800亿美元。',
];

/// 真实无关语音（测试语料2，3 段，与台本毫不相干）。
const _offScript = <String>[
  '美国众议员布莱恩·斯泰尔提出的旨在禁止国会议员、总统、副总统及'
      '美国最高法院大法官进行股票交易的法案，已在众议院以296票赞成、'
      '126票反对获得通过，其中超过80名民主党众议员投了赞成票。',
  '法案接下来将提交参议院审议，但能否通过仍存在不确定性，'
      '主要受限于国会日程紧张及剩余议事时间不足。',
  '斯泰尔表示，他认为参议院应该立即通过一致同意程序处理该法案，'
      '即所有参议员达成一致，只要没有人提出异议，法案便可直接通过，'
      '无须占用参议院正式辩论时间。',
];

/// 逐步增长地喂一条分句（模拟流式 partial），最后一条 final。
void _feedUtterance(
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
  group('无关语音不推动阅读位置', () {
    test('整段无关语音逐段喂入：位置与事件都不变', () {
      final sim = FollowSimulator(lines: _script);
      var ms = 1000;
      for (final paragraph in _offScript) {
        _feedUtterance(sim, startMs: ms, text: paragraph);
        ms += 4000;
      }

      expect(sim.line, 0);
      expect(sim.charOffset, 0);
      expect(sim.events, isEmpty, reason: '无关语音不得产生任何推进事件');
    });

    test('无关语音不得触发重锚通道', () {
      final sim = FollowSimulator(lines: _script);
      var ms = 1000;
      for (final paragraph in _offScript) {
        _feedUtterance(sim, startMs: ms, text: paragraph);
        ms += 4000;
      }
      // 连续未命中会走到失败重定位；重锚不得移动位置，也不得留下推进事件。
      expect(sim.events.where((e) => e.channel == 'reanchor'), isEmpty);
      expect(sim.line, 0);
    });

    test('无关语音不得消耗 10 秒跳行预算', () {
      // 预算只统计真实跳行；无关语音期间不产生跳行，后续合法跳行不受影响。
      final sim = FollowSimulator(lines: _script);
      _feedUtterance(sim, startMs: 1000, text: _offScript[1]);
      final eventsAfterOffScript = sim.events.length;
      expect(eventsAfterOffScript, 0);

      // 之后真读第 1 段，必须正常推进。
      _feedUtterance(sim, startMs: 6000, text: _script[0]);
      expect(sim.events, isNotEmpty, reason: '无关语音之后真读必须能推进');
      expect(sim.line, 0);
      expect(sim.charOffset, greaterThan(0));
    });
  });

  group('混合分句（真读 + 无关语音）', () {
    test('真读 + 无关尾巴：锚点不得越过真读段', () {
      final sim = FollowSimulator(lines: _script);
      final real = _script[0].substring(0, 14);
      final off = _offScript[1].substring(0, 20);
      _feedUtterance(sim, startMs: 1000, text: '$real$off');

      expect(sim.line, 0);
      expect(
        sim.charOffset,
        lessThanOrEqualTo(real.length - 1),
        reason: '锚点不得被无关尾巴推过真读段',
      );
    });

    test('无关开头 + 真读尾巴：真读段仍能推进', () {
      final sim = FollowSimulator(lines: _script);
      final off = _offScript[1].substring(0, 20);
      final real = _script[0].substring(0, 14);
      _feedUtterance(sim, startMs: 1000, text: '$off$real');

      expect(sim.events, isNotEmpty, reason: '真读段必须仍能推进');
      expect(sim.line, 0);
      expect(sim.charOffset, greaterThan(0));
    });

    test('真读 → 无关 → 真读：第二段真读能接上，不会卡死', () {
      final sim = FollowSimulator(lines: _script);
      _feedUtterance(sim, startMs: 1000, text: _script[0]);
      final afterFirst = sim.charOffset;
      expect(afterFirst, greaterThan(0));

      _feedUtterance(sim, startMs: 6000, text: _offScript[1]);
      expect(sim.charOffset, afterFirst, reason: '无关语音不得改变位置');
      expect(sim.line, 0);

      _feedUtterance(sim, startMs: 12000, text: _script[1]);
      expect(sim.line, 1, reason: '无关语音之后真读必须能继续推进');
    });
  });

  group('放宽态与档位', () {
    test('进入放宽态后无关语音仍不推进', () {
      final sim = FollowSimulator(lines: _script);
      // 先连续真读 4 段，把连续朗读监测推进到放宽态。
      var ms = 1000;
      for (var i = 0; i < 4; i++) {
        _feedUtterance(sim, startMs: ms, text: _script[i]);
        ms += 2000;
      }
      expect(sim.line, greaterThanOrEqualTo(3), reason: '前置真读必须真的推进');
      final lineBefore = sim.line;
      final charBefore = sim.charOffset;

      _feedUtterance(sim, startMs: ms, text: _offScript[0]);
      _feedUtterance(sim, startMs: ms + 4000, text: _offScript[2]);

      expect(sim.line, lineBefore, reason: '放宽态不得让无关语音推进');
      expect(sim.charOffset, charBefore);
    });

    test('最严格档下无关语音同样不推进', () {
      final sim = FollowSimulator(
        lines: _script,
        profile: MatchProfile.veryStrictProfile,
      );
      var ms = 1000;
      for (final paragraph in _offScript) {
        _feedUtterance(sim, startMs: ms, text: paragraph);
        ms += 4000;
      }
      expect(sim.events, isEmpty);
      expect(sim.line, 0);
      expect(sim.charOffset, 0);
    });

    test('宽松档下无关语音同样不推进（门槛不随档位放宽）', () {
      final sim = FollowSimulator(
        lines: _script,
        profile: MatchProfile.veryLooseProfile,
      );
      var ms = 1000;
      for (final paragraph in _offScript) {
        _feedUtterance(sim, startMs: ms, text: paragraph);
        ms += 4000;
      }
      expect(sim.events, isEmpty);
      expect(sim.line, 0);
      expect(sim.charOffset, 0);
    });
  });

  group('对照：真读必须照常推进', () {
    test('整篇真读逐段喂入：位置单调前进到篇尾', () {
      final sim = FollowSimulator(lines: _script);
      var ms = 1000;
      for (final paragraph in _script) {
        _feedUtterance(sim, startMs: ms, text: paragraph);
        ms += 4000;
      }
      expect(sim.line, _script.length - 1, reason: '真读必须跟到篇尾');
      for (final event in sim.events) {
        expect(event.rows, lessThanOrEqualTo(3), reason: '单次跳读不得超过 3 行');
      }
    });

    test('真读推进全部来自闸门/行内通道，没有重锚', () {
      final sim = FollowSimulator(lines: _script);
      var ms = 1000;
      for (final paragraph in _script) {
        _feedUtterance(sim, startMs: ms, text: paragraph);
        ms += 4000;
      }
      final channels = sim.events.map((e) => e.channel).toSet();
      expect(channels.contains('reanchor'), isFalse);
    });
  });

  group('边界：短文本与噪声文本', () {
    test('只有 1–2 个音节的噪声文本不推进（等待态）', () {
      final sim = FollowSimulator(lines: _script);
      for (var i = 0; i < 20; i++) {
        sim.onAsr(audioMs: 1000 + i * 200, text: '美国', isFinal: false);
      }
      expect(sim.events, isEmpty);
      expect(sim.line, 0);
      expect(sim.charOffset, 0);
    });

    test('纯口头语/重复音节不推进', () {
      final sim = FollowSimulator(lines: _script);
      for (var i = 0; i < 10; i++) {
        sim.onAsr(
          audioMs: 1000 + i * 300,
          text: '嗯嗯嗯嗯嗯嗯嗯嗯',
          isFinal: false,
        );
      }
      expect(sim.events, isEmpty);
      expect(sim.line, 0);
    });

    test('空文本与纯标点不推进', () {
      final sim = FollowSimulator(lines: _script);
      sim.onAsr(audioMs: 1000, text: '', isFinal: false);
      sim.onAsr(audioMs: 1200, text: '……——', isFinal: false);
      sim.onAsr(audioMs: 1400, text: '   ', isFinal: false);
      expect(sim.events, isEmpty);
      expect(sim.line, 0);
    });

    test('无关语音夹在真读分句之间（同一分句内）不改变最终位置', () {
      final sim = FollowSimulator(lines: _script);
      // 一条分句里前半真读、后半无关：锚点停在真读段内。
      final real = _script[1].substring(0, 18);
      _feedUtterance(sim, startMs: 1000, text: '$real${_offScript[0]}');
      expect(sim.line, 1);
      expect(sim.charOffset, lessThanOrEqualTo(real.length - 1));
    });
  });

  group('事件口径', () {
    test('任何推进事件的证据强度都满足页面门槛', () {
      final sim = FollowSimulator(lines: _script);
      var ms = 1000;
      for (final paragraph in _script) {
        _feedUtterance(sim, startMs: ms, text: paragraph);
        ms += 4000;
      }
      for (final event in sim.events) {
        expect(
          event.confidence,
          greaterThanOrEqualTo(MatchProfile.standardProfile.weakConfidence),
          reason: '推进事件的置信度必须过弱命中门槛',
        );
        expect(event.rows, lessThanOrEqualTo(3));
      }
    });

    test('无关语音期间不产生 matched 时间线事件', () {
      final sim = FollowSimulator(lines: _script);
      _feedUtterance(sim, startMs: 1000, text: _offScript[0]);
      expect(sim.matchedEvents, isEmpty);
    });
  });
}
