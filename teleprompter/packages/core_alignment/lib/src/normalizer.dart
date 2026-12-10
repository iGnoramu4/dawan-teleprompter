import 'package:lpinyin/lpinyin.dart';

import 'latin_terms.dart';

/// 归一化后的一个 token（对齐的最小单位）。
///
/// 中文的一「字」在读音口径下就是一个**音节**，因此 token = 音节；
/// 英文/数字按下面的策略折叠（见 [Normalizer] 文档）后同样只占一个 token。
class NormToken {
  /// 创建一个归一化 token。
  const NormToken({
    required this.raw,
    required this.pinyin,
    required this.fuzzy,
    required this.isLatin,
    required this.srcStart,
    required this.srcEnd,
    this.readings = const <String>{},
    this.tone = 0,
    this.syllables = 1,
  });

  /// 归一化后的原文（中文单字 / 英文小写单词）。
  final String raw;

  /// 主读音（无声调拼音；英文小写；数字为转换后的中文读法）。
  final String pinyin;

  /// 主读音的模糊等价类。
  final String fuzzy;

  /// 该 token 所有可能读音的模糊等价类（多音字会有多个，至少包含 [fuzzy]）。
  ///
  /// 对齐时只要两边的集合有交集即算命中；分词边界、多音字在词中的读法
  /// 变化都不会把同一段话拆成不同结果。
  final Set<String> readings;

  /// 主读音声调（1–4，0 = 轻声/未知/英文）。仅作加分项，不是硬条件。
  final int tone;

  /// 是否英文/拉丁 token。
  final bool isLatin;

  /// 该 token 的音节数估计：中文 1；拉丁按元音组估计（1–4）。
  ///
  /// 用于「证据是否足够」的判断（等待态、连续命中游程）：一个英文单词是
  /// 多个音节的整体，命中一次贡献的证据不止一个音节；按 1 计会让纯英文短句
  /// 永远停在等待态、也让英文密集的台本游程门槛失真。
  final int syllables;

  /// 在输入文本中的起始偏移。
  final int srcStart;

  /// 在输入文本中的结束偏移（不含）。
  final int srcEnd;

  /// 两个 token 是否读音命中。
  ///
  /// 判定顺序（只走读音，没有文字模式）：
  /// 1. 主读音的模糊等价类相同；
  /// 2. 任一侧的候选读音（多音字）相交；
  /// 3. 中文音节之间允许**编辑距离 ≤ 1**（漏读/多读/一个音素不同），
  ///    用来容忍识别把 `xian` 写成 `xie` 这类近似音。
  bool matches(NormToken other) {
    if (fuzzy == other.fuzzy) return true;
    if (readings.isEmpty || other.readings.isEmpty) return false;
    for (final key in readings) {
      if (other.readings.contains(key)) return true;
    }
    if (isLatin || other.isLatin) return false;
    for (final a in readings) {
      for (final b in other.readings) {
        if (Normalizer.nearSyllable(a, b)) return true;
      }
    }
    return false;
  }

  NormToken _withOffsets(int start, int end) => NormToken(
        raw: raw,
        pinyin: pinyin,
        fuzzy: fuzzy,
        readings: readings,
        tone: tone,
        isLatin: isLatin,
        syllables: syllables,
        srcStart: start,
        srcEnd: end,
      );

  @override
  String toString() => 'NormToken($raw/$fuzzy)';
}

/// 把台本与识别结果归一化成可比较的 token 流（§5.5 步骤 1）。
///
/// 口径约定：
/// 1. **中文**逐字成 token（一字 = 一个音节），多音字保留全部读音，比较时
///    取交集；因此「银行」读 yin-hang 还是自行切词都不影响命中。
/// 2. **数字**先转成中文口播读法再按音节切分：`12.5%` → `百分之十二点五`，
///    因此台本写数字、识别写成汉字也能对齐。
/// 3. **英文术语整体一个 token**：`SDK` / `Wi-Fi` / `sherpa-onnx` 视为一个
///    整体。理由是 ASR 按「词」输出英文，逐字母对齐会把 `sd` 误当成 `sdk`
///    并破坏字符偏移；被识别流拆开的术语（`I PHONE`）会先合并回一个 token。
/// 4. 标点/空白丢弃，不参与对齐。
class Normalizer {
  /// 创建归一化器（无状态，可复用）。
  ///
  /// [mergeLatinTerms] 控制是否把被拆散的英文术语（`I PHONE`）合并成单个
  /// token。该行为只应作用于**识别结果**：台本作者写的是 `iPhone` 或
  /// `sherpa-onnx`，若也对台本合并，会改变 ScriptIndex 的 token 数与偏移，
  /// 进而把行尾误判成下一行（D1）。因此台本索引用 `false`。
  const Normalizer({
    this.mergeLatinTerms = true,
  });

  /// 是否合并被拆散的拉丁术语（识别流默认开启，台本索引关闭）。
  final bool mergeLatinTerms;

  /// 拼音模糊等价类：只影响比较，不改变拼音本身。
  ///
  /// 按普通话实际混淆规律合并（左右两类互相等价）：
  /// - 平翘舌：zh/ch/sh → z/c/s；
  /// - 尖音：zi-/ci-/si- 与 ji-/qi-/xi-（`zian`/`jian` 等）合并；
  /// - n/l、r/l；
  /// - f/h（`hu`/`fu`）；
  /// - 前后鼻音：ang/an、eng/en、ing/in，以及 iang/ian、uang/uan；
  /// - iu/ou（`liu`/`lou`）。
  static String fuzzyOf(String pinyin) {
    var p = pinyin;
    if (p.startsWith('zh')) {
      p = 'z${p.substring(2)}';
    } else if (p.startsWith('ch')) {
      p = 'c${p.substring(2)}';
    } else if (p.startsWith('sh')) {
      p = 's${p.substring(2)}';
    }
    if (p.startsWith('n')) p = 'l${p.substring(1)}';
    if (p.startsWith('r')) p = 'l${p.substring(1)}';
    if (p.startsWith('f')) p = 'h${p.substring(1)}';
    p = p.replaceAll('uang', 'uan');
    p = p.replaceAll('iang', 'ian');
    p = p.replaceAll('iu', 'ou');
    p = p.replaceAll('ing', 'in');
    p = p.replaceAll('eng', 'en');
    p = p.replaceAll('ang', 'an');
    return p;
  }

  /// 两个音节是否「近似音」：编辑距离 ≤ 1（一处替换/漏读/多读）。
  ///
  /// 只用于中文音节，且要求声母相同——声母不同（t/x、m/n）的差异已由
  /// 上面的等价类覆盖，不能再放开，否则会把「妈/拿」这类无关字合并。
  static bool nearSyllable(String a, String b) {
    if (a == b) return true;
    if (a.isEmpty || b.isEmpty || a.codeUnitAt(0) != b.codeUnitAt(0)) {
      return false;
    }
    final la = a.length;
    final lb = b.length;
    if ((la - lb).abs() > 1) return false;
    var i = 0;
    while (i < la && i < lb && a.codeUnitAt(i) == b.codeUnitAt(i)) {
      i++;
    }
    if (la == lb) {
      return i + 1 >= la ? true : a.substring(i + 1) == b.substring(i + 1);
    }
    // 长度差 1：跳过较长串的一个字符后必须完全相同。
    return la > lb
        ? a.substring(i + 1) == b.substring(i)
        : a.substring(i) == b.substring(i + 1);
  }

  /// 把文本归一化为 token 流。
  List<NormToken> normalize(String text) {
    // 全角 ASCII（ＳＥＣ、１２、％）先转半角再分类：中文文档里粘贴来的全角
    // 字母/数字此前会被当成标点整段丢弃（识别输出「SEC」时台本侧没有对应
    // token）。逐码元 1:1 映射，token 偏移仍指向原文。
    final source = String.fromCharCodes(<int>[
      for (var k = 0; k < text.length; k++) _halfWidthUnit(text.codeUnitAt(k)),
    ]);
    final result = <NormToken>[];
    var i = 0;
    while (i < source.length) {
      final ch = source[i];
      if (_isDigit(ch)) {
        final start = i;
        while (i < source.length && (_isDigit(source[i]) || source[i] == '.')) {
          i++;
        }
        final numberText = source.substring(start, i);
        var hasPercent = false;
        if (i < source.length && source[i] == '%') {
          hasPercent = true;
          i++;
        }
        // 「10万」与「十万」必须归一化成同一个值：数字后面跟中文单位时，
        // 按「数值 × 单位」展开（整数才这么做；`1.89亿` 口语就是「一点八九亿」，
        // 不能乘）。
        if (!hasPercent && !numberText.contains('.')) {
          var unitEnd = i;
          var multiplier = 1;
          while (unitEnd < source.length && '十百千万亿'.contains(source[unitEnd])) {
            multiplier *= _unitValue(source[unitEnd]);
            unitEnd++;
          }
          if (multiplier > 1) {
            final value = (int.tryParse(numberText) ?? 0) * multiplier;
            i = unitEnd;
            _appendChinese(
              result,
              _numberToReading(value.toString(), false),
              start,
              i,
            );
            continue;
          }
        }
        final reading = _numberToReading(numberText, hasPercent);
        _appendChinese(result, reading, start, i);
        continue;
      }
      if (_isLatinLetter(ch)) {
        final start = i;
        while (i < source.length && _isLatinLetter(source[i])) {
          i++;
        }
        final word = source.substring(start, i).toLowerCase();
        result.add(
          NormToken(
            raw: word,
            pinyin: word,
            fuzzy: word,
            readings: _literalReadings(word),
            isLatin: true,
            syllables: _latinSyllables(word),
            srcStart: start,
            srcEnd: i,
          ),
        );
        continue;
      }
      if (ChineseHelper.isChinese(ch)) {
        final start = i;
        while (i < source.length && ChineseHelper.isChinese(source[i])) {
          i++;
        }
        _appendChineseRun(result, source.substring(start, i), start);
        continue;
      }
      // 标点、空白、符号：丢弃（对齐前统一去标点）。
      i++;
    }
    return mergeLatinTerms
        ? _mergeLatinTerms(_mergeAcronyms(result))
        : _mergeAcronyms(result);
  }

  /// 全角 ASCII（U+FF01–U+FF5E）转半角码元；全角空格转普通空格；其余原样。
  static int _halfWidthUnit(int unit) {
    if (unit >= 0xFF01 && unit <= 0xFF5E) return unit - 0xFEE0;
    if (unit == 0x3000) return 0x20;
    return unit;
  }

  /// 拉丁 token 的证据权重（音节数估计）。
  ///
  /// 一个英文单词是**整体匹配**，证据强度相当于一段 3 音节的中文短语命中，
  /// 因此至少记 3；单字母（`A` / `S`）证据弱，只记 1。
  static int _latinSyllables(String word) {
    if (word.length < 2) return 1;
    var groups = 0;
    var inVowel = false;
    for (var k = 0; k < word.length; k++) {
      final vowel = 'aeiouy'.contains(word[k]);
      if (vowel && !inVowel) groups++;
      inVowel = vowel;
    }
    if (groups < 3) return 3;
    return groups > 4 ? 4 : groups;
  }

  /// 连续单字母拉丁 token 合并成一个缩写 token（`S E C` → `sec`）。
  ///
  /// **两侧对称**：台本写 `SEC`、识别拆成 `S E C`（或反过来）都能对上。
  /// 只合并 2–5 个单字母 token，普通英文短语不受影响。
  List<NormToken> _mergeAcronyms(List<NormToken> tokens) {
    final out = <NormToken>[];
    var i = 0;
    while (i < tokens.length) {
      final token = tokens[i];
      if (!token.isLatin || token.raw.length != 1) {
        out.add(token);
        i++;
        continue;
      }
      var j = i;
      while (j < tokens.length &&
          tokens[j].isLatin &&
          tokens[j].raw.length == 1 &&
          j - i < 5) {
        j++;
      }
      if (j - i < 2) {
        out.add(token);
        i++;
        continue;
      }
      final span = tokens.sublist(i, j);
      final word = span.map((t) => t.raw).join();
      out.add(
        NormToken(
          raw: word,
          pinyin: word,
          fuzzy: word,
          readings: _literalReadings(word),
          isLatin: true,
          syllables: _latinSyllables(word),
          srcStart: span.first.srcStart,
          srcEnd: span.last.srcEnd,
        ),
      );
      i = j;
    }
    return out;
  }

  /// 术语表按「折叠重复字母后的写法」建索引：`wii fi` → `wiifi` → `wifi`。
  static final Map<String, String> _termIndex = {
    for (final term in latinTerms) _collapseRepeats(term): term,
  };

  /// 相邻拉丁 token 最多合并 4 段，避免把整句英文吞成一个 token。
  static const int _maxMergeSpan = 4;

  /// 把被拆散的同一条术语合并成单个 token（`I PHONE` → `iphone`）。
  ///
  /// 只有拼接结果（折叠重复字母后）命中 [latinTerms] 才合并，普通英文短语
  /// 不会被误并。逐次尝试更长的跨度，取最长匹配。
  List<NormToken> _mergeLatinTerms(List<NormToken> tokens) {
    final out = <NormToken>[];
    var i = 0;
    while (i < tokens.length) {
      if (!tokens[i].isLatin) {
        out.add(tokens[i]);
        i++;
        continue;
      }
      var merged = false;
      final limit = i + _maxMergeSpan;
      final upper = limit < tokens.length ? limit : tokens.length;
      for (var j = upper; j > i + 1; j--) {
        final span = tokens.sublist(i, j);
        if (!span.every((t) => t.isLatin)) continue;
        final concat = span.map((t) => t.raw).join();
        final term = _termIndex[_collapseRepeats(concat)];
        if (term == null) continue;
        out.add(
          NormToken(
            raw: term,
            pinyin: term,
            fuzzy: term,
            readings: _literalReadings(term),
            isLatin: true,
            syllables: _latinSyllables(term),
            srcStart: span.first.srcStart,
            srcEnd: span.last.srcEnd,
          ),
        );
        i = j;
        merged = true;
        break;
      }
      if (merged) continue;
      out.add(tokens[i]);
      i++;
    }
    return out;
  }

  /// 连续重复字母折叠：`wiifi` → `wifi`（仅用于匹配，不改变输出）。
  static String _collapseRepeats(String s) {
    final buffer = StringBuffer();
    var prev = '';
    for (var i = 0; i < s.length; i++) {
      final ch = s[i];
      if (ch != prev) buffer.write(ch);
      prev = ch;
    }
    return buffer.toString();
  }

  /// 把一个连续中文片段切成音节 token。
  ///
  /// 先把**中文数字读法**规范成阿拉伯数字再统一展开（`二百九十六` → `296`
  /// → `二九六`），这样台本写数字、识别写汉字（或反过来）也能对齐；随后用
  /// lpinyin 的词语多音字表做最长匹配取得**上下文主读音**（`银行` →
  /// yin/hang），再把该字的全部读音作为候选集合，保证切词方式不影响命中。
  void _appendChineseRun(List<NormToken> out, String run, int srcStart) {
    for (final piece in _splitNumerals(run)) {
      if (piece.isNumber) {
        final digits = _chineseNumberToDigits(piece.text);
        if (digits != null) {
          _appendChinese(
            out,
            _numberToReading(digits, false),
            srcStart + piece.start,
            srcStart + piece.end,
          );
          continue;
        }
      }
      _appendChineseText(out, piece.text, srcStart + piece.start);
    }
  }

  /// 逐字/逐词切分一段不含数字读法的中文。
  void _appendChineseText(List<NormToken> out, String run, int srcStart) {
    var i = 0;
    while (i < run.length) {
      if (run.length - i >= 2) {
        final multi = PinyinHelper.convertToMultiPinyin(
          run.substring(i),
          ',',
          PinyinFormat.WITH_TONE_NUMBER,
        );
        if (multi != null && multi.word != null && multi.pinyin != null) {
          final word = multi.word!;
          final syllables = multi.pinyin!
              .split(',')
              .where((s) => s.isNotEmpty)
              .toList(growable: false);
          if (syllables.length == word.length) {
            for (var k = 0; k < word.length; k++) {
              out.add(_chineseToken(word[k], srcStart + i + k, syllables[k]));
            }
            i += word.length;
            continue;
          }
        }
      }
      out.add(_chineseToken(run[i], srcStart + i, null));
      i++;
    }
  }

  /// 一段中文里的一个片段：普通文本或数字读法。
  static const String _numeralChars = '零〇一二三四五六七八九十百千万亿两';

  /// 纯数字字符（不含十/百/千/万/亿）：小数段只吃这些。
  static const String _digitOnlyChars = '零〇一二三四五六七八九两';

  /// 把中文片段切成「普通文本」与「数字读法」两类片段。
  static List<_RunPiece> _splitNumerals(String run) {
    final pieces = <_RunPiece>[];
    var i = 0;
    var textStart = 0;
    while (i < run.length) {
      if (!_numeralChars.contains(run[i])) {
        i++;
        continue;
      }
      var j = i;
      while (j < run.length && _numeralChars.contains(run[j])) {
        j++;
      }
      // 小数：数字 + 点 + 数字。小数段只吃**纯数字**（`一点八九亿` 的「亿」
      // 属于后面的独立片段，不能并进来，否则会被解析成 1.9 亿）。
      if (j + 1 < run.length &&
          run[j] == '点' &&
          _digitOnlyChars.contains(run[j + 1])) {
        j++;
        while (j < run.length && _digitOnlyChars.contains(run[j])) {
          j++;
        }
      }
      if (_chineseNumberToDigits(run.substring(i, j)) == null) {
        i = j;
        continue;
      }
      if (i > textStart) {
        pieces.add(_RunPiece(run.substring(textStart, i), textStart, i, false));
      }
      pieces.add(_RunPiece(run.substring(i, j), i, j, true));
      i = j;
      textStart = j;
    }
    if (textStart < run.length) {
      pieces.add(
        _RunPiece(run.substring(textStart), textStart, run.length, false),
      );
    }
    return pieces;
  }

  /// 把一段中文数字读法转成阿拉伯数字串；不是数字读法时返回 null。
  ///
  /// - 纯数字串（二零二八 / 二九六）→ 逐位；
  /// - 带单位（十/百/千/万/亿）→ 基数读法解析成整数；
  /// - 以「百/千/万/亿」开头的是词（万一、千千万万），不转换；
  /// - 单个字（一 / 十）保持原样：它们的读法本来就与数字展开一致
  ///   （小数部分例外：`一点五` 的整数/小数段都允许单个数字）。
  static String? _chineseNumberToDigits(String run,
      {bool allowSingle = false}) {
    if (run.isEmpty) return null;
    if ('百千万亿'.contains(run[0])) return null;

    final dot = run.indexOf('点');
    if (dot >= 0) {
      final head =
          _chineseNumberToDigits(run.substring(0, dot), allowSingle: true);
      final tail =
          _chineseNumberToDigits(run.substring(dot + 1), allowSingle: true);
      if (head == null || tail == null) return null;
      return '$head.$tail';
    }

    final hasUnit = run.split('').any(
          (ch) => ch == '十' || ch == '百' || ch == '千' || ch == '万' || ch == '亿',
        );
    if (!hasUnit) {
      if (run.length < 2 && !allowSingle) return null;
      final buffer = StringBuffer();
      for (final ch in run.split('')) {
        final digit = _digitValue(ch);
        if (digit < 0) return null;
        buffer.write(digit);
      }
      return buffer.toString();
    }
    final value = _parseChineseCardinal(run);
    return value?.toString();
  }

  static int _digitValue(String ch) {
    switch (ch) {
      case '零':
      case '〇':
        return 0;
      case '一':
        return 1;
      case '二':
      case '两':
        return 2;
      case '三':
        return 3;
      case '四':
        return 4;
      case '五':
        return 5;
      case '六':
        return 6;
      case '七':
        return 7;
      case '八':
        return 8;
      case '九':
        return 9;
      default:
        return -1;
    }
  }

  /// 中文数位的倍率（十/百/千/万/亿）。
  static int _unitValue(String ch) {
    switch (ch) {
      case '十':
        return 10;
      case '百':
        return 100;
      case '千':
        return 1000;
      case '万':
        return 10000;
      case '亿':
        return 100000000;
      default:
        return 1;
    }
  }

  /// 解析带单位的中文基数读法（`二百九十六` → 296、`十一万` → 110000）。
  static int? _parseChineseCardinal(String run) {
    var total = 0;
    var section = 0;
    var number = 0;
    var seenDigit = false;
    for (final ch in run.split('')) {
      final digit = _digitValue(ch);
      if (digit >= 0) {
        number = digit;
        seenDigit = true;
        continue;
      }
      switch (ch) {
        case '十':
        case '百':
        case '千':
          final unit = ch == '十' ? 10 : (ch == '百' ? 100 : 1000);
          if (!seenDigit) number = 1;
          section += number * unit;
          number = 0;
          seenDigit = false;
        case '万':
          section += number;
          number = 0;
          seenDigit = false;
          total += section * 10000;
          section = 0;
        case '亿':
          section += number;
          number = 0;
          seenDigit = false;
          total = (total + section) * 100000000;
          section = 0;
        default:
          return null;
      }
    }
    return total + section + number;
  }

  /// 构造单字音节 token。
  ///
  /// [primaryWithTone] 是上下文主读音（如 `hang2`）；为空时取该字的第一读音。
  NormToken _chineseToken(String ch, int start, String? primaryWithTone) {
    final all = _allReadings(ch);
    final primary =
        primaryWithTone ?? (all.isNotEmpty ? all.first : _safePinyin(ch));
    final tone = _toneOf(primary);
    final pinyin = _stripTone(primary);
    return NormToken(
      raw: ch,
      pinyin: pinyin,
      fuzzy: _fuzzyKey(pinyin, ch),
      readings: _readingsOf(pinyin, all),
      tone: tone,
      isLatin: false,
      srcStart: start,
      srcEnd: start + ch.length,
    );
  }

  /// 把一个中文读法片段追加为 token，字符偏移夹回原文区间。
  ///
  /// 读法本身已经是数字展开的结果（`二九六`），**不能再走数字规范化**，
  /// 否则会无限递归。
  void _appendChinese(
      List<NormToken> out, String text, int srcStart, int srcEnd) {
    final run = <NormToken>[];
    _appendChineseText(run, text, srcStart);
    for (var i = 0; i < run.length; i++) {
      // 数字读法的字符数可能多于原文（如 80% → 百分之八十），偏移夹在原文区间内。
      final offset = (srcStart + i).clamp(srcStart, srcEnd - 1);
      out.add(run[i]._withOffsets(offset, offset + 1));
    }
  }

  String _safePinyin(String ch) {
    try {
      final pinyin = PinyinHelper.getPinyin(ch, separator: '');
      return pinyin.isEmpty || pinyin.contains(' ') ? ch : pinyin;
    } catch (_) {
      return ch;
    }
  }

  /// 该字的全部读音（带声调数字，如 `hang2`）。
  List<String> _allReadings(String ch) {
    try {
      return PinyinHelper.convertToPinyinArray(
        ch,
        PinyinFormat.WITH_TONE_NUMBER,
      );
    } catch (_) {
      return const [];
    }
  }

  Set<String> _readingsOf(String primary, List<String> all) {
    final keys = <String>{fuzzyOf(primary)};
    for (final item in all) {
      final syllable = _stripTone(item);
      if (syllable.isEmpty) continue;
      keys.add(fuzzyOf(syllable));
    }
    return keys;
  }

  /// 英文/拉丁 token 整体作为一个读音单元，不做逐字母切分。
  Set<String> _literalReadings(String raw) => {raw};

  String _fuzzyKey(String pinyin, String fallback) {
    return pinyin.isEmpty ? fallback : fuzzyOf(pinyin);
  }

  static int _toneOf(String syllable) {
    if (syllable.isEmpty) return 0;
    final last = syllable.codeUnitAt(syllable.length - 1);
    if (last >= 49 && last <= 53) return last - 48;
    return 0;
  }

  static String _stripTone(String syllable) =>
      syllable.replaceAll(RegExp('[0-9]'), '');

  String _numberToReading(String raw, bool percent) {
    final parts = raw.split('.');
    final integer = parts.first;
    final buffer = StringBuffer();
    if (integer.length >= 3 ||
        (integer.length > 1 && integer.startsWith('0'))) {
      for (final ch in integer.split('')) {
        buffer.write(_digitChar(ch));
      }
    } else {
      buffer.write(_twoDigitReading(int.tryParse(integer) ?? 0));
    }
    if (parts.length > 1) {
      buffer.write('点');
      for (final ch in parts[1].split('')) {
        buffer.write(_digitChar(ch));
      }
    }
    if (percent) return '百分之${buffer.toString()}';
    return buffer.toString();
  }

  String _digitChar(String ch) {
    const digits = ['零', '一', '二', '三', '四', '五', '六', '七', '八', '九'];
    final n = int.tryParse(ch);
    if (n == null || n < 0 || n > 9) return '';
    return digits[n];
  }

  String _twoDigitReading(int n) {
    if (n <= 9) return _digitChar('$n');
    if (n == 10) return '十';
    if (n < 20) return '十${_digitChar('${n % 10}')}';
    final tens = _digitChar('${n ~/ 10}');
    final ones = n % 10;
    return ones == 0 ? '$tens十' : '$tens十${_digitChar('$ones')}';
  }

  bool _isDigit(String ch) => ch.codeUnitAt(0) >= 48 && ch.codeUnitAt(0) <= 57;

  bool _isLatinLetter(String ch) {
    final c = ch.codeUnitAt(0);
    return (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
  }
}

/// 中文片段里的一段：普通文本或数字读法。
class _RunPiece {
  const _RunPiece(this.text, this.start, this.end, this.isNumber);

  final String text;
  final int start;
  final int end;
  final bool isNumber;
}
