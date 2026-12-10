import 'package:core_alignment/core_alignment.dart';
import 'package:test/test.dart';

/// 归一化层回归：英文术语拆分合并 + 不误并普通英文短语。
void main() {
  const normalizer = Normalizer();

  List<String> raws(String text) =>
      normalizer.normalize(text).map((t) => t.raw).toList();

  group('英文术语合并', () {
    test('I PHONE 与 iPhone 归一化一致', () {
      expect(raws('I PHONE'), raws('iPhone'));
      expect(raws('I PHONE'), ['iphone']);
    });

    test('WIFI / Wi-Fi / WII FI 归一化一致', () {
      final expected = raws('Wi-Fi');
      expect(expected, ['wifi']);
      expect(raws('WIFI'), expected);
      expect(raws('WII FI'), expected);
    });

    test('sherpa-onnx 被拆成两段时合并', () {
      expect(raws('sherpa onnx'), ['sherpaonnx']);
      expect(raws('SHERPA-ONNX'), ['sherpaonnx']);
    });

    test('大小写不影响合并结果', () {
      expect(raws('IPHONE'), ['iphone']);
      expect(raws('i Phone'), ['iphone']);
    });

    test('合并 token 保留原文偏移区间', () {
      const text = '用 I PHONE 演示';
      final tokens = normalizer.normalize(text);
      final phone = tokens.firstWhere((t) => t.raw == 'iphone');
      expect(phone.srcStart, text.indexOf('I'));
      expect(phone.srcEnd, text.indexOf('PHONE') + 'PHONE'.length);
    });

    test('中文夹英文术语只合并英文部分', () {
      expect(raws('现场用的是 iPhone 和安卓双端同步'), [
        '现',
        '场',
        '用',
        '的',
        '是',
        'iphone',
        '和',
        '安',
        '卓',
        '双',
        '端',
        '同',
        '步'
      ]);
    });
  });

  group('普通英文短语不误并', () {
    test('两个普通单词保持独立', () {
      expect(raws('we can'), ['we', 'can']);
      expect(raws('the model is good'), ['the', 'model', 'is', 'good']);
    });

    test('长句不会被吞成单 token', () {
      expect(raws('I have a phone').length, 4);
      expect(raws('so on').length, 2);
      expect(raws('open the door').length, 3);
    });

    test('术语前缀不误并后续词', () {
      // `phone` 本身不是术语，只有 `i`+`phone` 才是。
      expect(raws('phone case'), ['phone', 'case']);
      // `api` 是术语，但 `api`+`key` 不是。
      expect(raws('api key'), ['api', 'key']);
    });
  });

  group('D1 术语合并只作用于识别流', () {
    test('台本索引保留原文 token 划分（不合并 sherpa-onnx）', () {
      final index = ScriptIndex.build([
        '这个功能依赖 sherpa-onnx。',
        '我们把音频流交给 SDK。',
      ]);
      expect(
        index.tokens.map((t) => t.raw).toList(),
        [
          '这',
          '个',
          '功',
          '能',
          '依',
          '赖',
          'sherpa',
          'onnx',
          '我',
          '们',
          '把',
          '音',
          '频',
          '流',
          '交',
          '给',
          'sdk'
        ],
      );
      expect(index.startTokenOfLine(1), 8);
    });

    test('识别流仍合并被拆开的术语', () {
      const recognition = Normalizer();
      expect(
        recognition.normalize('SHERPA ONNX').map((t) => t.raw).toList(),
        ['sherpaonnx'],
      );
    });

    test('行尾术语不会把候选行推到下一行', () {
      final index = ScriptIndex.build([
        '这个功能依赖 Flutter 的插件体系底层是 sherpa-onnx。',
        '我们把音频流交给 SDK。',
      ]);
      final result = AlignEngine(index).align(
        '这个功能依赖觉得插件体系底层是声音',
        currentLine: 0,
      );
      expect(result, isNotNull);
      expect(result!.anchorLine, 0);
    });
  });

  group('中文数字读法规范化（两侧一致）', () {
    test('基数读法与逐位读法归一化一致', () {
      expect(raws('二百九十六'), raws('296'));
      expect(raws('两千八百'), raws('2800'));
      expect(raws('二零二八'), raws('2028'));
      expect(raws('十一万'), raws('110000'));
      expect(raws('一千零五'), raws('1005'));
    });

    test('小数与百分号', () {
      expect(raws('一点八九'), raws('1.89'));
      expect(raws('百分之八'), raws('8%'));
    });

    test('两位数字与单字保持原读法', () {
      expect(raws('十二月'), raws('12月'));
      expect(raws('一'), ['一']);
      expect(raws('十'), ['十']);
    });

    test('以「百/千/万/亿」开头的是词，不转换', () {
      expect(raws('万一'), ['万', '一']);
      expect(raws('千千万万'), ['千', '千', '万', '万']);
      expect(raws('百般'), ['百', '般']);
    });

    test('数字 + 中文单位与全中文读法一致', () {
      expect(raws('10万'), raws('十万'));
      expect(raws('3千'), raws('三千'));
      expect(raws('5亿'), raws('五亿'));
    });

    test('小数不乘单位（口语就是「一点八九亿」）', () {
      expect(raws('1.89亿'), raws('一点八九亿'));
    });

    test('成语里的数字串会被规范化（两侧一致即可）', () {
      // 「一五一十」含单位，会被解析成 10 → 十；「三三两两」按逐位 → 3322。
      // 台本与识别写法一致时两侧同样规范化，对齐不受影响。
      expect(raws('一五一十'), raws('10'));
      expect(raws('三三两两'), raws('3322'));
    });

    test('数字 token 的偏移仍落在原文区间内', () {
      const text = '投票结果为296票';
      final tokens = normalizer.normalize(text);
      for (final token in tokens) {
        expect(token.srcStart, greaterThanOrEqualTo(0));
        expect(token.srcStart, lessThan(text.length));
      }
    });
  });

  group('缩写合并（两侧对称）', () {
    test('连续单字母合并成一个 token', () {
      expect(raws('S E C'), ['sec']);
      expect(raws('S E C'), raws('SEC'));
      expect(raws('A P I'), raws('API'));
    });

    test('普通英文短语不受影响', () {
      expect(raws('a b'), ['ab'], reason: '两个单字母也算缩写');
      expect(raws('we can'), ['we', 'can']);
      expect(raws('I have a phone'), ['i', 'have', 'a', 'phone']);
    });

    test('台本侧同样合并（不依赖 mergeLatinTerms）', () {
      const scriptSide = Normalizer(mergeLatinTerms: false);
      expect(
        scriptSide.normalize('提交 S E C 报告').map((t) => t.raw).toList(),
        ['提', '交', 'sec', '报', '告'],
      );
    });
  });

  group('拉丁 token 的证据权重', () {
    test('英文单词至少记 3 个音节，单字母记 1', () {
      final tokens = normalizer.normalize('提交SEC报告A');
      final sec = tokens.firstWhere((t) => t.raw == 'sec');
      final letter = tokens.firstWhere((t) => t.raw == 'a');
      expect(sec.syllables, greaterThanOrEqualTo(3));
      expect(letter.syllables, 1);
    });

    test('中文字符固定 1 个音节', () {
      final tokens = normalizer.normalize('提交');
      for (final token in tokens) {
        expect(token.syllables, 1);
      }
    });
  });

  group('全角字符', () {
    test('全角拉丁字母/数字/百分号按半角处理', () {
      expect(raws('ＳＥＣ'), raws('SEC'));
      expect(raws('１２月'), raws('12月'));
      expect(raws('８％'), raws('8%'));
    });

    test('全角空格不影响分词', () {
      expect(raws('提交　SEC　报告'), raws('提交 SEC 报告'));
    });
  });
}
