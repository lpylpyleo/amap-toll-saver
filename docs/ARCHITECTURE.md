# 架构

本文说明代码怎么分层、每块状态归谁管，以及几个设计取舍。函数签名以代码为准，入口是 [`packages/toll_engine/lib/toll_engine.dart`](../packages/toll_engine/lib/toll_engine.dart)。

## 分层

```mermaid
flowchart LR
	ui["app/ Flutter 界面"] --> planner["TripPlanner 流水线"]
	cli["bin/toll_saver.dart 命令行"] --> planner
	planner --> api["AmapApi 解析响应"]
	api --> client["AmapClient 限流和重试"]
	client --> amap["restapi.amap.com"]
	planner --> pure["evaluate / divergence / pinning / probe 纯函数"]
	ui --> link["amap_link 构造高德 URI"]
```

- `AmapClient` 是唯一碰 HTTP 的地方。它拥有串行队列、请求计数和重试。错误码在这里变成 `AmapError` 的子类。
- `AmapApi` 是唯一碰原始 JSON 的地方。高德返回的数字大多是字符串，在这里解析成 `RoutePath`、`Place`、`PlaceTip`、`ResolvedAddress` 和 `ServiceArea`。往上不传 `Map`。
- `evaluate.dart`、`divergence.dart`、`pinning.dart` 和 `probe.dart` 是纯函数，不做 IO，单元测试直接喂构造好的 `RoutePath` 和 `Polyline`。
- `TripPlanner` 只负责编排：按顺序调用 `AmapApi` 和纯函数，汇报进度，产出 `TripReport`。
- Flutter 应用只依赖 `TripPlanner`、`TripReport`、`AmapApi` 的领域接口（输入提示与 GPS 逆地理编码）和 `amap_link`，不直接解析高德 JSON；设备定位通过 `MainActivity.kt` 的系统 `LocationManager` `MethodChannel` 实现，不引入 Google Play Services 依赖。

## 核心类型

| 类型 | 文件 | 作用 |
| --- | --- | --- |
| `LngLat`、`Polyline` | `geo.dart` | 高德坐标、累计里程、最近距离、左右侧判断 |
| `Place`、`PlaceTip`、`ResolvedAddress`、`ServiceArea` | `amap/amap_api.dart` | 地点、输入提示候选、逆地理编码地址与高速服务区 |
| `RoutePath`、`RouteStep`、`DrivingStrategy`、`CarType` | `route.dart` | 路线与分段模型、四档 v5 多备选策略、避让探测标记、车型与限行标记 |
| `AmapError` | `amap/amap_error.dart` | 密封类：限流、额度用完、Key 无效、其他、网络失败 |
| `Evaluation`、`Verdict` | `engine/evaluate.dart` | 一条路线相对基准的过路费差、能耗差、净省金额、多花分钟和结论 |
| `Segment` | `engine/divergence.dart` | 候选路线上偏离基准的一段 |
| `buildCorridorBarrier`、`buildCombinedBarrier`、`extractExpresswayAnchors` | `engine/probe.dart` | 构造 `avoidpolygons` 避让方框，以及提取免费城区高架/城市快速路主线锚点 |
| `Pinning` | `engine/pinning.dart` | 密封类：已验证、没有服务区、验证失败 |
| `TripReport` | `engine/planner.dart` | 一次比价的全部结果 |

## 设计取舍

### 排序只用一个数

每条路线的综合成本是 `过路费 + 公里数 × 每公里能耗成本 + 分钟数 × 时薪 ÷ 60`（能耗默认 `0`）。基准不再机械取 Web API `strategy=32` 的 `paths[0]`，而是由 `selectBaseline` 从 `strategy=32` 的全部高速备选中按综合成本选出默认最优（优先无限行），避免把高德默认页已展示的路线虚报成优化增量。净省金额折合时薪高于用户时薪，等价于综合成本低于基准，所以「值得」的判定和排序仍然是同一件事。基准路线无限行时排除 `restriction=1` 路线；基准本身受限时则保留并提示，避免限行区目的地把候选清空。

旧方案先按城市分走廊，再在走廊内比单位费率。它和核心场景冲突：被隐藏的路线常常和首推路线经过相同城市，只是走平行高速。单位费率最低也不等于总花费最低。

### 精简冗余策略 + `avoidpolygons` 与城区高架混跑探测

实测 10 条国内典型长途线路表明，`37/38` 与 `32/34` 完全重合、`33/39/41/44/45` 亦无新增高速走廊。因此枚举精简为 `32 / 34 / 36 / 35`，将省下的请求额度投入两类主动探测：

- `avoidpolygons` 多块串联封锁探测（单块窄条会诱发县道局部绕行，多块 `3~6 km` 方框串联才能逼出真正的新平行高速走廊）；
- 城区高架/城市快速路混跑探测：复用已拿到的 `35/36` 路线提取免费高架主线走廊（优先出发侧第 1 条及相距 `>= 20 km` 的最长走廊），通过 `strategy=32 + waypoints` 试算「高架 + 高速混跑」方案，并通过轨迹回环验证把高架主线锚点与高速服务区联合钉回高德 App。

### 按分歧段找服务区与混合补点

旧方案在全程 40%、50%、60% 处找服务区。便宜路线经常只在局部和首推路线不同，全程中点可能在共用路段上。现在先比较两条折线找出分歧段，只在分歧段上采样（最多 4 点），并在解析层过滤掉 `180300` 父类连带返回的 `180303` 普通公路驿站。预筛条件要求服务区离候选路线 `<= 800 m`、离基准路线 `> 1500 m`，同侧按 `candDist - min(baseDist, 10000) * 0.05 + (停车区 ? 350 : 0)` 升序，优先完整服务区并远离分叉口。

回环验证既校验里程、动态收费容差（避免省额很小时退回首推仍假通过），也校验轨迹双向偏离（`<= 5 km`，允许城内几公里市政路差异）和目标分歧段覆盖率（`>= 80%`）。失败后，若当前途经点附近 `±5 km` 内无未覆盖分歧段、仅在更远处偏离目标，则从已有候选池里向最长未覆盖分歧段补点；否则退回轮换替换，避免反方向或诱发绕行的站点拖累。

### 方向靠右侧判断，靠验证兜底

同一服务区的两个方向是两个 POI，离路线中心线都很近。`Polyline.isOnRight` 用行进方向和服务区位置的叉积判断左右，右侧排前面。判断错了也没关系，回环验证会淘汰反方向的服务区并触发替换。

### 错误是类型，不是返回值

`AmapClient.get` 只在成功时返回。「策略没有路线」是空列表，「请求失败」是异常，两者不会混淆。只有 `RateLimited` 会重试。

### 状态用密封类

`Pinning` 和 `AmapError` 都是密封类，界面用 `switch` 穷举。Flutter 首页的状态也是密封类（空闲、计算中、完成、失败），不用几个布尔值拼。

## 测试策略

- 纯函数用手工构造的折线和路线测试。
- `AmapClient` 用 `package:http/testing` 的 `MockClient` 和假的 `sleep`、`now` 测试限流间隔和重试次数。
- `AmapApi` 和 `TripPlanner` 用 `test/fixtures/` 下的 JSON 样本测试。目前样本是按文档手写的，字段名还没有用真实响应核对。用命令行的 `--record` 跑一次真实路线后，换成录制的样本。
