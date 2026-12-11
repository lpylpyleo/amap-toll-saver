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
  Future<Place> locate(String address) async {
    final trimmed = address.trim();
    if (trimmed.isEmpty) {
      throw PlaceNotFound(address);
    }

    final geoJson = await client.get('/v3/geocode/geo', {'address': trimmed});
    final geocodes = _asList(geoJson['geocodes']);
    if (geocodes.isNotEmpty) {
      final first = _asMap(geocodes.first);
      final level = _asString(first['level']);
      final locText = _asString(first['location']);
      if (level != '道路' && locText.isNotEmpty) {
        return Place(trimmed, LngLat.parse(locText));
      }
    }

    final poiJson = await client.get('/v3/place/text', {
      'keywords': trimmed,
      'offset': '1',
      'page': '1',
    });
    final pois = _asList(poiJson['pois']);
    if (pois.isNotEmpty) {
      final first = _asMap(pois.first);
      final locText = _asString(first['location']);
      if (locText.isNotEmpty) {
        final poiName = _asString(first['name']);
        return Place(poiName.isEmpty ? trimmed : poiName, LngLat.parse(locText));
      }
    }

    throw PlaceNotFound(address);
  }

  /// `/v5/direction/driving`，带 `cartype=0` 和 `show_fields=cost,cities,polyline`。
  ///
  /// 返回 `route.paths` 的全部路线。[waypoints] 用 `;` 分隔。
  Future<List<RoutePath>> driving(
    LngLat origin,
    LngLat destination,
    DrivingStrategy strategy, {
    List<LngLat> waypoints = const [],
  }) async {
    final query = <String, String>{
      'origin': origin.toAmap(),
      'destination': destination.toAmap(),
      'strategy': '${strategy.code}',
      'cartype': '0',
      'show_fields': 'cost,cities,polyline',
    };
    if (waypoints.isNotEmpty) {
      query['waypoints'] = waypoints.map((p) => p.toAmap()).join(';');
    }

    final json = await client.get('/v5/direction/driving', query);
    final route = _asMap(json['route']);
    final paths = _asList(route['paths']);

    return [
      for (final rawPath in paths) _parsePath(_asMap(rawPath), strategy),
    ];
  }

  /// `/v3/place/around`，带 `types=180300|180301|180302`（高速服务区、加油站服务区、停车区），按距离排序。
  Future<List<ServiceArea>> serviceAreasAround(
    LngLat center, {
    int radiusM = 50000,
  }) async {
    final json = await client.get('/v3/place/around', {
      'location': center.toAmap(),
      'types': '180300|180301|180302',
      'radius': '$radiusM',
      'sortrule': 'distance',
      'offset': '25',
      'page': '1',
    });

    final pois = _asList(json['pois']);
    final result = <ServiceArea>[];
    for (final raw in pois) {
      final map = _asMap(raw);
      final locText = _asString(map['location']);
      if (locText.isEmpty) continue;
      final id = _asString(map['id']);
      final name = _asString(map['name']);
      if (id.isEmpty || name.isEmpty) continue;
      result.add(ServiceArea(
        id: id,
        name: name,
        location: LngLat.parse(locText),
        address: _asString(map['address']),
      ));
    }
    return result;
  }

  static RoutePath _parsePath(
    Map<String, dynamic> raw,
    DrivingStrategy strategy,
  ) {
    final cost = _asMap(raw['cost']);
    final rawSteps = _asList(raw['steps']);
    final steps = [for (final s in rawSteps) _parseStep(_asMap(s))];

    return RoutePath(
      strategy: strategy,
      distanceM: _asInt(raw['distance']),
      durationS: _asInt(cost['duration']),
      tolls: _asDouble(cost['tolls']),
      tollDistanceM: _asInt(cost['toll_distance']),
      steps: steps,
    );
  }

  static RouteStep _parseStep(Map<String, dynamic> raw) {
    final cost = _asMap(raw['cost']);
    final rawCities = _asList(raw['cities']);
    final cities = <String>[];
    for (final item in rawCities) {
      final cityMap = _asMap(item);
      var name = _asString(cityMap['city']);
      if (name.isEmpty) {
        name = _asString(cityMap['name']);
      }
      if (name.isNotEmpty) {
        cities.add(name);
      }
    }

    final polylineText = _asString(raw['polyline']);
    final points = <LngLat>[];
    if (polylineText.isNotEmpty) {
      for (final token in polylineText.split(';')) {
        final trimmed = token.trim();
        if (trimmed.isEmpty) continue;
        points.add(LngLat.parse(trimmed));
      }
    }

    var stepDistance = _asInt(raw['step_distance']);
    if (stepDistance == 0) {
      stepDistance = _asInt(raw['distance']);
    }

    return RouteStep(
      roadName: _asString(raw['road_name']),
      distanceM: stepDistance,
      tolls: _asDouble(cost['tolls']),
      cities: cities,
      points: points,
    );
  }
}

/// 高德接口常把空字符串返回成 `[]`，这里统一安全转换。
String _asString(Object? value) {
  if (value is String) return value.trim();
  if (value is num) return value.toString();
  return '';
}

int _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.round();
  if (value is String) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return 0;
    return int.tryParse(trimmed) ?? double.tryParse(trimmed)?.round() ?? 0;
  }
  return 0;
}

double _asDouble(Object? value) {
  if (value is num) return value.toDouble();
  if (value is String) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return 0.0;
    return double.tryParse(trimmed) ?? 0.0;
  }
  return 0.0;
}

List<Object?> _asList(Object? value) {
  if (value is List<Object?>) return value;
  return const [];
}

Map<String, dynamic> _asMap(Object? value) {
  if (value is Map<String, dynamic>) return value;
  return const {};
}
