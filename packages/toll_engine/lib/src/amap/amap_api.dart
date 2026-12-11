import '../geo.dart';
import '../route.dart';
import 'amap_client.dart';

final class Place {
  const Place(this.name, this.location);

  final String name;
  final LngLat location;
}

final class ServiceArea {
  const ServiceArea({
    required this.id,
    required this.name,
    required this.location,
    required this.address,
  });

  /// 高德 POI id。同一服务区的两个方向是两个不同的 POI。
  final String id;
  final String name;
  final LngLat location;
  final String address;

  Place get asPlace => Place(name, location);
}

/// 地址既不能地理编码，也搜不到 POI。
final class PlaceNotFound implements Exception {
  const PlaceNotFound(this.query);

  final String query;

  @override
  String toString() => 'PlaceNotFound($query)';
}

/// 流水线用到的高德接口。原始 JSON 在这里解析成领域类型，不往外传。
final class AmapApi {
  AmapApi(this.client);

  final AmapClient client;

  /// `/v3/geocode/geo`。`level` 为「道路」或没有结果时，改用 `/v3/place/text` 的第一个 POI。
  Future<Place> locate(String address) => throw UnimplementedError();

  /// `/v5/direction/driving`，带 `cartype=0` 和 `show_fields=cost,cities,polyline`。
  ///
  /// 返回 `route.paths` 的全部路线。[waypoints] 用 `;` 分隔。
  Future<List<RoutePath>> driving(
    LngLat origin,
    LngLat destination,
    DrivingStrategy strategy, {
    List<LngLat> waypoints = const [],
  }) =>
      throw UnimplementedError();

  /// `/v3/place/around`，带 `types=180300`（高速服务区），按距离排序。
  Future<List<ServiceArea>> serviceAreasAround(
    LngLat center, {
    int radiusM = 5000,
  }) =>
      throw UnimplementedError();
}
