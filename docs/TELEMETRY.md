# 遥测规范（Dulo）

借 OTel 的**数据模型**，不引 SDK、不跑 collector。目标是：字段可演进、查询便宜、隐私默认安全，
并且能落在现有唯一接收端（Caddy 访问日志里的 `req_body`，单次请求 ≤256KB）。

标记说明：**已实现** / **未实现**。

## 1. 记录形状（已实现）

每条事件是一条 **Event 形式的 LogRecord**（OTel：Event 即带 `eventName` 的 LogRecord，
不定义 `severityText`，severity 只有数字）。一行一个 JSON 对象：

```json
{
  "event_id": "3F0C…",
  "eventName": "dulo.manifest.fetch",
  "severityNumber": 9,
  "timeUnixNano": "1795844452000000000",
  "observedTimeUnixNano": "1795844452000000000",
  "attributes": { "http.status": "304", "cache.state": "not_modified",
                  "bytes": "0", "duration.ms": 12.5 },
  "resource": { "service.name": "dev.dulo.player", "service.version": "v0.3.0 (6)",
                "os.name": "ios", "os.version": "15.8.8", "device.model": "iPhone8,2" },
  "scope": { "name": "dulo.telemetry", "version": "1-0-2" },
  "session": { "id": "<uuid>", "launch_seq": 12 },
  "body": "可选的人读文本"
}
```

规则：

- `timeUnixNano`、`observedTimeUnixNano`、**所有整数属性**一律十进制字符串；
  浮点属性（`duration.ms`）保持 JSON 数字。int64 走字符串是为了不让读端悄悄四舍五入。
- 键名小写点分（`http.status`、`cache.state`、`duration.ms`）；自有键以 `dulo.` 起头，
  不占用 `http.`/`service.`/`os.` 等已知前缀。
- `eventName` 必须是**静态**字符串：`dulo.button.tap.settings` 这类动态名会直接打爆基数。
- 可查询维度进 `attributes`，人读文本进 `body`；id、URL、自由文本不进 attributes。
- 严重级别只发 9（info）、13（warn）、17（error），语义按 OTel：失败事件用 error。

## 2. 事件清单（已实现）

| eventName | severity | attributes（低基数） |
|---|---|---|
| `dulo.session.start` | 9 | `cold_start`(bool)、`experiment.variant` |
| `dulo.manifest.fetch` | 9/17 | `http.status`、`cache.state`(network/not_modified/disk)、`duration.ms`、`bytes`、`failure.kind` |
| `dulo.resolve` | 9/17 | `duration.ms`、`renditions`、`transport`(app_feed)、`http.status`、`failure.kind` |
| `dulo.first_frame` | 9 | `duration.ms`、`cache.tier`(L2_FULL/L2_PARTIAL/WAN_CDN)、`cache.hit`(只在整条已缓存时为 true)、`trigger`(swipe/settle) |
| `dulo.stall` | 13 | `duration.ms`、`reason`(buffer)、`sample_rate` |
| `dulo.playback.interrupt` | 9 | `reason`(audio/route/background) |
| `dulo.upstream.choice` | 9 | `line`(0/1/2，无 line 参数时省略)、`winner`(primary/variant)、`ttfb.ms`；每个冷启动视频只发一次 |
| `dulo.playback.error` | 17 | `error.domain`(CoreMediaErrorDomain/NSOSStatusErrorDomain/NSURLErrorDomain/AVFoundationErrorDomain/other)、`error.status`(int)、`rendition.host`(colds/api_play/other)；每个 item 只发首次 |
| `dulo.metrickit.report` | 9 | `payload.kind`(metric/diagnostic)、`payload.bytes`、`payload.truncated`；原始 JSON 在 `body`，截断到 16k 字符 |

**不喜欢**不发事件：`POST /dislike/{id}` 本身就是要留下的记录，再发一条遥测只是重复。

区间类（首帧、解析、manifest）同时开一条 `OSSignposter` 区间，**上报的是区间结果**，
不把 signpost 当传输通道；进入 MetricKit 日报告的只有 `MXMetricManager.makeLogHandle`
返回的 handle，其余日志与 signpost 不会被聚合。

崩溃、挂起、watchdog、系统测得的启动/能耗/卡顿一律交给 MetricKit（`MXDiagnosticPayload` 即时、
`MXMetricPayload` 24h 聚合），App **不自写崩溃路径**（已删掉 `NSSetUncaughtExceptionHandler` 的
同步落盘）。

## 3. 演进（已实现）

- `scope.version` 用 `MODEL-REVISION-ADDITION`（当前 `1-0-2`）。
- 只允许增可选字段与枚举扩张；删字段、改类型、改语义必须升 MODEL。
- 消费端必须忽略未知字段与未知枚举值；事件名不复用、不 `_v2` 改名。

## 4. 隐私与同意（部分实现）

- 默认脱敏：`os.Logger` 动态字符串默认 private，只有明确需要时才 `.public`。
- 事件里**禁止**出现 `aweme_id`、播放 URL、token、设备唯一标识；`host` 只允许白名单枚举。
- `consent.analytics`（`UserDefaults` 键 `dev.dulo.telemetry.consent`，默认开）为 false 时，
  自写事件在落盘前丢弃；MetricKit 由系统采集，不受 App 控制，UI 里已注明。
- 采样：**未实现**，当前全量。`dulo.stall` 的 `sample_rate` 字段已留好，接入时再写。
- 事件仍带 `session.id`（每次启动一个 UUID）与 `launch_seq`，只用于把一次运行的事件归组。

## 5. 落盘与上报（已实现）

- 唯一接收端：`POST http://192.168.2.3:8082/api/telemetry`，Caddy 把 `req_body` 写进访问日志。
- 单批 ≤ **200KB**（Caddy `request_body max_size 256KB` 的余量），请求体是 JSON 数组，
  每个元素就是本地 WAL 里的一条记录，原样拼装、不重复编码。
- 合并窗口 10 秒（`submitDelay`）：实测 3 秒时 146 条事件发了 42 个 POST、中位 2.1KB，
  约等于“一条一个请求”；10 秒后同样的流量约为 4 倍批量。
- 本地 WAL：`Application Support/dev.dulo.telemetry/telemetry.wal`，帧格式
  `[uint32 长度][uint32 CRC-32][payload]`（大端）。追加走 `O_APPEND`+`fsync`，
  读时在第一个长度或 CRC 不匹配的帧处停止并裁掉尾巴——被 kill 撕开的只能是最后一帧。
- **只在 2xx 后删除**；408/429/5xx 与传输错误保留记录，指数退避 + full jitter，尊重 `Retry-After`；
  其余 4xx（400/413/415/422）进死信计数（**未实现**：死信只计数，不单独落盘）。
- 后台上报**未实现**：进入后台即暂停，回到前台再排干。真正的延后上报应换 background `URLSession`
  （`isDiscretionary`），而不是 `BGProcessingTask`。
- 容量：2MB / 5,000 条，超限丢最旧、保留最新 75%，重写用 `.atomic` 覆盖。
- 服务端保留：访问日志 10MiB × 5 滚动，约 60MB；需要长期留存就在 atlas 定期拉走。

## 6. 实施状态

| 项 | 状态 |
|---|---|
| `TelemetryEvent`（OTel Event 形状、整数串化） | 已实现，`TelemetryEventTests` |
| WAL（帧 + CRC + 撕裂恢复 + 容量） | 已实现，`TelemetryStoreTests` |
| 客户端（批量/退避/`Retry-After`/死信计数/同意开关） | 已实现，`TelemetryClientTests` |
| manifest / resolve / 首帧 / stall / 中断 / 会话事件接线 | 已实现 |
| MetricKit 原样上报 | 已实现 |
| 采样、死信落盘、background `URLSession` | 未实现 |
| 崩溃路径 | 已删除，交给 MetricKit |

旧实现（9 类 payload + 自定义扁平 snake_case + 自写崩溃落盘 + 60s 性能心跳）已整体替换：
`Sources/Data/Telemetry` 2,492 → 2,047 行，其中事件模型 / WAL / 客户端从 1,793 → 1,387 行；
新增的 HUD 与诊断面板（`Sources/Feed/TelemetryHUD.swift`、`TelemetryPanel.swift`）另计 533 行。

## 参考

- OTel：Event = LogRecord with `EventName`（/docs/specs/semconv/general/events/）、naming（/general/naming/）、
  logs data model（severity 1–24）、OTLP/HTTP JSON（/docs/specs/otlp/）
- Snowplow SchemaVer、Segment common fields、Sentry data management、GA4 命名与基数上限
- Apple：`Logger` 级别持久化与 privacy 插值、`OSSignposter`、`MXMetricManager.makeLogHandle`、
  `MXDiagnosticPayload`/`MXMetricPayload`、`OSLogStore`（仅本进程/本次启动）、background `URLSession`
