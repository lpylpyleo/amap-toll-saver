import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:toll_engine/toll_engine.dart';

String _fixture(String name) => File('test/fixtures/$name').readAsStringSync();

http.Response _jsonResponse(String body) => http.Response(
      body,
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

void main() {
  test('locate returns exact geocode when level is not 道路', () async {
    final api = AmapApi(AmapClient(
      key: 'k',
      httpClient: MockClient((req) async {
        expect(req.url.path, '/v3/geocode/geo');
        return _jsonResponse(_fixture('geocode_exact.json'));
      }),
    ));

    final place = await api.locate('杭州东站');
    expect(place.name, '杭州东站');
    expect(place.location, const LngLat(120.2126, 30.2909));
    expect(place.poiId, isNull);
  });

  test('locate falls back to place/text when geocode level is 道路 and keeps poiId', () async {
    final paths = <String>[];
    final api = AmapApi(AmapClient(
      key: 'k',
      httpClient: MockClient((req) async {
        paths.add(req.url.path);
        if (req.url.path == '/v3/geocode/geo') {
          return _jsonResponse(_fixture('geocode_road.json'));
        }
        return _jsonResponse(_fixture('place_text_poi.json'));
      }),
      sleep: (_) async {},
    ));

    final place = await api.locate('合肥南站');
    expect(paths, ['/v3/geocode/geo', '/v3/place/text']);
    expect(place.name, '合肥南站');
    expect(place.location, const LngLat(117.291234, 31.798765));
    expect(place.poiId, 'B022701234');
  });

  test('locate throws PlaceNotFound when both endpoints are empty', () async {
    final api = AmapApi(AmapClient(
      key: 'k',
      httpClient: MockClient((req) async {
        if (req.url.path == '/v3/geocode/geo') {
          return http.Response('{"status":"1","geocodes":[]}', 200);
        }
        return http.Response('{"status":"1","pois":[]}', 200);
      }),
      sleep: (_) async {},
    ));

    await expectLater(api.locate('不存在的地方'), throwsA(isA<PlaceNotFound>()));
  });

  test('driving parses cost.duration, step_distance, [] fields, restriction, and extra params', () async {
    Uri? sentUri;
    final api = AmapApi(AmapClient(
      key: 'k',
      httpClient: MockClient((req) async {
        sentUri = req.url;
        return _jsonResponse(_fixture('driving_v5.json'));
      }),
    ));

    final paths = await api.driving(
      const LngLat(120.2126, 30.2909),
      const LngLat(117.291234, 31.798765),
      DrivingStrategy.recommended,
      waypoints: const [LngLat(119.5, 30.65), LngLat(118.7, 30.8)],
      originId: 'B022700001',
      destinationId: 'B022701234',
      carType: CarType.electric,
      plate: '浙AD12345',
    );

    expect(sentUri?.queryParameters['waypoints'], '119.500000,30.650000;118.700000,30.800000');
    expect(sentUri?.queryParameters['show_fields'], 'cost,cities,polyline');
    expect(sentUri?.queryParameters['origin_id'], 'B022700001');
    expect(sentUri?.queryParameters['destination_id'], 'B022701234');
    expect(sentUri?.queryParameters['cartype'], '1');
    expect(sentUri?.queryParameters['plate'], '浙AD12345');
    expect(paths, hasLength(2));

    expect(paths[0].distanceM, 606600);
    expect(paths[0].durationS, 22890);
    expect(paths[0].tolls, 342);
    expect(paths[0].restricted, isFalse);
    expect(paths[0].steps[0].roadName, '');
    expect(paths[0].steps[0].tolls, 0.0);
    expect(paths[0].steps[0].distanceM, 12000);
    expect(paths[0].cityChain, ['杭州市', '湖州市', '宣城市', '合肥市']);

    expect(paths[1].tolls, 239);
    expect(paths[1].tollsConsistent, isTrue);
    expect(paths[1].restricted, isFalse);
  });

  test('driving parses restriction=1 into RoutePath.restricted', () async {
    final api = AmapApi(AmapClient(
      key: 'k',
      httpClient: MockClient((_) async => _jsonResponse('''
{
  "status": "1",
  "infocode": "10000",
  "route": {
    "paths": [
      {
        "distance": "100000",
        "restriction": "1",
        "cost": {"duration": "3600", "tolls": "50", "toll_distance": "90000"},
        "steps": []
      }
    ]
  }
}
''')),
    ));

    final paths = await api.driving(
      const LngLat(120.0, 30.0),
      const LngLat(121.0, 30.0),
      DrivingStrategy.highwayFirst,
      avoidPolygons: const [
        [
          LngLat(120.2, 30.0),
          LngLat(120.25, 30.0),
          LngLat(120.25, 30.05),
          LngLat(120.2, 30.05),
        ],
        [
          LngLat(120.5, 30.0),
          LngLat(120.55, 30.0),
          LngLat(120.55, 30.05),
          LngLat(120.5, 30.05),
        ],
      ],
      fromAvoidProbe: true,
    );
    expect(paths.single.restricted, isTrue);
    expect(paths.single.fromAvoidProbe, isTrue);
    expect(paths.single.sourceLabel, '避让探测');
  });

  test('driving formats avoidpolygons with ; inside polygon and | between polygons', () async {
    Uri? sentUri;
    final api = AmapApi(AmapClient(
      key: 'k',
      httpClient: MockClient((req) async {
        sentUri = req.url;
        return _jsonResponse(_fixture('driving_v5.json'));
      }),
    ));

    await api.driving(
      const LngLat(120.0, 30.0),
      const LngLat(121.0, 30.0),
      DrivingStrategy.highwayFirst,
      avoidPolygons: const [
        [LngLat(120.1, 30.1), LngLat(120.2, 30.1), LngLat(120.2, 30.2)],
        [LngLat(120.3, 30.1), LngLat(120.4, 30.1), LngLat(120.4, 30.2)],
      ],
    );

    expect(
      sentUri?.queryParameters['avoidpolygons'],
      '120.100000,30.100000;120.200000,30.100000;120.200000,30.200000|'
      '120.300000,30.100000;120.400000,30.100000;120.400000,30.200000',
    );
  });

  test('serviceAreasAround requests types=180300|180301|180302, filters 180303 roadside stations', () async {
    Uri? sentUri;
    final api = AmapApi(AmapClient(
      key: 'k',
      httpClient: MockClient((req) async {
        sentUri = req.url;
        return _jsonResponse(_fixture('place_around_service_areas.json'));
      }),
    ));

    final areas = await api.serviceAreasAround(const LngLat(119.8, 30.9));
    expect(sentUri?.queryParameters['types'], '180300|180301|180302');
    expect(sentUri?.queryParameters['radius'], '50000');
    expect(sentUri?.queryParameters['offset'], '25');
    expect(areas, hasLength(2));
    expect(areas.map((a) => a.id), ['SA_RIGHT_1', 'SA_LEFT_1']);
    expect(areas[0].typecode, '180300');
    expect(areas[1].address, '');
  });

  test('inputTips sends datatype=poi + city/location bias, filters empty location and deduplicates', () async {
    Uri? sentUri;
    var calls = 0;
    final api = AmapApi(AmapClient(
      key: 'k',
      httpClient: MockClient((req) async {
        calls++;
        sentUri = req.url;
        return _jsonResponse(_fixture('inputtips.json'));
      }),
    ));

    expect(await api.inputTips('   '), isEmpty);
    expect(calls, 0);

    final tips = await api.inputTips(
      '宁波站',
      city: '0571',
      location: const LngLat(120.212605, 30.290846),
    );
    expect(sentUri?.path, '/v3/assistant/inputtips');
    expect(sentUri?.queryParameters['keywords'], '宁波站');
    expect(sentUri?.queryParameters['datatype'], 'poi');
    expect(sentUri?.queryParameters['city'], '0571');
    expect(sentUri?.queryParameters['location'], '120.212605,30.290846');
    expect(sentUri?.queryParameters.containsKey('citylimit'), isFalse);

    expect(tips, hasLength(2));
    expect(tips[0].id, 'B023E0YC7M');
    expect(tips[0].name, '宁波站');
    expect(tips[0].subtitle, '浙江省宁波市海曙区 · 南站东路19号');
    expect(tips[0].asPlace.poiId, 'B023E0YC7M');
    expect(tips[0].asPlace.location, const LngLat(121.536631, 29.861949));

    expect(tips[1].name, '杭州西湖风景名胜区');
    expect(tips[1].address, '');
    expect(tips[1].subtitle, '浙江省杭州市西湖区');
  });

  test('locateFromGps converts WGS-84 to GCJ-02 and reverse geocodes AOI name', () async {
    final paths = <String>[];
    final api = AmapApi(AmapClient(
      key: 'k',
      httpClient: MockClient((req) async {
        paths.add(req.url.path);
        if (req.url.path == '/v3/assistant/coordinate/convert') {
          expect(req.url.queryParameters['coordsys'], 'gps');
          expect(req.url.queryParameters['locations'], '120.207800,30.293200');
          return _jsonResponse(
            '{"status":"1","infocode":"10000","locations":"120.212346,30.290780"}',
          );
        }
        expect(req.url.path, '/v3/geocode/regeo');
        expect(req.url.queryParameters['location'], '120.212346,30.290780');
        expect(req.url.queryParameters['extensions'], 'all');
        return _jsonResponse(_fixture('regeo.json'));
      }),
      sleep: (_) async {},
    ));

    final resolved = await api.locateFromGps(const LngLat(120.2078, 30.2932));
    expect(paths, ['/v3/assistant/coordinate/convert', '/v3/geocode/regeo']);
    expect(resolved.place.name, '杭州东站');
    expect(resolved.place.location, const LngLat(120.212346, 30.29078));
    expect(resolved.place.poiId, isNull);
    expect(resolved.city, '杭州市');
    expect(resolved.cityCode, '0571');
    expect(resolved.district, '上城区');
    expect(resolved.subtitle, '浙江省杭州市上城区彭埠街道杭州东站(检票口10A)');
  });

  test('reverseGeocode handles municipality empty city array and nearby POI / street fallbacks', () async {
    final api = AmapApi(AmapClient(
      key: 'k',
      httpClient: MockClient((req) async {
        if (req.url.queryParameters['location'] == '121.473700,31.230400') {
          return _jsonResponse('''
{
  "status": "1",
  "infocode": "10000",
  "regeocode": {
    "formatted_address": "上海市黄浦区南京东路街道人民大道200号",
    "addressComponent": {
      "province": "上海市",
      "city": [],
      "citycode": "021",
      "district": "黄浦区",
      "township": "南京东路街道",
      "adcode": "310101",
      "streetNumber": {"street": "人民大道", "number": "200号"},
      "building": {"name": [], "type": []},
      "neighborhood": {"name": [], "type": []}
    },
    "aois": [],
    "pois": [
      {"id": "P1", "name": "人民广场", "distance": "85.2"}
    ]
  }
}
''');
        }
        return _jsonResponse('''
{
  "status": "1",
  "infocode": "10000",
  "regeocode": {
    "formatted_address": "浙江省杭州市拱墅区环城北路318号",
    "addressComponent": {
      "province": "浙江省",
      "city": "杭州市",
      "citycode": "0571",
      "district": "拱墅区",
      "township": "米市巷街道",
      "adcode": "330105",
      "streetNumber": {"street": "环城北路", "number": "318号"},
      "building": {"name": [], "type": []},
      "neighborhood": {"name": [], "type": []}
    },
    "aois": [],
    "pois": []
  }
}
''');
      }),
      sleep: (_) async {},
    ));

    final sh = await api.reverseGeocode(const LngLat(121.4737, 31.2304));
    expect(sh.city, '上海市');
    expect(sh.cityCode, '021');
    expect(sh.place.name, '人民广场附近');

    final streetOnly = await api.reverseGeocode(const LngLat(120.155, 30.274));
    expect(streetOnly.place.name, '环城北路318号');
  });
}
