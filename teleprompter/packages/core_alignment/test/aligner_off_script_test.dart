import 'dart:math' as math;

import 'package:core_alignment/core_alignment.dart';
import 'package:test/test.dart';

/// 「别人说话误触发」修复的边界与场景验证。
///
/// 真机取证（2026-12-10，设备 `f37aa514`）：
/// - 全程无关语音（美国国会股票交易法案，与台本毫不相干）：101 条更新里 99 条
///   被判为命中，最高置信度 0.33（弱命中阈值 0.35、放宽态 0.27），只差 0.02；
/// - 「本人朗读 25 s → 别人插话」：跨越切换点的混合分句置信度 0.40–0.53，
///   插话期间页面又前进 1 行 + 44 字。
///
/// 修复 = 三道**不随档位/放宽态变化**的硬门槛：
/// - 文本级连续命中：路径上最长连续命中 `matchRun ≥ 4`（短文本 3）；
/// - 锚点级连续命中：以锚点结尾的连续命中 `anchorRun ≥ 3`（短文本 2）；
/// - 锚点硬上限：路径上跳过的台本 token ≤ `max(8, 0.3 × 音节数)`。
///
/// 判据是「命中成段还是零散」：真实朗读成段，无关语音只能撞上零散同音。

/// 真实台本（测试语料1，11 段 / 505 字）。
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

/// 页面层最低的推进门槛（standard 档弱命中阈值）：低于它任何通道都不会推进。
const _weakConfidence = 0.35;

void main() {
  group('门槛边界：文本级连续命中', () {
    test('长文本（≥8 音节）最长连续命中 3 → 拒绝', () {
      // 前 3 个音节真读（run 3），后 5 个音节与台本无关（只能插入）。
      final index = ScriptIndex.build(['甲乙丙丁戊己庚辛壬癸']);
      final engine = AlignEngine(index)..diagnostics = true;

      final result = engine.align('甲乙丙狗鸟马牛羊', currentLine: 0)!;
      expect(result.textSyllables, 8);
      expect(result.matched, isFalse, reason: '长文本要求 4 连击');
    });

    test('长文本最长连续命中 4 → 通过', () {
      final index = ScriptIndex.build(['甲乙丙丁戊己庚辛壬癸']);
      final engine = AlignEngine(index)..diagnostics = true;

      final result = engine.align('甲乙丙丁狗鸟马牛', currentLine: 0)!;
      expect(result.textSyllables, 8);
      expect(result.matched, isTrue);
      expect(result.matchRun, 4);
      expect(result.anchorRun, 4);
    });

    test('短文本（<8 音节）最长连续命中 3 → 通过（阈值随文本长度切换）', () {
      // 同一段真读，只把无关尾巴从 5 个音节减到 4 个：7 音节走短文本阈值 3。
      final index = ScriptIndex.build(['甲乙丙丁戊己庚辛壬癸']);
      final engine = AlignEngine(index)..diagnostics = true;

      final result = engine.align('甲乙丙狗鸟马牛', currentLine: 0)!;
      expect(result.textSyllables, 7);
      expect(result.matched, isTrue);
      expect(result.matchRun, 3);
    });

    test('短文本最长连续命中 2 → 拒绝', () {
      final index = ScriptIndex.build(['甲乙丙丁戊己庚辛壬癸']);
      final engine = AlignEngine(index)..diagnostics = true;

      final result = engine.align('甲乙狗鸟马牛', currentLine: 0)!;
      expect(result.textSyllables, 6);
      expect(result.matched, isFalse, reason: '短文本要求 3 连击');
    });
  });

  group('门槛边界：锚点级连续命中', () {
    // 台本在「甲乙丙丁」与「庚辛」之间放一个文本里没有的音节，
    // 让「庚辛」成为必须跳过 1 个 token 才能命中的尾巴（比整段插入更便宜）。
    ScriptIndex tailIndex() => ScriptIndex.build(['甲乙丙丁猫庚辛壬癸']);

    test('长文本锚点游程 2（文本级 4）→ 拒绝', () {
      final engine = AlignEngine(tailIndex())..diagnostics = true;

      final result = engine.align('甲乙丙丁庚辛狗鸟马牛', currentLine: 0)!;
      expect(result.textSyllables, 10);
      expect(result.matched, isFalse, reason: '锚点落在 2 连击上，长文本要求 3');
    });

    test('长文本锚点游程 3 → 通过', () {
      final engine = AlignEngine(tailIndex())..diagnostics = true;

      final result = engine.align('甲乙丙丁庚辛壬狗鸟马', currentLine: 0)!;
      expect(result.textSyllables, 10);
      expect(result.matched, isTrue);
      expect(result.anchorRun, 3);
      expect(result.matchRun, 4, reason: '文本级游程仍由最长的「甲乙丙丁」决定');
    });

    test('短文本锚点游程 2 → 通过（短文本只要求 2）', () {
      final engine = AlignEngine(tailIndex())..diagnostics = true;

      final result = engine.align('甲乙丙丁庚辛', currentLine: 0)!;
      expect(result.textSyllables, 6);
      expect(result.matched, isTrue);
      expect(result.anchorRun, 2);
    });
  });

  group('门槛边界：锚点硬上限', () {
    test('跳过的台本 token 恰好等于余量 → 通过', () {
      // 10 个音节、余量 max(8, 3)=8：跳过 8 个台本 token。
      final index = ScriptIndex.build(['零' * 8 + '数据接口稳定运行正常']);
      final engine = AlignEngine(index)..diagnostics = true;

      final result = engine.align('数据接口稳定运行正常', currentLine: 0)!;
      expect(result.matched, isTrue);
      final skipped = result.anchorToken -
          result.windowStartToken +
          1 -
          result.textSyllables;
      expect(skipped, 8);
    });

    test('跳过的台本 token 比余量多 1 → 拒绝', () {
      final index = ScriptIndex.build(['零' * 9 + '数据接口稳定运行正常']);
      final engine = AlignEngine(index)..diagnostics = true;

      final result = engine.align('数据接口稳定运行正常', currentLine: 0)!;
      expect(result.matched, isFalse, reason: '跳过 9 个 token，余量只有 8');
    });

    test('长文本按 30% 给余量', () {
      // 40 个音节、余量 12：跳过 12 个通过，跳过 13 个拒绝。
      final units = <String>[
        for (var i = 0; i < 40; i++)
          String.fromCharCode(0x4e00 + (i * 37) % 2000),
      ];
      final spoken = units.join();
      final ok = AlignEngine(ScriptIndex.build(['零' * 12 + spoken]))
        ..diagnostics = true;
      final blocked = AlignEngine(ScriptIndex.build(['零' * 13 + spoken]))
        ..diagnostics = true;

      expect(ok.align(spoken, currentLine: 0)!.matched, isTrue);
      expect(blocked.align(spoken, currentLine: 0)!.matched, isFalse);
    });
  });

  group('真实语料：无关语音不构成证据', () {
    test('整段无关语音逐片对齐：不得产生页面会推进的结果', () {
      final index = ScriptIndex.build(_script);
      var worst = 0.0;
      var chunks = 0;
      for (final paragraph in _offScript) {
        for (var start = 0; start < paragraph.length; start += 6) {
          final end = math.min(paragraph.length, start + 24);
          final chunk = paragraph.substring(start, end);
          final engine = AlignEngine(index)..diagnostics = true;
          final result = engine.align(chunk, currentLine: 0);
          chunks++;
          if (result == null || !result.matched) continue;
          worst = math.max(worst, result.confidence);
          expect(
            result.confidence,
            lessThan(_weakConfidence),
            reason: '无关片段「$chunk」拿到可推进的置信度 ${result.confidence}',
          );
        }
      }
      expect(chunks, greaterThan(20), reason: '用例必须覆盖足够多的片段');
      expect(worst, lessThan(_weakConfidence));
    });

    test('整段无关语音逐片对齐：任何片段都不得越过文本级游程门槛', () {
      final index = ScriptIndex.build(_script);
      for (final paragraph in _offScript) {
        for (var start = 0; start < paragraph.length; start += 6) {
          final end = math.min(paragraph.length, start + 24);
          final chunk = paragraph.substring(start, end);
          final engine = AlignEngine(index)..diagnostics = true;
          final result = engine.align(chunk, currentLine: 0);
          if (result == null || !result.matched) continue;
          final required = result.textSyllables < AlignEngine.shortTextSyllables
              ? AlignEngine.minMatchRunShort
              : AlignEngine.minMatchRun;
          expect(result.matchRun, greaterThanOrEqualTo(required));
          expect(result.anchorRun, greaterThanOrEqualTo(required - 1));
        }
      }
    });

    test('对照：本人朗读同一台本必须命中且置信度足够', () {
      final index = ScriptIndex.build(_script);
      // 取第 2 段（长句）从行首开始的 24 个字，窗口起点就在该行行首。
      final spoken = _script[1].substring(0, 24);
      final engine = AlignEngine(index)..diagnostics = true;

      final result = engine.align(spoken, currentLine: 1)!;
      expect(result.matched, isTrue, reason: '真读不能被门槛误杀');
      expect(result.confidence, greaterThanOrEqualTo(_weakConfidence));
      expect(result.anchorLine, 1);
      expect(result.anchorCharOffset, greaterThanOrEqualTo(18));
    });
  });

  group('护栏：重复短语在识别变形下仍不得重锚（R18/D1）', () {
    /// 重复短语台本：line 0 与 line 3 以同一句开头，行长 13–23 音节
    /// （≥14 音节是重锚可移动的必要条件）。
    const repeatScript = <String>[
      '各位来宾大家好今天我要讲的是第一部分关于稳定性。',
      '这一段讲的是背景材料和现有方案的不足之处。',
      '下面我们来看具体的实现细节和关键指标。',
      '各位来宾大家好今天我要讲的是第二部分关于成本。',
      '这一段讲的是成本构成和优化空间。',
      '最后我们总结一下今天的内容。',
    ];
    const phrase = '各位来宾大家好今天我要讲的是';

    /// 近音替换表：模拟真实 ASR 的**声学近音**错误（各→格、位→为、宾→兵…）。
    const nearHomophone = <String, String>{
      '各': '格',
      '位': '为',
      '来': '莱',
      '宾': '兵',
      '大': '达',
      '家': '加',
      '好': '号',
      '今': '金',
      '天': '添',
      '我': '握',
      '要': '耀',
      '讲': '奖',
      '的': '得',
      '是': '事',
    };

    /// 每隔 [interval] 个字替换 1 个字（变形**均匀分布**在整条短语上）。
    String corrupt(int interval) {
      if (interval <= 0) return phrase;
      final chars = phrase.split('');
      for (var i = interval - 1; i < chars.length; i += interval) {
        final sub = nearHomophone[chars[i]];
        if (sub != null) chars[i] = sub;
      }
      return chars.join();
    }

    /// 真读 line 0 的短语 → 噪声制造连续未命中 → 再喂一遍（可能被变形）。
    /// 断言：不得重锚、锚点停在 line 0。
    void expectBlocked(int interval, String label) {
      final engine = AlignEngine(ScriptIndex.build(repeatScript));
      // 真读第一遍：锚点窗口命中，把这句话记进文本记忆。
      final first = engine.align(phrase, currentLine: 0, isFinal: true)!;
      expect(first.matched, isTrue, reason: '第一遍真读必须命中');

      // 噪声：制造连续未命中，触发重锚扫描。
      for (var i = 0; i < AlignEngine.reanchorAfterMisses + 2; i++) {
        engine.align('嗯嗯啊啊这个那个', currentLine: 0, isFinal: true);
      }

      // 第二遍：同一句话（可能被 ASR 变形）。
      final second =
          engine.align(corrupt(interval), currentLine: 0, isFinal: true)!;
      expect(
        second.reanchored,
        isFalse,
        reason: '$label：重复短语不得重锚到后面的重复处（line 3）',
      );
      expect(second.anchorLine, 0, reason: '$label：锚点必须停在 line 0');
    }

    test('无变形：重复短语不得重锚', () {
      expectBlocked(0, '每 0 字错 1 字');
    });

    test('均匀变形每 6 字错 1 字：仍不得重锚', () {
      expectBlocked(6, '每 6 字错 1 字');
    });

    test('均匀变形每 4 字错 1 字：仍不得重锚', () {
      expectBlocked(4, '每 4 字错 1 字');
    });

    test('均匀变形每 3 字错 1 字：仍不得重锚', () {
      expectBlocked(3, '每 3 字错 1 字');
    });

    test('均匀变形每 2 字错 1 字：仍不得重锚', () {
      expectBlocked(2, '每 2 字错 1 字');
    });

    test('对照：从未读过的行中段仍能重锚（判重不得饱和）', () {
      // 预热 4 行后前向跳到从未读过的 line 6 行中段：必须仍能重锚。
      // 这条守住「按模糊等价类判重不会退化成读音并集饱和」。
      final index = ScriptIndex.build(_script);
      final engine = AlignEngine(index);
      for (var line = 0; line < 4; line++) {
        engine.align(_script[line], currentLine: line, isFinal: true);
      }
      for (var i = 0; i < AlignEngine.reanchorAfterMisses + 2; i++) {
        engine.align('嗯嗯啊啊这个那个', currentLine: 3, isFinal: true);
      }
      final start = index.startTokenOfLine(6);
      final mid =
          index.tokens.sublist(start + 10, start + 24).map((t) => t.raw).join();

      // 重锚要求同一落点连续两次：第一次只给建议行，第二次才确认。
      final first = engine.align(mid, currentLine: 3, isFinal: true)!;
      expect(first.reanchored, isFalse, reason: '第一次重锚尝试只给建议行');
      expect(first.suggestedLine, 6);

      final second = engine.align(mid, currentLine: 3, isFinal: true)!;
      expect(
        second.reanchored,
        isTrue,
        reason: '从未读过的行中段必须仍能重锚（判重饱和会让重锚整段失效）',
      );
      expect(second.anchorLine, 6);
    });
  });

  group('护栏：预筛不得把锚点推到重复段落（R20/D6）', () {
    /// line 0 与 line 3 全文相同（重复短语台本）。
    const repeatScript = <String>[
      '各位来宾大家好今天我要讲的是第一部分关于稳定性。',
      '这一段讲的是背景材料和现有方案的不足之处。',
      '下面我们来看具体的实现细节和关键指标。',
      '各位来宾大家好今天我要讲的是第一部分关于稳定性。',
      '这一段讲的是成本构成和优化空间。',
      '最后我们总结一下今天的内容。',
    ];
    const phrase = '各位来宾大家好今天我要讲的是';

    /// 锚点已走过第一处（line 0）时，重读第一处的文本：预筛不得把锚点推到
    /// line 3 的重复处。
    ///
    /// 真机 R1/R1b 复现：锚点在 line 1 时重读 line 0，预筛命中 line 3，
    /// 轨迹 0→1→2→3。
    void expectNotPushedToRepeat(int currentLine) {
      final engine = AlignEngine(ScriptIndex.build(repeatScript));
      // 先真读 line 0，让它进入「已锚定行」。
      final first =
          engine.align(repeatScript[0], currentLine: 0, isFinal: true)!;
      expect(first.matched, isTrue);

      // 朗读者在 currentLine 重读第一处的文本。
      final result = engine.align(phrase, currentLine: currentLine)!;
      expect(
        result.source,
        isNot(AlignSource.prescreen),
        reason: '重复短语不得让预筛接管（currentLine=$currentLine）',
      );
      expect(
        result.anchorLine,
        lessThan(3),
        reason: '锚点不得被推到 line 3 的重复处（currentLine=$currentLine）',
      );
    }

    test('锚点在 line 1 时重读第一处：预筛不得接管', () {
      expectNotPushedToRepeat(1);
    });

    test('锚点在 line 2 时重读第一处：预筛不得接管', () {
      expectNotPushedToRepeat(2);
    });

    test('候选行就是刚锚定的那一行时不得被判重（正常推进）', () {
      // 预筛的窗口起点是「上一条更新推进前」的阅读位置，会滞后于锚点，
      // 候选行常常就是刚被锚定的那一行。拿它跟自己比永远 100% 重合，
      // 会把正常推进全部判死——必须排除自身。
      final engine = AlignEngine(ScriptIndex.build(repeatScript));
      engine.align(repeatScript[1], currentLine: 0, isFinal: true);
      // 现在 line 1 已锚定；再从 line 0 的窗口起点喂 line 1 的文本。
      final result = engine.align(repeatScript[1], currentLine: 0)!;
      expect(result.matched, isTrue, reason: '候选行等于已锚定行时不得判重');
      expect(result.anchorLine, 1);
    });

    test('对照：台本无重复时预筛正常接管', () {
      const noRepeat = <String>[
        '各位来宾大家好今天我要讲的是第一部分关于稳定性。',
        '这一段讲的是背景材料和现有方案的不足之处。',
        '下面我们来看具体的实现细节和关键指标。',
        '第三部分我们讨论成本构成和优化空间以及后续安排。',
        '这一段讲的是成本构成和优化空间。',
        '最后我们总结一下今天的内容。',
      ];
      final engine = AlignEngine(ScriptIndex.build(noRepeat));
      engine.align(noRepeat[0], currentLine: 0, isFinal: true);
      final result = engine.align(noRepeat[1], currentLine: 0)!;
      expect(result.matched, isTrue);
      expect(result.anchorLine, 1, reason: '无重复台本的预筛跨行必须仍生效');
    });
  });

  group('护栏：门槛放宽不得放行无关语料（R17/D6）', () {
    /// 长文本口径（≥[AlignEngine.shortTextSyllables] 个音节）是真实分句的
    /// 主形态：一条分句只要说到 8 个音节以上就走这条路。
    ///
    /// 离线穷举（r14 取证）：真机无关语料 4808 个 m≥8 切片 × 全台本全部窗口
    /// 起点，**matched 次数为 0**。这条断言把它钉成回归护栏——后续任何门槛
    /// 放宽（`minMatchRun` / `minAnchorRun` / `minSkipAllowance` /
    /// `skipAllowanceRatio` / `minScore`）只要让任何一个长无关切片重新命中，
    /// 这里立刻变红。
    ///
    /// 口径说明：只穷举「流式前缀」而不是全部滑窗，行内偏移按步长 3 抽样，
    /// 以便在单测时间内跑完；离线全量穷举的结果与该抽样一致（0 命中）。
    test('长文本（m≥8）无关切片在任意窗口起点都不得命中', () {
      final index = ScriptIndex.build(_script);
      const normalizer = Normalizer();
      var slices = 0;
      final hits = <String>[];

      for (final paragraph in _offScript) {
        for (var k = 1; k <= paragraph.length; k++) {
          final slice = paragraph.substring(0, k);
          final asr = normalizer.normalize(slice);
          if (asr.length < AlignEngine.shortTextSyllables) continue;
          slices++;
          for (var line = 0; line < index.lineCount; line++) {
            final start = index.startTokenOfLine(line);
            final end = index.endTokenOfLine(line);
            for (var tok = start; tok < end; tok += 3) {
              final engine =
                  AlignEngine.fromProfile(index, MatchProfile.standardProfile);
              final result = engine.align(
                slice,
                currentLine: line,
                currentCharOffset: index.tokens[tok].srcStart,
              );
              if (result != null && result.matched) {
                hits.add('line=$line tok=$tok m=${asr.length} '
                    'conf=${result.confidence.toStringAsFixed(3)} '
                    'src=${result.source.name} '
                    'text="${slice.length > 16 ? slice.substring(slice.length - 16) : slice}"');
              }
            }
          }
        }
      }

      expect(slices, greaterThan(100), reason: '用例必须覆盖足够多的长切片');
      expect(
        hits,
        isEmpty,
        reason: '长文本无关切片命中了 ${hits.length} 次，'
            '门槛被放宽到能放行无关语音：\n${hits.take(5).join("\n")}',
      );
    });

    /// 短文本（3–7 音节）走 `minMatchRunShort = 3`，无关切片**能**在特定窗口
    /// 起点命中（离线取证：m=3 最高 0.967，m=4–7 最高 0.54–0.74）。
    ///
    /// 这不是缺陷：这些窗口起点要求阅读位置正好落在那几处，真实链路里锚点
    /// 窗口起点由阅读位置决定，够不到。页面层验证（`tool/eval` 的
    /// `off_script_injection_test.dart`）确认无关语料流式喂入产生 0 个推进
    /// 事件。这里把「短文本的已知残余」显式记下来，避免后续误以为短文本也
    /// 有零命中保证。
    test('短文本（3–7 音节）无关切片可能命中——已知残余，页面层兜底', () {
      final index = ScriptIndex.build(_script);
      const normalizer = Normalizer();
      var matched = 0;
      var worst = 0.0;
      for (final paragraph in _offScript) {
        for (var k = 3; k <= paragraph.length && k <= 7; k++) {
          final slice = paragraph.substring(0, k);
          final asr = normalizer.normalize(slice);
          if (asr.isEmpty || asr.length >= AlignEngine.shortTextSyllables) {
            continue;
          }
          for (var line = 0; line < index.lineCount; line++) {
            final start = index.startTokenOfLine(line);
            final end = index.endTokenOfLine(line);
            for (var tok = start; tok < end; tok += 3) {
              final engine =
                  AlignEngine.fromProfile(index, MatchProfile.standardProfile);
              final result = engine.align(
                slice,
                currentLine: line,
                currentCharOffset: index.tokens[tok].srcStart,
              );
              if (result == null || !result.matched) continue;
              matched++;
              worst = math.max(worst, result.confidence);
              // 短文本命中仍必须满足短文本门槛本身。
              expect(result.matchRun,
                  greaterThanOrEqualTo(AlignEngine.minMatchRunShort));
              expect(result.anchorRun,
                  greaterThanOrEqualTo(AlignEngine.minAnchorRunShort));
            }
          }
        }
      }
      // 记录当前基线：命中数与最高置信度。数值变化说明门槛被改动。
      expect(matched, greaterThan(0), reason: '基线预期短文本存在命中（若为 0 说明语料或口径变了）');
      expect(worst, lessThan(1.0));
    });
  });

  group('混合分句：真读与无关语音拼接', () {
    final realHead = _script[1].substring(0, 20);
    final realTail = _script[1].substring(20, 40);
    final off = _offScript[1].substring(0, 20);

    test('真读 + 无关尾巴：锚点不得越过真读段', () {
      final engine = AlignEngine(ScriptIndex.build(_script))
        ..diagnostics = true;
      final result = engine.align('$realHead$off', currentLine: 1)!;
      if (result.matched) {
        expect(
          result.anchorCharOffset,
          lessThanOrEqualTo(realHead.length - 1),
          reason: '锚点不得被无关尾巴推过真读段',
        );
        expect(
            result.anchorRun, greaterThanOrEqualTo(AlignEngine.minAnchorRun));
      }
    });

    test('无关开头 + 真读尾巴：锚点必须落在真读段', () {
      final engine = AlignEngine(ScriptIndex.build(_script))
        ..diagnostics = true;
      final result = engine.align('$off$realTail', currentLine: 1)!;
      expect(result.matched, isTrue, reason: '真读段必须仍能命中');
      expect(
        result.anchorCharOffset,
        greaterThanOrEqualTo(20),
        reason: '锚点必须落在真读段内，不能被无关开头带偏',
      );
    });

    test('真读 + 无关 + 真读：锚点落在第二段真读内，不被无关段带偏', () {
      final engine = AlignEngine(ScriptIndex.build(_script))
        ..diagnostics = true;
      // 两段真读在台本里相邻（0–19、20–39），中间夹 20 个无关音节：
      // 无关段只能按插入处理，锚点必须落在第二段真读里，既不被无关段拖走，
      // 也不越过真读末尾。
      final result = engine.align('$realHead$off$realTail', currentLine: 1)!;
      expect(result.matched, isTrue);
      expect(result.anchorCharOffset, inInclusiveRange(20, 39));
    });
  });

  group('边界输入', () {
    test('少于 3 个音节仍是「等待」，不参与任何门槛', () {
      final engine = AlignEngine(ScriptIndex.build(_script));
      final result = engine.align('美国', currentLine: 0)!;
      expect(result.pending, isTrue);
      expect(result.matched, isFalse);
    });

    test('只有标点/空白：归一化后为空，不产生结果', () {
      final engine = AlignEngine(ScriptIndex.build(_script));
      expect(engine.align('……——', currentLine: 0), isNull);
    });

    test('纯口头语（重复音节）不命中', () {
      final engine = AlignEngine(ScriptIndex.build(_script))
        ..diagnostics = true;
      final result = engine.align('嗯嗯嗯嗯嗯嗯嗯嗯', currentLine: 0);
      expect(result == null || !result.matched, isTrue);
    });

    test('真读漏读英文术语：尾巴 2 连击不计入锚点（已知取舍）', () {
      // 台本「提交季度SEC报告」，说话人漏读 SEC：锚点落在「报告」上，
      // 锚点游程只有 2（前面隔着一次台本删除），低于长文本阈值 3，
      // 因此这条更新不计入锚点——宁可少跟 2 个字，也不让锚点落在弱证据上。
      final index = ScriptIndex.build(_script);
      final engine = AlignEngine(index)..diagnostics = true;
      const spoken = '推迟向美国证券交易委员会提交季度报告';
      final offset = _script[9].indexOf('推迟向美国');
      expect(offset, greaterThan(0));

      final result =
          engine.align(spoken, currentLine: 9, currentCharOffset: offset)!;
      expect(result.matched, isFalse, reason: '锚点游程 2 < 3');
    });

    test('同一分句在漏读之前必须命中（门槛只扣掉尾巴，不卡住整句）', () {
      final index = ScriptIndex.build(_script);
      final engine = AlignEngine(index)..diagnostics = true;
      const spoken = '推迟向美国证券交易委员会提交季度';
      final offset = _script[9].indexOf('推迟向美国');

      final result =
          engine.align(spoken, currentLine: 9, currentCharOffset: offset)!;
      expect(result.matched, isTrue);
      expect(result.anchorLine, 9);
      expect(result.anchorCharOffset, _script[9].indexOf('度'));
      expect(result.confidence, greaterThanOrEqualTo(_weakConfidence));
      expect(result.anchorRun, greaterThanOrEqualTo(AlignEngine.minAnchorRun));
    });

    test('漏读英文术语后的下一条分句能接上（不会累积卡死）', () {
      // 上一页锚点停在「度」，下一条分句读到下一段：前缀跳过在免费额度内，
      // 仍然必须命中——门槛扣掉的只是上一条分句的尾巴，不会累积成卡死。
      final index = ScriptIndex.build(_script);
      final engine = AlignEngine(index)..diagnostics = true;
      final start = _script[9].indexOf('度');

      final result = engine.align(
        _script[10],
        currentLine: 9,
        currentCharOffset: start,
      )!;
      expect(result.matched, isTrue);
      expect(result.anchorLine, 10);
      expect(result.anchorRun, greaterThanOrEqualTo(AlignEngine.minAnchorRun));
    });

    test('同一输入重复对齐结果一致（无随机性）', () {
      final index = ScriptIndex.build(_script);
      final a = AlignEngine(index)..diagnostics = true;
      final b = AlignEngine(index)..diagnostics = true;
      final ra = a.align(_offScript[1], currentLine: 0);
      final rb = b.align(_offScript[1], currentLine: 0);
      expect(ra?.matched, rb?.matched);
      expect(ra?.confidence, rb?.confidence);
      expect(ra?.anchorToken, rb?.anchorToken);
    });
  });

  group('不变量', () {
    test('任何被接受的结果都满足三道门槛', () {
      final cases = <List<Object>>[
        [_script, _offScript[0]],
        [_script, _offScript[1]],
        [_script, _offScript[2]],
        [_script, '${_script[1].substring(0, 20)}${_offScript[1]}'],
        [_script, _script[1]],
        [_script, _script[9]],
        [
          ['甲乙丙丁戊己庚辛壬癸'],
          '甲乙丙狗鸟马牛羊'
        ],
        [
          ['甲乙丙丁猫庚辛壬癸'],
          '甲乙丙丁庚辛狗鸟马牛'
        ],
        [
          ['零' * 12 + '数据接口稳定运行正常'],
          '数据接口稳定运行正常'
        ],
        [_script, '美国众议员布莱恩'],
        [_script, '法案接下来将提交参议院审议'],
      ];
      for (var i = 0; i < cases.length; i++) {
        final script = cases[i][0] as List<String>;
        final text = cases[i][1] as String;
        final engine = AlignEngine(ScriptIndex.build(script))
          ..diagnostics = true;
        final result = engine.align(text, currentLine: 0);
        if (result == null || !result.matched) continue;

        final m = result.textSyllables;
        final requiredRun = m < AlignEngine.shortTextSyllables
            ? AlignEngine.minMatchRunShort
            : AlignEngine.minMatchRun;
        final requiredAnchor = m < AlignEngine.shortTextSyllables
            ? AlignEngine.minAnchorRunShort
            : AlignEngine.minAnchorRun;
        expect(result.matchRun, greaterThanOrEqualTo(requiredRun),
            reason: '用例 $i：文本级游程 ${result.matchRun} < $requiredRun');
        expect(result.anchorRun, greaterThanOrEqualTo(requiredAnchor),
            reason: '用例 $i：锚点级游程 ${result.anchorRun} < $requiredAnchor');
        expect(result.anchorRun, lessThanOrEqualTo(result.matchRun),
            reason: '用例 $i：锚点游程不可能超过文本级最长游程');

        final skipped = result.anchorToken - result.windowStartToken + 1 - m;
        final allowance = math.max(
          AlignEngine.minSkipAllowance,
          (m * AlignEngine.skipAllowanceRatio).floor(),
        );
        expect(skipped, lessThanOrEqualTo(allowance),
            reason: '用例 $i：跳过 $skipped 个台本 token，余量 $allowance');
        expect(result.confidence, greaterThan(0));
      }
    });

    test('门槛常量关系：短文本阈值不高于长文本阈值', () {
      expect(AlignEngine.minMatchRunShort,
          lessThanOrEqualTo(AlignEngine.minMatchRun));
      expect(AlignEngine.minAnchorRunShort,
          lessThanOrEqualTo(AlignEngine.minAnchorRun));
      expect(AlignEngine.shortTextSyllables,
          greaterThan(AlignEngine.pendingMinSyllables));
      expect(AlignEngine.minSkipAllowance,
          greaterThanOrEqualTo(AlignEngine.freePrefixTokens));
    });
  });
}
