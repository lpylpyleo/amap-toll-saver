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
  });

  test('locate falls back to place/text when geocode level is 道路', () async {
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

  test('driving parses cost.duration, step_distance, [] fields, and ; waypoints', () async {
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
    );

    expect(sentUri?.queryParameters['waypoints'], '119.500000,30.650000;118.700000,30.800000');
    expect(sentUri?.queryParameters['show_fields'], 'cost,cities,polyline');
    expect(paths, hasLength(2));

    expect(paths[0].distanceM, 606600);
    expect(paths[0].durationS, 22890);
    expect(paths[0].tolls, 342);
    expect(paths[0].steps[0].roadName, '');
    expect(paths[0].steps[0].tolls, 0.0);
    expect(paths[0].steps[0].distanceM, 12000);
    expect(paths[0].cityChain, ['杭州市', '湖州市', '宣城市', '合肥市']);

    expect(paths[1].tolls, 239);
    expect(paths[1].tollsConsistent, isTrue);
  });

  test('serviceAreasAround requests types=180300|180301|180302, radius=50000, offset=25', () async {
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
    expect(areas[0].id, 'SA_RIGHT_1');
    expect(areas[1].address, '');
  });
}
