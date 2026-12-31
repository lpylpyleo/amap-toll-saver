# 高德自驾过路费比价工具（Amap Toll Saver）

利用高德开放平台免费的「Web 服务」路径规划接口，挖掘被导航 App 去重算法隐藏的高性价比路线，并通过省钱路线分歧段上的高速服务区作途经点，把省钱路线钉回高德地图 App。

## 核心原理

导航 App 为了界面简洁，通常只展示 2~3 条「长得最不像」的路线。如果某条省钱路线与首推路线大方向重合，例如仅在局部换了平行低费高速或绕开高价桥隧，即使便宜上百元、里程几乎一致，也会因为「太像」而被 App 屏蔽。

本工具分三步解决：

1. 多策略全量捞取 + 避让探测。先用 `32 / 34 / 36 / 35` 四档多备选 `strategy` 调接口并遍历全部 `route.paths`，再用 `avoidpolygons` 多块串联封锁主动逼出隐藏平行高速走廊。
2. 按综合成本排序。综合成本是 `过路费 + 公里数 × 每公里能耗成本 + 分钟数 × 时薪 ÷ 60`（能耗默认 `0`，可按油车/电车配置，并支持车牌限行判断），只有比首推路线低才值得走。
3. 服务区途经点钉死路线。在省钱路线和首推路线分开的那一段挑同向完整高速服务区作途经点，并用 `waypoints` 回环验证总里程、总过路费与轨迹覆盖一致后，再交给高德 App 导航。

## 目录

| 路径 | 内容 |
| --- | --- |
| [`SKILL.md`](SKILL.md) | 给 AI Agent 用的比价 Skill 规范 |
| [`docs/DEV_PLAN.md`](docs/DEV_PLAN.md) | 开发计划、流水线步骤、已知风险 |
| [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | 分层、核心类型、设计取舍 |
| [`packages/toll_engine/`](packages/toll_engine/) | 纯 Dart 比价引擎和命令行工具 |
| [`app/`](app/) | Flutter 应用（Android） |

## 开发

仓库是一个 Dart pub workspace，在根目录解析一次依赖即可。

```bash
flutter pub get
```

运行引擎测试：

```bash
cd packages/toll_engine
dart test
```

用命令行跑一次真实比价。Key 必须是「Web 服务」类型。

```bash
cd packages/toll_engine
AMAP_KEY=你的KEY dart run toll_engine:toll_saver --from 杭州东站 --to 合肥南站 --rate 60 --energy 0.6 --cartype fuel
```

加 `--record recordings/` 会把每个原始响应存成 JSON 文件，可以拿来当测试样本。`recordings/` 已在 `.gitignore` 里。

构建 Android 安装包：

```bash
cd app
flutter build apk --debug
```
