# 语音跟随「自动跳读」根因定位与修复开发方案

> 状态：**P0–P2 已执行并真机复测；P3-1 已实现（锚点硬上限），P3-2 未做** ｜ 责任人：ALG/FE ｜ 更新：2026-12-10 ｜ 适用：`0.28.3+2037` 及之后
>
> 范围：语音跟随「阅读位置抢到朗读前面（跳读）」与「别人说话误触发」的根因定位、取证插桩与分阶段修复方案。
> **执行结果与偏差见 `docs/testing/records/20261210-voice-follow-jump-fix.md`**（含修复前后七种场景对照表）。
>
> 证据标注：`【查证】` 可由本地代码/测试/日志核对；`【估计】` 基于代码推断；`【需实测】` 必须真机确认。
>
> 阅读对象：接替执行的 AI Agent / 工程师。**本文档自包含**，不依赖任何历史会话上下文。

---

## 执行结果（2026-12-10）

| 阶段 | 状态 | 说明 |
|---|---|---|
| 取证插桩 | 已完成 | 三轮真机取证，确认 R1 为主因 |
| P4 评测口径 | 已完成 | `follow_sim` 与页面同口径，新增跳读注入回归集 |
| P0 对齐层 | 已完成 | 免费前缀跳过限额 5、置信度统计整条路径、置信度归零不命中、重定位最小 6 音节 |
| P0-3 锚点硬约束 | 已完成 | 路径上跳过的台本 token ≤ `max(8, 0.3 × 音节数)` |
| P0-4 最小证据 | 已完成（口径调整） | 改为文本级连续命中 ≥4 / 锚点级连续命中 ≥3（短文本 3 / 2），锚点窗口最小音节数仍为 3 |
| P1 通道统一 | 已完成 | 跨行上限统一 `min(档位, 证据)`、覆盖率门槛提到强命中、平滑模式与**行内 `same_line` 补弱命中门槛**、阈值随档位 |
| P2 状态一致性 | 已完成 | 切档重建 early arm + 同步对齐器、状态清零、监测改用页面锚点、严格档关闭自适应 |
| P3-1 前进量可解释 | 已完成 | 由锚点硬上限实现 |
| P3-2 棘轮最小间隔 | 未做 | 无棘轮证据（10 秒内总前进最多 3 行，与语速一致），加最小间隔只会增加卡顿 |
| 别人说话误触发 | 已完成（方案外新增） | 无关语音取证 + 连续命中游程门槛；纯无关语音命中数 99 → 0，插话期间推进 1 行 + 44 字 → 0 |
| 失败重定位扫描起点 | 已完成（方案外新增） | 「行首 + 200 token」→「阅读位置 + 带宽」，短行脚本下旧起点已在 +3 行红线之外 |
| P0-5 收紧 `nearSyllable` | 未做 | 假命中在命中区间内是零代价完全命中，模糊层不是主因 |

---

## 0. 结论摘要（TL;DR）

1. **现象**：语音跟随经常自动跳读，**把匹配档位调到最严格（`veryStrict`）也无效**。
2. **结论**：不是"阈值不够严"，而是
   - 对齐层会给**远处的假命中**打出 0.8–1.0 的满分置信度（免费前缀跳过 + 置信度只统计首个命中之后）；【查证】
   - 页面层实际有 **4 条推进通道**（闸门 / 覆盖率 / 重锚 / early arm），其中 **3 条完全绕过档位**；【查证】
   - 累计上限只统计"跳行"，**逐行 +1 的棘轮不受任何上限约束**；【查证】
   - 离线评测器与真机逻辑不一致，**结构上无法复现多行跳读**，历史"红线复测 0 跳读"不能作为真机不跳读的证据。【查证】
3. **已完成**：取证插桩（对齐层 + 会话层 + 阅读页 + 开关），4 项检查通过，`core_alignment` 136 项、`apps/app` 215 项测试全过。**未改任何阈值、闸门、通道逻辑、版本号。**
4. **下一步顺序**：真机取证（用插桩字段确认 R1 是否为主因）→ P0 根因修复 → P1 通道统一 → P2 状态一致性 → P3 累计上限 → P4 评测口径。**P4 必须在改代码前或同时完成，否则改完无法验证。**

---

## 1. 任务目标与验收口径

### 1.1 目标

真机连续朗读（含句内停顿、漏读、口头语、快读）下，**阅读位置不得抢到朗读前面**；出现跳读时必须能由日志定位到具体通道与证据。

### 1.2 红线（**不得放宽、不得为迁就结果调整**）

| 红线 | 口径 |
|---|---|
| 静音误触发 | 30 分钟静音 **0 次** |
| 单次跳读 | **≤ 3 行**（`maxAutoLeapLines = 3` 为全局不变量，任何档位、任何通道） |
| 时间窗累计 | 任意 10 秒内**跳行**总和 ≤ 3 行 |
| 覆盖率 | 测试覆盖率 ≥ 70%，不得下调阈值或排除文件刷指标 |

### 1.3 回归对照要求

- 必须**同环境、同模型、同语料**的改前/改后对照；不得用跨架构、跨管线的旧 baseline 衬托。
- **效果验证必须用真人麦克风采集的朗读语料**；现有 10 段 TTS 语料只用于红线回归。
- 未在真机验证的功能不得写入"已修复"，需在测试记录中标注。

### 1.4 提交前四项检查（缺一不可）

```bash
# 1. 格式化（路径含中文与空格，flutter analyze 会崩，用 dart analyze）
dart format --set-exit-if-changed .

# 2. 静态检查
cd teleprompter/packages/core_alignment && dart analyze --fatal-infos --fatal-warnings
cd teleprompter/apps/app && dart analyze --fatal-infos --fatal-warnings

# 3. 分层依赖
cd teleprompter && dart run tool/check_imports.dart

# 4. 测试 + 覆盖率
cd teleprompter/packages/core_alignment && dart test
cd teleprompter/apps/app && flutter test --coverage
```

> 注意：`flutter test` 会顺带改写 `apps/app/pubspec.lock` 与 `apps/app/macos/Flutter/*.xcconfig`、生成 `apps/app/macos/Podfile`。**跑完必须 `git checkout` 还原这三类文件并删除 Podfile**，保持工作区只含本次改动。

---

## 2. 链路概览（数据流）

```
ASR isolate（sherpa-onnx 流式）
  └─ AsrUpdate{ text=本分句累积文本, isFinal=端点, decodeMs }      packages/asr_kit/lib/src/asr_engine.dart
      └─ VoiceFollowSession._onAsrUpdate                           apps/app/lib/features/reader/voice_follow.dart:349
          ├─ 窗口起点 = 页面锚点（anchorCharLine/anchorCharHint）
          └─ AlignEngine.align()                                   packages/core_alignment/lib/src/aligner.dart
              ├─ 锚点窗口 DP（窗口起点 = 分句起点）
              ├─ 预筛窗口 DP（currentLine..+lookAheadLines）
              └─ 失败重定位 DP（连续 3 次未命中后，+900 token 扫描）
      └─ AlignTracker.update()                                     packages/core_alignment/lib/src/tracker.dart
      └─ 阅读页 _onVoiceUpdate                                     apps/app/lib/features/reader/reader_page.dart
          ├─ ① 重锚通道（align.reanchored）
          ├─ ② 覆盖率通道（LineCoverageTracker）
          ├─ ③ 闸门通道（LineStepGate）
          ├─ ④ early arm（EarlyArmDetector，闸门未推进时才评估）
          └─ ⑤ 平滑模式（lineStepFollow=false 时，无任何门槛）
      └─ _advanceTo()（唯一入口，夹 AutoAdvanceBudget）            reader_page.dart:1211
          └─ ReadingFollower 视觉行吸附
```

**关键事实**：`_advanceTo` 是所有自动推进的唯一入口，累计跳行预算只在这里夹一次；但**每条通道各自的置信门槛与跨行上限互不一致**。

---

## 3. 根因机制清单

> 行号基于 2026-12-10 插桩后的代码。改动后请按**符号名**重新定位，不要盲信行号。

### R1（最核心）对齐层：免费前缀跳过 + 置信度只统计首个命中之后

| 项 | 内容 |
|---|---|
| 机制 | ① 台本前缀整行免费：`aligner.dart:647` 把 `dp[i] = 0` 铺满第 0 行，配合 `aligner.dart:656` 的带宽 `\|i-j\| <= band`（band 默认 40），**首个命中可以零代价落在窗口起点之后最多 40 个音节**；② 置信度只统计首个命中之后的区间：`aligner.dart:739-746`，`span = m - firstJ + 1`、`spanError = bestCost - firstCost`，**首个命中之前的插入/替换/删除代价完全不计入置信度**；③ 最小证据只有 3 个音节：`aligner.dart:282` `pendingMinSyllables = 3`。 |
| 后果 | 短分句（端点后首帧）只要在前方 40 音节内有一段能模糊匹配上，就能得到 `span ≥ 3`、`spanError ≈ 0` → **confidence 0.67–1.0**，而锚点已在 2–4 行之外。真实位置只要有 **1 个识别错误**就会输给这条"零代价 + 零错误"的假路径（路径按总代价最小选，只有完全平局才偏向靠前）。 |
| 实证 | 新增测试 `packages/core_alignment/test/aligner_diagnostics_test.dart`：短语位于窗口起点后 35 音节时 **`cost = 0`、`spanCost = 0`、`confidence = 1.0`、锚点前移 35 音节**；位于 50 音节（超带宽）时整体未命中 → 免费跳过上限 = band = 40。【查证】 |
| 放大器 | 模糊层过宽：`normalizer.dart:120-139` 合并 zh/z、n/l、r/l、f/h、前后鼻音、iu/ou、iang/ian、uang/uan；`normalizer.dart:145-164` 允许同声母编辑距离 ≤1；`normalizer.dart:56-69` 多音字读音集合求交。 |
| 影响面 | **所有通道的共同证据来源**——闸门/覆盖率/重锚/early arm 都吃这个 confidence。 |

### R2 页面层：覆盖率通道与重锚通道绕过档位

| 项 | 内容 |
|---|---|
| 机制 | 覆盖率通道（`reader_page.dart:2968-2994`）在闸门**之前**判定，门槛只有 `confidence >= weakConfidence`，跨行上限用全局 `leapCapForEvidence`（`limits.dart:24-31`：span≥6 且 conf≥0.8 即返回 3）。重锚通道（`reader_page.dart:2920-2945`）同理。 |
| 后果 | `veryStrict` 的 `maxLeap: 1` / `confirmConfidence: 0.78` / `weakHitsRequired: 3`（`match_tolerance.dart:69-79`）**全部被绕过**，单次可 +3 行。 |
| 补充 | 重锚阈值 `reanchorMinConfidence = 0.5` / `reanchorDirectConfidence = 0.8`（`aligner.dart:294/297`）、预筛接管 `_prescreenTakeoverFloor = 0.5` / `_prescreenTakeoverMargin = 0.2`（`aligner.dart:430/433`）、跟踪器 `leapConfidence = 0.6`（`tracker.dart:52`，`fromProfile` 不设置）**都是全局常量，不随档位变化**。 |

### R3 early arm 在严格档"关不掉"（实现缺陷）

| 项 | 内容 |
|---|---|
| 机制 | `_earlyArm` 只在 `initState`（`reader_page.dart:240`）用**默认档 standard** 创建；`_applySettings`（`reader_page.dart:354-388`）切档时只重建 `_lineGate`、只对 `_tracker` 应用档位，**从不重建 `_earlyArm`**。 |
| 后果 | `early_arm.dart:39-52` 的"严格两档关闭"**永远不生效**，标准档 early arm 一直在跑。且 `early_arm.dart:116-121` 的 `spokenFraction` 在锚点已跨行时会被 clamp 成 1.0（等于自动满足），尾部 2 个音节模糊命中 + `isFinal` 即可 +1/+2 行（短尾捷径 `early_arm.dart:136-164`）。 |

### R4 累计上限只统计"跳行"，逐行 +1 棘轮不受限

| 项 | 内容 |
|---|---|
| 机制 | `advance_budget.dart:35` `if (delta <= 1) return to;` —— 逐行推进**不计入预算**；页面每条 partial 更新（80–160 ms 一次）都可能触发一次 +1。 |
| 后果 | 10 秒内可推进任意多行。`docs/releases/0.28.3.md:57` 已实测到"45 秒档 10 秒推进 4 行，与语音 2.7 行/10 s 不符"，当时按"不收紧总前进行数"保留。【查证】 |
| 放大 | 对齐器窗口起点在分句内固定（`aligner.dart` 的 `_utteranceStartToken`），页面 +1 后窗口不前移，**同一个远处锚点会反复驱动 +1**，直到页面追上假锚点。 |

### R5 档位 / 会话状态不一致

| 项 | 内容 |
|---|---|
| 档位不传到对齐器 | `voice_follow.dart:92` `_profile` 是 `final`；对齐器只在 `restartWith`（`voice_follow.dart:135`）重建，而 **reader_page 从不调用 `restartWith`** → 运行中切档后，对齐器的 `lookAheadLines` / `minScore` 仍停在会话创建时的档位。 |
| 放宽态用错信号 | `reader_page.dart:2840` `_speechMonitor.onUpdate(line: update.tracker.line)` 用**跟踪器行号**统计推进；跟踪器会独立棘轮超前于页面锚点 → 更容易进入放宽态（闸门阈值 −0.08、弱命中次数 −1），且该 monitor **从不 reset**。 |
| 状态不清零 | `_resetFollowState`（`reader_page.dart:1139`）只重置 tracker/gate/earlyArm；`_coverage`、`_jumpBudget`、`_speechMonitor` 在开始跟随、暂停恢复、循环回篇首时**都不清零**（`_coverage.reset()` / `_jumpBudget.reset()` 只在手动滚动 `reader_page.dart:1163/1165`、手动跳行 `2380/2381`、重锚分支 `2935` 出现）。上一轮覆盖率会让新一轮第一帧就放行。 |
| 平滑模式无门槛 | `lineStepFollow = false` 时（`reader_page.dart:3055`）**完全没有置信门槛**，只要 `align.matched`（confidence 可为 0）且 `alignLine > _anchor` 就直接推进。 |

### R6 离线评测口径结构性失效

| 项 | 内容 |
|---|---|
| 机制 | `tool/eval/lib/follow_sim.dart`：① `:128-133` 窗口起点用 `tracker.line`，真机用页面锚点（0.28.3 的核心修复）；② `:145-152` `tracker.update(...)` 与 `:189-194` `_gate.evaluate(...)` **都没有传 `spanLength`**，`leapCapForEvidence(spanLength: 0)` 恒返回 1 → **模拟器结构上无法产生多行跳读**；③ 无重锚分支、无 `ContinuousSpeechMonitor` 放宽态、覆盖率通道上限口径也不同。 |
| 后果 | 历史评测报告里的"单次跳读 0 / 全程跳行 0"是必然结果，**不能作为真机不跳读的证据**。 |

---

## 4. 已完成：取证插桩（2026-12-10）

### 4.1 改动清单（纯观测，不改判定）

| 文件 | 改动 |
|---|---|
| `packages/core_alignment/lib/src/aligner.dart` | 新增 `AlignSource` 枚举（`anchorWindow` / `prescreen` / `reanchor` / `hold`）；`AlignResult` 新增只读字段 `source`、`textSyllables`、`windowStartToken`、`firstHitToken`、`firstHitTextIndex`；DP 内新增"首个命中的台本 token"记录，**仅在 `AlignEngine.diagnostics = true` 时分配数组**（默认关闭，生产路径零额外开销）；`AlignEngine` 新增 `diagnostics` 字段与 `utteranceStartToken` / `missStreak` / `reanchorCooldown` 三个只读 getter。 |
| `apps/app/lib/features/reader/voice_follow.dart` | 新增 `diagnostics` 入参并透传给对齐器（`restartWith` 重建时保持）；`align_miss` 日志补齐取证字段。 |
| `apps/app/lib/features/reader/reader_page.dart` | `_advanceTo` 新增必填 `channel` 参数（7 个调用点全部标注：`reanchor` / `same_line` / `coverage` / `early_arm` / `gate` / `smooth`），新增 `voice/advance` 事件；`diag/voice` 事件补齐取证字段。**不记录识别原文**（CODING §7）。 |
| `apps/app/lib/shared/dev_flags.dart` | 新增 `devVoiceDiagEnabled`（debug 默认开；release 需 `--dart-define=TP_VOICE_DIAG=true`）。 |
| `packages/core_alignment/test/aligner_diagnostics_test.dart` | 新增 6 项取证字段回归（含"开关不得改变判定结果"与 R1 的实证用例）。 |

### 4.2 日志字段字典

**`voice/advance`**（每次**真正生效**的推进，含行内字符推进）：

| 字段 | 含义 |
|---|---|
| `ch` | 发起通道：`gate` / `coverage` / `early_arm` / `reanchor` / `same_line` / `smooth` |
| `from` / `to` / `raw` | 推进前页面行 / 实际落点行 / 通道希望的行（`raw != to` 即被预算夹过） |
| `fromChar` / `toChar` | 行内字符偏移 |
| `rows` | 本次实际前进行数（**分析跳读按 `rows > 0` 过滤**） |
| `clamped` | 是否被 10 秒跳行预算夹过 |
| `conf` / `span` | 本次证据的原始置信度与跨度（音节数） |

**`diag/voice`**（每条识别更新）：

| 字段 | 含义 |
|---|---|
| `src` | 对齐结果来源通道（`anchorWindow` / `prescreen` / `reanchor` / `hold`） |
| `textSyl` | 本次识别文本音节数 |
| `winStart` | DP 窗口起点 token |
| `anchorTok` / `anchorDist` | 锚点 token / **锚点距窗口起点** |
| `firstTok` / `firstHitOff` | 首个命中的台本 token / **首个命中距窗口起点**（需 `devVoiceDiagEnabled`，否则为 -1） |
| `firstTextIdx` | 首个命中在识别文本中的下标（0 起） |
| `uttStart` / `miss` / `cool` | 分句起点 / 连续未命中次数 / 重锚冷却剩余命中数 |
| `tol` / `relaxed` / `lineStep` | 当前档位 / 是否放宽态 / 是否逐行模式 |

### 4.3 验证结果（实测通过）

- `dart format --set-exit-if-changed`：0 变更。
- `dart analyze --fatal-infos --fatal-warnings`：`core_alignment` 与 `apps/app` 均 **No issues found**。
- `dart run tool/check_imports.dart`：**OK**（core 包未引入 Flutter 依赖）。
- `dart test`（core_alignment）：**136 项全过**（原 130 + 新增 6）。
- `flutter test`（apps/app 全量）：**215 项全过**。

### 4.4 未做

- **未跑 `flutter test --coverage`**（覆盖率门槛未验证）。
- 未改任何阈值、闸门、通道逻辑；未改版本号；未更新 `CHANGELOG` / `docs/testing/records/`。

---

## 5. 待执行：分阶段修改方案

> **执行顺序要求**：P4（评测口径）必须在动 P0–P3 之前或同时完成，否则改完无法验证。
> **每一项都必须先有真机取证数据支撑**（见 §6），不得仅靠调参。

### P0 — 对齐层：让"远处假命中"拿不到高分（根因修复）

| # | 位置 | 改法 | 验收 |
|---|---|---|---|
| P0-1 | `aligner.dart:647` 免费前缀跳过 | 把"任意 i 免费"改为"仅窗口起点后 `k` 个 token 免费（建议 k = 3–5），超出按 `delCost` 计费"；或给跳过前缀加随距离增长的代价 | 新增用例：短语位于窗口起点后 ≥ band 处时，不得再出现 `cost = 0` + `confidence = 1.0` |
| P0-2 | `aligner.dart:739-746` 置信度口径 | `span` 改为从文本起点计（或要求 `firstJ ≤ 2`），使"文本前缀全是插入、只有尾部 3 音节命中"的路径拿不到高分；保留"命中前是已读上下文"的补偿但改用**显式位置窗口**而非免费跳过 | 短分句（3–8 音节）落在远处的用例，置信度必须显著低于真实命中 |
| P0-3 | `align()` 返回前 | **锚点位置硬约束**：锚点 token ≤ `分句起点 + 本次文本音节数 + slack(建议 2–3)`。真实朗读的锚点必然能被"已识别音节数"解释，该夹取不依赖任何阈值、无需调参 | 不变量测试：任意输入下 `anchorToken - utteranceStartToken <= textSyllables + slack` |
| P0-4 | `aligner.dart:282` | `pendingMinSyllables` 由 3 提到 5–6；并要求**连续命中 ≥ 3 个音节**（而非 span ≥ 3 且 0 错误） | 3 音节短文本不再产生可推进证据 |
| P0-5 | `normalizer.dart:145-164` | `nearSyllable` 收紧：只在"同声母 + 同韵母主元音"时生效，或仅对已确认的低置信候选启用 | 现有 `phonetic_match_test.dart` 全过 + 新增"3–6 音节偶然等价"反例 |

### P1 — 推进通道统一：所有通道尊重档位

| # | 位置 | 改法 |
|---|---|---|
| P1-1 | `reader_page.dart` 四条通道 | 统一调用同一个 `advanceCap(profile, span, conf)`：跨行上限取 `min(profile.maxLeap, leapCapForEvidence(...))` |
| P1-2 | `reader_page.dart:2968-2994` | 覆盖率通道门槛从 `weakConfidence` 提到 `confirmConfidence`（或至少 `weakConfidence` + 连续两次） |
| P1-3 | `aligner.dart:294/297/430/433`、`tracker.dart:52` | 重锚、预筛接管、跟踪器 leap 阈值全部改为随档位取值 |
| P1-4 | `reader_page.dart:3055` | 平滑模式补最低置信门槛与跨行夹取，**不允许 confidence = 0 的结果推进** |

### P2 — 状态与档位一致性

| # | 位置 | 改法 |
|---|---|---|
| P2-1 | `reader_page.dart:354-388` + `voice_follow.dart:92` | 切档时重建 `_earlyArm`；给 `VoiceFollowSession` 加 `applyProfile`，去掉 `final _profile`（或让 `restartWith` 真正被调用） |
| P2-2 | `reader_page.dart:1139` 及 `_toggleMic` / `_startReplay` / `_restartLoop` | 统一重置 `_coverage`、`_jumpBudget`、`_speechMonitor` |
| P2-3 | `reader_page.dart:2840` | `ContinuousSpeechMonitor` 改用**页面锚点**统计推进；最严格/严格档禁用自适应放宽 |

### P3 — 累计上限与棘轮

| # | 位置 | 改法 |
|---|---|---|
| P3-1 | `advance_budget.dart` / `_advanceTo` | 前进量必须能被"本分句已覆盖的台本 token 数"解释；未被解释的前进一律降级为 +1 |
| P3-2 | `advance_budget.dart:35` | 保留"任意 10 秒跳行 ≤ 3 行"硬红线；额外增加"同一分句内连续 +1 的最小间隔"（不短于 1/实测语速），专治 partial 级棘轮 |

> **禁止**：以放宽任何红线换取跟手；延迟优化不得通过放宽跳读限制实现。

### P4 — 评测口径修复（必须先做）

| # | 位置 | 改法 |
|---|---|---|
| P4-1 | `tool/eval/lib/follow_sim.dart` | 对齐真机：窗口起点改页面锚点；`tracker.update` / `_gate.evaluate` 传 `spanLength`；补重锚分支；补放宽态；覆盖率通道同口径 |
| P4-2 | `tool/eval/` | 新增"跳读注入"回归集：台本构造重复短语/同音短语 + 短分句，断言锚点不得越过"已读位置 + 3 行"且 10 秒内总前进不超红线 |

---

## 6. 取证与复现流程

### 6.1 构建

- debug 构建：`devVoiceDiagEnabled` 默认开启（`kDebugMode`）。
- release 构建取证：必须 `--dart-define=TP_VOICE_DIAG=true`，否则 `firstTok` / `firstHitOff` 恒为 -1（其余取证字段不受影响）。

### 6.2 步骤

1. 用**真人麦克风**连续朗读（60–120 s，含句内停顿、漏读、口头语），在设置里把档位切到最严格。
2. 复现跳读后导出当日日志（`app-YYYYMMDD.jsonl`）。
3. 定位跳读时刻：筛 `event == "advance"` 且 `rows > 0` 的记录。
4. 关联同一时刻的 `diag/voice`，按 §6.3 判读。

### 6.3 判读规则

| 观察 | 结论 |
|---|---|
| `ch` ∈ {`coverage`, `early_arm`, `reanchor`} | 通道绕过档位（R2 / R3） |
| `ch` == `gate` | 闸门本身放行，需看置信度是否被 R1 抬高 |
| `firstHitOff` 接近 40（band） | 锚点靠免费前缀跳过落到前面（**R1 成立**） |
| `anchorDist` 明显大于 `textSyl` | 锚点超前于已识别音节数（R1 / R4） |
| `clamped == true` 频繁 | 跳行预算在起作用，但 +1 棘轮未被约束（R4） |
| 同一分句内多条 `advance` 且 `rows == 1` | 逐行棘轮（R4） |
| `tol` 与 `relaxed` 不一致 / `relaxed == true` | 放宽态被误触发（R5） |

> **若真机数据显示 `firstHitOff` 一直很小而跳读依旧**，说明 R1 不是主因，必须回到 §3 重新定位（优先怀疑 R4 棘轮与 R5 状态不一致），**不得直接调参**。

### 6.4 语料准备（工作区已提供，2026-12-10 出现，未纳入 Git）

`测试语料/` 目录内容：

| 文件 | 时长 | 格式 | 内容 |
|---|---|---|---|
| `测试语料1.mp3` | 81.0 s | 44.1 kHz / 立体声 / mp3 | 新闻稿，播音腔、语速较快；含大量数字（11月25日、12月4日、111111美元、1.89亿美元、1美元、2800亿美元、8%）、英文术语（SEC）、人名与机构名 |
| `测试语料2.mp3` | 43.9 s | 同上 | 法案新闻稿；含数字（296票、126票、80名） |
| `嘈杂环境音.mp3` | 237.7 s | 同上 | 环境噪声底噪，用于叠加做噪声对照 |
| `测试语料1.txt` / `测试语料2.txt` | — | 纯文本 | 对应台本原文，**单行、无空行** |

**使用前必须处理（缺一不可）**：

1. **格式转换**：产品与评测链路固定 16 kHz / 单声道 / PCM16，mp3 必须先转 WAV，例如
   `ffmpeg -i 测试语料1.mp3 -ac 1 -ar 16000 -sample_fmt s16 测试语料1.wav`。
2. **台本切段**：`teleprompter/packages/core_models/lib/src/script_model.dart:117-122` 的段落化**只按空行切分**。两份 txt 都是单行，直接导入会变成**一条约 500 / 230 字的语义行**，行级红线（单次 ≤3 行）、覆盖率通道与 `voice/advance` 的 `rows` 都会失去意义。必须先按句群插入空行（建议每 1–3 句一段），并让段数与朗读节奏匹配。
3. **来源必须先向用户确认**：`测试语料1.txt` 首部标注「(播音腔 语速较快)」，且音频为 44.1 kHz 立体声，**不能默认是真人麦克风采集**。按项目约束，**只有真人麦克风语料才能用于证明修复效果**；若为 TTS 合成，只能做红线回归。**在确认来源前不得用它下任何效果结论。**
4. **噪声对照**：把 `嘈杂环境音.mp3` 与朗读音频按固定信噪比叠加，用于验证噪声下是否更容易出现假命中（R1）。

---

## 7. 约束与禁止事项（项目硬约束）

- 不得改动或删除项目根目录的「提词器项目规划方案.md」「提词器项目落地计划.md」以及 APK 文件。
- 遇到需要 sudo / 管理员密码 / 系统权限弹窗 / 签名凭据 / 私钥密码的步骤，**必须停下说明，由用户手动处理**。
- 缺 Flutter SDK、Android SDK、ASR 依赖时如实报告并给出安装命令，**不得假装功能已跑通**。
- 每个阶段结束必须明确说明：哪些环节**已实际验证**、哪些**仅搭建骨架尚未运行**。
- 未在真机验证的功能不得并入"已修复"项。
- `core_*` 包不得依赖 Flutter 或平台相关包。
- 模型权重不得提交 Git；发布前必须完成 license_scan。
- 发布 APK 必须在格式化收敛后的干净源码上重新构建。
- **本项目每个对话窗口满 10 轮后必须新开窗口接替**，新窗口首条消息需带上任务目标、当前进度、关键文件路径、未完成项与约束。

---

## 8. 文档同步要求（DOCUMENTATION_POLICY §4）

| 变更 | 必须同步 |
|---|---|
| 本文档新增 | `docs/README.md` 设计文档索引（`docs/design/` 表格新增一行） |
| 新增/修改日志字段（本次插桩已新增） | `docs/standards/CODING.md` §7 日志表、相关接口文档 |
| 缺陷修复（P0–P3 落地后） | `teleprompter/CHANGELOG.md` 的 Fixed；重要缺陷写入发布说明 |
| 涉及"对齐窗口锚点修复"的改动 | 发布说明与 CHANGELOG **必须写明根因**，不得笼统描述为性能优化 |
| 测试记录 | `docs/testing/records/YYYYMMDD-<milestone>.md`（归档后不改写） |

---

## 9. 关键文件索引

| 作用 | 路径（仓库根相对） |
|---|---|
| 对齐引擎 / 置信度 / 重锚 / 预筛 | `teleprompter/packages/core_alignment/lib/src/aligner.dart` |
| 归一化与模糊匹配 | `teleprompter/packages/core_alignment/lib/src/normalizer.dart`、`latin_terms.dart` |
| 台本索引（token↔行↔字符偏移） | `teleprompter/packages/core_alignment/lib/src/script_index.dart` |
| 锚点跟踪器 | `teleprompter/packages/core_alignment/lib/src/tracker.dart` |
| 逐行闸门 | `teleprompter/packages/core_alignment/lib/src/line_step_gate.dart` |
| 跨行上限常量（红线） | `teleprompter/packages/core_alignment/lib/src/limits.dart` |
| 累计跳行预算 | `teleprompter/packages/core_alignment/lib/src/advance_budget.dart` |
| 行级覆盖率 | `teleprompter/packages/core_alignment/lib/src/line_coverage.dart` |
| early arm | `teleprompter/packages/core_alignment/lib/src/early_arm.dart` |
| 连续朗读放宽态 | `teleprompter/packages/core_alignment/lib/src/continuous_speech.dart` |
| 匹配档位参数 | `teleprompter/packages/core_alignment/lib/src/match_tolerance.dart` |
| 会话（ASR → 对齐 → 跟踪） | `teleprompter/apps/app/lib/features/reader/voice_follow.dart` |
| 阅读页（四条通道 + `_advanceTo`） | `teleprompter/apps/app/lib/features/reader/reader_page.dart` |
| 开发开关 | `teleprompter/apps/app/lib/shared/dev_flags.dart` |
| 本地日志 | `teleprompter/apps/app/lib/data/app_log.dart` |
| 离线评测器（口径失真） | `teleprompter/tool/eval/lib/follow_sim.dart`、`run_set.dart`、`metrics.dart` |
| 评测集 | `teleprompter/eval/`（10 段 TTS，仅红线回归） |
| 新增语料（未纳入 Git） | `测试语料/`（mp3 + txt，来源待确认，见 §6.4） |
| 取证测试 | `teleprompter/packages/core_alignment/test/aligner_diagnostics_test.dart` |
| 分层依赖检查 | `teleprompter/tool/check_imports.dart` |

---

## 10. 未完成项与风险

1. **真人麦克风语料仍未确认** —— `teleprompter/eval/` 的 10 段为合成语料；工作区新增的 `测试语料/` 存在但**来源（真人 / TTS）未确认**，且格式（44.1 kHz 立体声 mp3）与台本切段都不满足直接使用条件，详见 §6.4。本次插桩正是为了拿到第一份可用的真机证据。
2. **未跑 `flutter test --coverage`** —— 覆盖率门槛（≥70%）尚未验证。
3. **`voice/advance` 会对行内字符推进也写日志** —— 分析跳读必须按 `rows > 0` 过滤；日志量在长会话下会增长。
4. **R1 尚未在真机证实** —— 单测已证明机制存在（`cost=0` + `confidence=1.0` + 锚点前移 35 音节），但真机上是否为主因必须由 §6 的 `firstHitOff` / `anchorDist` 数据确认。
5. **P4 未完成前，任何 P0–P3 改动都无法用现有评测器验证** —— 必须先修 `follow_sim.dart`。
6. 切换到 209 MB 双语模型会丢失/改变对齐口径的评估结论；不得在未评估并保留回退选项的情况下切换模型。
