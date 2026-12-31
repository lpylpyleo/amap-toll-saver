import '../geo.dart';
import '../route.dart';
import 'amap_client.dart';
import 'amap_error.dart';

final class Place {
  const Place(this.name, this.location, {this.poiId});

  final String name;
  final LngLat location;

  /// POI 定位或输入提示获取的高德 POI ID，可透传给 `origin_id` / `destination_id`。
  final String? poiId;
}

/// `/v3/assistant/inputtips` 返回的一条可选地点（已过滤无坐标项）。
final class PlaceTip {
  const PlaceTip({
    required this.id,
    required this.name,
    required this.location,
    this.district = '',
    this.address = '',
    this.adcode = '',
    this.typecode = '',
  });

  final String id;
  final String name;
  final LngLat location;
  final String district;
  final String address;
  final String adcode;
  final String typecode;

  /// 展示副标题（行政区 · 详细地址），自动跳过空字段和重复前缀。
  String get subtitle {
    if (district.isEmpty) return address;
    if (address.isEmpty) return district;
    if (address.startsWith(district)) return address;
    return '$district · $address';
  }

  Place get asPlace => Place(
        name,
        location,
        poiId: id.isEmpty ? null : id,
      );
}

/// `/v3/geocode/regeo` 解析出的当前位置地址。
final class ResolvedAddress {
  const ResolvedAddress({
    required this.place,
    required this.formattedAddress,
    this.city = '',
    this.cityCode = '',
    this.district = '',
    this.adcode = '',
  });

  /// 可直接作为算路起终点的地点（保留真实高德坐标，名称为精简地标或街道地址）。
  final Place place;
  final String formattedAddress;
  final String city;
  final String cityCode;
  final String district;
  final String adcode;

  /// 展示用副标题。
  String get subtitle {
    if (formattedAddress.isNotEmpty && formattedAddress != place.name) {
      return formattedAddress;
    }
    return [city, district].where((s) => s.isNotEmpty).join(' · ');
  }
}

final class ServiceArea {
  const ServiceArea({
    required this.id,
    required this.name,
    required this.location,
    required this.address,
    this.typecode = '',
    this.isExpresswayAnchor = false,
  });

  /// 高德 POI id（城区高架主线锚点为内部去重标识，不作为高德 POI id 透传）。
  final String id;
  final String name;
  final LngLat location;
  final String address;

  /// 高德 POI 分类码（如 `180300` 高速服务区、`180301` 加油站服务区、`180302` 停车区）。
  final String typecode;

  /// 是否为城区高架/城市快速路主线锚点（而非高速服务区 POI）。
  final bool isExpresswayAnchor;

  /// 是否属于小型高速停车区。部分停车区匝道或出口容易诱发绕行，排序优先级低于完整服务区。
  bool get isParkingArea =>
      !isExpresswayAnchor &&
      (typecode.split('|').any((c) => c.trim() == '180302') ||
          name.contains('停车区'));

  Place get asPlace => Place(
        name,
        location,
        poiId: isExpresswayAnchor || id.isEmpty ? null : id,
      );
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

  static const _allowedServiceAreaTypecodes = {'180300', '180301', '180302'};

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
      final loc = LngLat.tryParse(_asString(first['location']));
      if (level != '道路' && loc != null) {
        return Place(trimmed, loc);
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
      final loc = LngLat.tryParse(_asString(first['location']));
      if (loc != null) {
        final poiName = _asString(first['name']);
        final poiId = _asString(first['id']);
        return Place(
          poiName.isEmpty ? trimmed : poiName,
          loc,
          poiId: poiId.isEmpty ? null : poiId,
        );
      }
    }

    throw PlaceNotFound(address);
  }

  /// `/v3/assistant/inputtips` 地址补全，固定 `datatype=poi` 并过滤无坐标条目。
  ///
  /// 传入 [city] / [location] 时只做同城和附近优先排序（不设 `citylimit=true`），
  /// 避免长途自驾输入异地目的地被拦截。
  Future<List<PlaceTip>> inputTips(
    String keywords, {
    String? city,
    LngLat? location,
  }) async {
    final trimmed = keywords.trim();
    if (trimmed.isEmpty) return const [];

    final query = <String, String>{
      'keywords': trimmed,
      'datatype': 'poi',
    };
    final trimmedCity = city?.trim();
    if (trimmedCity != null && trimmedCity.isNotEmpty) {
      query['city'] = trimmedCity;
    }
    if (location != null) {
      query['location'] = location.toAmap();
    }

    final json = await client.get('/v3/assistant/inputtips', query);
    final rawTips = _asList(json['tips']);
    final result = <PlaceTip>[];
    final seen = <String>{};

    for (final raw in rawTips) {
      final map = _asMap(raw);
      final name = _asString(map['name']);
      final loc = LngLat.tryParse(_asString(map['location']));
      if (name.isEmpty || loc == null) continue;

      final id = _asString(map['id']);
      final dedupKey = id.isNotEmpty ? id : '$name@${loc.toAmap()}';
      if (!seen.add(dedupKey)) continue;

      result.add(PlaceTip(
        id: id,
        name: name,
        location: loc,
        district: _asString(map['district']),
        address: _asString(map['address']),
        adcode: _asString(map['adcode']),
        typecode: _asString(map['typecode']),
      ));
    }
    return result;
  }

  /// `/v3/assistant/coordinate/convert` 将设备 GPS（WGS-84）坐标转为高德坐标（GCJ-02）。
  Future<LngLat> convertGpsToGcj02(LngLat wgs84) async {
    final json = await client.get('/v3/assistant/coordinate/convert', {
      'locations': wgs84.toAmap(),
      'coordsys': 'gps',
    });
    final rawLocations = _asString(json['locations']);
    final first = rawLocations.split(';').first.trim();
    final parsed = LngLat.tryParse(first);
    if (parsed == null) {
      throw const NetworkFailure('高德坐标转换未返回有效坐标');
    }
    return parsed;
  }

  /// `/v3/geocode/regeo` 逆地理编码，将高德坐标解析为可读地标/街道地址及所在城市。
  Future<ResolvedAddress> reverseGeocode(
    LngLat gcj02, {
    int radiusM = 300,
  }) async {
    final json = await client.get('/v3/geocode/regeo', {
      'location': gcj02.toAmap(),
      'extensions': 'all',
      'radius': '$radiusM',
    });
    final regeocode = _asMap(json['regeocode']);
    final formatted = _asString(regeocode['formatted_address']);
    final ac = _asMap(regeocode['addressComponent']);

    final province = _asString(ac['province']);
    final rawCity = _asString(ac['city']);
    // 四个直辖市在 regeo 中 city 常返回空数组 []，此时回退 province。
    final city = rawCity.isNotEmpty ? rawCity : province;
    final cityCode = _asString(ac['citycode']);
    final district = _asString(ac['district']);
    final township = _asString(ac['township']);
    final adcode = _asString(ac['adcode']);

    final displayName = _pickConciseLocationName(
      regeocode: regeocode,
      addressComponent: ac,
      district: district,
      township: township,
      formattedAddress: formatted,
    );

    return ResolvedAddress(
      place: Place(displayName, gcj02),
      formattedAddress: formatted,
      city: city,
      cityCode: cityCode,
      district: district,
      adcode: adcode,
    );
  }

  /// 将设备原始 GPS（WGS-84）坐标转换为高德坐标并解析可读地址。
  Future<ResolvedAddress> locateFromGps(LngLat wgs84) async {
    final gcj02 = await convertGpsToGcj02(wgs84);
    return reverseGeocode(gcj02);
  }

  static String _pickConciseLocationName({
    required Map<String, dynamic> regeocode,
    required Map<String, dynamic> addressComponent,
    required String district,
    required String township,
    required String formattedAddress,
  }) {
    // 1. 若位于有名 AOI（车站、小区、商圈、景区）内，直接使用 AOI 名称。
    String? bestAoiName;
    var bestAoiDist = double.infinity;
    for (final raw in _asList(regeocode['aois'])) {
      final aoi = _asMap(raw);
      final name = _asString(aoi['name']);
      if (name.isEmpty) continue;
      final dist = double.tryParse(_asString(aoi['distance']));
      if (dist != null && dist <= 50 && dist < bestAoiDist) {
        bestAoiDist = dist;
        bestAoiName = name;
      }
    }
    if (bestAoiName != null) return bestAoiName;

    // 2. 否则取 150 m 内最近 POI，超过 40 m 时加「附近」避免误导。
    String? bestPoiName;
    var bestPoiDist = double.infinity;
    for (final raw in _asList(regeocode['pois'])) {
      final poi = _asMap(raw);
      final name = _asString(poi['name']);
      if (name.isEmpty) continue;
      final distText = _asString(poi['distance']);
      final dist = double.tryParse(distText);
      if (dist == null || dist > 150) continue;
      if (dist < bestPoiDist) {
        bestPoiDist = dist;
        bestPoiName = name;
      }
    }
    if (bestPoiName != null) {
      return bestPoiDist <= 40 ? bestPoiName : '$bestPoiName附近';
    }

    // 3. 建筑 / 小区名。
    final buildingName = _asString(_asMap(addressComponent['building'])['name']);
    if (buildingName.isNotEmpty) return buildingName;
    final neighborhoodName =
        _asString(_asMap(addressComponent['neighborhood'])['name']);
    if (neighborhoodName.isNotEmpty) return neighborhoodName;

    // 4. 街道门牌。
    final streetNumber = _asMap(addressComponent['streetNumber']);
    final street = _asString(streetNumber['street']);
    final number = _asString(streetNumber['number']);
    if (street.isNotEmpty) {
      return number.isNotEmpty ? '$street$number' : street;
    }

    // 5. 区县/街道办 -> 完整地址 -> 兜底文案。
    final area = '$district$township';
    if (area.isNotEmpty) return area;
    if (formattedAddress.isNotEmpty) return formattedAddress;
    return '当前位置';
  }

  /// `/v5/direction/driving`，带 `cartype` 和 `show_fields=cost,cities,polyline`。
  ///
  /// 返回 `route.paths` 的全部路线。[waypoints] 用 `;` 分隔；[avoidPolygons] 的多边形内顶点用 `;`
  /// 分隔、多个多边形之间用 `|` 分隔。
  Future<List<RoutePath>> driving(
    LngLat origin,
    LngLat destination,
    DrivingStrategy strategy, {
    List<LngLat> waypoints = const [],
    List<List<LngLat>> avoidPolygons = const [],
    bool fromAvoidProbe = false,
    bool fromExpresswayProbe = false,
    ServiceArea? probeVia,
    String? originId,
    String? destinationId,
    CarType carType = CarType.fuel,
    String? plate,
  }) async {
    final query = <String, String>{
      'origin': origin.toAmap(),
      'destination': destination.toAmap(),
      'strategy': '${strategy.code}',
      'cartype': '${carType.code}',
      'show_fields': 'cost,cities,polyline',
    };
    final trimmedOriginId = originId?.trim();
    if (trimmedOriginId != null && trimmedOriginId.isNotEmpty) {
      query['origin_id'] = trimmedOriginId;
    }
    final trimmedDestId = destinationId?.trim();
    if (trimmedDestId != null && trimmedDestId.isNotEmpty) {
      query['destination_id'] = trimmedDestId;
    }
    final trimmedPlate = plate?.trim();
    if (trimmedPlate != null && trimmedPlate.isNotEmpty) {
      query['plate'] = trimmedPlate;
    }
    if (waypoints.isNotEmpty) {
      query['waypoints'] = waypoints.map((p) => p.toAmap()).join(';');
    }
    final validPolygons =
        avoidPolygons.where((poly) => poly.length >= 3).toList();
    if (validPolygons.isNotEmpty) {
      query['avoidpolygons'] = validPolygons
          .map((poly) => poly.map((p) => p.toAmap()).join(';'))
          .join('|');
    }

    final json = await client.get('/v5/direction/driving', query);
    final route = _asMap(json['route']);
    final paths = _asList(route['paths']);

    return [
      for (final rawPath in paths)
        _parsePath(
          _asMap(rawPath),
          strategy,
          fromAvoidProbe: fromAvoidProbe,
          fromExpresswayProbe: fromExpresswayProbe,
          probeVia: probeVia,
        ),
    ];
  }

  /// `/v3/place/around`，带 `types=180300|180301|180302`（高速服务区、加油站服务区、停车区），按距离排序。
  ///
  /// 高德父类码 `180300` 实测会连带返回 `180303`（普通公路/景区驿站），此处在解析层过滤掉。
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
      final typecode = _asString(map['typecode']);
      if (typecode.isNotEmpty) {
        final codes = typecode.split('|').map((c) => c.trim());
        if (!codes.any(_allowedServiceAreaTypecodes.contains)) {
          continue;
        }
      }
      result.add(ServiceArea(
        id: id,
        name: name,
        location: LngLat.parse(locText),
        address: _asString(map['address']),
        typecode: typecode,
      ));
    }
    return result;
  }

  static RoutePath _parsePath(
    Map<String, dynamic> raw,
    DrivingStrategy strategy, {
    bool fromAvoidProbe = false,
    bool fromExpresswayProbe = false,
    ServiceArea? probeVia,
  }) {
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
      restricted: _asInt(raw['restriction']) == 1,
      fromAvoidProbe: fromAvoidProbe,
      fromExpresswayProbe: fromExpresswayProbe,
      probeVia: probeVia,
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
