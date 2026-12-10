import 'normalizer.dart';
import 'script_index.dart';

/// 一行台本的读音覆盖度。
class LineCoverage {
  /// 创建覆盖度快照。
  const LineCoverage({
    required this.line,
    required this.matched,
    required this.total,
    required this.farthest,
  });

  /// 行号。
  final int line;

  /// 已命中的有效音节数。
  final int matched;

  /// 该行的有效音节总数。
  final int total;

  /// 最远命中的音节下标（0 起；无命中为 0）。
  final int farthest;

  /// 覆盖率 = 命中音节 / 有效音节。
  double get ratio => total == 0 ? 0 : matched / total;

  /// 最远命中位置比例（防止只读到行首就放行）。
  double get farthestRatio => total == 0 ? 0 : (farthest + 1) / total;

  @override
  String toString() => 'LineCoverage(line=$line, $matched/$total, '
      'ratio=${ratio.toStringAsFixed(2)}, far=${farthestRatio.toStringAsFixed(2)})';
}

/// 行级读音覆盖率累加器。
///
/// 判定单位从「逐字命中」改为「整行覆盖」：识别流里读到的音节按行内顺序
/// 打点，行内个别字漏读/错读/跳词只让覆盖率略降，不会卡住跟随。
///
/// 两个防作弊条件（缺一不可）：
/// 1. 覆盖率达标（按行长分档，见 [requiredCoverage]）；
/// 2. 最远命中位置达标（[minFarthestRatio]）——只读到行首关键词、或者
///    零散同音命中，都无法靠「分子够大」蒙混过关。
///
/// 命中只允许在行内**单调前进**（可跳过最多 [skipWindow] 个音节），
/// 乱序命中不计入；这使噪声很难偶然拼出高覆盖率。
class LineCoverageTracker {
  /// 创建累加器。
  LineCoverageTracker(this.index);

  /// 台本索引。
  final ScriptIndex index;

  /// 行内允许一次跳过的未命中音节数（跳词/口误容忍）。
  static const int skipWindow = 3;

  /// 至少命中多少个音节才算有效证据。
  static const int minMatched = 3;

  /// 最远命中位置下限：最后一击必须落在本行 60% 之后。
  static const double minFarthestRatio = 0.6;

  /// 判定为「已读到行尾」的最远命中位置。
  ///
  /// 命中在行内单调前进（每步最多跳 [skipWindow] 个音节），能走到行尾说明
  /// 朗读确实覆盖了整行，而不是零散同音凑出来的。取 0.9：无关语音实测上界
  /// 0.56，真读普遍 1.00，0.9 落在两者之间且偏向真读一侧。
  static const double tailFarthestRatio = 0.9;

  /// 已读到行尾时要求的覆盖率。
  ///
  /// 低于 [requiredCoverage] 的常规门槛：行尾本身就是强证据，此时覆盖率只
  /// 作「确实读了不少」的兜底，避免噪声下识别错误把整行覆盖通道整个关掉。
  static const double tailCoverage = 0.35;

  /// 按行长分档的覆盖率门槛。
  ///
  /// 短行（≤5 音节）一个字的权重太大，要求 90%；长行允许 35% 的漏读。
  static double requiredCoverage(int total) {
    if (total <= 5) return 0.9;
    if (total <= 12) return 0.8;
    if (total <= 25) return 0.72;
    return 0.65;
  }

  int _line = -1;
  List<bool> _hit = const <bool>[];
  int _cursor = 0;

  /// 清空累计（手动跳转 / 停止跟随时调用）。
  void reset() {
    _line = -1;
    _hit = const <bool>[];
    _cursor = 0;
  }

  /// 当前行的覆盖度快照。
  LineCoverage get coverage {
    final total = _hit.length;
    var matched = 0;
    var farthest = 0;
    for (var i = 0; i < total; i++) {
      if (_hit[i]) {
        matched++;
        farthest = i;
      }
    }
    return LineCoverage(
      line: _line,
      matched: matched,
      total: total,
      farthest: farthest,
    );
  }

  /// 用一段识别文本更新 [line] 行的覆盖度。
  LineCoverage update(int line, List<NormToken> spoken) {
    final from = index.startTokenOfLine(line);
    final to = index.endTokenOfLine(line);
    if (line != _line) {
      _line = line;
      _hit = List<bool>.filled(to - from, false);
      _cursor = from;
    }
    if (_hit.isEmpty) return coverage;

    for (final token in spoken) {
      var j = _cursor;
      final limit = _cursor + skipWindow;
      while (j < to && j <= limit) {
        if (index.tokens[j].matches(token)) {
          _hit[j - from] = true;
          _cursor = j + 1;
          break;
        }
        j++;
      }
    }
    return coverage;
  }

  /// 当前行是否达到放行条件。
  bool allowsAdvance(LineCoverage value) {
    if (value.total == 0 || value.matched < minMatched) return false;
    if (value.farthestRatio < minFarthestRatio) return false;
    // 读到行尾时放宽覆盖率：噪声下识别错误会让覆盖率掉到 0.4–0.5（真机 0 dB
    // 实测最高 0.49、5 dB 0.83），而长行要求 0.65，整行覆盖通道因此从不放行，
    // 明明已经读到行尾却只能等闸门弱命中累计（weakHitsRequired）慢慢推。
    //
    // 安全性依据（真机对照）：无关语音的 farthestRatio 上界只有 0.56
    // （r1_post 0.56 / r1_reanchor_repeat 0.36 / r4_reread_post 0.02），
    // 真读普遍到 1.00——两者在「最远命中位置」上分离得很干净，因此行尾
    // 区间可以安全地只要求较低覆盖率。
    final required = value.farthestRatio >= tailFarthestRatio
        ? tailCoverage
        : requiredCoverage(value.total);
    return value.ratio >= required;
  }
}
