import 'amap/amap_api.dart';
import 'geo.dart';

/// 流水线枚举的四档 v5 多备选驾车策略。
///
/// 实测跨 10 条国内典型长途线路：`37`（大路优先）与 `32` 完全重合、`38`（速度最快）与 `34` 完全重合、
/// `33/39/41/44/45` 亦未产出新高速走廊；因此精简为 `32 / 34 / 36 / 35`，把省下的 2 次请求额度
/// 交给 `avoidpolygons` 主动封锁探测平行高速。
enum DrivingStrategy {
  recommended(32, '高德推荐'),
  highwayFirst(34, '高速优先'),
  lessToll(36, '少收费'),
  noHighway(35, '不走高速');

  const DrivingStrategy(this.code, this.label);

  /// `/v5/direction/driving` 的 `strategy` 参数值。
  final int code;
  final String label;
}

/// `/v5/direction/driving` 的车辆类型 `cartype` 参数。
enum CarType {
  fuel(0, '燃油车'),
  electric(1, '纯电车'),
  plugInHybrid(2, '插电混动');

  const CarType(this.code, this.label);

  /// 高德 `cartype` 枚举值：0 普通燃油、1 纯电动、2 插电式混动。
  final int code;
  final String label;
}

final class RouteStep {
  const RouteStep({
    required this.roadName,
    required this.distanceM,
    required this.tolls,
    required this.cities,
    required this.points,
  });

  /// 无名道路为空字符串。
  final String roadName;
  final int distanceM;

  /// 本段过路费（元），无收费时为 0。
  final double tolls;

  /// 本段途经城市名，按出现顺序。
  final List<String> cities;
  final List<LngLat> points;
}

final class RoutePath {
  RoutePath({
    required this.strategy,
    required this.distanceM,
    required this.durationS,
    required this.tolls,
    required this.tollDistanceM,
    required this.steps,
    this.restricted = false,
    this.fromAvoidProbe = false,
    this.fromExpresswayProbe = false,
    this.probeVia,
  });

  /// 返回这条路线的策略。多档策略返回同一路线时，去重保留最先出现的。
  final DrivingStrategy strategy;
  final int distanceM;

  /// 取自 `path.cost.duration`，`path` 根级没有 `duration`。
  final int durationS;
  final double tolls;
  final int tollDistanceM;
  final List<RouteStep> steps;

  /// 高德 `restriction == 1`，表示该路线存在无法规避的限行路段。
  final bool restricted;

  /// 是否由 `avoidpolygons` 避让探测主动发现。
  final bool fromAvoidProbe;

  /// 是否由「城区高架/城市快速路 + 高速混跑」探测主动发现。
  final bool fromExpresswayProbe;

  /// 若由城区高架混跑探测发现，记录当时命中的高架主线锚点，供回环验证优先复用。
  final ServiceArea? probeVia;

  /// 供界面和命令行展示的路线来源名称。
  String get sourceLabel {
    if (fromExpresswayProbe) return '高架混跑';
    if (fromAvoidProbe) return '避让探测';
    return strategy.label;
  }

  /// 拼接全部 step 的折线，去掉相邻重复点。
  late final Polyline polyline = _buildPolyline();

  Polyline _buildPolyline() {
    final pts = <LngLat>[];
    for (final step in steps) {
      for (final p in step.points) {
        if (pts.isEmpty || pts.last != p) {
          pts.add(p);
        }
      }
    }
    return Polyline(pts);
  }

  double get durationMin => durationS / 60;

  /// 过路费为 0，或者收费路段不足总里程的 10%（如跨江桥收费的纯国道方案）。
  bool get isNonHighway =>
      tolls == 0 || (distanceM > 0 && tollDistanceM < distanceM * 0.1);

  /// 逐段过路费之和与总过路费相差小于 2 元。
  bool get tollsConsistent {
    final sum = steps.fold<double>(0.0, (acc, s) => acc + s.tolls);
    return (sum - tolls).abs() < 2.0;
  }

  /// 途经城市链，用于展示走廊。
  ///
  /// 除了合并相邻重复外，还会折叠跨省/跨市锯齿边界导致的往返重复（例如
  /// `无锡市 → 常州市 → 无锡市 → 常州市`），同时保持起点城市在首、终点城市在尾。
  List<String> get cityChain {
    final raw = <String>[];
    for (final step in steps) {
      for (final city in step.cities) {
        final trimmed = city.trim();
        if (trimmed.isEmpty) continue;
        if (raw.isEmpty || raw.last != trimmed) {
          raw.add(trimmed);
        }
      }
    }
    if (raw.length <= 2) return raw;

    final first = raw.first;
    final last = raw.last;
    final result = <String>[first];
    final seen = <String>{first};
    if (last != first) {
      seen.add(last);
    }
    for (var i = 1; i < raw.length - 1; i++) {
      final city = raw[i];
      if (seen.add(city)) {
        result.add(city);
      }
    }
    if (last != first) {
      result.add(last);
    }
    return result;
  }

  /// 去重指纹：道路名序列（去掉相邻重复和空名）、里程公里数取整、过路费元数取整。
  String get fingerprint {
    final roads = <String>[];
    for (final step in steps) {
      final name = step.roadName.trim();
      if (name.isEmpty) continue;
      if (roads.isEmpty || roads.last != name) {
        roads.add(name);
      }
    }
    return '${roads.join('>')}|${(distanceM / 1000).round()}|${tolls.round()}';
  }
}
