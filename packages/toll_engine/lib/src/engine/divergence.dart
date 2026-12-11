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
}) =>
    throw UnimplementedError();

/// 在分歧段上取服务区搜索的采样点。
///
/// 段长不超过 [spacingM] 时只取中点。更长时等距取点，最多 [maxSamples] 个，不含两端。
List<LngLat> samplePoints(
  Polyline line,
  Segment segment, {
  double spacingM = 40000,
  int maxSamples = 3,
}) =>
    throw UnimplementedError();
