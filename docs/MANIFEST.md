# 分片清单（schemaVersion 2）

单个 `manifest.json` 是 6.79 MB / 28,287 条，冷启动必须先下完并解完它才能解析第一页；
实测在 A9 上占 1.4–2.8 s。分片把首屏需要的那部分缩到约 22 KB（gzip）。

## 产物

```
public/manifest.index.json         6.9 KB，每次启动重验证（Cache-Control: no-cache）
public/s/<stamp>/00000.json        44 KB / 200 条（gzip 约 15 KB）
public/s/<stamp>/00141.json        末片，87 条
```

`<stamp>` = 交错后清单的 sha256 前 8 位。路径含 stamp，因此分片内容一经发布不再变化，
可以长期缓存；stamp 变更就是一套新路径，下次启动自然换片，无需客户端逻辑。

```json
{ "schemaVersion": 2, "build": "559439c9", "shardSize": 200, "count": 28287,
  "shards": [ { "p": "s/559439c9/00000.json", "n": 200, "b": 43941 } ] }
```

## 分片顺序无关（交错规则）

分片是顺序无关的 200 条背包，靠 `build_shards.py` 的分数位次交错保证任意一片都是
作者混排：作者 a 的第 j 条落在全序列的 `(j + 0.5) / len(a)` 位置，平局按作者序破结，
确定性可复现。此前按作者轮转的交错在尾部退化（末片 87/87 全是最大作者），随机起始片
命中即整屏同一作者；分数位次摊开后每片作者数 ≥68，单一作者在任一片 ≤6 条。

## 客户端约定

- 首屏只取 index + 一片**随机起始片**；其余 141 片从起始片之后轮转、后台顺序拉取
  （并发 1），每片并入播放池，**不重建流**，所以当前页不会跳。
- 顺序：`ShuffledVideoQueue` 一轮 = 全部条目的置换；分片并入只扩大池子，不改当前轮。
- 重复：一轮内零重复（置换，不是独立抽样）；跨轮才可能重复。`mergedShardPaths`
  保证同一片不会并入两次。
- 失败：index 取不到、版本不是 2、或起始片为空 → 显示错误与重试按钮。没有整份
  manifest 回退——App 只认分片协议。

## 生成

```bash
cd ~/dulo
python3 build_shards.py --catalog catalog.jsonl --public stage
```

脚本复用 `build_manifest` 的 catalog 装载与作者分组，交错后切片；142 片拼回的
28,287 条与整份清单逐条一致。
