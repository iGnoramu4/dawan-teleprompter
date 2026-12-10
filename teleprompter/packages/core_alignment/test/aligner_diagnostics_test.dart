import 'package:core_alignment/core_alignment.dart';
import 'package:test/test.dart';

/// 取证字段回归：只增加可观测性，不允许改变任何判定结果。
void main() {
  group('取证字段', () {
    test('关闭时 firstHitToken 为 -1，且判定结果与开启时完全一致', () {
      final index = ScriptIndex.build(['数据接口稳定', '零' * 35]);
      final off = AlignEngine(index);
      final on = AlignEngine(index)..diagnostics = true;

      final a = off.align('数据接口稳定', currentLine: 0)!;
      final b = on.align('数据接口稳定', currentLine: 0)!;

      expect(a.firstHitToken, -1);
      expect(b.firstHitToken, isNot(-1));
      // 判定口径不得因取证开关而变化。
      expect(b.anchorToken, a.anchorToken);
      expect(b.anchorLine, a.anchorLine);
      expect(b.confidence, a.confidence);
      expect(b.cost, a.cost);
      expect(b.spanLength, a.spanLength);
    });

    test('首个命中落在窗口起点后很远时不再零代价命中（取证反例已修复）', () {
      // 短语在窗口起点之后 35 个音节（带宽 40 之内）：旧实现靠台本前缀免费
      // 跳过拿到 cost=0 / confidence=1.0，锚点被推到朗读前面（R1）。
      // 现在前缀跳过超出免费额度按删除代价计费，置信度归零即按未命中处理。
      final index = ScriptIndex.build(['零' * 35 + '数据接口稳定']);
      final engine = AlignEngine(index)..diagnostics = true;

      final result = engine.align('数据接口稳定', currentLine: 0)!;
      expect(result.matched, isFalse);
      expect(result.source, AlignSource.hold);
      expect(result.firstHitToken, -1);
    });

    test('首个命中超出带宽时窗口内完全打不到，只能整体未命中', () {
      // 短语在 50 个音节之外（带宽 40 之外）：`|i-j| <= band` 让路径进不去，
      // 说明免费前缀跳过最多把首个命中推到窗口起点后 40 个音节。
      final index = ScriptIndex.build(['零' * 50 + '数据接口稳定']);
      final engine = AlignEngine(index)..diagnostics = true;

      final result = engine.align('数据接口稳定', currentLine: 0)!;
      expect(result.matched, isFalse);
      expect(result.source, AlignSource.hold);
      expect(result.firstHitToken, -1);
    });

    test('等待（证据不足）走 hold 通道并带回音节数', () {
      final engine = AlignEngine(ScriptIndex.build(['数据接口稳定']))
        ..diagnostics = true;
      final result = engine.align('你', currentLine: 0)!;
      expect(result.matched, isFalse);
      expect(result.pending, isTrue);
      expect(result.source, AlignSource.hold);
      expect(result.textSyllables, 1);
      expect(result.firstHitToken, -1);
    });

    test('重定位结果标记为 reanchor 通道并保留窗口起点', () {
      final index = ScriptIndex.build([
        '零' * 250,
        '零' * 350 + '数据接口稳定',
        '零' * 100,
      ]);
      final engine = AlignEngine(index)..diagnostics = true;

      AlignResult? last;
      // reanchorAfterMisses 次未命中触发第一次重锚尝试，同一落点连续第二次
      // 才确认（R14/D1 取消单次确认）→ 确认发生在第 reanchorAfterMisses+1 条。
      for (var i = 0; i < AlignEngine.reanchorAfterMisses + 1; i++) {
        last = engine.align('数据接口稳定', currentLine: 0);
      }
      expect(last, isNotNull);
      expect(last!.reanchored, isTrue);
      expect(last.source, AlignSource.reanchor);
      expect(last.windowStartToken, greaterThan(0));
      expect(last.firstHitToken, greaterThanOrEqualTo(last.windowStartToken));
    });

    test('引擎暴露分句起点与未命中计数供日志使用', () {
      final engine = AlignEngine(ScriptIndex.build(['零' * 250]));
      expect(engine.utteranceStartToken, -1);
      expect(engine.missStreak, 0);
      expect(engine.reanchorCooldown, 0);

      final result = engine.align('数据接口稳定', currentLine: 0)!;
      expect(result.matched, isFalse);
      expect(engine.utteranceStartToken, 0);
      expect(engine.missStreak, 1);
    });
  });
}
