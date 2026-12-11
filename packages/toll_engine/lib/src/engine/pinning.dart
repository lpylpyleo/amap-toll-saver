import '../amap/amap_api.dart';
import '../geo.dart';
import '../route.dart';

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
/// [minBaselineDistanceM] 的服务区。行进方向右侧的排前面，同侧按离 [candidate] 的距离升序。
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
  final scored = <({ServiceArea area, bool onRight, double dist})>[];

  for (final area in areas) {
    if (!seenIds.add(area.id)) continue;
    final candDist = candidate.nearest(area.location).distanceM;
    if (candDist > maxOffsetM) continue;
    final baseDist = baseline.nearest(area.location).distanceM;
    if (baseDist <= minBaselineDistanceM) continue;
    scored.add((
      area: area,
      onRight: candidate.isOnRight(area.location),
      dist: candDist,
    ));
  }

  scored.sort((a, b) {
    if (a.onRight != b.onRight) {
      return a.onRight ? -1 : 1;
    }
    return a.dist.compareTo(b.dist);
  });

  return [for (final item in scored) item.area];
}

/// 验证路线和目标路线的里程差不超过 [distanceTolM]，过路费差不超过 [tollTolYuan]。
bool reproduces(
  RoutePath verify,
  RoutePath target, {
  int distanceTolM = 5000,
  double tollTolYuan = 10,
}) {
  return (verify.distanceM - target.distanceM).abs() <= distanceTolM &&
      (verify.tolls - target.tolls).abs() <= tollTolYuan;
}
