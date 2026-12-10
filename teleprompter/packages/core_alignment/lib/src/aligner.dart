import 'dart:math' as math;

import 'match_tolerance.dart';
import 'normalizer.dart';
import 'script_index.dart';

/// 对齐结果来自哪条通道（取证用，不参与任何判定）。
enum AlignSource {
  /// 锚点窗口 DP。
  anchorWindow,

  /// 预筛窗口 DP。
  prescreen,

  /// 失败重定位 DP。
  reanchor,

  /// 未命中 / 等待，没有位置变更。
  hold,
}

/// 一次对齐的结果（§5.5 输出）。
class AlignResult {
  /// 创建对齐结果。
  const AlignResult({
    required this.anchorToken,
    required this.anchorLine,
    required this.confidence,
    required this.cost,
    required this.isFinal,
    this.anchorCharOffset = 0,
    this.spanLength = 0,
    this.spanCost = 0,
    this.matched = true,
    this.pending = false,
    this.reanchored = false,
    this.suggestedLine = -1,
    this.source = AlignSource.anchorWindow,
    this.textSyllables = 0,
    this.windowStartToken = -1,
    this.firstHitToken = -1,
    this.firstHitTextIndex = -1,
    this.matchRun = 0,
    this.anchorRun = 0,
  });

  /// 无位置变更的结果（未命中 / 证据不足）。
  ///
  /// 这类结果仍然要送到 UI：识别文本和解码耗时必须继续刷新，
  /// 否则「对不上台本」会被误认成「识别坏了」。位置由 [anchorLine] 原样带回。
  const AlignResult.hold({
    required this.anchorLine,
    this.anchorCharOffset = 0,
    this.isFinal = false,
    this.pending = false,
    this.suggestedLine = -1,
    this.textSyllables = 0,
    this.windowStartToken = -1,
  })  : anchorToken = -1,
        confidence = 0,
        cost = 0,
        spanLength = 0,
        spanCost = 0,
        matched = false,
        reanchored = false,
        source = AlignSource.hold,
        firstHitToken = -1,
        firstHitTextIndex = -1,
        matchRun = 0,
        anchorRun = 0;

  /// 命中的 token 下标。
  final int anchorToken;

  /// 命中的行号（段落化后即段落号）。
  final int anchorLine;

  /// 命中 token 在行文本内的字符偏移。
  ///
  /// 段落化后一行包含整段文字，阅读锚点需要下沉到段内字符才能连续跟随；
  /// 旧版按句切行时该值通常为 0。
  final int anchorCharOffset;

  /// 归一化置信度（0–1）。
  final double confidence;

  /// DP 路径代价。
  final double cost;

  /// 是否为最终结果。
  final bool isFinal;

  /// 置信度统计区间的长度（音节数）= 本次识别文本的全部音节。
  ///
  /// 统计区间从**文本起点**算起（不是从首个命中算起）：首个命中之前的台本
  /// 跳过与文本插入同样计入 [spanCost]，否则「前面全是跳过/插入、只有尾部
  /// 3 个音节命中」的假路径能拿到满分置信度。
  final int spanLength;

  /// 置信度统计区间内的累计代价（整条 DP 路径的代价）。
  final double spanCost;

  /// 是否真正命中台本。
  ///
  /// false 表示本次只用于刷新识别展示，不得作为位置推进依据。
  final bool matched;

  /// 证据不足（端点重置后只有 1–2 个音节）：等待，不当作零证据。
  final bool pending;

  /// 本条结果来自「失败重定位」路径。
  final bool reanchored;

  /// 重定位发现、但被 +3 行规则拒绝的候选行；-1 表示没有。
  ///
  /// 只用于日志/提示，调用方不得据此移动阅读位置。
  final int suggestedLine;

  /// 本条结果来自哪条通道（取证用）。
  final AlignSource source;

  /// 本次识别文本的音节数（取证用）。
  final int textSyllables;

  /// 本次 DP 的窗口起点 token（取证用；hold 结果为分句起点或 -1）。
  final int windowStartToken;

  /// 路径上第一个命中的台本 token 绝对下标（取证用）。
  ///
  /// 与 [windowStartToken] 相减即「首个命中距窗口起点多少个音节」：该值接近
  /// `band` 说明锚点靠免费前缀跳过才落到前面，是跳读取证的关键字段。
  /// 仅在 [AlignEngine.diagnostics] 打开时有值，否则为 -1。
  final int firstHitToken;

  /// 路径上第一个命中的识别音节下标（0 起，取证用；无命中为 -1）。
  final int firstHitTextIndex;

  /// 路径上出现过的最长连续命中游程（音节数）。
  ///
  /// 无关语音的命中是零散的（真机取证：无关内容最长游程 2–3），真实朗读成段
  /// 出现；低于 `AlignEngine.minMatchRun` 的结果不作为命中返回。
  final int matchRun;

  /// **以锚点结尾**的连续命中游程（音节数）。
  ///
  /// 混合分句（本人朗读 → 别人插话）里 maxRun 很长但锚点落在零散命中上；
  /// 低于 `AlignEngine.minAnchorRun` 的结果不作为命中返回。
  final int anchorRun;

  AlignResult _asReanchored() => AlignResult(
        anchorToken: anchorToken,
        anchorLine: anchorLine,
        confidence: confidence,
        cost: cost,
        isFinal: isFinal,
        anchorCharOffset: anchorCharOffset,
        spanLength: spanLength,
        spanCost: spanCost,
        reanchored: true,
        source: AlignSource.reanchor,
        textSyllables: textSyllables,
        windowStartToken: windowStartToken,
        firstHitToken: firstHitToken,
        firstHitTextIndex: firstHitTextIndex,
        matchRun: matchRun,
        anchorRun: anchorRun,
      );

  @override
  String toString() =>
      'AlignResult(line=$anchorLine, token=$anchorToken, conf=${confidence.toStringAsFixed(2)})';
}

/// 对齐性能计数：只在评测/诊断时打开，生产路径保持关闭（零额外开销）。
class AlignMetrics {
  /// 是否采集（默认关闭）。
  bool enabled = false;

  /// DP 总次数（锚点窗口 + 预筛 + 重锚）。
  int dpRuns = 0;

  /// DP 实际访问的格子数（受窗口 200 / 带宽 40 约束）。
  int dpCells = 0;

  /// 其中由预筛额外触发的 DP 次数。
  int prescreenDpRuns = 0;

  /// 重锚扫描（在 900 token 范围上做音节命中率滑窗）的次数。
  int reanchorScans = 0;

  /// 重锚扫描后再跑 DP 的次数。
  int reanchorDpRuns = 0;

  /// 累计 DP 耗时（微秒）。
  double dpMicros = 0;

  final Stopwatch _clock = Stopwatch();

  /// 清零计数。
  void reset() {
    dpRuns = 0;
    dpCells = 0;
    prescreenDpRuns = 0;
    reanchorScans = 0;
    reanchorDpRuns = 0;
    dpMicros = 0;
  }

  /// 序列化为报告字段。
  Map<String, Object?> toJson() => {
        'dpRuns': dpRuns,
        'dpCells': dpCells,
        'prescreenDpRuns': prescreenDpRuns,
        'reanchorScans': reanchorScans,
        'reanchorDpRuns': reanchorDpRuns,
        'dpMicros': (dpMicros * 10).round() / 10,
      };
}

/// 拼音音节命中率预筛 + 窗口单调 DP 精定位（§5.5 步骤 2）。
///
/// 口径（0.25.0 起）：对齐单位是**音节**——中文一字即一个音节，英文术语整体
/// 一个 token；比较用无声调拼音的模糊等价类，声调只作为同音/近音之间的
/// 微小加分（[toneMismatchCost]），不构成硬条件。
///
/// 代价与置信度也按音节重算：
/// - 替换/漏读（台本有、识别没有）/多读（识别有、台本没有）各记 1 个音节错误；
/// - 声调不同额外 +0.1，仅用于在多音字候选之间做稳定选择；
/// - `span` = 本次识别文本的全部音节数（含首个命中之前的部分）；
/// - `confidence = 1 - spanError / (span × errorBudgetPerSyllable)`，即
///   **整条路径的音节一致率**（1 = 每个音节都对上，0 = 完全对不上）。
///   首个命中之前的台本跳过与文本插入同样计入 `spanError`：锚点必须能被
///   已识别音节解释，远处一段偶然同音拿不到高分；置信度归零按未命中处理。
class AlignEngine {
  /// 创建对齐引擎。
  AlignEngine(
    this.index, {
    this.windowW = 200,
    this.band = 40,
    this.matchCost = 0.0,
    this.subCost = 1.0,
    this.delCost = 1.0,
    this.insCost = 1.0,
    this.toneMismatchCost = 0.1,
    this.errorBudgetPerSyllable = 1.0,
    this.lookAheadLines = 3,
    this.minScore = 0.35,
    this.prescreenTakeoverFloor = 0.5,
    this.reanchorMinConfidence = 0.5,
    Normalizer normalizer = const Normalizer(),
  }) : _normalizer = normalizer;

  /// 按匹配档位创建对齐引擎（与 `LineStepGate.fromProfile` 同源）。
  factory AlignEngine.fromProfile(
    ScriptIndex index,
    MatchProfile profile, {
    Normalizer normalizer = const Normalizer(),
  }) {
    return AlignEngine(
      index,
      lookAheadLines: profile.lookAheadLines,
      minScore: profile.weakConfidence,
      prescreenTakeoverFloor: profile.confirmConfidence,
      reanchorMinConfidence: profile.confirmConfidence,
      normalizer: normalizer,
    );
  }

  /// 运行中切换匹配档位：只改阈值，不重建索引、不重置分句状态。
  ///
  /// 切档后对齐器的窗口范围与接管阈值必须跟着变，否则「最严格档」只在闸门
  /// 生效，对齐层仍在用会话创建时的档位（R5）。
  void applyProfile(MatchProfile profile) {
    lookAheadLines = profile.lookAheadLines;
    minScore = profile.weakConfidence;
    prescreenTakeoverFloor = profile.confirmConfidence;
    reanchorMinConfidence = profile.confirmConfidence;
  }

  /// 台本索引。
  final ScriptIndex index;

  /// DP 窗口宽度（token 数）。
  final int windowW;

  /// 单调约束带宽（token 数）。
  final int band;

  /// 匹配代价。
  final double matchCost;

  /// 替换代价（1 个音节对不上）。
  final double subCost;

  /// 删除代价（台本有、识别漏读 1 个音节）。
  final double delCost;

  /// 插入代价（识别多出 1 个音节，如口头禅）。
  final double insCost;

  /// 声调不同的额外代价：只做加分项，不影响是否命中。
  final double toneMismatchCost;

  /// 每个音节允许的累计错误预算（置信度归零点），1.0 = 音节一致率。
  final double errorBudgetPerSyllable;

  /// 预筛向前看的行数（随档位变化）。
  int lookAheadLines;

  /// 预筛命中率下限（低于该值不额外跑窗口；随档位变化）。
  double minScore;

  /// 预筛接管的置信度下限（随档位变化）。
  double prescreenTakeoverFloor;

  /// 失败重定位接受的置信度下限（随档位变化）。
  double reanchorMinConfidence;

  final Normalizer _normalizer;

  /// 诊断计数（默认关闭；评测用 `metrics.enabled = true` 打开）。
  final AlignMetrics metrics = AlignMetrics();

  /// 是否采集取证字段（默认关闭，生产路径零额外开销）。
  ///
  /// 打开后 DP 会额外记录「路径上第一个命中的台本 token」，用于在真机上
  /// 区分「锚点靠免费前缀跳过才落到前面」与「锚点确实跟着朗读前进」。
  /// 只影响 [AlignResult.firstHitToken] 是否有值，不改变任何判定结果。
  bool diagnostics = false;

  /// 当前分句起点 token（取证用；尚未建立时为 -1）。
  int get utteranceStartToken => _utteranceStartToken ?? -1;

  /// 连续未命中次数（取证用）。
  int get missStreak => _missStreak;

  /// 重定位冷却剩余的正常命中次数（取证用）。
  int get reanchorCooldown => _reanchorCooldown;

  /// 少于 3 个音节不构成证据：端点重置后的第一个 partial 记为「等待」，
  /// 不计入未命中次数，也不清零闸门的弱命中累计。
  static const int pendingMinSyllables = 3;

  /// 窗口起点之后允许**免费跳过**的台本 token 数。
  ///
  /// 识别文本的起点未必正好落在窗口起点（分句起点估计偏早/偏晚）：真机取证
  /// （2026-12-10，干净语料）显示正常跟随时首个命中距窗口起点的中位数是 4、
  /// p90 是 7，这几个音节的偏差必须容忍。超出部分按 [delCost] 计费：旧实现
  /// 把整行前缀都设为免费（`dp[i] = 0`），首个命中可以零代价落在窗口起点后
  /// 最多 `band`(40) 个音节，远处一段偶然同音就能拿到满分置信度，锚点于是
  /// 抢到朗读前面（取证：端点后 3 个音节的噪声文本命中前方 23 个音节、
  /// 置信度 0.97，页面在行内一次前跳 30 个字符）。
  static const int freePrefixTokens = 5;

  /// 失败重定位要求的最小识别音节数。
  ///
  /// 与 `minLeapSpanSyllables` 同口径：短文本不足以支撑一次重定位（3 个音节
  /// 在 900 token 范围里几乎必然能撞上同音片段），短文本只允许原地等待，
  /// 等同一条分句继续变长后再评估。
  static const int reanchorMinSyllables = 6;

  /// 锚点硬上限的漏读余量下限（音节）。
  ///
  /// 锚点最多落在「窗口起点 + 已识别音节数 + 余量」处；余量按
  /// [skipAllowanceRatio] 给，短文本至少给这么多，避免「读漏一个词」就被判死。
  /// 8 = 免费前缀 5 + 3 个音节的读漏。
  static const int minSkipAllowance = 8;

  /// 锚点硬上限的漏读余量比例（相对本次识别音节数）。
  ///
  /// 真机取证（干净语料）路径上跳过的台本 token 最多占 11%，10 dB 噪声下
  /// 最多占 26%（101 音节跳过 26 个）；超过 30% 的对齐基本都是噪声里凑出来的。
  static const double skipAllowanceRatio = 0.3;

  /// 要求的最小连续命中游程（长文本）。
  ///
  /// 无关语音（别人说话）能在窗口里撞上零散同音，置信度能到 0.3 上下，但
  /// 命中是散的；真实朗读的命中成段出现。取 4：中文四字短语级别的巧合仍可能
  /// 出现，但配合置信度门槛已不足以驱动推进。
  static const int minMatchRun = 4;

  /// 短文本（少于 [shortTextSyllables] 个音节）要求的最小连续命中游程。
  ///
  /// 3–7 个音节的分句本身最长游程就有限，要求 4 会让「谢谢大家」这类短句
  /// 永远拿不到证据；短句仍由置信度门槛把关。
  static const int minMatchRunShort = 3;

  /// 短文本的音节数上限（低于该值用 [minMatchRunShort]）。
  static const int shortTextSyllables = 8;

  /// 锚点自身要求的最小连续命中（长文本）。
  ///
  /// 锚点必须落在一段连续命中的末尾：混合分句（本人朗读 → 别人插话）里，
  /// DP 会用零散同音把锚点一点点往前推，锚点级游程能识别出这种情况。
  static const int minAnchorRun = 3;

  /// 短文本的锚点最小连续命中。
  static const int minAnchorRunShort = 2;

  /// 连续未命中多少次后尝试重定位。
  static const int reanchorAfterMisses = 3;

  /// 重定位向前扫描的 token 上限（约 900 个音节）。
  static const int reanchorScanTokens = 900;

  /// 重定位单次允许的最大跨行数，与其他三条通道共用同一红线。
  static const int reanchorMaxLeapLines = 3;

  /// 重定位接受的置信度下限（默认 0.5；由档位通过 [applyProfile] 覆盖）。
  static const double defaultReanchorMinConfidence = 0.5;

  /// 单次即确认的高置信度。
  ///
  /// **已停用（R14/D1）**：重复短语台本下朗读者重读一遍开场白就能拿到
  /// conf = 1.000，这个阈值必然命中，「连续两次同落点」形同虚设，一次就跳
  /// 3 行。重锚现在一律要求同一落点连续两次。保留常量只为不破坏公开 API，
  /// 不再有任何判定引用它。
  static const double reanchorDirectConfidence = 0.8;

  /// 一次重定位确认后，必须先出现多少次正常命中才允许下一次重定位。
  ///
  /// 没有这道冷却，「卡住 → 重锚 3 行 → 又卡住 → 再重锚 3 行」会在几秒内
  /// 累积成十行以上的跳读；正常命中说明新窗口已经和朗读位置对上，才重新放行。
  static const int reanchorCooldownMatches = 3;

  /// 重锚要求的「文本新颖度」下限（R16/D1）。
  ///
  /// 「同一落点连续两次」在流式 partial 下形同虚设：一条分句的多个 partial
  /// 文本高度相关，等于免费给了好几次「确认」。重复短语台本下，朗读者重读
  /// 一遍开场白就能让两个 partial 都落在后面那处重复上，锚点一次跳 3 行。
  ///
  /// 新颖度按**文本序列**判重：本次识别文本与「之前分句已对齐过的文本」之间
  /// 最长公共连续片段占本次文本的比例；比例越高说明这次念的是念过的原话。
  ///
  /// **不能按读音判重**（R16 返工）：中文常用音节只有几百个，读过几行之后
  /// 「已见读音」就饱和了——一个从未读过的全新行，只要用字常见就会被判成
  /// 「念旧内容」。实测预热 4 行后目标行新颖度跌到 0.286、预热 6 行跌到
  /// 0.071，重锚通道整段失效，而这是「行中段命中」的唯一通道（预筛对行中段
  /// `skipped=12/8 → rejectBy=skipCap`）。按 token 序列判重没有这个问题：
  /// 同一段话要**逐 token 连续**相同才算重复。
  static const double reanchorMaxRepeatRatio = 0.5;

  /// 文本记忆的保留条数（最近多少个分句）。
  ///
  /// 有界即可：判重是按序列的，不会像读音并集那样饱和，所以这里只防内存
  /// 增长，不承担「自愈」职责。换稿 / 手动跳行 / 重新开始跟随仍应调用
  /// [resetConsumed] 立即清空。
  static const int consumedMemory = 32;

  int _missStreak = 0;
  int _reanchorLine = -1;
  int _reanchorHits = 0;
  int _reanchorCooldown = 0;

  /// 分句代数：每次判定为新分句时递增。
  ///
  /// 只与**更早分句**的文本比对，避免同一条分句的 partial 互相判重（后一个
  /// partial 天然包含前一个 partial 作为前缀）。
  int _utteranceGeneration = 0;

  /// 最近 [consumedMemory] 个分句里已被接受的对齐文本（模糊等价类序列）。
  ///
  /// 只在**锚点窗口 / 预筛 / 重锚确认**这三种「真正接受」的结果上累积；
  /// 未命中与等待态不累积。
  final List<_ConsumedText> _consumedHistory = <_ConsumedText>[];

  /// 把一次被接受的识别文本记入 [_consumedHistory]。
  void _recordConsumed(List<NormToken> asr) {
    _consumedHistory.add(_ConsumedText(
      generation: _utteranceGeneration,
      fuzzies: [for (final token in asr) token.fuzzy],
    ));
    while (_consumedHistory.length > consumedMemory) {
      _consumedHistory.removeAt(0);
    }
  }

  /// 本次识别文本与更早分句的最长公共连续片段长度（token 数，按模糊等价类）。
  int _longestRepeat(List<NormToken> asr) {
    if (asr.isEmpty || _consumedHistory.isEmpty) return 0;
    final fuzzies = [for (final token in asr) token.fuzzy];
    var best = 0;
    for (final entry in _consumedHistory) {
      if (entry.generation >= _utteranceGeneration) continue;
      final run = _longestCommonRun(fuzzies, entry.fuzzies);
      if (run > best) best = run;
    }
    return best;
  }

  /// 本次识别文本是否「基本是念过的原话」（重锚通道的判重闸）。
  ///
  /// 口径：模糊等价类序列的最长公共连续片段占本次文本的比例
  /// ≥ [reanchorMaxRepeatRatio] 即判为重复。
  bool _isRepeat(List<NormToken> asr) {
    if (asr.isEmpty) return false;
    return _longestRepeat(asr) / asr.length >= reanchorMaxRepeatRatio;
  }

  /// 已被锚点命中过的**行**的模糊等价类内容（最近 [consumedMemory] 行）。
  ///
  /// 预筛判重用：候选行如果与某个**别的**已读行内容高度重合，说明它是台本里
  /// 的重复段落，朗读者重读前面那处时预筛会误把锚点推到这里。
  final List<_AnchoredLine> _anchoredLineContent = <_AnchoredLine>[];

  /// 记录一次被接受的对齐所命中的行内容。
  void _recordAnchoredLine(int line) {
    if (index.tokenCount == 0) return;
    final start = index.startTokenOfLine(line);
    final end = index.endTokenOfLine(line);
    if (end <= start) return;
    _anchoredLineContent.add(_AnchoredLine(
      line: line,
      fuzzies: [for (var i = start; i < end; i++) index.tokens[i].fuzzy],
    ));
    while (_anchoredLineContent.length > consumedMemory) {
      _anchoredLineContent.removeAt(0);
    }
  }

  /// 候选行是否是「已读行的重复」（预筛通道的判重闸，R19/D6）。
  ///
  /// 与重锚的判重口径不同，这里比的是**台本内容**而不是识别文本：
  /// 预筛的语义是「远行命中率严格高于当前行」，重复短语台本下这条语义会
  /// 失效——锚点一旦走过第一处，当前行命中率变低，朗读者**重读**第一处的
  /// 文本反而让后面那处重复拿到严格更高的命中率（真机 R1/R1b：0→1→2→3）。
  ///
  /// 按「候选行内容 vs 已锚定行内容」判重，而不是按「识别文本 vs 已消费
  /// 文本」：后者会把「反复喂同一段证据去推一个**全新**的落点」也判死
  /// （`follow_sim_test` 的 10 秒预算用例就是这种形态），那不是重复短语。
  ///
  /// **必须排除候选行自身**：预筛的窗口起点是「上一条更新推进前」的阅读位置，
  /// 会滞后于锚点，候选行常常就是刚被锚定的那一行；拿它跟自己比永远 100%
  /// 重合，会把正常推进全部判死。
  bool _isRepeatedLine(int candidateLine) {
    if (_anchoredLineContent.isEmpty) return false;
    final start = index.startTokenOfLine(candidateLine);
    final end = index.endTokenOfLine(candidateLine);
    if (end <= start) return false;
    final fuzzies = [
      for (var i = start; i < end; i++) index.tokens[i].fuzzy,
    ];
    var best = 0;
    for (final entry in _anchoredLineContent) {
      if (entry.line == candidateLine) continue;
      final run = _longestCommonRun(fuzzies, entry.fuzzies);
      if (run > best) best = run;
    }
    return best / fuzzies.length >= reanchorMaxRepeatRatio;
  }

  /// 两个模糊等价类序列的最长公共连续片段长度。
  static int _longestCommonRun(List<String> a, List<String> b) {
    if (a.isEmpty || b.isEmpty) return 0;
    var best = 0;
    // 滚动一行，O(|a| × |b|) 时间、O(|b|) 空间。
    var prev = List<int>.filled(b.length + 1, 0);
    var cur = List<int>.filled(b.length + 1, 0);
    for (var i = 1; i <= a.length; i++) {
      for (var j = 1; j <= b.length; j++) {
        if (a[i - 1] == b[j - 1]) {
          cur[j] = prev[j - 1] + 1;
          if (cur[j] > best) best = cur[j];
        } else {
          cur[j] = 0;
        }
      }
      final swap = prev;
      prev = cur;
      cur = swap;
    }
    return best;
  }

  /// 清空文本记忆（换稿 / 重新开始跟随 / 手动跳行时调用）。
  void resetConsumed() {
    _consumedHistory.clear();
  }

  /// 当前分句（utterance）的起点 token。端点后重设，分句内保持不变。
  ///
  /// ASR 文本是「本分句累积」的：端点前每次 partial 都在尾部追加，阅读位置
  /// 只落在文本末尾附近。若窗口跟着阅读位置滑动，文本前缀就落在窗口之前，
  /// 只能记为插入代价；更糟的是 DP 带宽 `|i-j| <= band`，当一条分句超过
  /// `band` 个音节（约 8 秒快速朗读）时，真实路径直接落到带宽之外，DP 只能
  /// 用「删掉台本前一段 + 把文本尾巴对到更后面」的假路径，锚点于是先于朗读
  /// 位置滑到后面几行，置信度掉到 0.2–0.3，滚行被冻结（zh_fast 实测
  /// 8.1 s 起连锁前跳、21.5 s 才靠端点新分句追回）。
  ///
  /// 以分句起点为窗口起点后，整条文本重新落在 DP 对角线附近，真实路径可达；
  /// 带宽只约束文本内部的局部错位，不再限制分句长度。
  int? _utteranceStartToken;

  /// 上一次 `align` 是否是端点结果：下一次调用属于新分句。
  bool _lastWasFinal = false;

  /// 上一次识别文本的音节序列（用于判断是否换分句）。
  List<String> _lastRaws = const <String>[];

  /// 对齐一段识别文本；[currentLine] 是当前锚点行。
  ///
  /// [currentCharOffset] 是锚点在该行内的字符偏移（阅读位置）。对齐窗口从
  /// 阅读位置附近开始，而不是从行首开始：识别按端点重置后，新 utterance 往往
  /// 从段落中间开始，从行首起算会把「行首到阅读位置」记成删除代价，DP 于是
  /// 选一条短而错的路径把锚点拉回行首（长段落卡住，读到下一段再猛跳）。
  AlignResult? align(
    String asrText, {
    required int currentLine,
    int currentCharOffset = 0,
    bool isFinal = false,
  }) {
    final asr = _normalizer.normalize(asrText);
    if (asr.isEmpty) return null;

    final raws = [for (final t in asr) t.raw];
    final common = _commonPrefix(raws, _lastRaws);
    // 换分句的判定：端点（显式）或文本与上次几乎没有公共前缀（识别重置、
    // 或调用方换了朗读位置）。同一分句内 partial 只会在尾部追加/小改，
    // 公共前缀仍然很长。
    final newUtterance = _lastWasFinal ||
        _lastRaws.isEmpty ||
        common < math.max(3, (_lastRaws.length * 0.5).floor());
    _lastWasFinal = isFinal;

    // 证据是否足够：按**音节权重**计（拉丁 token 是一个词，记 3）。
    // 纯英文短答（`OK` / `API`）此前只有 1 个 token，永远停在等待态。
    final evidence = asr.fold<int>(0, (sum, t) => sum + t.syllables);
    if (evidence < pendingMinSyllables) {
      return AlignResult.hold(
        anchorLine: currentLine,
        anchorCharOffset: currentCharOffset,
        isFinal: isFinal,
        pending: true,
        textSyllables: asr.length,
        windowStartToken: _utteranceStartToken ?? -1,
      );
    }
    _lastRaws = raws;
    if (newUtterance) _utteranceGeneration++;

    final lineStart = index.startTokenOfLine(currentLine);
    var hint = index.tokenAtOrAfter(currentLine, currentCharOffset);
    // 字符偏移必须属于 [currentLine] 行。调用方可能在跟踪器已内部前移、而
    // 阅读位置还没跟上时沿用上一行的偏移；`tokenAtOrAfter` 越界会返回
    // **下一行行首**，窗口于是整体越过当前行，DP 只能去更后面找词，
    // 表现为「低置信但一直往前跳」。越界即视为过期偏移，退回行首。
    if (hint >= index.endTokenOfLine(currentLine)) hint = lineStart;
    if (newUtterance || _utteranceStartToken == null) {
      _utteranceStartToken = hint;
    } else if (hint - _utteranceStartToken! > asr.length * 1.5 + 10) {
      // 阅读位置已经远远越过「分句起点 + 文本长度」能解释的范围：说明
      // 调用方换了朗读位置（手动跳行/断点续读），旧分句起点作废。
      _utteranceStartToken = hint;
    }
    var anchorResult = _runDp(
      asr,
      _utteranceStartToken!,
      isFinal: isFinal,
      source: AlignSource.anchorWindow,
    );
    if (anchorResult == null && hint > _utteranceStartToken!) {
      // 页面跃迁后窗口起点可能过期：锚点硬上限会把「起点之后很远」的文本
      // 判成未命中，而分句起点还停在跃迁之前（`hint - 起点` 没到重置阈值
      // 时不会重设），于是整条分句一直未命中直到端点。
      // 失败时用当前阅读位置重试一次；门槛（游程/硬上限/置信度）照常生效。
      anchorResult = _runDp(
        asr,
        hint,
        isFinal: isFinal,
        source: AlignSource.anchorWindow,
      );
      if (anchorResult != null) _utteranceStartToken = hint;
    }

    final preLine = _prescreenLine(asr, currentLine);
    AlignResult? preResult;
    if (preLine != null) {
      if (metrics.enabled) metrics.prescreenDpRuns++;
      preResult = _runDp(
        asr,
        index.startTokenOfLine(preLine),
        isFinal: isFinal,
        source: AlignSource.prescreen,
      );
      // 预筛判重闸（R19/D6）：候选行如果是「已读行的重复段落」，拒绝接管。
      //
      // 预筛的语义是「远行命中率严格高于当前行」，重复短语台本下这条语义会
      // 失效——锚点一旦走过第一处，当前行命中率变低，朗读者**重读**第一处的
      // 文本反而让后面那处重复拿到严格更高的命中率，预筛于是把锚点推到重复
      // 处（真机 R1/R1b：0→1→2→3）。
      //
      // 按台本内容判重（候选行 vs 已锚定行），不按识别文本判重：后者会把
      // 「反复喂同一段证据去推一个**全新**落点」也判死（`follow_sim_test`
      // 的 10 秒预算用例），那不是重复短语。
      if (preResult != null && _isRepeatedLine(preLine)) preResult = null;
    }

    final best = _pick(anchorResult, preResult);
    if (best != null) {
      _missStreak = 0;
      _clearReanchor();
      if (_reanchorCooldown > 0) _reanchorCooldown--;
      _recordConsumed(asr);
      _recordAnchoredLine(best.anchorLine);
      return best;
    }

    // 窗口内没有任何命中：连续失败到阈值后做一次更大范围的重定位。
    _missStreak++;
    if (_missStreak >= reanchorAfterMisses) {
      final re = _tryReanchor(
        asr,
        currentLine: currentLine,
        currentCharOffset: currentCharOffset,
        isFinal: isFinal,
      );
      if (re != null) return re;
    }

    return AlignResult.hold(
      anchorLine: currentLine,
      anchorCharOffset: currentCharOffset,
      isFinal: isFinal,
      textSyllables: asr.length,
      windowStartToken: _utteranceStartToken ?? -1,
    );
  }

  /// 预筛接管需要的置信优势（相对锚点窗口结果）。
  static const double _prescreenTakeoverMargin = 0.2;

  /// 锚点窗口有结果时优先使用；预筛只在「显著更优」时才接管。
  ///
  /// 之前允许预筛以 +0.1 的置信优势覆盖锚点结果，快速朗读时会出现
  /// 「0→1→2→3」的低置信连锁前跳：每一次都只是「下一行看起来稍好」，
  /// 但几次叠加后锚点已经冲到尚未读到的段落，随后再也匹配不上。
  ///
  /// 现在要求预筛同时满足「自身置信 ≥ [prescreenTakeoverFloor]（档位强命中
  /// 阈值）」和「比锚点高 ≥0.2」才接管：真正跨行的高置信证据仍能前移，
  /// 而 +0.1 的低置信抖动不再驱动滚动。
  ///
  /// 锚点窗口**失败**时（噪声 / 无关语音的常态）原先直接返回预筛结果，
  /// 完全没有置信度下限（R13/D3）：预筛只要命中率过 [minScore] 就跑 DP，
  /// DP 自身只要求 `confidence > 0`，于是 0.01–0.5 的低置信预筛结果也能
  /// 作为命中交给页面，页面层只剩弱命中阈值一道防线。现在锚点窗口失败时
  /// 预筛同样必须过 [minScore] 下限，否则按未命中处理（走 hold / 重锚）。
  AlignResult? _pick(AlignResult? anchorResult, AlignResult? preResult) {
    if (anchorResult == null) {
      return preResult != null && preResult.confidence >= minScore
          ? preResult
          : null;
    }
    if (preResult == null) return anchorResult;
    if (preResult.confidence >= prescreenTakeoverFloor &&
        preResult.confidence >
            anchorResult.confidence + _prescreenTakeoverMargin) {
      return preResult;
    }
    return anchorResult;
  }

  void _clearReanchor() {
    _reanchorLine = -1;
    _reanchorHits = 0;
  }

  /// 失败重定位：只在正常窗口之外向前扫描，命中后仍受 +3 行硬约束。
  ///
  /// 防跳规则：
  /// - 只允许落在当前行之后（不后退）；
  /// - 落点超过 `currentLine + reanchorMaxLeapLines` 时**不改变位置**，
  ///   只把候选行放进 [AlignResult.suggestedLine] 供展示/日志；
  /// - 同一落点必须连续两次才能确认，避免一次偶然同音就把整页翻过去。
  ///   （单次高置信直接确认已取消，见 [reanchorDirectConfidence]。）
  AlignResult? _tryReanchor(
    List<NormToken> asr, {
    required int currentLine,
    required int currentCharOffset,
    required bool isFinal,
  }) {
    if (index.tokenCount == 0) return null;
    // 冷却期：上一次重锚之后还没重新和朗读位置对上，不再允许第二次跳。
    if (_reanchorCooldown > 0) return null;
    // 短文本不构成重定位证据：3 个音节在 900 token 范围里几乎必然能撞上
    // 同音片段，等同一条分句继续变长后再评估。
    if (asr.length < reanchorMinSyllables) return null;
    if (metrics.enabled) metrics.reanchorScans++;
    // 扫描起点 = 阅读位置之后一个带宽：锚点窗口靠「免费前缀 + 漏读余量」最多
    // 也只能覆盖到那里，再往前就是窗口够不着的范围。
    // 旧实现用「当前行行首 + windowW(200)」，短行脚本（每行 <50 字）下这个
    // 起点已经在 +3 行红线之外，重定位因此永远只会记 suggestedLine、不会移动
    // 锚点——位置错得稍远就再也追不回来。
    final hint = index.tokenAtOrAfter(currentLine, currentCharOffset);
    final from = math.max(hint, index.startTokenOfLine(currentLine)) + band;
    // 终点沿用旧口径（当前行行首 + windowW + 扫描长度），只把起点往前挪，
    // 保证「只给建议行」的远距离发现能力不退化。
    final to = math.min(
      index.tokenCount,
      index.startTokenOfLine(currentLine) + windowW + reanchorScanTokens,
    );
    if (to - from < asr.length) return null;

    final spokenKeys = <String>{for (final token in asr) ...token.readings};
    final span = math.max(asr.length, 6);
    int? bestStart;
    var bestScore = 0.0;
    for (var p = from; p + span <= to; p++) {
      var hit = 0;
      for (var q = p; q < p + span; q++) {
        if (index.tokens[q].readings.any(spokenKeys.contains)) hit++;
      }
      final score = hit / span;
      if (score > bestScore) {
        bestScore = score;
        bestStart = p;
      }
    }
    if (bestStart == null || bestScore < minScore) return null;

    final result = _runDp(
      asr,
      bestStart,
      isFinal: isFinal,
      source: AlignSource.reanchor,
    );
    if (metrics.enabled) metrics.reanchorDpRuns++;
    if (result == null || result.confidence < reanchorMinConfidence) {
      return null;
    }
    // 文本新颖度闸（R16/D1）：本次文本若与「更早分句已对齐过的文本」存在很长
    // 的公共连续片段，说明朗读者只是把念过的原话又念了一遍，不构成「往前走了」
    // 的证据。按模糊等价类序列判重：同一段话要逐 token 连续相同才算重复，
    // 全新行用字再常见也不会被误判。放在置信度之后、落点判定之前：低置信与
    // 超红线仍按原口径处理。
    if (_isRepeat(asr)) {
      return null;
    }
    final line = result.anchorLine;
    // 不后退：重定位只解决「卡在已读位置」，不负责回看。
    if (line <= currentLine) return null;
    if (line > currentLine + reanchorMaxLeapLines) {
      return AlignResult.hold(
        anchorLine: currentLine,
        anchorCharOffset: currentCharOffset,
        isFinal: isFinal,
        suggestedLine: line,
        textSyllables: asr.length,
        windowStartToken: bestStart,
      );
    }
    // 单次高置信直接确认已取消（R14/D1）：重复短语台本下，朗读者重读一遍
    // 开场白就能拿到 conf = 1.000，`reanchorDirectConfidence` 必然命中，
    // 「连续两次同落点」形同虚设；叠加 `span >= minLeapSpanSyllables` 与
    // `conf >= minLeapConfidence` 让 leapCap 放行 3 行，冷却又只对下一次
    // 生效——三道防线同时失效，一次就跳 3 行。现在一律要求同一落点连续两次。
    if (_reanchorLine == line) {
      _reanchorHits++;
    } else {
      _reanchorLine = line;
      _reanchorHits = 1;
    }
    if (_reanchorHits >= 2) {
      _clearReanchor();
      _reanchorCooldown = reanchorCooldownMatches;
      _recordConsumed(asr);
      return result._asReanchored();
    }
    return AlignResult.hold(
      anchorLine: currentLine,
      anchorCharOffset: currentCharOffset,
      isFinal: isFinal,
      suggestedLine: line,
      textSyllables: asr.length,
      windowStartToken: bestStart,
    );
  }

  /// 命中率预筛：只向前看 [currentLine, currentLine+lookAhead]。
  ///
  /// 不再回看 currentLine-2：预筛到后方行会制造「锚点回跳」的对齐起点，
  /// 与「锚点单调不后退」冲突（P3 回跳）。
  ///
  /// **不加距离约束**（R15/D2 复核结论）：曾按「候选行行首须落在
  /// `anchorStart + m + allowance` 之内」加过一道界，离线测量显示它把
  /// 45% / 55% 合成损坏下的整篇真读从「跟到篇尾」打回「卡在第 1 行」——
  /// `_utteranceStartToken` 在强噪声下会滞后，`reach` 偏小，合法候选行被
  /// 整片排除。同时 4000 次随机搜索（朗读者真在 line 0、文本为 line 0 的
  /// 10–70% 损坏版）里，预筛跳到 line≥2 的次数为 **0**：`score > bestScore`
  /// 的严格大于语义 + `bestLine == currentLine` 直接返回 null，已经保证
  /// 预筛只在「远行命中率严格高于当前行」时接管，而那本身就是朗读者已经
  /// 走到远行的证据。原 D2 取证（currentLine=0 喂 line 3 全文）属于
  /// 「朗读者跳过 3 行」的合法场景，不是误触发。
  int? _prescreenLine(List<NormToken> asr, int currentLine) {
    final from = math.max(0, currentLine);
    final to = math.min(index.lineCount - 1, currentLine + lookAheadLines);
    int? bestLine;
    var bestScore = 0.0;
    for (var line = from; line <= to; line++) {
      final keys = index.lineKeys[line];
      if (keys.isEmpty) continue;
      var hit = 0;
      for (final token in asr) {
        // 多音字/近音字按候选读音集合求交，预筛与 DP 口径一致。
        if (token.readings.any(keys.contains)) hit++;
      }
      final score = hit / asr.length;
      if (score > bestScore) {
        bestScore = score;
        bestLine = line;
      }
    }
    if (bestLine == null || bestScore < minScore) return null;
    if (bestLine == currentLine) {
      // 与当前锚点一致，不必额外跑一次窗口。
      return null;
    }
    return bestLine;
  }

  static int _commonPrefix(List<String> a, List<String> b) {
    final n = math.min(a.length, b.length);
    var i = 0;
    while (i < n && a[i] == b[i]) {
      i++;
    }
    return i;
  }

  AlignResult? _runDp(
    List<NormToken> asr,
    int startToken, {
    required bool isFinal,
    required AlignSource source,
  }) {
    if (index.tokenCount == 0 || asr.isEmpty) return null;
    final sw = metrics.enabled
        ? (metrics._clock
          ..reset()
          ..start())
        : null;
    try {
      return _runDpInner(asr, startToken, isFinal: isFinal, source: source);
    } finally {
      if (sw != null) {
        sw.stop();
        metrics.dpRuns++;
        metrics.dpMicros += sw.elapsedMicroseconds;
      }
    }
  }

  AlignResult? _runDpInner(
    List<NormToken> asr,
    int startToken, {
    required bool isFinal,
    required AlignSource source,
  }) {
    if (index.tokenCount == 0 || asr.isEmpty) return null;

    final m = asr.length;

    final start = startToken < 0 ? 0 : startToken;
    // 长分句（> windowW）必须把窗口放长到能覆盖整条文本，否则真实路径落到
    // 窗口之外；带宽已经把访问格子数限制在 m × (2·band+1)，放长窗口不增加
    // 实际 DP 计算量。上限 600 音节（约 2 分钟不停顿）防止异常输入吃内存。
    final reachable = math.min(index.tokenCount - start, 600);
    final n = math.min(reachable, math.max(windowW, m + 2 * band));
    if (n <= 0) return null;
    final cols = n + 1;
    final dp = List<double>.filled((m + 1) * cols, double.infinity);
    final lastMatch = List<int>.filled((m + 1) * cols, -1);
    // 连续命中游程：
    // - curRun：以本格结尾的连续命中长度；
    // - maxRun：整条路径上出现过的最长连续命中（文本级证据）；
    // - anchorRun：**以锚点（最后一个命中 token）结尾**的连续命中长度。
    // 无关语音（别人说话）也能在窗口里撞上零散同音，置信度因此能到 0.3–0.5
    // （真机取证：无关内容最高 0.33；「本人朗读 → 别人插话」的混合分句 0.40–0.53），
    // 但它的命中是**散的**：maxRun 短，或者锚点落在零散命中上（anchorRun 短）。
    final curRun = List<int>.filled((m + 1) * cols, 0);
    final maxRun = List<int>.filled((m + 1) * cols, 0);
    final anchorRun = List<int>.filled((m + 1) * cols, 0);
    // 取证：首个命中的识别音节下标与台本 token。只有 diagnostics 打开时才分配。
    final collect = diagnostics;
    final firstJ =
        collect ? List<int>.filled((m + 1) * cols, -1) : const <int>[];
    final firstToken =
        collect ? List<int>.filled((m + 1) * cols, -1) : const <int>[];

    dp[0] = 0;
    // 台本前缀只在 [freePrefixTokens] 个 token 内免费，超出按删除代价计费。
    // 旧实现把整行前缀都设为免费（`dp[i] = 0`），首个命中可以零代价落在窗口
    // 起点后最多 band 个音节，远处一段偶然同音因此拿到满分置信度（R1）。
    for (var i = 1; i <= n; i++) {
      // dp[i]：已消费 i 个台本 token、尚未消费任何识别音节时的代价。
      dp[i] = i <= freePrefixTokens ? 0 : (i - freePrefixTokens) * delCost;
    }
    for (var j = 1; j <= m; j++) {
      dp[j * cols] = j * insCost;
    }

    var cells = 0;
    for (var j = 1; j <= m; j++) {
      for (var i = 1; i <= n; i++) {
        if ((i - j).abs() > band) continue;
        cells++;
        var best = double.infinity;
        var bestLast = -1;
        var bestFirstJ = -1;
        var bestFirstToken = -1;
        var bestCurRun = 0;
        var bestMaxRun = 0;
        var bestAnchorRun = 0;
        final diagIndex = (j - 1) * cols + (i - 1);
        final upIndex = (j - 1) * cols + i;
        final leftIndex = j * cols + (i - 1);

        final skipAsr = dp[upIndex] + insCost;
        if (skipAsr < best) {
          best = skipAsr;
          bestLast = lastMatch[upIndex];
          bestCurRun = 0;
          bestMaxRun = maxRun[upIndex];
          bestAnchorRun = anchorRun[upIndex];
          if (collect) {
            bestFirstJ = firstJ[upIndex];
            bestFirstToken = firstToken[upIndex];
          }
        }
        final skipScript = dp[leftIndex] + delCost;
        if (skipScript < best) {
          best = skipScript;
          bestLast = lastMatch[leftIndex];
          bestCurRun = 0;
          bestMaxRun = maxRun[leftIndex];
          bestAnchorRun = anchorRun[leftIndex];
          if (collect) {
            bestFirstJ = firstJ[leftIndex];
            bestFirstToken = firstToken[leftIndex];
          }
        }
        final scriptToken = index.tokens[start + i - 1];
        final spokenToken = asr[j - 1];
        final same = scriptToken.matches(spokenToken);
        // 读音命中即等价；声调相同额外减 0.1，作为多音字消歧的加分项。
        // 拉丁 token 没有声调：命中按 0 计，既不拿加分也不吃声调惩罚
        // （否则英文术语密集的台本置信度会被系统性拉低）。
        final latinMatch = scriptToken.isLatin || spokenToken.isLatin;
        final toneMatched = same &&
            !latinMatch &&
            scriptToken.tone != 0 &&
            scriptToken.tone == spokenToken.tone;
        final substitute = dp[diagIndex] +
            (same
                ? (latinMatch || toneMatched
                    ? matchCost
                    : matchCost + toneMismatchCost)
                : subCost);
        if (substitute < best) {
          best = substitute;
          // 锚点只能落在真正命中的 token 上：末尾未命中的替换（识别尾字
          // 被硬对齐到本行最后一个 token）会把阅读锚点推到行尾，随后整行
          // 语音都"在锚点后面"，不再推进（D2）。
          bestLast = same ? start + i - 1 : lastMatch[diagIndex];
          // 连续命中按**音节**计：拉丁 token 是一个词（多个音节），
          // 命中一次贡献的证据不止一个音节。
          final runGain = same ? spokenToken.syllables : 0;
          bestCurRun = same ? curRun[diagIndex] + runGain : 0;
          bestMaxRun = same
              ? math.max(maxRun[diagIndex], bestCurRun)
              : maxRun[diagIndex];
          bestAnchorRun =
              same ? curRun[diagIndex] + runGain : anchorRun[diagIndex];
          if (collect) {
            // 路径上第一次命中：此前没有任何命中 token。
            if (same && lastMatch[diagIndex] < 0) {
              bestFirstJ = j;
              bestFirstToken = start + i - 1;
            } else {
              bestFirstJ = firstJ[diagIndex];
              bestFirstToken = firstToken[diagIndex];
            }
          }
        }

        // 拉丁「一对多」：识别侧把被拆开的术语合并成一个 token（sherpaonnx），
        // 台本侧连字符写法是相邻的两个 token（sherpa + onnx）时，按一次命中
        // 跨两个台本 token 处理，避免每处记 1 替换 + 1 删除。
        if (spokenToken.isLatin && i >= 2 && scriptToken.isLatin) {
          final prevScript = index.tokens[start + i - 2];
          if (prevScript.isLatin &&
              '${prevScript.raw}${scriptToken.raw}' == spokenToken.raw) {
            final wide = (j - 1) * cols + (i - 2);
            final wideCost = dp[wide] + matchCost;
            if (wideCost < best) {
              best = wideCost;
              bestLast = start + i - 1;
              bestCurRun = curRun[wide] + spokenToken.syllables;
              bestMaxRun = math.max(maxRun[wide], bestCurRun);
              bestAnchorRun = bestCurRun;
              if (collect) {
                if (lastMatch[wide] < 0) {
                  bestFirstJ = j;
                  bestFirstToken = start + i - 2;
                } else {
                  bestFirstJ = firstJ[wide];
                  bestFirstToken = firstToken[wide];
                }
              }
            }
          }
        }

        final cell = j * cols + i;
        dp[cell] = best;
        lastMatch[cell] = bestLast;
        curRun[cell] = bestCurRun;
        maxRun[cell] = bestMaxRun;
        anchorRun[cell] = bestAnchorRun;
        if (collect) {
          firstJ[cell] = bestFirstJ;
          firstToken[cell] = bestFirstToken;
        }
      }
    }

    var bestCost = double.infinity;
    var bestI = -1;
    if (metrics.enabled) metrics.dpCells += cells;
    for (var i = 0; i <= n; i++) {
      final cost = dp[m * cols + i];
      if (cost < bestCost) {
        bestCost = cost;
        bestI = i;
      }
    }
    if (bestI < 0) return null;
    final endCell = m * cols + bestI;
    final last = lastMatch[endCell];
    if (last < 0) return null;

    // 锚点硬上限：锚点不得超出「窗口起点 + 已识别音节数 + 漏读余量」。
    // 路径上每跳过一个台本 token 记 1 个删除代价，但 DP 仍可能为了凑命中
    // 把零散的同音片段摊到很宽的台本范围上（真机 10 dB 噪声：101 个音节里
    // 跳过了 26 个台本 token）。漏读余量按比例给，短文本给一个固定下限。
    final skipped = last - start + 1 - m;
    final allowance =
        math.max(minSkipAllowance, (m * skipAllowanceRatio).floor());
    if (skipped > allowance) return null;

    // 最小连续命中（文本级）：无关语音（别人说话）也能在窗口里撞上零散同音，
    // 置信度因此能到 0.3 上下（真机取证：无关内容最高 0.33，弱命中阈值 0.35、
    // 放宽态 0.27），但它的命中是散的。真实朗读的命中成段出现。
    final run = maxRun[endCell];
    final requiredRun = m < shortTextSyllables ? minMatchRunShort : minMatchRun;
    if (run < requiredRun) return null;

    // 最小连续命中（锚点级）：锚点必须落在一段连续命中的末尾。
    // 「本人朗读 → 别人插话」的混合分句里，前半段是真读（maxRun 很长），
    // 后半段是无关语音，DP 会用零散同音把锚点一点点往前推（真机取证：
    // 置信度 0.40–0.53 期间页面又前进 1 行 + 44 字）。要求锚点自身有连续
    // 命中证据，锚点才不会被零散命中带走。
    final anchorRunLength = anchorRun[endCell];
    final requiredAnchorRun =
        m < shortTextSyllables ? minAnchorRunShort : minAnchorRun;
    if (anchorRunLength < requiredAnchorRun) return null;

    // 置信度统计整条路径（span = 本次识别文本的全部音节）：首个命中之前的
    // 台本跳过与文本插入同样计入错误。旧口径只统计首个命中之后的区间，
    // 「前面全是跳过/插入、只有尾部几个音节命中」的假路径因此能拿满分。
    final span = m;
    final spanError = bestCost;
    final confidence =
        (1 - spanError / (span * errorBudgetPerSyllable)).clamp(0.0, 1.0);
    if (confidence <= 0) {
      // 锚点无法被本次已识别音节解释：按未命中处理（计入未命中次数，连续
      // 失败后仍可走失败重定位），绝不作为可推进的命中返回。
      return null;
    }
    final anchorLine = index.lineOfToken(last);
    return AlignResult(
      anchorToken: last,
      anchorLine: anchorLine,
      anchorCharOffset: index.tokens[last].srcStart,
      confidence: confidence,
      cost: bestCost,
      isFinal: isFinal,
      spanLength: span,
      spanCost: spanError,
      source: source,
      textSyllables: m,
      windowStartToken: start,
      firstHitToken: collect ? firstToken[endCell] : -1,
      firstHitTextIndex:
          collect && firstJ[endCell] > 0 ? firstJ[endCell] - 1 : -1,
      matchRun: run,
      anchorRun: anchorRunLength,
    );
  }
}

/// 一条已被接受的对齐文本（用于文本新颖度判重）。
class _ConsumedText {
  const _ConsumedText({required this.generation, required this.fuzzies});

  /// 记录时所属的分句代数；只与更早分句比对，避免同分句 partial 互相判重。
  final int generation;

  /// 识别文本的**模糊等价类**序列（`NormToken.fuzzy`）。
  ///
  /// 用模糊等价类而不是 `raw`：真实 ASR 的错误是分散的声学近音（各→格、
  /// 位→为、宾→兵），按 `raw` 精确比对时每错一个字就把连续片段打断一次，
  /// 14 字短语每 6 字错 1 字就把最长片段压到 5 字（ratio 0.36），D1 漏回。
  /// 用模糊等价类后声学近音仍算相同，五档均匀变形全部保持 ratio 1.00。
  ///
  /// 不会退化成 v1 的「读音并集」饱和问题：这里仍然是**序列**判重，要求逐
  /// 位置连续相同；从未读过的行中段实测 ratio 0.00–0.14，与精确比对一致。
  final List<String> fuzzies;
}

/// 一条已被锚点命中过的行（用于预筛通道的重复行判重）。
class _AnchoredLine {
  const _AnchoredLine({required this.line, required this.fuzzies});

  /// 行号；比对时用来排除候选行自身。
  final int line;

  /// 该行全部 token 的模糊等价类序列。
  final List<String> fuzzies;
}
