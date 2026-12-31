import 'dart:math' as math;

import '../geo.dart';
import 'divergence.dart';

const _metersPerDegLat = 111194.92664455873;

/// 高德 `/v5/direction/driving` 单次最多支持的避让多边形数。
const maxAvoidPolygons = 32;

/// 低于该里程（50 km）不启用避让区域探测，避免避让框覆盖市区起终点。
const minProbeDistanceM = 50000.0;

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
