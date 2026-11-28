# 分片清单（schemaVersion 2）

单个 `manifest.json` 是 6.79 MB / 28,287 条，冷启动必须先下完并解完它才能解析第一页；
实测在 A9 上占 1.4–2.8 s。分片把首屏需要的那部分缩到约 22 KB（gzip）。

## 产物

```
public/manifest.index.json         6.9 KB，每次启动重验证（Cache-Control: no-cache）
public/s/<build>/00000.json        44 KB / 200 条（gzip 约 15 KB）
public/s/<build>/00141.json        末片，87 条
public/manifest.json               保留：分片不可用时整份回退
```

`<build>` = 整份清单的 sha256 前 8 位。路径含 build，因此分片内容一经发布不再变化，
可以长期缓存。

```json
{ "schemaVersion": 2, "build": "388d50f6", "shardSize": 200, "count": 28287,
  "shards": [ { "p": "s/388d50f6/00000.json", "n": 200, "b": 43941 } ] }
```

## 客户端约定

- 首屏只取 index + 第 0 片；其余 141 片后台顺序拉取（并发 1），每片并入播放池，
  **不重建流**，所以当前页不会跳。
- 顺序：`ShuffledVideoQueue` 一轮 = 全部条目的置换；分片并入只扩大池子，不改当前轮。
- 重复：一轮内零重复（置换，不是独立抽样）；跨轮才可能重复。`mergedShardPaths`
  保证同一片不会并入两次；`stamp` 变了应当重建队列而不是拼接。
- 失败：index 取不到、版本不是 2、或第 0 片为空 → 回退整份 `manifest.json`。
- 遥测：分片模式下 `dulo.manifest.fetch` 只记 index 一次（`bytes` 为索引大小），
  分片本身不逐条上报，避免每会话 142 条。

## 生成

```bash
cd ~/dulo
python3 build_shards.py --catalog catalog.jsonl --public /srv/dulo-static/public
```

脚本复用 `build_manifest.build()`，因此顺序、字段、`ar` 的取舍与整份清单完全一致；
142 片拼回的 28,287 条已与线上 `manifest.json` 逐条比对确认相同。
