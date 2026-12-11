import '../geo.dart';

/// 候选路线上偏离基准路线的一段，用候选路线的累计里程表示。
final class Segment {
  const Segment(this.startM, this.endM);

  final double startM;
  final double endM;

  double get lengthM => endM - startM;

  @override
  bool operator ==(Object other) =>
      other is Segment && other.startM == startM && other.endM == endM;

  @override
  int get hashCode => Object.hash(startM, endM);

  @override
  String toString() => 'Segment(${startM.round()}..${endM.round()} m)';
}

/// 找出 [candidate] 上离 [baseline] 超过 [offRouteM] 的连续部分。
///
/// 短于 [minLengthM] 的部分忽略。结果按里程升序。
List<Segment> divergentSegments(
  Polyline candidate,
  Polyline baseline, {
  double offRouteM = 300,
  double minLengthM = 2000,
}) {
  final pts = candidate.points;
  if (pts.length < 2 || baseline.points.isEmpty) {
    return const [];
  }

  final cum = candidate.cumulativeM;
  final segments = <Segment>[];
  int? runStartIdx;

  void flush(int endIdx) {
    final startIdx = runStartIdx;
    if (startIdx == null) return;
    final startM = cum[startIdx];
    final endM = cum[endIdx];
    if (endM - startM >= minLengthM) {
      segments.add(Segment(startM, endM));
    }
    runStartIdx = null;
  }

  for (var i = 0; i < pts.length; i++) {
    final offRoute = baseline.nearest(pts[i]).distanceM > offRouteM;
    if (offRoute) {
      runStartIdx ??= i;
    } else if (runStartIdx != null) {
      flush(i - 1);
    }
  }
  flush(pts.length - 1);

  return segments;
}

/// 在分歧段上取服务区搜索的采样点。
///
/// 段长不超过 [spacingM] 时只取中点。更长时等距取点，最多 [maxSamples] 个，不含两端。
List<LngLat> samplePoints(
  Polyline line,
  Segment segment, {
  double spacingM = 40000,
  int maxSamples = 3,
}) {
  if (segment.lengthM <= 0 || maxSamples <= 0 || line.points.isEmpty) {
    return const [];
  }
  final count = segment.lengthM <= spacingM
      ? 1
      : (segment.lengthM / spacingM).ceil().clamp(1, maxSamples);

  return [
    for (var k = 1; k <= count; k++)
      line.pointAt(segment.startM + segment.lengthM * k / (count + 1)),
  ];
}
