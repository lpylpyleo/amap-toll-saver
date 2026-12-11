import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:toll_engine/toll_engine.dart';

Map<String, dynamic> _drivingResponse(List<Map<String, dynamic>> paths) => {
      'status': '1',
      'info': 'OK',
      'infocode': '10000',
      'route': {'paths': paths},
    };

http.Response _jsonOk(Object payload) => http.Response(
      jsonEncode(payload),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

Map<String, dynamic> _pathJson({
  required int distanceM,
  int? tollDistanceM,
  required int durationS,
  required int tolls,
  required String road,
  required List<String> cities,
  required List<LngLat> points,
}) =>
    {
      'distance': '$distanceM',
      'cost': {
        'duration': '$durationS',
        'tolls': '$tolls',
        'toll_distance': '${tollDistanceM ?? (tolls == 0 ? 0 : distanceM)}',
      },
      'steps': [
        {
          'road_name': road,
          'step_distance': '$distanceM',
          'cost': {'tolls': '$tolls'},
          'cities': [
            for (final c in cities) {'city': c}
          ],
          'polyline': points.map((p) => p.toAmap()).join(';'),
        }
      ],
    };

void main() {
  const origin = Place('起点', LngLat(120.0, 30.0));
  const dest = Place('终点', LngLat(120.5, 30.0));
  final baselinePts = [
    for (var i = 0; i <= 25; i++) LngLat(120.0 + i * 0.02, 30.0),
  ];
  final cheaperPts = [
    const LngLat(120.0, 30.0),
    for (var i = 2; i <= 23; i++) LngLat(120.0 + i * 0.02, 30.05),
    const LngLat(120.5, 30.0),
  ];
  final freePts = [
    const LngLat(120.0, 30.0),
    const LngLat(120.25, 29.9),
    const LngLat(120.5, 30.0),
  ];

  test('TripPlanner discovers paths[1], pins service area, and reports non-highway ref with bridge toll', () async {
    final mock = MockClient((req) async {
      final qp = req.url.queryParameters;
      if (req.url.path == '/v5/direction/driving') {
        if (qp.containsKey('waypoints')) {
          expect(qp['strategy'], '32');
          expect(qp['waypoints'], '120.260000,30.048000');
          return _jsonOk(_drivingResponse([
              _pathJson(
                distanceM: 607000,
                durationS: 24000,
                tolls: 240,
                road: 'S1',
                cities: ['杭州', '宣城'],
                points: cheaperPts,
              ),
            ]));
        }
        return _jsonOk(switch (qp['strategy']) {
            '32' => _drivingResponse([
                _pathJson(
                  distanceM: 606600,
                  durationS: 22890,
                  tolls: 342,
                  road: 'G25',
                  cities: ['杭州', '湖州'],
                  points: baselinePts,
                ),
                _pathJson(
                  distanceM: 606900,
                  durationS: 24030,
                  tolls: 239,
                  road: 'S1',
                  cities: ['杭州', '宣城'],
                  points: cheaperPts,
                ),
              ]),
            '35' => _drivingResponse([
                _pathJson(
                  distanceM: 425887,
                  tollDistanceM: 91,
                  durationS: 30033,
                  tolls: 20,
                  road: 'G104',
                  cities: ['杭州'],
                  points: freePts,
                ),
              ]),
            _ => _drivingResponse([]),
          });
      }
      if (req.url.path == '/v3/place/around') {
        return _jsonOk({
            'status': '1',
            'infocode': '10000',
            'pois': [
              {
                'id': 'RIGHT_SA',
                'name': '宣城服务区(西向)',
                'location': '120.260000,30.048000',
                'address': 'S1',
              },
              {
                'id': 'LEFT_SA',
                'name': '宣城服务区(东向)',
                'location': '120.260000,30.052000',
                'address': 'S1',
              },
            ],
          });
      }
      throw StateError('Unexpected path ${req.url.path}');
    });

    final client = AmapClient(key: 'k', httpClient: mock, sleep: (_) async {});
    final fixedNow = DateTime.utc(2026, 12, 11, 12, 0);
    final planner = TripPlanner(AmapApi(client), now: () => fixedNow);

    final report = await planner.planBetween(origin, dest);
    expect(report.computedAt, fixedNow);
    expect(report.baseline.tolls, 342);
    expect(report.nonHighwayReference?.tolls, 20);
    expect(report.nonHighwayReference?.distanceM, 425887);
    expect(report.plans, hasLength(1));

    final plan = report.plans.single;
    expect(plan.evaluation.savedYuan, 103);
    expect(plan.pinning, isA<Pinned>());
    final pinned = plan.pinning as Pinned;
    expect(pinned.vias.single.id, 'RIGHT_SA');
    expect(pinned.verifyPath.tolls, 240);
    expect(report.requestCount, 7); // 4 strategies + 2 around (>40 km seg) + 1 verify
  });

  test('returns NoServiceArea when divergence yields no valid service area', () async {
    final mock = MockClient((req) async {
      if (req.url.path == '/v5/direction/driving') {
        if (req.url.queryParameters['strategy'] == '32') {
          return http.Response(
            jsonEncode(_drivingResponse([
              _pathJson(
                distanceM: 600000,
                durationS: 20000,
                tolls: 300,
                road: 'G25',
                cities: ['A'],
                points: baselinePts,
              ),
              _pathJson(
                distanceM: 601000,
                durationS: 20500,
                tolls: 200,
                road: 'S1',
                cities: ['A'],
                points: cheaperPts,
              ),
            ])),
            200,
          );
        }
        return http.Response(jsonEncode(_drivingResponse([])), 200);
      }
      return http.Response('{"status":"1","infocode":"10000","pois":[]}', 200);
    });

    final planner = TripPlanner(
      AmapApi(AmapClient(key: 'k', httpClient: mock, sleep: (_) async {})),
    );
    final report = await planner.planBetween(origin, dest);
    expect(report.plans.single.pinning, isA<NoServiceArea>());
  });

  test('returns VerifyFailed with attempt count when every verify misses tolerance', () async {
    final mock = MockClient((req) async {
      if (req.url.path == '/v5/direction/driving') {
        final qp = req.url.queryParameters;
        if (qp.containsKey('waypoints')) {
          return http.Response(
            jsonEncode(_drivingResponse([
              _pathJson(
                distanceM: 650000, // > 5 km off target
                durationS: 26000,
                tolls: 350, // > 10 yuan off target
                road: 'G25',
                cities: ['A'],
                points: baselinePts,
              ),
            ])),
            200,
          );
        }
        if (qp['strategy'] == '32') {
          return http.Response(
            jsonEncode(_drivingResponse([
              _pathJson(
                distanceM: 600000,
                durationS: 20000,
                tolls: 300,
                road: 'G25',
                cities: ['A'],
                points: baselinePts,
              ),
              _pathJson(
                distanceM: 601000,
                durationS: 20500,
                tolls: 200,
                road: 'S1',
                cities: ['A'],
                points: cheaperPts,
              ),
            ])),
            200,
          );
        }
        return http.Response(jsonEncode(_drivingResponse([])), 200);
      }
      return _jsonOk({
          'status': '1',
          'infocode': '10000',
          'pois': [
            {
              'id': 'SA_1',
              'name': '服务区1',
              'location': '120.260000,30.048000',
              'address': 'S1',
            },
            {
              'id': 'SA_2',
              'name': '服务区2',
              'location': '120.280000,30.048000',
              'address': 'S1',
            },
          ],
        });
    });

    final planner = TripPlanner(
      AmapApi(AmapClient(key: 'k', httpClient: mock, sleep: (_) async {})),
    );
    final report = await planner.planBetween(origin, dest);
    final pinning = report.plans.single.pinning;
    expect(pinning, isA<VerifyFailed>());
    expect((pinning as VerifyFailed).attempts, 2);
  });
}
