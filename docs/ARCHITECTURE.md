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
	planner --> pure["evaluate / divergence / pinning 纯函数"]
	ui --> link["amap_link 构造高德 URI"]
```

- `AmapClient` 是唯一碰 HTTP 的地方。它拥有串行队列、请求计数和重试。错误码在这里变成 `AmapError` 的子类。
- `AmapApi` 是唯一碰原始 JSON 的地方。高德返回的数字大多是字符串，在这里解析成 `RoutePath`、`Place` 和 `ServiceArea`。往上不传 `Map`。
- `evaluate.dart`、`divergence.dart` 和 `pinning.dart` 是纯函数，不做 IO，单元测试直接喂构造好的 `RoutePath` 和 `Polyline`。
- `TripPlanner` 只负责编排：按顺序调用 `AmapApi` 和纯函数，汇报进度，产出 `TripReport`。
- Flutter 应用只依赖 `TripPlanner`、`TripReport` 和 `amap_link`。它不知道高德的 JSON 长什么样。

## 核心类型

| 类型 | 文件 | 作用 |
| --- | --- | --- |
| `LngLat`、`Polyline` | `geo.dart` | 高德坐标、累计里程、最近距离、左右侧判断 |
| `RoutePath`、`RouteStep` | `route.dart` | 一条路线和它的分段 |
| `AmapError` | `amap/amap_error.dart` | 密封类：限流、额度用完、Key 无效、其他、网络失败 |
| `Evaluation`、`Verdict` | `engine/evaluate.dart` | 一条路线相对基准的省钱金额、多花分钟和结论 |
| `Segment` | `engine/divergence.dart` | 候选路线上偏离基准的一段 |
| `Pinning` | `engine/pinning.dart` | 密封类：已验证、没有服务区、验证失败 |
| `TripReport` | `engine/planner.dart` | 一次比价的全部结果 |

## 设计取舍

### 排序只用一个数

每条路线的综合成本是 `过路费 + 分钟数 × 时薪 ÷ 60`。折合时薪高于用户时薪，等价于综合成本低于基准，所以「值得」的判定和排序是同一件事。

旧方案先按城市分走廊，再在走廊内比单位费率。它和核心场景冲突：被隐藏的路线常常和首推路线经过相同城市，只是走平行高速。单位费率最低也不等于总花费最低。

### 按分歧段找服务区

旧方案在全程 40%、50%、60% 处找服务区。便宜路线经常只在局部和首推路线不同，全程中点可能在共用路段上。现在先比较两条折线找出分歧段，只在分歧段上采样。预筛条件要求服务区离基准路线超过 `1500 m`，否则钉了也区分不开两条路线。

### 方向靠右侧判断，靠验证兜底

同一服务区的两个方向是两个 POI，离路线中心线都很近。`Polyline.isOnRight` 用行进方向和服务区位置的叉积判断左右，右侧排前面。判断错了也没关系，回环验证会淘汰反方向的服务区。

### 错误是类型，不是返回值

`AmapClient.get` 只在成功时返回。「策略没有路线」是空列表，「请求失败」是异常，两者不会混淆。只有 `RateLimited` 会重试。

### 状态用密封类

`Pinning` 和 `AmapError` 都是密封类，界面用 `switch` 穷举。Flutter 首页的状态也是密封类（空闲、计算中、完成、失败），不用几个布尔值拼。

## 测试策略

- 纯函数用手工构造的折线和路线测试。
- `AmapClient` 用 `package:http/testing` 的 `MockClient` 和假的 `sleep`、`now` 测试限流间隔和重试次数。
- `AmapApi` 和 `TripPlanner` 用 `test/fixtures/` 下的 JSON 样本测试。目前样本是按文档手写的，字段名还没有用真实响应核对。用命令行的 `--record` 跑一次真实路线后，换成录制的样本。
