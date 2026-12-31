import 'dart:math' as math;

import '../amap/amap_api.dart';
import '../geo.dart';
import '../route.dart';
import 'divergence.dart';

const _metersPerDegLat = 111194.92664455873;

/// 高德 `/v5/direction/driving` 单次最多支持的避让多边形数。
const maxAvoidPolygons = 32;

/// 低于该里程（50 km）不启用避让区域探测，避免避让框覆盖市区起终点。
const minProbeDistanceM = 50000.0;

const _expresswayIncludeKeywords = [
  '高架',
  '快速路',
  '快速干线',
  '快速通道',
  '内环',
  '中环',
  '外环',
  '绕城',
];

const _expresswayExcludeKeywords = [
  '高速',
  '辅路',
  '匝道',
  '收费站',
  '服务区',
  '立交',
  '桥下',
  '地面',
  '掉头',
];

/// 从无高速/少收费路线中提取出的免费城区高架/城市快速路锚点。
final class ExpresswayAnchor {
  const ExpresswayAnchor({
    required this.roadName,
    required this.location,
    required this.corridorLengthM,
  });

  final String roadName;
  final LngLat location;
  final int corridorLengthM;

  ServiceArea toVia() => ServiceArea(
        id: 'EXP:${location.toAmap()}',
        name: '$roadName(主线)',
        location: location,
        address: roadName,
        isExpresswayAnchor: true,
      );
}

/// 判断路段名是否属于免费城区高架 / 城市快速路主线（排除收费高速、辅路、短匝道）。
///
/// 高德经常把「从入口上高架并连跑 10 km」的长路段命名为 `xxx高架入口`，
/// 因此长度 `>= 2 km` 的含「入口/出口」路段在取 50% 中点时仍视为有效主线。
bool isUrbanExpresswayMainline(String roadName, {int stepDistanceM = 0}) {
  final trimmed = roadName.trim();
  if (trimmed.isEmpty) return false;
  for (final bad in _expresswayExcludeKeywords) {
    if (trimmed.contains(bad)) return false;
  }
  if ((trimmed.contains('入口') || trimmed.contains('出口')) &&
      stepDistanceM < 2000) {
    return false;
  }
  for (final good in _expresswayIncludeKeywords) {
    if (trimmed.contains(good)) return true;
  }
  return false;
}

String _normalizeExpresswayName(String roadName) {
  var name = roadName.trim();
  if (name.endsWith('入口') || name.endsWith('出口')) {
    name = name.substring(0, name.length - 2).trim();
  }
  return name.isEmpty ? roadName.trim() : name;
}

/// 从 [routes]（通常为 `strategy=35 / 36`）中提取最长的免费城区高架 / 城市快速路走廊中点，
/// 用于后续通过 `strategy=32 + waypoints` 探测「城区高架 + 城际高速」混跑方案。
List<ExpresswayAnchor> extractExpresswayAnchors(
  Iterable<RoutePath> routes, {
  Polyline? baseline,
  LngLat? origin,
  LngLat? destination,
  double minCorridorLengthM = 4000,
  double minBaselineDistanceM = 1500,
  double endpointClearanceM = 3000,
  double minSpacingM = 20000,
  int maxAnchors = 2,
}) {
  if (maxAnchors <= 0) return const [];

  final candidates = <ExpresswayAnchor>[];

  for (final route in routes) {
    final steps = route.steps;
    var currentSteps = <RouteStep>[];
    var currentLengthM = 0;

    void flushCorridor() {
      if (currentLengthM >= minCorridorLengthM && currentSteps.isNotEmpty) {
        final anchor = _anchorFromSteps(
          currentSteps,
          corridorLengthM: currentLengthM,
          baseline: baseline,
          origin: origin,
          destination: destination,
          minBaselineDistanceM: minBaselineDistanceM,
          endpointClearanceM: endpointClearanceM,
        );
        if (anchor != null) {
          candidates.add(anchor);
        }
      }
      currentSteps = <RouteStep>[];
      currentLengthM = 0;
    }

    for (final step in steps) {
      final isFreeExpress = step.tolls == 0 &&
          step.distanceM > 0 &&
          step.points.isNotEmpty &&
          isUrbanExpresswayMainline(
            step.roadName,
            stepDistanceM: step.distanceM,
          );
      if (isFreeExpress) {
        currentSteps.add(step);
        currentLengthM += step.distanceM;
      } else if (currentSteps.isNotEmpty &&
          step.tolls == 0 &&
          step.distanceM <= 400) {
        // 允许跨立交/短连接段（<= 400 m）保持同一快速路走廊连续。
        continue;
      } else {
        flushCorridor();
      }
    }
    flushCorridor();
  }

  final selected = <ExpresswayAnchor>[];
  if (candidates.isEmpty) return selected;

  // 优先选第 1 个出发侧合格高架走廊（尽早借免费高架、避免先上收费高速再折下再上），
  // 剩余名额再按走廊长度降序挑出相距 >= minSpacingM 的其他城市高架。
  selected.add(candidates.first);

  final byLength = [...candidates]
    ..sort((a, b) => b.corridorLengthM.compareTo(a.corridorLengthM));
  for (final cand in byLength) {
    if (selected.length >= maxAnchors) break;
    final tooClose = selected.any(
      (s) => distanceM(s.location, cand.location) < minSpacingM,
    );
    if (tooClose) continue;
    selected.add(cand);
  }
  return selected;
}

/// 从 [target] 落在指定分歧段 [segment] 内的免费城区高架 / 快速路主线中提取锚点，
/// 在该分歧段没有高速服务区时用于回环验真与钉点。
List<ServiceArea> extractExpresswayViasForSegment(
  RoutePath target,
  Segment segment, {
  required Polyline baseline,
  double minStepLengthM = 1500,
  double minBaselineDistanceM = 1500,
  double minSpacingM = 8000,
}) {
  if (target.polyline.points.length < 2 || baseline.points.length < 2) {
    return const [];
  }

  final scored = <({RouteStep step, LngLat mid, String cleanName})>[];
  for (final step in target.steps) {
    if (step.tolls > 0 || step.distanceM < minStepLengthM) continue;
    if (step.points.isEmpty) continue;
    if (!isUrbanExpresswayMainline(
      step.roadName,
      stepDistanceM: step.distanceM,
    )) {
      continue;
    }

    final mid = _stepMidpoint(step);
    final nearest = target.polyline.nearest(mid);
    final alongM = target.polyline.cumulativeM[nearest.index];
    if (alongM < segment.startM || alongM > segment.endM) continue;
    if (baseline.nearest(mid).distanceM <= minBaselineDistanceM) continue;

    scored.add((
      step: step,
      mid: mid,
      cleanName: _normalizeExpresswayName(step.roadName),
    ));
  }

  scored.sort((a, b) => b.step.distanceM.compareTo(a.step.distanceM));

  final result = <ServiceArea>[];
  for (final item in scored) {
    final tooClose = result.any(
      (existing) => distanceM(existing.location, item.mid) < minSpacingM,
    );
    if (tooClose) continue;
    result.add(ExpresswayAnchor(
      roadName: item.cleanName,
      location: item.mid,
      corridorLengthM: item.step.distanceM,
    ).toVia());
  }
  return result;
}

ExpresswayAnchor? _anchorFromSteps(
  List<RouteStep> steps, {
  required int corridorLengthM,
  required Polyline? baseline,
  required LngLat? origin,
  required LngLat? destination,
  required double minBaselineDistanceM,
  required double endpointClearanceM,
}) {
  final ordered = [...steps]..sort((a, b) {
      final aHasRamp =
          a.roadName.contains('入口') || a.roadName.contains('出口');
      final bHasRamp =
          b.roadName.contains('入口') || b.roadName.contains('出口');
      if (aHasRamp != bHasRamp && a.distanceM >= 2000 && b.distanceM >= 2000) {
        return aHasRamp ? 1 : -1;
      }
      return b.distanceM.compareTo(a.distanceM);
    });

  for (final step in ordered) {
    final mid = _stepMidpoint(step);
    if (_nearEndpoints(mid, origin, destination, endpointClearanceM)) {
      continue;
    }
    if (baseline != null &&
        baseline.points.length >= 2 &&
        baseline.nearest(mid).distanceM <= minBaselineDistanceM) {
      continue;
    }
    return ExpresswayAnchor(
      roadName: _normalizeExpresswayName(step.roadName),
      location: mid,
      corridorLengthM: corridorLengthM,
    );
  }
  return null;
}

LngLat _stepMidpoint(RouteStep step) {
  if (step.points.length == 1) return step.points.first;
  final poly = Polyline(step.points);
  return poly.pointAt(poly.lengthM * 0.5);
}

/// 沿 [line] 构造一组横跨主线的矩形避让区域，用于通过 `avoidpolygons` 逼出平行高速走廊。
///
/// - 仅对里程不小于 [minProbeDistanceM] 的路线生效；
/// - 避让框半边长默认按总里程的 0.8% 夹在 `1500..3000 m`（即 3×3 km ~ 6×6 km，面积远小于高德 81 km² 上限）；
/// - 自动跳过离 [origin] 或 [destination] 不足 [endpointClearanceM]（默认 6 km）的区域，避免封死起终点进出通道。
List<List<LngLat>> buildCorridorBarrier(
  Polyline line, {
  List<double> fractions = const [0.25, 0.45, 0.65],
  double? halfSizeM,
  LngLat? origin,
  LngLat? destination,
  double endpointClearanceM = 6000,
}) {
  if (line.points.length < 2 || line.lengthM < minProbeDistanceM) {
    return const [];
  }

  final half =
      (halfSizeM ?? (line.lengthM * 0.008)).clamp(1500.0, 3000.0).toDouble();
  final polygons = <List<LngLat>>[];
  final centers = <LngLat>[];

  for (final frac in fractions) {
    if (frac <= 0 || frac >= 1) continue;
    final along = line.lengthM * frac;
    final center = line.pointAt(along);
    if (_nearEndpoints(center, origin, destination, endpointClearanceM)) {
      continue;
    }
    if (centers.any((c) => distanceM(c, center) < half)) {
      continue;
    }
    final bearing = _bearingAt(line, along);
    polygons.add(_orientedSquare(center, half, bearing));
    centers.add(center);
    if (polygons.length >= maxAvoidPolygons) break;
  }

  return polygons;
}

/// 联合封锁 [baseline] 与最多 [maxAlternatives] 条已发现备选高速的分歧核心段，
/// 用一次 `avoidpolygons` 请求逼出被前排路线遮挡的更深层平行走廊。
List<List<LngLat>> buildCombinedBarrier({
  required Polyline baseline,
  required List<Polyline> alternatives,
  LngLat? origin,
  LngLat? destination,
  int maxAlternatives = 2,
  double endpointClearanceM = 6000,
}) {
  if (baseline.points.length < 2 || baseline.lengthM < minProbeDistanceM) {
    return const [];
  }

  final half = (baseline.lengthM * 0.008).clamp(1500.0, 3000.0).toDouble();
  final polygons = <List<LngLat>>[];
  final centers = <LngLat>[];

  void tryAdd(Polyline line, double alongM) {
    if (polygons.length >= maxAvoidPolygons) return;
    final center = line.pointAt(alongM);
    if (_nearEndpoints(center, origin, destination, endpointClearanceM)) {
      return;
    }
    if (centers.any((c) => distanceM(c, center) < half)) {
      return;
    }
    final bearing = _bearingAt(line, alongM);
    polygons.add(_orientedSquare(center, half, bearing));
    centers.add(center);
  }

  for (final frac in const [0.25, 0.45, 0.65]) {
    tryAdd(baseline, baseline.lengthM * frac);
  }

  var addedAlts = 0;
  for (final alt in alternatives) {
    if (addedAlts >= maxAlternatives || polygons.length >= maxAvoidPolygons) {
      break;
    }
    final divs = divergentSegments(alt, baseline);
    if (divs.isEmpty) continue;

    final longest = divs.reduce((a, b) => a.lengthM >= b.lengthM ? a : b);
    if (longest.lengthM < 4000) continue;

    final before = polygons.length;
    if (longest.lengthM >= 15000) {
      tryAdd(alt, longest.startM + longest.lengthM * 0.35);
      tryAdd(alt, longest.startM + longest.lengthM * 0.65);
    } else {
      tryAdd(alt, longest.startM + longest.lengthM * 0.5);
    }
    if (polygons.length > before) {
      addedAlts++;
    }
  }

  return polygons;
}

bool _nearEndpoints(
  LngLat p,
  LngLat? origin,
  LngLat? destination,
  double clearanceM,
) {
  if (origin != null && distanceM(p, origin) < clearanceM) return true;
  if (destination != null && distanceM(p, destination) < clearanceM) {
    return true;
  }
  return false;
}

double _bearingAt(Polyline line, double alongM) {
  final step = math.min(1000.0, line.lengthM * 0.02);
  final a = line.pointAt(math.max(0.0, alongM - step));
  final b = line.pointAt(math.min(line.lengthM, alongM + step));
  final cosLat = math.cos(a.lat * math.pi / 180).abs();
  final dx = (b.lng - a.lng) * _metersPerDegLat * math.max(cosLat, 1e-6);
  final dy = (b.lat - a.lat) * _metersPerDegLat;
  if (dx == 0 && dy == 0) return 0.0;
  return math.atan2(dy, dx);
}

List<LngLat> _orientedSquare(LngLat center, double halfM, double bearingRad) {
  final cosLat = math.cos(center.lat * math.pi / 180).abs();
  final metersPerDegLng = _metersPerDegLat * math.max(cosLat, 1e-6);
  final ca = math.cos(bearingRad);
  final sa = math.sin(bearingRad);

  const offsets = [
    (-1.0, -1.0),
    (1.0, -1.0),
    (1.0, 1.0),
    (-1.0, 1.0),
  ];

  return [
    for (final (su, sv) in offsets)
      LngLat(
        center.lng + (su * halfM * ca - sv * halfM * sa) / metersPerDegLng,
        center.lat + (su * halfM * sa + sv * halfM * ca) / _metersPerDegLat,
      ),
  ];
}
