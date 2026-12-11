import 'geo.dart';

/// 流水线枚举的四档驾车策略。
enum DrivingStrategy {
  recommended(32, '高德推荐'),
  costFirst(1, '费用优先'),
  noHighway(35, '不走高速'),
  lessToll(36, '少收费');

  const DrivingStrategy(this.code, this.label);

  /// `/v5/direction/driving` 的 `strategy` 参数值。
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
  });

  /// 返回这条路线的策略。多档策略返回同一路线时，去重保留最先出现的。
  final DrivingStrategy strategy;
  final int distanceM;

  /// 取自 `path.cost.duration`，`path` 根级没有 `duration`。
  final int durationS;
  final double tolls;
  final int tollDistanceM;
  final List<RouteStep> steps;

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

  /// 去掉相邻重复后的途经城市链，用于展示走廊。
  List<String> get cityChain {
    final chain = <String>[];
    for (final step in steps) {
      for (final city in step.cities) {
        final trimmed = city.trim();
        if (trimmed.isEmpty) continue;
        if (chain.isEmpty || chain.last != trimmed) {
          chain.add(trimmed);
        }
      }
    }
    return chain;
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
