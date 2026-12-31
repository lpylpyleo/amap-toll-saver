import 'dart:math' as math;

import '../amap/amap_api.dart';
import '../geo.dart';
import '../route.dart';
import 'divergence.dart';

/// 一个省钱方案能不能用服务区途经点钉回高德 App。
sealed class Pinning {
  const Pinning();
}

/// 回环验证通过。[vias] 按行进顺序排列。
final class Pinned extends Pinning {
  const Pinned(this.vias, this.verifyPath);

  final List<ServiceArea> vias;

  /// 用 [vias] 作途经点、`strategy=32` 重新算出的路线。卡片上的验收双数取自这里。
  final RoutePath verifyPath;
}

/// 分歧段附近没有符合条件的高速服务区。
final class NoServiceArea extends Pinning {
  const NoServiceArea();
}

/// 有服务区，但每次回环验证都和目标路线对不上。
final class VerifyFailed extends Pinning {
  const VerifyFailed(this.attempts);

  final int attempts;
}

/// 筛选并排序可作途经点的服务区。
///
/// 按 id 去重。只保留离 [candidate] 不超过 [maxOffsetM]、离 [baseline] 超过
/// [minBaselineDistanceM] 的服务区。行进方向右侧的排前面；同侧按综合距离分
/// `candDist - min(baseDist, 10000) * 0.05 + (isParkingArea ? 350 : 0)` 升序
/// （优先完整服务区与贴近目标主线，同时在 10 km 上限内偏好远离基准路线）。
List<ServiceArea> rankServiceAreas(
  Iterable<ServiceArea> areas, {
  required Polyline candidate,
  required Polyline baseline,
  double maxOffsetM = 800,
  double minBaselineDistanceM = 1500,
}) {
  if (candidate.points.isEmpty || baseline.points.isEmpty) {
    return const [];
  }

  final seenIds = <String>{};
  final scored = <({ServiceArea area, bool onRight, double score, double dist})>[];

  for (final area in areas) {
    if (!seenIds.add(area.id)) continue;
    final candDist = candidate.nearest(area.location).distanceM;
    if (candDist > maxOffsetM) continue;
    final baseDist = baseline.nearest(area.location).distanceM;
    if (baseDist <= minBaselineDistanceM) continue;
    final parkingPenalty = area.isParkingArea ? 350.0 : 0.0;
    final score =
        candDist - math.min(baseDist, 10000.0) * 0.05 + parkingPenalty;
    scored.add((
      area: area,
      onRight: candidate.isOnRight(area.location),
      score: score,
      dist: candDist,
    ));
  }

  scored.sort((a, b) {
    if (a.onRight != b.onRight) {
      return a.onRight ? -1 : 1;
    }
    final byScore = a.score.compareTo(b.score);
    if (byScore != 0) return byScore;
    return a.dist.compareTo(b.dist);
  });

  return [for (final item in scored) item.area];
}

/// 验证路线是否忠实复现目标路线：
/// 1. 若目标不是非高速路线，验证路线也不能退化成非高速路线；
/// 2. 若提供了 [baseline] 且基准无限行，验证路线也不能包含无法规避的限行；
/// 3. 总里程差不超过 [distanceTolM]；
/// 4. 过路费差不超过容差（若提供了 [baseline] 且目标省过路费，容差收紧为
///    `min(tollTolYuan, max(1, 省下过路费 / 2))`，且验证过路费必须低于基准）；
/// 5. 轨迹双向偏离（阈值 [offRouteM]、最短 [minDivergenceLengthM]）累计均不超过 [distanceTolM]；
///    若提供了 [baseline]，验证路线还必须覆盖目标分歧段总长的至少 [minDivergentCoverage]。
bool reproduces(
  RoutePath verify,
  RoutePath target, {
  RoutePath? baseline,
  int distanceTolM = 5000,
  double tollTolYuan = 10,
  double offRouteM = 500,
  double minDivergenceLengthM = 2000,
  double minDivergentCoverage = 0.8,
}) {
  if (!target.isNonHighway && verify.isNonHighway) {
    return false;
  }
  if (baseline != null && !baseline.restricted && verify.restricted) {
    return false;
  }
  if ((verify.distanceM - target.distanceM).abs() > distanceTolM) {
    return false;
  }

  var effectiveTollTol = tollTolYuan;
  if (baseline != null) {
    final savedToll = baseline.tolls - target.tolls;
    if (savedToll > 0) {
      if (verify.tolls >= baseline.tolls) {
        return false;
      }
      effectiveTollTol = math.min(tollTolYuan, math.max(1.0, savedToll / 2));
    }
  }
  if ((verify.tolls - target.tolls).abs() > effectiveTollTol) {
    return false;
  }

  if (verify.polyline.points.length >= 2 &&
      target.polyline.points.length >= 2) {
    final verifyOffTarget = divergentSegments(
      verify.polyline,
      target.polyline,
      offRouteM: offRouteM,
      minLengthM: minDivergenceLengthM,
    );
    final verifyOffLen =
        verifyOffTarget.fold<double>(0, (sum, seg) => sum + seg.lengthM);
    if (verifyOffLen > distanceTolM) {
      return false;
    }

    final targetOffVerify = divergentSegments(
      target.polyline,
      verify.polyline,
      offRouteM: offRouteM,
      minLengthM: minDivergenceLengthM,
    );
    final targetOffLen =
        targetOffVerify.fold<double>(0, (sum, seg) => sum + seg.lengthM);
    if (targetOffLen > distanceTolM) {
      return false;
    }

    if (baseline != null && baseline.polyline.points.length >= 2) {
      final targetDiv = divergentSegments(target.polyline, baseline.polyline);
      if (targetDiv.isNotEmpty) {
        var totalDivM = 0.0;
        var matchedDivM = 0.0;
        for (final seg in targetDiv) {
          final sampleCount = (seg.lengthM / 1000).ceil().clamp(5, 200);
          final stepWeight = seg.lengthM / sampleCount;
          for (var k = 0; k < sampleCount; k++) {
            final along = seg.startM + seg.lengthM * (k + 0.5) / sampleCount;
            final p = target.polyline.pointAt(along);
            totalDivM += stepWeight;
            if (verify.polyline.nearest(p).distanceM <= offRouteM) {
              matchedDivM += stepWeight;
            }
          }
        }
        if (totalDivM > 0 && matchedDivM / totalDivM < minDivergentCoverage) {
          return false;
        }
      }
    }
  }

  return true;
}
