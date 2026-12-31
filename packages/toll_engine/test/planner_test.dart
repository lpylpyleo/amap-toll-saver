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
  const origin = Place('起点', LngLat(120.0, 30.0), poiId: 'ORI_POI');
  const dest = Place('终点', LngLat(121.0, 30.0), poiId: 'DST_POI');
  // ~96 km eastbound baseline so avoidpolygons probing (>50 km) exercises cleanly.
  final baselinePts = [
    for (var i = 0; i <= 50; i++) LngLat(120.0 + i * 0.02, 30.0),
  ];
  final cheaperPts = [
    const LngLat(120.0, 30.0),
    for (var i = 4; i <= 46; i++) LngLat(120.0 + i * 0.02, 30.05),
    const LngLat(121.0, 30.0),
  ];
  final probedPts = [
    const LngLat(120.0, 30.0),
    for (var i = 4; i <= 46; i++) LngLat(120.0 + i * 0.02, 29.93),
    const LngLat(121.0, 30.0),
  ];
  final freePts = [
    const LngLat(120.0, 30.0),
    const LngLat(120.5, 29.85),
    const LngLat(121.0, 30.0),
  ];

  test('TripPlanner enumerates 4 strategies + 2 avoidpolygons probes, forwards POI IDs/plate/cartype, and pins probed route', () async {
    final seenStrategies = <String>[];
    final seenAvoidPolygons = <String>[];
    final mock = MockClient((req) async {
      final qp = req.url.queryParameters;
      if (req.url.path == '/v5/direction/driving') {
        expect(qp['origin_id'], 'ORI_POI');
        expect(qp['destination_id'], 'DST_POI');
        expect(qp['cartype'], '1');
        expect(qp['plate'], '浙AD12345');
        if (qp.containsKey('waypoints')) {
          expect(qp['strategy'], '32');
          if (qp['waypoints'] == '120.500000,29.928000') {
            return _jsonOk(_drivingResponse([
              _pathJson(
                distanceM: 605000,
                durationS: 23500,
                tolls: 210,
                road: 'G56',
                cities: ['杭州', '宣城'],
                points: probedPts,
              ),
            ]));
          }
          expect(qp['waypoints'], '120.500000,30.048000');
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
        if (qp.containsKey('avoidpolygons')) {
          seenAvoidPolygons.add(qp['avoidpolygons']!);
          expect(qp['strategy'], '34');
          if (seenAvoidPolygons.length == 1) {
            return _jsonOk(_drivingResponse([
              _pathJson(
                distanceM: 605000,
                durationS: 23500,
                tolls: 210,
                road: 'G56',
                cities: ['杭州', '宣城'],
                points: probedPts,
              ),
            ]));
          }
          // Second probe returns no route failure (AmapFailure) -> must be skipped gracefully.
          return _jsonOk({
            'status': '0',
            'infocode': '20803',
            'info': 'ROUTE_FAIL',
          });
        }
        seenStrategies.add(qp['strategy']!);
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
              ]),
            '34' => _drivingResponse([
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
        final loc = qp['location']!;
        if (loc.contains('29.93')) {
          return _jsonOk({
            'status': '1',
            'infocode': '10000',
            'pois': [
              {
                'id': 'PROBED_SA',
                'name': '宁国服务区(西向)',
                'typecode': '180300',
                'location': '120.500000,29.928000',
                'address': 'G56',
              },
            ],
          });
        }
        return _jsonOk({
            'status': '1',
            'infocode': '10000',
            'pois': [
              {
                'id': 'RIGHT_SA',
                'name': '宣城服务区(西向)',
                'typecode': '180300',
                'location': '120.500000,30.048000',
                'address': 'S1',
              },
              {
                'id': 'LEFT_SA',
                'name': '宣城服务区(东向)',
                'typecode': '180300',
                'location': '120.500000,30.052000',
                'address': 'S1',
              },
            ],
          });
      }
      throw StateError('Unexpected path ${req.url.path}');
    });

    final client = AmapClient(key: 'k', httpClient: mock, sleep: (_) async {});
    final fixedNow = DateTime.utc(2026, 12, 11, 12, 0);
    final planner = TripPlanner(
      AmapApi(client),
      config: const PlannerConfig(
        carType: CarType.electric,
        plate: '浙AD12345',
      ),
      now: () => fixedNow,
    );

    final report = await planner.planBetween(origin, dest);
    expect(seenStrategies, ['32', '34', '36', '35']);
    expect(seenAvoidPolygons, hasLength(2));
    expect(seenAvoidPolygons[0].split('|'), hasLength(3));
    expect(seenAvoidPolygons[1].split('|').length, greaterThan(3));
    expect(report.computedAt, fixedNow);
    expect(report.baseline.tolls, 342);
    expect(report.nonHighwayReference?.tolls, 20);
    expect(report.plans, hasLength(2));

    // Probed route (¥210) ranks #1 ahead of s32[1] (¥239).
    final topPlan = report.plans[0];
    expect(topPlan.evaluation.path.fromAvoidProbe, isTrue);
    expect(topPlan.evaluation.path.sourceLabel, '避让探测');
    expect(topPlan.evaluation.savedYuan, 132);
    expect((topPlan.pinning as Pinned).vias.single.id, 'PROBED_SA');

    final secondPlan = report.plans[1];
    expect(secondPlan.evaluation.savedYuan, 103);
    expect((secondPlan.pinning as Pinned).vias.single.id, 'RIGHT_SA');
  });

  test('TripPlanner adds a second service area in uncovered split segment when first pin only holds first half', () async {
    // First-half verify stays on cheaperPts through 120.48, then drops back to baselinePts.
    final partialVerifyPts = [
      const LngLat(120.0, 30.0),
      for (var i = 4; i <= 24; i++) LngLat(120.0 + i * 0.02, 30.05),
      for (var i = 25; i <= 50; i++) LngLat(120.0 + i * 0.02, 30.0),
    ];
    final verifyWaypoints = <String>[];

    final mock = MockClient((req) async {
      final qp = req.url.queryParameters;
      if (req.url.path == '/v5/direction/driving') {
        if (qp.containsKey('waypoints')) {
          final wp = qp['waypoints']!;
          verifyWaypoints.add(wp);
          if (!wp.contains(';')) {
            return _jsonOk(_drivingResponse([
              _pathJson(
                distanceM: 606800,
                durationS: 23500,
                tolls: 290,
                road: 'S1',
                cities: ['杭州', '湖州'],
                points: partialVerifyPts,
              ),
            ]));
          }
          return _jsonOk(_drivingResponse([
            _pathJson(
              distanceM: 606950,
              durationS: 24010,
              tolls: 240,
              road: 'S1',
              cities: ['杭州', '宣城'],
              points: cheaperPts,
            ),
          ]));
        }
        if (qp['strategy'] == '32') {
          return _jsonOk(_drivingResponse([
            _pathJson(
              distanceM: 606600,
              durationS: 22890,
              tolls: 342,
              road: 'G25',
              cities: ['杭州', '湖州'],
              points: baselinePts,
            ),
          ]));
        }
        if (qp['strategy'] == '34') {
          return _jsonOk(_drivingResponse([
            _pathJson(
              distanceM: 606900,
              durationS: 24030,
              tolls: 239,
              road: 'S1',
              cities: ['杭州', '宣城'],
              points: cheaperPts,
            ),
          ]));
        }
        return _jsonOk(_drivingResponse([]));
      }
      if (req.url.path == '/v3/place/around') {
        return _jsonOk({
          'status': '1',
          'infocode': '10000',
          'pois': [
            {
              'id': 'SA_FIRST_HALF',
              'name': '前半段服务区',
              'typecode': '180300',
              // Closer to candidate (~111 m south), so ranked #1.
              'location': '120.240000,30.049000',
              'address': 'S1',
            },
            {
              'id': 'SA_SECOND_HALF',
              'name': '后半段服务区',
              'typecode': '180300',
              // Inside missed segment 120.50..120.92.
              'location': '120.720000,30.048000',
              'address': 'S1',
            },
          ],
        });
      }
      throw StateError('Unexpected path ${req.url.path}');
    });

    final planner = TripPlanner(
      AmapApi(AmapClient(key: 'k', httpClient: mock, sleep: (_) async {})),
      config: const PlannerConfig(enableAvoidProbe: false),
    );
    final report = await planner.planBetween(origin, dest);
    final pinning = report.plans.single.pinning;
    expect(pinning, isA<Pinned>());
    final pinned = pinning as Pinned;
    expect(pinned.vias.map((v) => v.id), ['SA_FIRST_HALF', 'SA_SECOND_HALF']);
    expect(verifyWaypoints, [
      '120.240000,30.049000',
      '120.240000,30.049000;120.720000,30.048000',
    ]);
  });

  test('TripPlanner replaces wrong-side service area instead of stacking when verify overshoots without missed split', () async {
    final verifyWaypoints = <String>[];
    final mock = MockClient((req) async {
      final qp = req.url.queryParameters;
      if (req.url.path == '/v5/direction/driving') {
        if (qp.containsKey('waypoints')) {
          final wp = qp['waypoints']!;
          verifyWaypoints.add(wp);
          if (wp == '120.200000,30.049000') {
            // Wrong-side U-turn: covers cheaperPts but adds +12 km & +15 yuan.
            return _jsonOk(_drivingResponse([
              _pathJson(
                distanceM: 619000,
                durationS: 25000,
                tolls: 254,
                road: 'S1',
                cities: ['杭州', '宣城'],
                points: cheaperPts,
              ),
            ]));
          }
          return _jsonOk(_drivingResponse([
            _pathJson(
              distanceM: 606900,
              durationS: 24000,
              tolls: 239,
              road: 'S1',
              cities: ['杭州', '宣城'],
              points: cheaperPts,
            ),
          ]));
        }
        if (qp['strategy'] == '32') {
          return _jsonOk(_drivingResponse([
            _pathJson(
              distanceM: 606600,
              durationS: 22890,
              tolls: 342,
              road: 'G25',
              cities: ['杭州', '湖州'],
              points: baselinePts,
            ),
          ]));
        }
        if (qp['strategy'] == '34' && !qp.containsKey('avoidpolygons')) {
          return _jsonOk(_drivingResponse([
            _pathJson(
              distanceM: 606900,
              durationS: 24030,
              tolls: 239,
              road: 'S1',
              cities: ['杭州', '宣城'],
              points: cheaperPts,
            ),
          ]));
        }
        return _jsonOk(_drivingResponse([]));
      }
      return _jsonOk({
        'status': '1',
        'infocode': '10000',
        'pois': [
          {
            'id': 'SA_BAD',
            'name': '反方向服务区',
            'location': '120.200000,30.049000',
            'address': 'S1',
          },
          {
            'id': 'SA_GOOD',
            'name': '同向服务区',
            'location': '120.320000,30.048000',
            'address': 'S1',
          },
        ],
      });
    });

    final planner = TripPlanner(
      AmapApi(AmapClient(key: 'k', httpClient: mock, sleep: (_) async {})),
    );
    final report = await planner.planBetween(origin, dest);
    final pinned = report.plans.single.pinning as Pinned;
    expect(pinned.vias.map((v) => v.id), ['SA_GOOD']);
    expect(verifyWaypoints, [
      '120.200000,30.049000',
      '120.320000,30.048000',
    ]);
  });

  test('returns NoServiceArea when divergence yields no valid service area', () async {
    final mock = MockClient((req) async {
      if (req.url.path == '/v5/direction/driving') {
        final qp = req.url.queryParameters;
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
            ])),
            200,
          );
        }
        if (qp['strategy'] == '34' && !qp.containsKey('avoidpolygons')) {
          return http.Response(
            jsonEncode(_drivingResponse([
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
            ])),
            200,
          );
        }
        if (qp['strategy'] == '34' && !qp.containsKey('avoidpolygons')) {
          return http.Response(
            jsonEncode(_drivingResponse([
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

  test('planEndpoints reuses pre-resolved origin Place and only geocodes destination string', () async {
    final geocodeQueries = <String>[];
    final progress = <String>[];
    final mock = MockClient((req) async {
      if (req.url.path == '/v3/geocode/geo') {
        geocodeQueries.add(req.url.queryParameters['address'] ?? '');
        return _jsonOk({
          'status': '1',
          'infocode': '10000',
          'geocodes': [
            {'level': '兴趣点', 'location': '121.000000,30.000000'}
          ],
        });
      }
      if (req.url.path == '/v5/direction/driving') {
        if (req.url.queryParameters['strategy'] == '32' &&
            !req.url.queryParameters.containsKey('avoidpolygons')) {
          return _jsonOk(_drivingResponse([
            _pathJson(
              distanceM: 40000,
              durationS: 2400,
              tolls: 25,
              road: 'G25',
              cities: ['杭州'],
              points: baselinePts,
            ),
          ]));
        }
        return _jsonOk(_drivingResponse([]));
      }
      throw StateError('Unexpected ${req.url.path}');
    });

    final planner = TripPlanner(
      AmapApi(AmapClient(key: 'k', httpClient: mock, sleep: (_) async {})),
      config: const PlannerConfig(enableAvoidProbe: false),
    );
    final report = await planner.planEndpoints(
      origin: const Place('杭州东站', LngLat(120.212346, 30.29078)),
      to: '绍兴北站',
      onProgress: progress.add,
    );

    expect(geocodeQueries, ['绍兴北站']);
    expect(progress.first, '正在定位终点...');
    expect(report.origin.name, '杭州东站');
    expect(report.destination.name, '绍兴北站');
    expect(report.requestCount, 5); // 1 geocode + 4 strategies
  });

  test('TripPlanner probes urban expressways from strategy=35 and pins hybrid route via expressway mainline anchor', () async {
    final hybridPts = [
      const LngLat(120.0, 30.0),
      for (var i = 4; i <= 46; i++) LngLat(120.0 + i * 0.02, 30.12),
      const LngLat(121.0, 30.0),
    ];
    final expressStepPts = [
      for (var i = 10; i <= 30; i++) LngLat(120.0 + i * 0.02, 30.12),
    ];

    Map<String, dynamic> hybridPathJson() => {
          'distance': '400000',
          'cost': {
            'duration': '16500',
            'tolls': '150',
            'toll_distance': '250000',
          },
          'steps': [
            {
              'road_name': 'G15沈海高速',
              'step_distance': '150000',
              'cost': {'tolls': '75'},
              'cities': [
                {'city': '苏州市'}
              ],
              'polyline': hybridPts.take(11).map((p) => p.toAmap()).join(';'),
            },
            {
              'road_name': '金城快速路',
              'step_distance': '15000',
              'cost': {'tolls': '0'},
              'cities': [
                {'city': '无锡市'}
              ],
              'polyline': expressStepPts.map((p) => p.toAmap()).join(';'),
            },
            {
              'road_name': 'G42沪蓉高速',
              'step_distance': '235000',
              'cost': {'tolls': '75'},
              'cities': [
                {'city': '南京市'}
              ],
              'polyline': hybridPts.skip(30).map((p) => p.toAmap()).join(';'),
            },
          ],
        };

    final probedWaypoints = <String>[];
    final mock = MockClient((req) async {
      final qp = req.url.queryParameters;
      if (req.url.path == '/v5/direction/driving') {
        if (qp.containsKey('waypoints')) {
          probedWaypoints.add(qp['waypoints']!);
          expect(qp['strategy'], '32');
          return _jsonOk(_drivingResponse([hybridPathJson()]));
        }
        return switch (qp['strategy']) {
          '32' => _jsonOk(_drivingResponse([
              _pathJson(
                distanceM: 430000,
                durationS: 16200,
                tolls: 244,
                road: 'G40沪陕高速',
                cities: ['苏州市', '南通市', '南京市'],
                points: baselinePts,
              ),
            ])),
          '35' => _jsonOk(_drivingResponse([
              {
                'distance': '390000',
                'cost': {'duration': '25000', 'tolls': '0', 'toll_distance': '0'},
                'steps': [
                  {
                    'road_name': '金城快速路',
                    'step_distance': '15000',
                    'cost': {'tolls': '0'},
                    'cities': [
                      {'city': '无锡市'}
                    ],
                    'polyline': expressStepPts.map((p) => p.toAmap()).join(';'),
                  },
                ],
              },
            ])),
          _ => _jsonOk(_drivingResponse([])),
        };
      }
      // No highway service areas found on this elevated expressway segment.
      return _jsonOk({'status': '1', 'infocode': '10000', 'pois': <Object?>[]});
    });

    final planner = TripPlanner(
      AmapApi(AmapClient(key: 'k', httpClient: mock, sleep: (_) async {})),
      config: const PlannerConfig(enableAvoidProbe: false),
    );
    final report = await planner.planBetween(origin, dest);

    expect(probedWaypoints, isNotEmpty);
    expect(report.plans, hasLength(1));
    final plan = report.plans.single;
    expect(plan.evaluation.path.fromExpresswayProbe, isTrue);
    expect(plan.evaluation.path.sourceLabel, '高架混跑');
    expect(plan.pinning, isA<Pinned>());
    final pinned = plan.pinning as Pinned;
    expect(pinned.vias.single.isExpresswayAnchor, isTrue);
    expect(pinned.vias.single.name, '金城快速路(主线)');
  });

  test('TripPlanner uses best strategy=32 highway as honest baseline and records raw paths[0]', () async {
    final mock = MockClient((req) async {
      final qp = req.url.queryParameters;
      if (req.url.path == '/v5/direction/driving') {
        if (qp['strategy'] == '32') {
          return _jsonOk(_drivingResponse([
            _pathJson(
              distanceM: 433000,
              durationS: 16320,
              tolls: 244,
              road: 'G40',
              cities: ['苏州市', '南通市'],
              points: baselinePts,
            ),
            _pathJson(
              distanceM: 416000,
              durationS: 15600,
              tolls: 193,
              road: 'G42',
              cities: ['苏州市', '南京市'],
              points: cheaperPts,
            ),
          ]));
        }
        return _jsonOk(_drivingResponse([]));
      }
      return _jsonOk({'status': '1', 'infocode': '10000', 'pois': <Object?>[]});
    });

    final planner = TripPlanner(
      AmapApi(AmapClient(key: 'k', httpClient: mock, sleep: (_) async {})),
      config: const PlannerConfig(
        enableAvoidProbe: false,
        enableExpresswayProbe: false,
      ),
    );
    final report = await planner.planBetween(origin, dest);
    expect(report.baseline.tolls, 193);
    expect(report.recommendedFirst?.tolls, 244);
    expect(report.plans, isEmpty);
  });
}
