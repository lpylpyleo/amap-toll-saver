# AGENTS.md

本仓库是一个 Dart pub workspace，包含纯 Dart 比价引擎、命令行工具与 Flutter Android 应用。

## 仓库结构

- `packages/toll_engine/`：纯 Dart 比价引擎与命令行入口 `bin/toll_saver.dart`，禁止引入 Flutter 依赖。
- `app/`：Flutter Android 应用，只通过 `TripPlanner`、`TripReport`、`AmapApi` 领域方法（`inputTips`、`locateFromGps`）和 `amap_link` 调用引擎，不直接解析高德 JSON；设备定位走 `MainActivity.kt` 原生 `LocationManager` `MethodChannel`。
- `SKILL.md`：给 AI Agent 使用的高德比价策略与操作规范。
- `docs/DEV_PLAN.md` 与 `docs/ARCHITECTURE.md`：开发计划、流水线步骤、模块边界与设计取舍。

## 策略与文档同步铁律

当代码修改涉及以下任意一项时，必须在同一轮改动中同步更新 `SKILL.md`（若涉及流水线或结构，同时更新 `docs/DEV_PLAN.md` 与 `docs/ARCHITECTURE.md`）：

- 驾车算路 `strategy` 枚举档位、去重指纹或综合成本排序公式。
- 非高速（纯国道）参考路线的判定阈值。
- 分歧段检测、采样间距、服务区 `types`、`radius` 或左右侧筛选规则。
- `waypoints` 回环验证容差或重试上限。
- 高德错误码分类与限流重试策略。
- 高德客户端 `amapuri://` 或网页 `uri.amap.com` 链接参数与分隔符。

## 高德接口与领域不变量

- 原始 JSON 解析只放在 `packages/toll_engine/lib/src/amap/amap_api.dart`。高德常把空字段返回成空数组 `[]`，解析时必须走安全转换函数，不能直接强转 `String`。
- `/v5/direction/driving` 的总耗时取 `path.cost.duration`（`path` 根级没有 `duration`），分段距离取 `step.step_distance`（回退 `step.distance`）。
- 高德 v5 会把总过路费平均摊到每个收费 `step`，所以分段 `cost.tolls` 求和只用于校验总账一致性，不能拿单步元/公里直接判定高价桥隧。
- `strategy=1` 是「不走收费路段且耗时最少」的单路径旧档位，不用于高速比价；流水线串行枚举 v5 多备选档位 `32`、`34`、`36`、`35`，并在里程 `>= 50 km` 时追加至多 2 次 `strategy=34` + `avoidpolygons` 多块串联方框探测（单框 `3~6 km`，距起终点 `>= 6 km`），再从 `35/36` 中提取免费城区高架/快速路主线（连续 `>= 4 km`、距起终点 `>= 3 km`、距基准 `> 1500 m`）试算至多 2 次 `strategy=32 + waypoints` 混跑方案。
- 凡 `tolls == 0` 或 `toll_distance < distance * 0.1` 的路线均属于非高速参考，必须从高速候选排序中排除。基准路线无无法规避限行（`!baseline.restricted`）时，剔除 `restriction == 1` 的候选路线。
- 服务区周边搜索调用 `/v3/place/around` 时固定传 `types=180300|180301|180302`、`radius=50000`、`offset=25`、`sortrule=distance`，不要同时传 `keywords`（高德对 `keywords` 与 `types` 取交集，会漏掉名称不带「服务区」的站点）；解析层必须按 `typecode` 过滤掉高德父类码 `180300` 连带返回的 `180303` 普通公路驿站，并在排序中优先完整服务区而非 `180302` 停车区。
- 回环验证必须同时校验里程容差、动态过路费容差（有省过路费时收紧至 `min(10, max(1, 省下过路费 / 2))` 且低于基准）、非高速/限行不退化，以及轨迹双向偏离（`<= 5 km`）与目标分歧段覆盖率（`>= 80%`）。
- 分隔符规则不要混用。Web API 的 `waypoints` 用英文分号 `;`，`avoidpolygons` 多边形内顶点用 `;`、多边形间用 `|`，Android `amapuri://route/plan/` 的 `vialons`、`vialats`、`vianames` 用竖线 `|`。
- 所有网络请求必须经 `AmapClient` 串行发出，保持 `400 ms` 以上最小间隔，仅对限流错误码（`10004`、`10014`、`10019`、`10020`、`10021`）重试。
- 不要把高德 Key、`.env`、`*.key` 或 `packages/toll_engine/recordings/` 提交进 Git 仓库。

## 校验命令

```bash
dart analyze packages/toll_engine
cd packages/toll_engine && dart test

cd app && flutter --no-version-check --suppress-analytics analyze
cd app && flutter --no-version-check --suppress-analytics test
```

若本机安装了 FVM 或旧版 Flutter，优先使用工作区对应的 Dart / Flutter 可执行文件。修改命令行或真实请求逻辑后，可用自备 Key 实跑一次：

```bash
cd packages/toll_engine
AMAP_KEY=你的KEY dart run toll_engine:toll_saver --from 杭州东站 --to 合肥南站 --record recordings/
```
