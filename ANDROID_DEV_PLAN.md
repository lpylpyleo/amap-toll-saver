# 高德自驾比价 Android App 开发计划

## 1. 产品定位

做一个轻量、自用、零后端成本的 **「出发前自驾比价计算器 + 高德导航启动器」**。

- **做什么**：自动跑完高德 Web 服务多策略比价、走廊归组、等效时薪排序、中段高速服务区筛选与 `waypoints` 回环验证，给出明确的省钱方案与“验收双数”，并一键拉起手机里的高德地图 App。
- **不做什么**：**不重造地图与语音导航**，不集成臃肿的高德 Android 地图 SDK，不搭建远程后端服务器。

---

## 2. 技术选型与架构

### 2.1 为什么 Android App 依然用「Web 服务」Key？
- 本应用只做路线数据计算与比价，不需要在 App 内渲染矢量地图。
- 直接在 Android 端通过 HTTP 客户端请求高德 `https://restapi.amap.com/...` 接口，完全免去配置 Android 包名、SHA1 指纹与 SDK 体积膨胀的问题，也避开了浏览器网页的 CORS 跨域限制。
- Key 由用户在 App「设置」页自行填写，存储在本地加密/私有存储（`EncryptedSharedPreferences` 或 `DataStore`），不硬编码进源码仓库。

### 2.2 推荐技术栈
- **首选方案（轻量纯原生）**：
  - 语言与 UI：**Kotlin + Jetpack Compose**（Material 3）
  - 网络层：**OkHttp + Kotlinx Serialization**（或 Retrofit）
  - 并发与限频：**Kotlin Coroutines + 串行请求限流队列**
  - 本地存储：**Jetpack DataStore**（保存 API Key、默认时薪底线、历史查询记录）
  - 定位（可选）：Android 原生 `FusedLocationProviderClient` + 高德 `/v3/assistant/coordinate/convert`（WGS-84 转 GCJ-02）
- **备选方案（跨平台）**：
  - **Flutter**（`dio` + `shared_preferences` + `url_launcher`），若后续计划兼顾 iOS 可选。

### 2.3 模块分层结构
```text
app/src/main/java/com/example/amaptollsaver/
├── data/
│   ├── api/            # 高德 Web 服务 API 封装 + 3 QPS 串行节流器 + 10021 重试器
│   ├── model/          # 接口 DTO 与领域模型（RouteCandidate, CorridorGroup, VerifiedPlan）
│   └── prefs/          # API Key、时薪配置、历史记录持久化
├── domain/
│   ├── RouteComparator.kt      # 多策略枚举、收费自检、走廊归组、等效时薪计算
│   ├── ServiceAreaFinder.kt    # 轨迹中段采样 + 周边搜索服务区 + waypoints 回环验证
│   └── AmapLauncher.kt         # 高德 Intent 唤起、URI 构造、分段导航与剪贴板兜底
└── ui/
    ├── HomeScreen.kt           # 起终点输入、时薪滑块、进度条、结果卡片列表
    ├── SettingsDialog.kt       # Web 服务 Key 配置与连通性一键测试
    └── components/             # 方案卡片、高价桥隧警示标签、验收双数徽章
```

---

## 3. 核心业务流程设计

### 3.1 串行限频队列（解决 3 QPS 与 10021 报错）
高德个人 Key 全局并发上限为 **3 QPS**，单次比价总调用约 `10~15 次`：
- 所有请求统一通过单通道节流器发送，**两次请求最小间隔 `400 ms`**（约 2.5 QPS 安全水位）。
- 若响应中 `status == "0"` 且 `infocode == "10021"`（或路径数组为空且触发限频），自动延迟 **`1,500 ms`** 重试，最多重试 2 次。
- 全流程预计耗时 `6~8 秒`，UI 实时展示阶段进度（如：`定位起终点 → 枚举策略 3/4 → 搜索中段服务区 → 回环验证 2/2`）。

### 3.2 比价引擎流水线
1. **起终点解析**：
   - 调用 `/v3/geocode/geo`；若 `geocodes[0].level == "道路"`，自动补调 `/v3/place/text` 精确定位。
   - 若用户点击「当前位置」，先获取设备 GPS（WGS-84），再调 `/v3/assistant/coordinate/convert?coordsys=gps` 转为高德坐标（GCJ-02）。
2. **四档策略全量采集**：
   - 串行请求 `/v5/direction/driving`，`strategy` 依次为 `32`（高德推荐）、`1`（费用优先）、`35`、`36`，固定带 `cartype=0&show_fields=cost,cities,polyline`。
   - 展开每一档的全部 `route.paths[0..n]`，按路径指纹去重。
   - **字段注意**：总耗时取自 `path.cost.duration`，不是 `path.duration`。
3. **收费可信度校验 & 桥隧识别**：
   - 计算 `sum(steps[].cost.tolls)` 与 `path.cost.tolls` 的绝对差值，`< 2 元` 标记为可信。
   - 扫描每段 `step` 的单价，对费率 `> 0.6 元/km` 的长收费段打上「高价桥隧提醒」标签。
   - 对 `strategy=35 / 36` 返回的“0 元、几乎全程国道”方案单独归类为「纯国道参考基线」，不干扰高速候选排序。
4. **走廊分簇与时薪评估**：
   - 以 `strategy=32` 的 `paths[0]` 作为基准（即高德 App 默认首推方案）。
   - 提取 `steps[].cities` 生成走廊签名进行分簇，同走廊保留单位费率最优者。
   - 计算相对基准的 `deltaTolls`（省下的钱）与 `deltaMinutes`（多花的分钟数）：
     - 若 `deltaTolls > 0 && deltaMinutes <= 0`：标注为 **「又快又省（必选）」**。
     - 若 `deltaTolls > 0 && deltaMinutes > 0`：计算 `hourlyRate = deltaTolls / deltaMinutes * 60`，高于用户设置的时薪底线则进入「推荐省钱候选」。

### 3.3 自动挑服务区 + `waypoints` 回环验证（核心亮点）
对每个进入推荐列表的省钱方案：
1. **提取中段坐标**：从该方案的 `polyline` 中，按累计距离截取总里程 `40%`、`50%`、`60%` 附近的 1~2 个锚点坐标。
2. **搜索附近高速服务区**：调用 `/v3/place/around`（`keywords=服务区`，`radius=10000`），收集沿线候选服务区 POI（通常包含正反两个方向的独立 POI）。
3. **回环验证（自动淘汰反方向/非主线点）**：
   - 使用 **高德默认策略 `strategy=32`**，将候选服务区经纬度放入 `waypoints` 参数（**多点必须用 `;` 分隔，禁止用 `|` **），重新请求 `/v5/direction/driving`。
   - 拿返回的首推路径 `paths[0]` 与目标省钱方案比对：
     - `|distance_verify - distance_target| <= 5000`（米）
     - `|tolls_verify - tolls_target| <= 10`（元）
   - 校验通过即锁定该服务区为 **「已验证卡点」**；若方向选反，验证结果的里程和费用会明显暴涨，自动被淘汰。

### 3.4 结果卡片与高德拉起策略
每张方案卡片聚焦关键决策信息：
- **核心收益**：`省 ¥103 · 多 19 分钟 · 折合时薪 ¥325/h`
- **走廊概览**：途经城市链（如 `杭州 → 湖州 → 宣城 → 芜湖`）
- **已验证服务区**：`某某服务区（往西方向）`（带绿色「已验真」标记）
- **验收双数（高亮显示）**：`总里程 606.9 km | 总过路费 ¥239`
- **操作按钮**：
  1. **一键拉起高德**：通过 Android `ACTION_VIEW` Intent 调用高德客户端协议（`amapuri://route/plan/...`）传入起终点与途经服务区。
  2. **复制服务区名（兜底推荐）**：一键复制到剪贴板并可顺手打开高德，在路线页手动加途经点粘贴，30 秒完成，避免高德忽略 URI 途经点。
  3. **分段导航（终极兜底）**：提供两颗子按钮——`① 起点 → 服务区` 与 `② 服务区 → 终点`。

---

## 4. 安卓端专属避坑清单

1. **高德 URI 唤起兼容性**：手机端原生唤起优先用 `amapuri://route/plan/`（需先检测本机是否安装高德包名 `com.autonavi.minimap`，未安装时降级打开 `https://uri.amap.com/navigation?...`）。由于高德 App 对外部传入途经点的重算逻辑偶有不稳定，UI 必须显眼提示用户核对「验收双数」。
2. **Android 11+ 包可见性声明**：在 `AndroidManifest.xml` 中必须声明 `<queries><package android:name="com.autonavi.minimap" /></queries>`，否则系统会误判未安装高德地图。
3. **坐标系转换**：Android 原生 GPS 给出的是 WGS-84，高德接口使用 GCJ-02，务必先调转换接口，否则定位起点会偏移数百米。
4. **隐私与安全**：`local.properties` 与 `.gitignore` 中排除任何本地调试 Key；App 内提供「清空 Key」选项。

---

## 5. 分阶段迭代计划（MVP → 完善版）

### Phase 1：v0.1 最小可用版（核心跑通）
- [ ] 初始化 Android 项目骨架（Kotlin + Jetpack Compose + OkHttp + Coroutines）。
- [ ] 实现设置页：保存「Web 服务」Key + 一键连通性测试（调 `/v3/geocode/geo`）。
- [ ] 实现 3 QPS 串行节流器与 `infocode=10021` 自动重试机制。
- [ ] 实现四档策略比价引擎（枚举全部 `paths`、收费自检、走廊归组、等效时薪计算）。
- [ ] 实现中段服务区搜索与 `waypoints` 回环验证逻辑。
- [ ] 极简主界面：输入起终点、显示进度、渲染结果卡片与「复制服务区名」按钮。
- [ ] 实测 2~3 条典型长途高速（500 km+），核对与高德 App 实际路线误差。

### Phase 2：v0.2 顺手日常版（体验打磨）
- [ ] 接入高德 App Intent 一键唤起 + 「分段导航」双按钮。
- [ ] 增加 GPS「当前位置」作为起点（内置 WGS-84 → GCJ-02 转换）。
- [ ] 增加「自定义时薪底线」滑块与历史查询记录列表。
- [ ] 标注高价跨江/跨湖桥隧路段（费率 `> 0.6 元/km`）及纯国道参考基线。

### Phase 3：v0.3 进阶增强版（按需）
- [ ] 接入高德免费天气接口（5,000 次/月），在卡片中提示沿途主要城市的雨雪大雾预警。
- [ ] 支持电车/油车能耗粗估（结合总里程与电价/油价，算“过路费 + 能耗”总账）。
- [ ] 导出/分享整套行程比价卡片（含服务区卡点与验收双数），方便发给同车副驾操作。
