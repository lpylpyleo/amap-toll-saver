import 'dart:math' as math;

/// 高德坐标（GCJ-02）。
final class LngLat {
  const LngLat(this.lng, this.lat);

  /// 解析高德接口返回的 `lng,lat` 字符串。
  factory LngLat.parse(String text) {
    final parts = text.split(',');
    if (parts.length != 2) {
      throw FormatException('坐标格式应为 lng,lat', text);
    }
    return LngLat(double.parse(parts[0]), double.parse(parts[1]));
  }

  final double lng;
  final double lat;

  /// 高德接口要求经纬度小数点后不超过 6 位。
  String toAmap() => '${lng.toStringAsFixed(6)},${lat.toStringAsFixed(6)}';

  @override
  bool operator ==(Object other) =>
      other is LngLat && other.lng == lng && other.lat == lat;

  @override
  int get hashCode => Object.hash(lng, lat);

  @override
  String toString() => toAmap();
}

const _earthRadiusM = 6371000.0;

/// 两点间的球面距离，单位米。
double distanceM(LngLat a, LngLat b) {
  double rad(double deg) => deg * math.pi / 180;
  final dLat = rad(b.lat - a.lat);
  final dLng = rad(b.lng - a.lng);
  final h = math.pow(math.sin(dLat / 2), 2) +
      math.cos(rad(a.lat)) * math.cos(rad(b.lat)) * math.pow(math.sin(dLng / 2), 2);
  return 2 * _earthRadiusM * math.asin(math.sqrt(h));
}

/// 带累计里程的折线。
///
/// 一条 600 km 的路线有上万个点，[nearest] 要用空间网格索引，不能逐点扫描。
final class Polyline {
  Polyline(List<LngLat> points) : points = List.unmodifiable(points) {
    throw UnimplementedError();
  }

  final List<LngLat> points;

  /// 与 [points] 等长，第 i 项是从起点到 `points[i]` 的累计里程（米）。
  List<double> get cumulativeM => throw UnimplementedError();

  double get lengthM => throw UnimplementedError();

  /// 沿折线走 [alongM] 米处的点，超出范围时取端点。
  LngLat pointAt(double alongM) => throw UnimplementedError();

  /// 点到折线的最近距离（米），以及最近线段的起点下标。
  ({double distanceM, int index}) nearest(LngLat p) => throw UnimplementedError();

  /// 点在行进方向右侧时返回 true。中国靠右行驶，同向服务区在右侧。
  bool isOnRight(LngLat p) => throw UnimplementedError();
}
