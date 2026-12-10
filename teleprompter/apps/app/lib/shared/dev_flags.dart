import 'package:flutter/foundation.dart';

/// 开发测试入口开关。
///
/// release 包默认关闭；调试构建或显式
/// `--dart-define=TP_DEV_AUDIO=true` 构建时开启。
const bool devAudioEnabled = kDebugMode || bool.fromEnvironment('TP_DEV_AUDIO');

/// 语音对齐取证开关。
///
/// 打开后对齐器会额外记录「路径上第一个命中的台本 token」，阅读页日志里
/// 出现 `firstTok` / `firstHitOff` / `anchorDist` 等字段，用于定位跳读是
/// 「锚点靠免费前缀跳过落到前面」还是「锚点确实跟着朗读前进」。
/// 只增加可观测性，不改变任何判定结果；调试构建默认开启，release 包需显式
/// `--dart-define=TP_VOICE_DIAG=true`。
const bool devVoiceDiagEnabled =
    kDebugMode || bool.fromEnvironment('TP_VOICE_DIAG');
