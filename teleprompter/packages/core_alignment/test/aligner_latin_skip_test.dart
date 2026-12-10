import 'package:core_alignment/core_alignment.dart';
import 'package:test/test.dart';

/// 「台本含英文术语且被漏读」的边界与场景验证。
///
/// 已知取舍（见 `docs/testing/records/20261210-voice-follow-jump-fix.md` §6）：
/// 台本「提交季度SEC报告」被读成「提交季度报告」时，锚点落在「报告」上，
/// 锚点级连续命中只有 2（前面隔着一次台本删除），低于长文本阈值 3，
/// 该次更新不计入锚点。本文件把这条取舍的边界钉死，并验证它不会累积成卡死。
///
/// 同时覆盖算法审视中确认的几处归一化行为（全角字符、连字符术语、
/// 三位以上数字的读法），避免后续改动在无声中改变口径。

/// 术语在句中：尾巴长度决定锚点级游程。
const _midTermLine = '本季度提交SEC报告的说明';

AlignEngine _engine(List<String> lines) =>
    AlignEngine(ScriptIndex.build(lines))..diagnostics = true;

void main() {
  group('术语漏读：尾巴长度与锚点级游程', () {
    test('尾巴 3 音节 → 通过，锚点落在尾巴末尾', () {
      final engine = _engine([_midTermLine]);
      // 漏读 SEC，尾巴「报告的」= 3 连击；后面补 3 个无关音节把文本拉到长文本。
      final result = engine.align('本季度提交报告的猫狗鸟', currentLine: 0)!;

      expect(result.matched, isTrue);
      expect(result.textSyllables, 11);
      expect(result.anchorRun, 3);
      expect(result.matchRun, greaterThanOrEqualTo(5),
          reason: '前缀「本季度提交」是 5 连击');
      expect(result.anchorCharOffset, _midTermLine.indexOf('的'));
    });

    test('尾巴 2 音节 → 拒绝（已知取舍）', () {
      final engine = _engine([_midTermLine]);
      final result = engine.align('本季度提交报告猫狗鸟', currentLine: 0)!;

      expect(result.textSyllables, 10);
      expect(result.matched, isFalse, reason: '锚点游程 2 < 长文本阈值 3');
    });

    test('尾巴 1 音节 → 代价打平，锚点取最靠前的落点（不推进到歧义区）', () {
      final engine = _engine([_midTermLine]);
      // 「跳过 SEC + 命中报」与「整体插入尾巴」代价相同（1 删除 + 4 插入 = 5），
      // 打平时取最靠前的落点：锚点停在「交」，尾巴不被计入。
      final result = engine.align('本季度提交报猫狗鸟马', currentLine: 0)!;

      expect(result.textSyllables, 10);
      expect(result.matched, isTrue);
      expect(result.anchorCharOffset, 4, reason: '锚点停在术语之前');
      expect(result.anchorRun, 5);
    });

    test('代价打平时锚点取最靠前的落点（不变量）', () {
      // 同一条文本在「命中尾巴」与「插入尾巴」代价相同时，必须选靠前的锚点。
      final engine = _engine([_midTermLine]);
      final result = engine.align('本季度提交报猫狗鸟马', currentLine: 0)!;
      expect(result.anchorToken, 4);
      expect(result.spanCost, closeTo(5, 1e-9));
    });

    test('同一段真读，短文本（<8 音节）尾巴 2 音节即可通过', () {
      final engine = _engine([_midTermLine]);
      // 7 个音节走短文本阈值（锚点游程 ≥2）。
      final result = engine.align('本季度提交报告', currentLine: 0)!;

      expect(result.textSyllables, 7);
      expect(result.matched, isTrue);
      expect(result.anchorRun, 2);
    });

    test('术语漏读不改变置信度口径：只记 1 次台本删除', () {
      final engine = _engine([_midTermLine]);
      final result = engine.align('本季度提交报告的说明', currentLine: 0)!;

      expect(result.matched, isTrue);
      expect(result.spanCost, closeTo(1, 1e-9), reason: '漏读 1 个术语 = 1 次删除');
      expect(result.confidence, closeTo(1 - 1 / 10, 1e-9));
    });
  });

  group('术语漏读：术语所在位置', () {
    test('术语在句尾 → 锚点停在术语之前', () {
      final engine = _engine(['本季度提交SEC']);
      final result = engine.align('本季度提交', currentLine: 0)!;

      expect(result.matched, isTrue);
      expect(result.anchorCharOffset, 4, reason: '锚点是「交」，术语之后的尾巴为空');
      expect(result.anchorRun, 5);
    });

    test('术语在句首 → 锚点是后续连续命中', () {
      final engine = _engine(['SEC报告已经提交给交易所']);
      final result = engine.align('报告已经提交给交易所', currentLine: 0)!;

      expect(result.matched, isTrue);
      expect(result.anchorRun, 10);
      expect(result.anchorCharOffset, 'SEC报告已经提交给交易所'.indexOf('所'));
    });

    test('术语在句首且后续只有 2 个音节 → 等待态（少于 3 个音节）', () {
      final engine = _engine(['SEC报告']);
      final result = engine.align('报告', currentLine: 0)!;

      expect(result.pending, isTrue);
      expect(result.matched, isFalse);
    });
  });

  group('术语被读成其它形式', () {
    test('术语读成中文近音（SEC → 赛克）→ 尾巴足够长仍通过', () {
      final engine = _engine([_midTermLine]);
      final result = engine.align('本季度提交赛克报告的说明', currentLine: 0)!;

      expect(result.matched, isTrue);
      expect(result.anchorRun, 5, reason: '尾巴「报告的说明」成段');
      expect(result.spanCost, greaterThanOrEqualTo(1));
    });

    test('术语被拆成字母且在术语表中（SDK）→ 识别侧合并成 1 个 token', () {
      final engine = _engine(['提交SDK之后的结果']);
      final result = engine.align('提交 S D K 之后的结果', currentLine: 0)!;

      expect(result.matched, isTrue);
      expect(result.anchorRun, greaterThanOrEqualTo(5));
      // 拉丁 token 没有声调，命中记 toneMismatchCost（0.1）而不是 0。
      expect(result.spanCost, closeTo(0, 1e-9),
          reason: '合并后与台本 1:1 对齐，拉丁命中不记声调惩罚');
    });

    test('术语被拆成字母但不在术语表中（SEC）→ 缩写合并后同样 1:1 对齐', () {
      // 连续单字母 token 两侧对称合并（`S E C` → `sec`），不再依赖术语表。
      final engine = _engine([_midTermLine]);
      final merged = engine.align('本季度提交SEC报告的说明', currentLine: 0)!;
      final split = engine.align('本季度提交 S E C 报告的说明', currentLine: 0)!;

      expect(merged.matched, isTrue);
      expect(split.matched, isTrue);
      expect(split.spanCost, closeTo(merged.spanCost, 1e-9));
      expect(split.anchorCharOffset, merged.anchorCharOffset);
    });

    test('术语完全没读且尾巴为 0 → 整条只有前缀，锚点停在术语之前', () {
      final engine = _engine(['本季度提交SEC']);
      final result = engine.align('本季度提交', currentLine: 0)!;
      expect(result.anchorCharOffset, 4);
    });
  });

  group('多个术语与锚点硬上限', () {
    test('两个术语都被漏读 → 通过，跳过数 = 2', () {
      final engine = _engine(['提交SDK和API之后的结果']);
      final result = engine.align('提交和之后的结果', currentLine: 0)!;

      expect(result.matched, isTrue);
      final skipped = result.anchorToken -
          result.windowStartToken +
          1 -
          result.textSyllables;
      expect(skipped, 2);
      expect(result.anchorRun, 5);
    });

    test('一行 10 个术语全部漏读 → 硬上限拒绝（漏读太多，对齐不可信）', () {
      const line = '甲SDK乙API丙JSON丁XML戊CSS己HTML庚SQL辛HTTP壬URL癸';
      final engine = _engine([line]);
      final result = engine.align('甲乙丙丁戊己庚辛壬癸', currentLine: 0)!;

      expect(result.textSyllables, 10);
      expect(result.matched, isFalse, reason: '跳过 10 个台本 token > 余量 8');
    });

    test('漏读计入跳过数（不变量）', () {
      final engine = _engine(['提交SDK和API之后的结果']);
      final result = engine.align('提交和之后的结果', currentLine: 0)!;
      if (result.matched) {
        final m = result.textSyllables;
        final skipped = result.anchorToken - result.windowStartToken + 1 - m;
        final allowance = AlignEngine.minSkipAllowance > (m * 0.3).floor()
            ? AlignEngine.minSkipAllowance
            : (m * AlignEngine.skipAllowanceRatio).floor();
        expect(skipped, lessThanOrEqualTo(allowance));
      }
    });
  });

  group('持续漏读不累积成卡死', () {
    test('连续 3 条分句各漏读一个术语：锚点仍逐条前进', () {
      const lines = [
        '本季度提交SEC报告的说明',
        '审核通过API接口完成',
        '结果写入JSON文件里',
      ];
      final engine = _engine(lines);
      // 模拟页面：每条分句的窗口起点 = 上一条推进后的阅读位置。
      var line = 0;
      var charOffset = 0;
      final anchors = <int>[];
      for (final spoken in [
        '本季度提交报告的说明',
        '审核通过接口完成',
        '结果写入文件里',
      ]) {
        final result = engine.align(
          spoken,
          currentLine: line,
          currentCharOffset: charOffset,
          isFinal: true,
        )!;
        expect(result.matched, isTrue, reason: '「$spoken」必须命中');
        line = result.anchorLine;
        charOffset = result.anchorCharOffset;
        anchors.add(result.anchorToken);
      }

      expect(anchors[0], lessThan(anchors[1]));
      expect(anchors[1], lessThan(anchors[2]), reason: '锚点必须单调前进');
      expect(line, 2, reason: '最后一条分句必须走到第 3 行');
    });

    test('漏读分句与正常分句交替：位置持续前进', () {
      const lines = [
        '本季度提交SEC报告的说明',
        '审核通过API接口完成',
      ];
      final engine = _engine(lines);
      var line = 0;
      var charOffset = 0;
      for (final spoken in [
        '本季度提交报告的说明', // 漏读
        '审核通过API接口完成', // 正常
      ]) {
        final result = engine.align(
          spoken,
          currentLine: line,
          currentCharOffset: charOffset,
          isFinal: true,
        )!;
        expect(result.matched, isTrue, reason: '「$spoken」必须命中');
        line = result.anchorLine;
        charOffset = result.anchorCharOffset;
      }
      expect(line, 1);
    });

    test('上一条因尾巴过短被拒，下一条从页面锚点继续仍能命中', () {
      const line = '本季度提交SEC报告的说明已经提交给交易所';
      final engine = _engine([line]);
      // 第一条：锚点推进到「交」。
      final first = engine.align('本季度提交', currentLine: 0)!;
      expect(first.matched, isTrue);
      final pageChar = first.anchorCharOffset;

      // 第二条：漏读 SEC 且尾巴只有 2 音节 → 长文本下被锚点游程门槛拒掉。
      final rejected = engine.align(
        '报告猫狗鸟马牛',
        currentLine: 0,
        currentCharOffset: pageChar,
      )!;
      expect(rejected.matched, isFalse, reason: '尾巴 2 连击 < 3');

      // 第三条：从同一页面锚点继续，把整段读完 → 必须命中（不累积卡死）。
      final next = engine.align(
        '报告的说明已经提交给交易所',
        currentLine: 0,
        currentCharOffset: pageChar,
        isFinal: true,
      )!;
      expect(next.matched, isTrue, reason: '被拒之后下一条分句不能卡死');
      expect(next.anchorRun, greaterThanOrEqualTo(AlignEngine.minAnchorRun));
    });
  });

  group('归一化边界（算法审视）', () {
    test('大小写不敏感：台本 SEC 对识别 sec', () {
      final engine = _engine(['提交SEC报告']);
      final result = engine.align('提交sec报告', currentLine: 0)!;
      expect(result.matched, isTrue);
      // 拉丁 token 命中按 0 计（无声调，不吃声调惩罚）。
      expect(result.spanCost, closeTo(0, 1e-9));
    });

    test('全角拉丁字母与全角数字按半角处理', () {
      final engine = _engine(['提交ＳＥＣ报告１２月']);
      final result = engine.align('提交SEC报告12月', currentLine: 0)!;
      expect(result.matched, isTrue, reason: '全角字符此前会被整段丢弃');
      expect(result.spanCost, closeTo(0, 1e-9));
    });

    test('连字符术语：台本 2 个 token、识别 1 个 token → 一对多命中，代价 0', () {
      // 台本「Wi-Fi」按 2 个 token 建索引（合并只作用于识别流，D1），
      // 识别「WIFI」是 1 个 token：对齐器按一次命中跨两个台本 token 处理。
      final engine = _engine(['连接Wi-Fi网络之后就可以上网了']);
      final result = engine.align('连接WIFI网络之后就可以上网了', currentLine: 0)!;

      expect(result.matched, isTrue);
      expect(result.spanCost, closeTo(0, 1e-9), reason: '一对多命中不记替换/删除');
      expect(result.anchorRun, greaterThanOrEqualTo(3));
    });

    test('连字符术语被识别拆成两个词：识别侧合并 + 一对多命中', () {
      // 「WI FI」在识别侧合并成 wifi（1 token），台本是 wi + fi（2 token）。
      final engine = _engine(['连接Wi-Fi网络之后就可以上网了']);
      final result = engine.align('连接 WI FI 网络之后就可以上网了', currentLine: 0)!;

      expect(result.matched, isTrue);
      expect(result.spanCost, closeTo(0, 1e-9));
    });

    test('台本把缩写写成空格分隔的字母：两侧对称合并后仍 1:1 对齐', () {
      final engine = _engine(['提交 S E C 报告']);
      final result = engine.align('提交SEC报告', currentLine: 0)!;

      expect(result.matched, isTrue);
      expect(result.spanCost, closeTo(0, 1e-9));
    });

    test('两位数字：台本 12月4日 对识别 十二月四日', () {
      final engine = _engine(['时间定在12月4日']);
      final result = engine.align('时间定在十二月四日', currentLine: 0)!;
      expect(result.matched, isTrue);
      expect(result.spanCost, closeTo(0, 1e-9));
    });

    test('三位以上数字：台本写数字、识别写基数读法 → 规范化后一致', () {
      // 中文数字读法先规范成阿拉伯数字（`二百九十六` → 296）再统一展开，
      // 两侧因此一致；此前记 3 替换 + 2 插入并被锚点游程门槛拒掉。
      final engine = _engine(['投票结果为296票']);
      final result = engine.align('投票结果为二百九十六票', currentLine: 0)!;

      expect(result.textSyllables, 9, reason: '二百九十六 → 296 → 二九六');
      expect(result.matched, isTrue);
      expect(result.spanCost, closeTo(0, 1e-9));
    });

    test('三位以上数字：台本与识别都写数字时一致', () {
      final engine = _engine(['投票结果为296票']);
      final result = engine.align('投票结果为296票', currentLine: 0)!;
      expect(result.matched, isTrue);
      expect(result.spanCost, closeTo(0, 1e-9));
    });

    test('术语与中文之间的空格与标点不影响对齐', () {
      final engine = _engine(['提交 SEC 报告。']);
      final result = engine.align('提交SEC报告', currentLine: 0)!;
      expect(result.matched, isTrue);
      expect(result.spanCost, closeTo(0, 1e-9));
    });

    test('纯英文短答：按词计证据权重，不再永远等待', () {
      final engine = _engine(['请回答OK']);
      final result = engine.align('OK', currentLine: 0)!;
      expect(result.pending, isFalse, reason: '一个英文单词是整体匹配');
      expect(result.matched, isTrue);
      expect(
          result.matchRun, greaterThanOrEqualTo(AlignEngine.minMatchRunShort));
    });

    test('单个字母仍是弱证据，停在等待态', () {
      final engine = _engine(['请回答A']);
      final result = engine.align('A', currentLine: 0)!;
      expect(result.pending, isTrue);
      expect(result.matched, isFalse);
    });
  });

  group('页面跃迁后窗口起点过期', () {
    test('页面跃迁后旧分句起点过期：失败时用阅读位置重试，不永久卡死', () {
      // 每行 6 个 token；页面从第 0 行跃迁到第 2 行（+12 token），
      // 旧分句起点还在第 0 行行首：硬上限会把这条文本判成未命中，
      // 重试必须把它救回来。
      const lines = [
        '甲乙丙丁戊己',
        '庚辛壬癸子丑',
        '寅卯辰巳午未',
      ];
      final engine = _engine(lines);
      // 第一条分句把分句起点钉在第 0 行行首（未命中，但起点已建立）。
      engine.align('猫狗鸟鱼马牛', currentLine: 0, currentCharOffset: 0);

      // 页面已经跃迁到第 2 行，文本说的是第 2 行。
      final result = engine.align(
        '寅卯辰巳午未',
        currentLine: 2,
        currentCharOffset: 0,
      )!;
      expect(result.matched, isTrue, reason: '过期起点不得造成永久卡死');
      expect(result.anchorLine, 2);
    });

    test('阅读位置没动时不做多余重试', () {
      const lines = ['甲乙丙丁戊己'];
      final engine = _engine(lines);
      engine.align('猫狗鸟鱼马牛', currentLine: 0, currentCharOffset: 0);
      final result = engine.align('猫狗鸟鱼马牛', currentLine: 0)!;
      expect(result.matched, isFalse, reason: '无关语音不得因重试而命中');
    });
  });
}
