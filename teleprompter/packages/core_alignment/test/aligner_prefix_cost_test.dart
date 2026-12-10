import 'dart:math' as math;

import 'package:core_alignment/core_alignment.dart';
import 'package:test/test.dart';

/// P0 回归：台本前缀免费跳过与置信度口径。
///
/// 真机取证（2026-12-10，run2/run3）：端点后的短文本（3–14 音节）在窗口起点
/// 之后 23–41 个音节处偶然命中，旧实现给 `cost=0` / `confidence=0.93–1.0`，
/// 页面在行内一次前跳 30 个字符（阅读位置抢到朗读前面）。
void main() {
  group('前缀跳过计费', () {
    test('短文本命中窗口起点后 23 个音节：不再作为命中返回', () {
      final index = ScriptIndex.build(['零' * 23 + '数据接口']);
      final engine = AlignEngine(index)..diagnostics = true;

      final result = engine.align('数据接口', currentLine: 0)!;
      expect(result.matched, isFalse, reason: '4 个音节不足以解释 23 个音节的跳跃');
      expect(result.source, AlignSource.hold);
    });

    test('免费额度内的起点偏差仍然零代价命中', () {
      // 识别文本起点比窗口起点晚 2 个音节：属于分句起点估计误差，必须容忍。
      final index = ScriptIndex.build(['零零数据接口稳定']);
      final engine = AlignEngine(index)..diagnostics = true;

      final result = engine.align('数据接口稳定', currentLine: 0)!;
      expect(result.matched, isTrue);
      expect(result.confidence, 1.0);
      expect(result.firstHitToken - result.windowStartToken, 2);
    });

    test('超出免费额度的跳过按删除代价计费并压低置信度', () {
      // 10 个音节命中窗口起点后 8 个音节：前缀代价 8-5=3，置信度 1-3/10。
      final index = ScriptIndex.build(['零' * 8 + '数据接口稳定运行正常']);
      final engine = AlignEngine(index)..diagnostics = true;

      final result = engine.align('数据接口稳定运行正常', currentLine: 0)!;
      expect(result.matched, isTrue);
      expect(result.spanLength, 10, reason: '统计区间 = 本次识别文本的全部音节');
      expect(result.spanCost, closeTo(3, 1e-9));
      expect(result.confidence, closeTo(1 - 3 / 10, 1e-9));
    });

    test('锚点硬上限：跳过的台本 token 超出漏读余量即不命中', () {
      // 10 个音节命中窗口起点后 12 个音节：置信度 1-7/10=0.3 仍为正，但路径上
      // 跳过了 12 个台本 token，超过余量 max(8, 0.3×10)=8。
      final index = ScriptIndex.build(['零' * 12 + '数据接口稳定运行正常']);
      final engine = AlignEngine(index)..diagnostics = true;

      final result = engine.align('数据接口稳定运行正常', currentLine: 0)!;
      expect(result.matched, isFalse, reason: '锚点不得超出已识别音节 + 漏读余量');
    });

    test('长分句按比例给漏读余量', () {
      // 40 个音节里跳过 10 个台本 token（25%），在 30% 余量内。
      final units = <String>[
        for (var i = 0; i < 40; i++)
          String.fromCharCode(0x4e00 + (i * 37) % 2000),
      ];
      final index = ScriptIndex.build([units.join() + '零' * 10]);
      final engine = AlignEngine(index)..diagnostics = true;

      // 文本比台本短 10 个音节（漏读结尾一段），锚点仍应命中。
      final result = engine.align(units.join(), currentLine: 0)!;
      expect(result.matched, isTrue);
    });
  });

  group('置信度覆盖整条路径', () {
    test('文本前缀全是插入、只有尾部命中：拿不到高分', () {
      // 8 个音节里前 5 个是口头语（插入），只有尾部 3 个音节命中远处。
      final index = ScriptIndex.build(['零' * 30 + '数据接口']);
      final engine = AlignEngine(index)..diagnostics = true;

      final result = engine.align('那个我们就是说数据接口', currentLine: 0)!;
      expect(result.matched, isFalse);
    });

    test('漏读一段（路径内删除）不会被判成未命中', () {
      final index = ScriptIndex.build(['甲乙丙丁戊己庚辛壬癸']);
      final engine = AlignEngine(index)..diagnostics = true;

      final result = engine.align('甲乙丙丁壬癸', currentLine: 0)!;
      expect(result.matched, isTrue);
      expect(result.confidence, greaterThan(0));
    });

    test('长分句里的少量漏读只轻微拉低置信度', () {
      final units = <String>[
        for (var i = 0; i < 40; i++)
          String.fromCharCode(0x4e00 + (i * 37) % 2000),
      ];
      // 漏读中间 5 个音节。
      final spoken = <String>[...units.sublist(0, 20), ...units.sublist(25)];
      final index = ScriptIndex.build([units.join()]);
      final engine = AlignEngine(index)..diagnostics = true;

      final result = engine.align(spoken.join(), currentLine: 0)!;
      expect(result.matched, isTrue);
      expect(result.confidence, greaterThan(0.8));
    });
  });

  group('锚点硬约束（P0-3 不变量）', () {
    test('任何被接受的结果：首个命中距窗口起点 ≤ 免费额度 + 文本音节数', () {
      final cases = <List<String>>[
        ['零' * 23 + '数据接口'],
        ['零' * 10 + '数据接口稳定运行正常'],
        ['数据接口稳定', '零' * 35],
        ['零' * 40 + '数据接口稳定'],
        ['甲乙丙丁戊己庚辛壬癸'],
      ];
      final texts = <String>[
        '数据接口',
        '数据接口稳定运行正常',
        '数据接口稳定',
        '那个我们就是说数据接口',
        '甲乙丙丁壬癸',
      ];
      for (var i = 0; i < cases.length; i++) {
        final engine = AlignEngine(ScriptIndex.build(cases[i]))
          ..diagnostics = true;
        final result = engine.align(texts[i], currentLine: 0);
        if (result == null || !result.matched) continue;
        final offset = result.firstHitToken - result.windowStartToken;
        expect(
          offset,
          lessThanOrEqualTo(
            AlignEngine.freePrefixTokens + result.textSyllables,
          ),
          reason: '用例 $i：首个命中距窗口起点 $offset 超出可解释范围',
        );
      }
    });

    test('置信度归零的结果一律不作为命中返回', () {
      final index = ScriptIndex.build(['零' * 35 + '数据接口稳定']);
      final engine = AlignEngine(index);
      final result = engine.align('数据接口稳定', currentLine: 0)!;
      expect(result.matched, isFalse);
      expect(result.confidence, 0);
    });

    test('任何被接受的结果：跳过的台本 token 不超过漏读余量', () {
      final cases = <List<String>>[
        ['零' * 8 + '数据接口稳定运行正常'],
        ['数据接口稳定', '零' * 35],
        ['甲乙丙丁戊己庚辛壬癸'],
      ];
      final texts = <String>['数据接口稳定运行正常', '数据接口稳定', '甲乙丙丁壬癸'];
      for (var i = 0; i < cases.length; i++) {
        final engine = AlignEngine(ScriptIndex.build(cases[i]))
          ..diagnostics = true;
        final result = engine.align(texts[i], currentLine: 0);
        if (result == null || !result.matched) continue;
        final skipped = result.anchorToken -
            result.windowStartToken +
            1 -
            result.textSyllables;
        final allowance = math.max(
          AlignEngine.minSkipAllowance,
          (result.textSyllables * AlignEngine.skipAllowanceRatio).floor(),
        );
        expect(
          skipped,
          lessThanOrEqualTo(allowance),
          reason: '用例 $i：跳过 $skipped 个台本 token，超出余量 $allowance',
        );
      }
    });
  });

  group('无关语音（别人说话）不构成证据', () {
    test('零散同音命中：最长连续游程不足，不作为命中返回', () {
      // 台本里「甲」「丙」永远隔着 2 个 token：文本每个音节都能对上，但连不起来。
      final index = ScriptIndex.build(['甲乙丙丁' * 5]);
      final engine = AlignEngine(index)..diagnostics = true;

      final result = engine.align('甲丙甲丙甲丙甲丙甲丙', currentLine: 0)!;
      expect(result.matched, isFalse, reason: '零散命中不是朗读证据');
    });

    test('成段命中通过，并回传最长连续游程', () {
      final index = ScriptIndex.build(['甲乙丙丁戊己庚辛壬癸']);
      final engine = AlignEngine(index)..diagnostics = true;

      final result = engine.align('甲乙丙丁', currentLine: 0)!;
      expect(result.matched, isTrue);
      expect(result.matchRun, 4);
    });

    test('短文本只要求 3 连击，3 连击可以通过', () {
      final index = ScriptIndex.build(['甲乙丙丁戊己庚辛壬癸']);
      final engine = AlignEngine(index)..diagnostics = true;

      final result = engine.align('甲乙丙', currentLine: 0)!;
      expect(result.matched, isTrue);
      expect(result.matchRun, 3);
      expect(result.anchorRun, 3);
    });

    test('混合分句（真读 + 无关尾巴）：锚点不得越过真读段', () {
      // 前 4 个音节真读（成段命中），后 6 个音节与台本无关：
      // 锚点必须停在真读段末尾，或者整条不作为命中返回。
      final index = ScriptIndex.build(['甲乙丙丁戊己庚辛壬癸']);
      final engine = AlignEngine(index)..diagnostics = true;

      final result = engine.align('甲乙丙丁猫狗鸟鱼马牛', currentLine: 0)!;
      if (result.matched) {
        expect(result.anchorToken, lessThanOrEqualTo(3), reason: '锚点不得越过真读段');
        expect(
            result.anchorRun, greaterThanOrEqualTo(AlignEngine.minAnchorRun));
      }
    });
  });

  group('失败重定位的最小证据', () {
    test('短文本（<6 音节）不触发重定位', () {
      final index = ScriptIndex.build([
        '零' * 250,
        '零' * 350 + '数据接口',
        '零' * 100,
      ]);
      final engine = AlignEngine(index)..diagnostics = true;

      AlignResult? last;
      for (var i = 0; i < 5; i++) {
        last = engine.align('数据接口', currentLine: 0);
      }
      expect(last, isNotNull);
      expect(last!.reanchored, isFalse, reason: '4 个音节不足以支撑一次重定位');
      expect(last.matched, isFalse);
    });
  });
}
