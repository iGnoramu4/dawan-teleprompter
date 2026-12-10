import 'dart:math' as math;

import 'package:core_alignment/core_alignment.dart';

import 'metrics.dart';

/// 一条「对齐命中」的时间线记录（评测延迟分解用）。
class AlignTimelineEvent {
  const AlignTimelineEvent({
    required this.ms,
    required this.line,
    required this.confidence,
    required this.trackerLine,
  });

  final int ms;
  final int line;
  final double confidence;
  final int trackerLine;
}

/// 复刻真机「会话层 + 页面层」推进链路（默认 `lineStepFollow=true`）。
///
/// 口径来源（2026-12-10，R6）：
/// - 会话层 `voice_follow.dart` 的 `_onAsrUpdate`：窗口起点用**页面锚点**
///   （`anchorCharLine` / `anchorCharHint`），偏移只在「偏移所属行 == 窗口
///   起点行」时有效；`tracker.update` 传 `spanLength`；未命中用 `snapshot()`。
/// - 页面层 `reader_page.dart` 的 `_onVoiceUpdate` + `_advanceTo`：重锚 /
///   覆盖率 / 闸门 / early arm 四条通道、连续朗读放宽态、累计跳行预算、
///   锚点单调不后退。
///
/// 未镜像（评测里不存在对应输入）：平滑模式（`lineStepFollow=false`）、
/// `_speechMonitor.tick` 的周期检查、用户手动滚动/跳行导致的 `forceLine`。
/// 输入是 ASR 事件流，输出是「锚点行/段内字符」变化事件，用于计算跟随延迟
/// 与误触发。不依赖 Flutter，也不改产品代码。
class FollowSimulator {
  FollowSimulator({
    required this.lines,
    this.profile = MatchProfile.standardProfile,
    int initialLine = 0,
    this.latencyCompensation = false,
    this.lineCoverage = true,
    this.chunkMs = 20,
  })  : index = ScriptIndex.build(lines),
        _normalizer = const Normalizer(),
        tracker = AlignTracker.fromProfile(profile, lineCount: lines.length) {
    _aligner = AlignEngine.fromProfile(index, profile, normalizer: _normalizer);
    // 评测需要 DP 耗时/次数分解；真机不走这个类，开销只落在评测里。
    _aligner.metrics.enabled = true;
    _gate = LineStepGate.fromProfile(profile);
    // 与 reader_page 当前实现一致：early arm 按**当前档位**创建，切档时重建
    // （P2-1 修复后）。
    _earlyArm = EarlyArmDetector.fromProfile(index, profile);
    _coverage = LineCoverageTracker(index);
    // 最严格/严格档禁用自适应放宽（P2-3 修复后）。
    _speechMonitor.enabled = profile.tolerance != MatchTolerance.veryStrict &&
        profile.tolerance != MatchTolerance.strict;
    _line = initialLine;
  }

  /// 当前匹配档位（对应页面 `_settings.matchTolerance`）。
  final MatchProfile profile;

  /// 是否开启端到端延迟补偿（对照实验用）。
  ///
  /// 补偿把滚动目标提前「采集分片 + 解码 + 一帧」的时延；在事件流上等价于
  /// 滚动事件时间戳提前同样的量，因此这里按该口径记账（上限 400 ms）。
  final bool latencyCompensation;

  /// 是否开启行级覆盖率放行（关闭即为 0.26.0 的逐行闸门口径）。
  ///
  /// 关闭时仍然照页面口径记账覆盖率，只是不放行，便于同一条事件流做对照。
  final bool lineCoverage;

  /// 采集分片大小（ms），用于补偿估计。
  final int chunkMs;

  late final LineCoverageTracker _coverage;

  final Normalizer _normalizer;

  final List<String> lines;
  final ScriptIndex index;
  final AlignTracker tracker;
  late final AlignEngine _aligner;
  late final LineStepGate _gate;
  late final EarlyArmDetector _earlyArm;

  /// 连续朗读检测（页面 `_speechMonitor`）：只喂命中更新；最严格/严格档关闭。
  final ContinuousSpeechMonitor _speechMonitor = ContinuousSpeechMonitor();

  /// 本次证据允许的单次跨行上限：档位上限与证据强度上限取小（页面 `_leapCap`）。
  int _leapCap(int spanLength, double confidence) {
    final evidence =
        leapCapForEvidence(spanLength: spanLength, confidence: confidence);
    return profile.maxLeap < evidence ? profile.maxLeap : evidence;
  }

  late int _line;
  int _char = 0;

  /// 会话侧回填的窗口锚点（`VoiceFollowSession.anchorCharLine/Hint`）。
  ///
  /// 页面在每次 `_onVoiceUpdate` **开头**（本次推进之前）回填，因此下一条
  /// 识别文本的窗口起点是「上一条更新推进前」的阅读位置，与真机同序。
  int _anchorCharLine = -1;
  int _anchorCharHint = 0;

  final AutoAdvanceBudget _budget = AutoAdvanceBudget();
  final List<ScrollEvent> events = <ScrollEvent>[];

  /// 每次 `align()` 的墙钟耗时（微秒），用于对齐段预算。
  final List<double> alignUs = <double>[];

  /// 相邻两条 ASR 文本更新的音频时间间隔（ms）。
  final List<int> asrGapsMs = <int>[];

  /// 命中事件时间线：用来拆分「ASR 跨行证据」与「闸门放行」两段等待。
  final List<AlignTimelineEvent> matchedEvents = <AlignTimelineEvent>[];

  int _lastAsrAtMs = -1;

  /// 对齐器内部的 DP 次数/耗时/扫描量。
  AlignMetrics get alignMetrics => _aligner.metrics;

  /// 逐条对齐诊断（仅在评测 dump 时使用）。
  void Function(String log)? trace;

  int get line => _line;
  int get charOffset => _char;

  /// 与 `reader_page._advanceTo` 同口径的唯一推进入口。
  ///
  /// 顺序：预算夹取 → 字符偏移按目标行文本长度 clamp → 锚点单调守卫 →
  /// 记录事件（通道名 / 是否被预算夹过 / 本次前进行数 / 置信度 / span）。
  void _advance({
    required int line,
    required int charOffset,
    required int atMs,
    required String channel,
    required double confidence,
    required int spanLength,
  }) {
    if (lines.isEmpty) return;
    final raw = line.clamp(0, lines.length - 1);
    final fromLine = _line;
    final fromChar = _char;
    // 所有自动推进都经过这里，累计跳行上限也只在这里夹一次。
    final target = _budget.limit(from: _line, to: raw, nowMs: atMs);
    final offset =
        (target == raw ? charOffset : 0).clamp(0, lines[target].length).toInt();
    // 锚点单调不后退：回退只允许用户显式跳行或时间轴拖动。
    if (target < _line) return;
    if (target == _line && offset < _char) return;
    _line = target;
    _char = offset;
    events.add(ScrollEvent(
      audioMs: atMs,
      line: target,
      charOffset: offset,
      confidence: confidence,
      reason: _legacyReason(channel),
      channel: channel,
      clamped: target != raw,
      rows: target - fromLine,
      spanLength: spanLength,
    ));
    trace?.call('  advance ${atMs}ms ch=$channel from=$fromLine/$fromChar '
        'to=$target/$offset raw=$raw rows=${target - fromLine} '
        'clamped=${target != raw} conf=${confidence.toStringAsFixed(2)} '
        'span=$spanLength');
  }

  /// 评测报告历史字段名（`metrics.dart` / `run_set.dart` 依赖）。
  static String _legacyReason(String channel) {
    switch (channel) {
      case 'gate':
        return 'line_step';
      case 'coverage':
        return 'line_coverage';
      default:
        return channel;
    }
  }

  /// 处理一条 ASR 结果。
  void onAsr({
    required int audioMs,
    required String text,
    required bool isFinal,
    double decodeMs = 0,
  }) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    final atMs = _compensated(audioMs, decodeMs);
    if (_lastAsrAtMs >= 0) asrGapsMs.add(atMs - _lastAsrAtMs);
    _lastAsrAtMs = atMs;

    // 会话层：窗口起点跟页面阅读位置，而不是跟踪器；偏移只在「偏移所属行
    // == 窗口起点行」时有效，跨行后旧偏移没有意义。
    final pageLine = _anchorCharLine >= 0 ? _anchorCharLine : tracker.line;
    final hint = _anchorCharLine == pageLine ? _anchorCharHint : 0;
    final alignClock = Stopwatch()..start();
    final align = _aligner.align(
      trimmed,
      currentLine: pageLine,
      currentCharOffset: hint,
      isFinal: isFinal,
    );
    alignUs.add(alignClock.elapsedMicroseconds.toDouble());
    if (align == null) return;

    // 未命中/等待只刷新展示：不推进锚点、不污染弱命中与降级计数。
    final trackerUpdate = align.matched
        ? tracker.update(
            candidateLine: align.anchorLine,
            rawConfidence: align.confidence,
            isFinal: isFinal,
            spanLength: align.spanLength,
          )
        : tracker.snapshot();

    trace?.call('  align ${atMs}ms page=$pageLine/$hint '
        'tracker=${trackerUpdate.line} '
        'cand=${align.anchorLine} char=${align.anchorCharOffset} '
        'token=${align.anchorToken} conf=${align.confidence.toStringAsFixed(2)} '
        'cost=${align.cost.toStringAsFixed(1)} '
        'span=${align.spanLength}/${align.spanCost.toStringAsFixed(1)} '
        'src=${align.source.name} reanchored=${align.reanchored} '
        'text="${trimmed.length > 36 ? trimmed.substring(trimmed.length - 36) : trimmed}"');

    // 页面层 `_onVoiceUpdate` 开头把当前阅读位置回填给会话（本次推进之前）。
    _anchorCharHint = _char;
    _anchorCharLine = _line;

    // 连续朗读 → 闸门自适应放宽；未命中/等待不是「低置信证据」，不喂 monitor。
    // 页面传的是**页面锚点**（P2-3 修复后），这里同口径镜像。
    if (align.matched) {
      _speechMonitor.onUpdate(
        at: DateTime.fromMillisecondsSinceEpoch(atMs),
        confidence: align.confidence,
        line: _line,
      );
      matchedEvents.add(AlignTimelineEvent(
        ms: atMs,
        line: align.anchorLine,
        confidence: align.confidence,
        trackerLine: trackerUpdate.line,
      ));
    }
    // `_applyAdaptiveGate`：把检测结果同步到闸门（monitor 自身从不 reset）。
    _gate.relaxed = _speechMonitor.relaxed;

    // 未命中/等待只刷新展示，不能作为位置推进证据（与真机链路同口径）。
    if (!align.matched) return;

    final maxLine = math.max(0, lines.length - 1);
    final candidate = trackerUpdate.line.clamp(0, maxLine);
    final alignLine = align.anchorLine.clamp(0, maxLine);
    final alignChar = align.anchorCharOffset < 0 ? 0 : align.anchorCharOffset;

    // 失败重定位：对齐器已保证落点 ≤ 当前行 +3、只前进、超限只给建议行；
    // 页面再按证据强度夹一次，并清空闸门/覆盖率/early arm（不清预算与 monitor）。
    if (align.reanchored) {
      final target = math.min(
        alignLine,
        _line + _leapCap(align.spanLength, align.confidence),
      );
      _gate.reset();
      _coverage.reset();
      _earlyArm.reset();
      _advance(
        line: target,
        charOffset: target == alignLine ? alignChar : 0,
        atMs: atMs,
        channel: 'reanchor',
        confidence: align.confidence,
        spanLength: align.spanLength,
      );
      return;
    }

    final spoken = _normalizer.normalize(trimmed);
    // 同一行内：字符级锚点只用于滚动位置/坐标，不作为跨行放行条件。
    if (alignLine == _line) {
      // 行内字符推进必须过档位弱命中阈值（页面同口径）。
      if (alignChar > _char && align.confidence >= profile.weakConfidence) {
        _advance(
          line: _line,
          charOffset: alignChar,
          atMs: atMs,
          channel: 'same_line',
          confidence: align.confidence,
          spanLength: align.spanLength,
        );
      }
      // 行级覆盖只在行内记账，不在行内滚行：句末停顿里滚行属于抢行。
      _coverage.update(_line, spoken);
      return;
    }

    // 行级覆盖率放行：整行覆盖达标就不再要求逐字连续命中/弱命中累计。
    // 前置条件是「对齐已跨到别的行」，因此不会在句末静音里靠累积覆盖抢行。
    final cover = _coverage.update(_line, spoken);
    // 覆盖率通道过档位**强命中**阈值（P1-2 修复后）；early arm 仍用弱命中阈值。
    final weakConfidence = profile.weakConfidence;
    if (lineCoverage &&
        _line + 1 < lines.length &&
        align.confidence >= profile.confirmConfidence &&
        _coverage.allowsAdvance(cover)) {
      final target = math.min(
        alignLine,
        _line + _leapCap(align.spanLength, align.confidence),
      );
      _advance(
        line: target,
        charOffset: target == alignLine ? alignChar : 0,
        atMs: atMs,
        channel: 'coverage',
        confidence: align.confidence,
        spanLength: align.spanLength,
      );
      return;
    }

    final decision = _gate.evaluate(
      currentLine: _line,
      candidateLine: candidate,
      confidence: align.confidence,
      isFinal: isFinal,
      spanLength: align.spanLength,
    );
    if (!decision.advanced) {
      // 闸门未推进时检查下一行前缀能否提前跨行；低置信不触发。
      final arm = align.confidence < weakConfidence
          ? null
          : _earlyArm.evaluate(
              currentLine: _line,
              anchorToken: align.anchorToken,
              spoken: spoken,
              isFinal: isFinal,
            );
      if (arm != null && arm.armed) {
        final target = math.min(
          arm.line,
          _line + _leapCap(align.spanLength, align.confidence),
        );
        _advance(
          line: target,
          charOffset: 0,
          atMs: atMs,
          channel: 'early_arm',
          confidence: align.confidence,
          spanLength: align.spanLength,
        );
      }
      return;
    }
    _advance(
      line: decision.line,
      charOffset: decision.line == alignLine ? alignChar : 0,
      atMs: atMs,
      channel: 'gate',
      confidence: align.confidence,
      spanLength: align.spanLength,
    );
  }

  /// 端到端延迟补偿：事件时间提前「分片 + 解码 + 一帧」，最多 400 ms。
  int _compensated(int audioMs, double decodeMs) {
    if (!latencyCompensation) return audioMs;
    final lead = (chunkMs + decodeMs + 16.7).clamp(0.0, 400.0);
    return (audioMs - lead).round().clamp(0, audioMs);
  }
}
