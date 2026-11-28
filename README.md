# Dulo iOS

SwiftUI 全量重写的 Dulo iOS 客户端（Android 版：`dev.dulo.player`）。纵向无限信息流。应用服务端已不存在：只剩一个 Caddy 静态源托管 manifest 与两个 append-only sink。面向 TrollStore 侧载分发，不做 App Store 上架。

## 架构

- `Sources/Data` — 清单/解析/lease 数据层：`manifest.index.json` + 分片拉取（整份 `manifest.json` 仍是兜底）；播放地址由 `DouyinClient` 经 nec 的 `/detail/{id}` 单一 wire 解析（抖音侧形状钉在 Caddyfile，App 零 douyin 头），不再有 `/resolve` 接口；lease 缓存在内存与磁盘各一层，签名 URL 存活到自己的 `x-expires`。
- `Sources/Feed` — 流存储、乱序队列、`UICollectionView` 垂直分页；每页使用 player pool 的 AVPlayer，预加载邻居页。播放 item 失败时带 `force` 重新走 App 内解析器，并用新 URL 重建 item。
- `Sources/Player` — 播放 URL 统一经过本地 HTTP 代理；UA/Referer 由代理注入上游 CDN，不依赖 AVURLAsset 的非公开 header 选项。
- 音频焦点是单一 owner 状态机；系统中断或耳机拔出后保持暂停，滑动翻页、真正回到前台、插回耳机或显式播放才会恢复，同一页不会自动外放。
- 静态源内化在代码里（`AppSettings.assetsBaseUrl` = `http://192.168.2.3:8082`）：目录分片、`POST /dislike/{id}`、`/detail/{id}` 同一个基址。分片是静态文件、detail 是反代；dislike 没有后端进程——Caddy 用 `log_append` 把路径直接写进访问日志，接收端就是日志本身。无设置界面；HUD 只剩复制 id 与 dislike 两个动作，没有隐藏退出手势。

## 构建（GitHub Actions）

无需本地 Xcode：push 到 `main` 即构建，产物在 Actions 的 **Dulo.ipa** artifact。

```
push → macos-15 → xcodegen generate → 模拟器单测 → 无签名 archive → zip IPA
```

IPA 不签名（TrollStore 安装时自动 fakesign）。

## 版本规则

任何改动（代码、配置、文档、CI）都必须递增 `project.yml` 的
`CURRENT_PROJECT_VERSION`。PR 的 CI 会对比 `main`，未递增时直接失败。
`MARKETING_VERSION` 仅在发布时提升。

## 本地开发

```sh
brew install xcodegen
xcodegen generate
open Dulo.xcodeproj        # 需要完整 Xcode
swift build --target DuloCore   # 无 Xcode：CLT 只做核心模块编译检查
# 单测需要 XCTest（CLT 不带），由 CI 在 iOS 模拟器上跑
```

## 安装

1. Actions 下载 `Dulo.ipa`。
2. 传到 iPhone（AirDrop/文件）。
3. 打开方式 → TrollStore → Install。

## 与 Android 版的差异

- 首次联网会弹 iOS 本地网络权限框，允许即可。
