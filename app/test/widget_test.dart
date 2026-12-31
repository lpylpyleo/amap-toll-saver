import 'dart:convert';

import 'package:amap_toll_saver/amap_launcher.dart';
import 'package:amap_toll_saver/location_service.dart';
import 'package:amap_toll_saver/pages/home_page.dart';
import 'package:amap_toll_saver/settings.dart';
import 'package:amap_toll_saver/widgets/plan_card.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart' hide Evaluation;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:toll_engine/toll_engine.dart';

final class _FakeLocationProvider implements DeviceLocationProvider {
  _FakeLocationProvider({this.onGetPosition});

  Future<DevicePosition> Function(bool requestPermission, bool forceRefresh)?
      onGetPosition;
  int openedLocationSettings = 0;
  int openedAppSettings = 0;

  @override
  Future<DevicePosition> getCurrentPosition({
    bool requestPermission = true,
    bool forceRefresh = false,
  }) async {
    final handler = onGetPosition;
    if (handler == null) {
      throw const DeviceLocationException(
        DeviceLocationErrorCode.unsupported,
        'unsupported',
      );
    }
    return handler(requestPermission, forceRefresh);
  }

  @override
  Future<void> openLocationSettings() async {
    openedLocationSettings++;
  }

  @override
  Future<void> openAppSettings() async {
    openedAppSettings++;
  }
}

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

http.Response _jsonOk(Object payload) => http.Response(
      jsonEncode(payload),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      MethodChannelLocationProvider.defaultChannel,
      (_) async => throw PlatformException(code: 'UNSUPPORTED'),
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      MethodChannelLocationProvider.defaultChannel,
      null,
    );
  });

  testWidgets('shows missing-key banner and navigates to settings', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final store = SettingsStore();

    await tester.pumpWidget(MaterialApp(home: HomePage(store: store)));
    await tester.pumpAndSettle();

    expect(find.text('尚未配置高德 Web 服务 Key'), findsOneWidget);

    await tester.tap(find.text('尚未配置高德 Web 服务 Key'));
    await tester.pumpAndSettle();

    expect(find.text('高德 Web 服务 Key'), findsOneWidget);
    expect(find.text('测试连通性'), findsOneWidget);
  });

  testWidgets('renders Pinned, NoServiceArea, VerifyFailed, and copies/launches',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'amap_web_api_key': 'test-web-key',
      'hourly_rate': 60.0,
    });
    final store = SettingsStore();

    String? clipboardText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          final args = call.arguments as Map<dynamic, dynamic>;
          clipboardText = args['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    final launchedUris = <Uri>[];
    final launcher = AmapLauncher(
      canLaunch: (uri) async => uri.scheme == 'amapuri',
      launch: (uri) async {
        launchedUris.add(uri);
        return true;
      },
    );

    final baselinePts = [
      for (var i = 0; i <= 25; i++) LngLat(120.0 + i * 0.02, 30.0),
    ];
    final plan1Pts = [
      const LngLat(120.0, 30.0),
      for (var i = 2; i <= 23; i++) LngLat(120.0 + i * 0.02, 30.05),
      const LngLat(120.5, 30.0),
    ];
    final plan2Pts = [
      const LngLat(120.0, 30.0),
      for (var i = 2; i <= 23; i++) LngLat(120.0 + i * 0.02, 30.10),
      const LngLat(120.5, 30.0),
    ];
    final plan3Pts = [
      const LngLat(120.0, 30.0),
      for (var i = 2; i <= 23; i++) LngLat(120.0 + i * 0.02, 30.15),
      const LngLat(120.5, 30.0),
    ];

    final mock = MockClient((req) async {
      final path = req.url.path;
      final qp = req.url.queryParameters;

      if (path == '/v3/geocode/geo') {
        final addr = qp['address'];
        final loc = addr == '杭州东站' ? '120.000000,30.000000' : '120.500000,30.000000';
        return _jsonOk({
          'status': '1',
          'infocode': '10000',
          'geocodes': [
            {'level': '兴趣点', 'location': loc}
          ],
        });
      }

      if (path == '/v5/direction/driving') {
        final waypoints = qp['waypoints'];
        if (waypoints != null) {
          if (waypoints == '120.260000,30.048000') {
            return _jsonOk({
              'status': '1',
              'infocode': '10000',
              'route': {
                'paths': [
                  _pathJson(
                    distanceM: 606900,
                    durationS: 24000,
                    tolls: 239,
                    road: 'S1',
                    cities: ['杭州', '宣城'],
                    points: plan1Pts,
                  ),
                ],
              },
            });
          }
          // Plan 3 verification fails tolerance
          return _jsonOk({
            'status': '1',
            'infocode': '10000',
            'route': {
              'paths': [
                _pathJson(
                  distanceM: 690000,
                  durationS: 28000,
                  tolls: 342,
                  road: 'G25',
                  cities: ['杭州'],
                  points: baselinePts,
                ),
              ],
            },
          });
        }

        return _jsonOk({
          'status': '1',
          'infocode': '10000',
          'route': {
            'paths': switch (qp['strategy']) {
              '32' => [
                  _pathJson(
                    distanceM: 606600,
                    durationS: 22890,
                    tolls: 342,
                    road: 'G25',
                    cities: ['杭州', '湖州'],
                    points: baselinePts,
                  ),
                ],
              '34' => [
                  _pathJson(
                    distanceM: 606900,
                    durationS: 24030,
                    tolls: 239,
                    road: 'S1',
                    cities: ['杭州', '宣城'],
                    points: plan1Pts,
                  ),
                  _pathJson(
                    distanceM: 608000,
                    durationS: 24200,
                    tolls: 245,
                    road: 'S2',
                    cities: ['杭州', '芜湖'],
                    points: plan2Pts,
                  ),
                ],
              '36' => [
                  _pathJson(
                    distanceM: 610000,
                    durationS: 24600,
                    tolls: 255,
                    road: 'S3',
                    cities: ['杭州', '马鞍山'],
                    points: plan3Pts,
                  ),
                ],
              '35' => [
                  _pathJson(
                    distanceM: 625000,
                    tollDistanceM: 91,
                    durationS: 42000,
                    tolls: 20,
                    road: 'G104',
                    cities: ['杭州'],
                    points: baselinePts,
                  ),
                ],
              _ => <Map<String, dynamic>>[],
            },
          },
        });
      }

      if (path == '/v3/place/around') {
        final loc = qp['location']!;
        if (loc.endsWith('30.050000')) {
          return _jsonOk({
            'status': '1',
            'infocode': '10000',
            'pois': [
              {
                'id': 'SA_PIN',
                'name': '太湖服务区(往西)',
                'location': '120.260000,30.048000',
                'address': 'S1',
              }
            ],
          });
        }
        if (loc.endsWith('30.150000')) {
          return _jsonOk({
            'status': '1',
            'infocode': '10000',
            'pois': [
              {
                'id': 'SA_FAIL',
                'name': '芜湖服务区',
                'location': '120.260000,30.148000',
                'address': 'S3',
              }
            ],
          });
        }
        return _jsonOk({'status': '1', 'infocode': '10000', 'pois': []});
      }

      throw StateError('Unexpected $path');
    });

    await tester.pumpWidget(
      MaterialApp(
        home: HomePage(
          store: store,
          launcher: launcher,
          plannerFactory: (key, config) => TripPlanner(
            AmapApi(AmapClient(key: key, httpClient: mock, sleep: (_) async {})),
            config: config,
            now: () => DateTime(2026, 12, 11, 14, 30),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.widgetWithText(TextField, '起点'), '杭州东站');
    await tester.enterText(find.widgetWithText(TextField, '终点'), '合肥南站');
    await tester.tap(find.text('开始比价'));
    await tester.pumpAndSettle();

    expect(find.textContaining('高德默认最优基准：总里程 606.6 km | 总过路费 ¥342'), findsOneWidget);
    expect(find.textContaining('途经服务区：太湖服务区(往西)'), findsOneWidget);
    expect(find.text('验收双数：总里程 606.9 km | 总过路费 ¥239'), findsOneWidget);

    await tester.ensureVisible(find.text('复制服务区名'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('复制服务区名'));
    await tester.pumpAndSettle();
    expect(clipboardText, '太湖服务区(往西)');

    await tester.ensureVisible(find.text('拉起高德导航'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('拉起高德导航'));
    await tester.pumpAndSettle();
    expect(launchedUris, hasLength(1));
    expect(launchedUris.single.scheme, 'amapuri');
    expect(launchedUris.single.queryParameters['vianames'], '太湖服务区(往西)');

    await tester.scrollUntilVisible(find.text('分歧段无可用服务区'), 300);
    expect(find.text('分歧段无可用服务区'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('回环验证未通过（尝试 1 次）'), 300);
    expect(find.text('回环验证未通过（尝试 1 次）'), findsOneWidget);

    await tester.scrollUntilVisible(find.textContaining('不走高速参考：625.0 km'), 300);
    expect(find.textContaining('不走高速参考：625.0 km | 700 分钟 | 过路费 ¥20'), findsOneWidget);
  });

  testWidgets('persists energy cost, carType, and plate and displays net savings breakdown', (tester) async {
    SharedPreferences.setMockInitialValues({
      'amap_web_api_key': 'test-web-key',
      'hourly_rate': 60.0,
      'energy_cost_per_km': 0.6,
      'car_type': 1,
      'plate': '浙AD12345',
    });
    final store = SettingsStore();
    PlannerConfig? capturedConfig;

    final baselinePts = [
      for (var i = 0; i <= 25; i++) LngLat(120.0 + i * 0.02, 30.0),
    ];
    final planPts = [
      const LngLat(120.0, 30.0),
      for (var i = 2; i <= 23; i++) LngLat(120.0 + i * 0.02, 30.05),
      const LngLat(120.5, 30.0),
    ];

    final mock = MockClient((req) async {
      final path = req.url.path;
      final qp = req.url.queryParameters;
      if (path == '/v3/geocode/geo') {
        final loc = qp['address'] == '杭州东站'
            ? '120.000000,30.000000'
            : '120.500000,30.000000';
        return _jsonOk({
          'status': '1',
          'infocode': '10000',
          'geocodes': [
            {'level': '兴趣点', 'location': loc}
          ],
        });
      }
      if (path == '/v5/direction/driving') {
        if (qp.containsKey('waypoints')) {
          return _jsonOk({
            'status': '1',
            'infocode': '10000',
            'route': {
              'paths': [
                _pathJson(
                  distanceM: 630000,
                  durationS: 23400,
                  tolls: 240,
                  road: 'S1',
                  cities: ['杭州', '宣城'],
                  points: planPts,
                ),
              ],
            },
          });
        }
        if (qp['strategy'] == '32') {
          return _jsonOk({
            'status': '1',
            'infocode': '10000',
            'route': {
              'paths': [
                _pathJson(
                  distanceM: 600000,
                  durationS: 22800,
                  tolls: 340,
                  road: 'G25',
                  cities: ['杭州', '湖州'],
                  points: baselinePts,
                ),
              ],
            },
          });
        }
        if (qp['strategy'] == '34' && !qp.containsKey('avoidpolygons')) {
          return _jsonOk({
            'status': '1',
            'infocode': '10000',
            'route': {
              'paths': [
                _pathJson(
                  distanceM: 630000, // +30 km -> +18 yuan energy, toll saves 100 -> net 82
                  durationS: 23400,
                  tolls: 240,
                  road: 'S1',
                  cities: ['杭州', '宣城'],
                  points: planPts,
                ),
              ],
            },
          });
        }
        return _jsonOk({
          'status': '1',
          'infocode': '10000',
          'route': {'paths': <Map<String, dynamic>>[]},
        });
      }
      return _jsonOk({'status': '1', 'infocode': '10000', 'pois': []});
    });

    await tester.pumpWidget(
      MaterialApp(
        home: HomePage(
          store: store,
          plannerFactory: (key, config) {
            capturedConfig = config;
            return TripPlanner(
              AmapApi(AmapClient(key: key, httpClient: mock, sleep: (_) async {})),
              config: config,
              now: () => DateTime(2026, 12, 11, 14, 30),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('能耗 ¥0.60/km'), findsOneWidget);
    expect(find.text('纯电车'), findsOneWidget);
    expect(find.text('浙AD12345'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, '起点'), '杭州东站');
    await tester.enterText(find.widgetWithText(TextField, '终点'), '合肥南站');
    await tester.tap(find.text('开始比价'));
    await tester.pumpAndSettle();

    expect(capturedConfig?.energyCostPerKm, 0.6);
    expect(capturedConfig?.carType, CarType.electric);
    expect(capturedConfig?.plate, '浙AD12345');
    expect(find.text('方案 1 · 净省 ¥82'), findsOneWidget);
    expect(find.textContaining('过路费省 ¥100 · 能耗多 ¥18'), findsOneWidget);
  });

  testWidgets('settings page saves energy preset, car type, and uppercase plate', (tester) async {
    SharedPreferences.setMockInitialValues({
      'amap_web_api_key': 'test-web-key',
      'hourly_rate': 60.0,
    });
    final store = SettingsStore();

    await tester.pumpWidget(MaterialApp(home: HomePage(store: store)));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();

    final settingsScrollable = find.byType(Scrollable).last;
    await tester.scrollUntilVisible(
      find.text('燃油 ¥0.60'),
      300,
      scrollable: settingsScrollable,
    );
    await tester.tap(find.text('燃油 ¥0.60'));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('插电混动'),
      300,
      scrollable: settingsScrollable,
    );
    await tester.tap(find.text('插电混动'));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('保存设置'),
      300,
      scrollable: settingsScrollable,
    );
    await tester.enterText(find.widgetWithText(TextField, '车牌号（可选）'), '浙a88888');
    await tester.tap(find.text('保存设置'));
    await tester.pumpAndSettle();

    final saved = await store.load();
    expect(saved.energyCostPerKm, closeTo(0.6, 1e-6));
    expect(saved.carType, CarType.plugInHybrid);
    expect(saved.plate, '浙A88888');

    expect(find.text('能耗 ¥0.60/km'), findsOneWidget);
    expect(find.text('插电混动'), findsOneWidget);
    expect(find.text('浙A88888'), findsOneWidget);
  });

  testWidgets('auto-locates origin on launch, suggests destination tips with distance, and skips geocode', (tester) async {
    SharedPreferences.setMockInitialValues({
      'amap_web_api_key': 'test-web-key',
      'hourly_rate': 60.0,
    });
    final store = SettingsStore();

    final seenPaths = <String>[];
    String? capturedOriginParam;
    String? capturedDestId;
    Uri? tipsUri;

    final mock = MockClient((req) async {
      seenPaths.add(req.url.path);
      final qp = req.url.queryParameters;
      if (req.url.path == '/v3/assistant/coordinate/convert') {
        return _jsonOk({
          'status': '1',
          'infocode': '10000',
          'locations': '120.212346,30.290780',
        });
      }
      if (req.url.path == '/v3/geocode/regeo') {
        return _jsonOk({
          'status': '1',
          'infocode': '10000',
          'regeocode': {
            'formatted_address': '浙江省杭州市上城区彭埠街道杭州东站',
            'addressComponent': {
              'province': '浙江省',
              'city': '杭州市',
              'citycode': '0571',
              'district': '上城区',
              'township': '彭埠街道',
              'adcode': '330102',
              'streetNumber': {'street': '天城路', 'number': '1号'},
              'building': {'name': <Object?>[], 'type': <Object?>[]},
              'neighborhood': {'name': <Object?>[], 'type': <Object?>[]},
            },
            'aois': [
              {'id': 'B023B08WDR', 'name': '杭州东站', 'distance': '0'}
            ],
            'pois': <Object?>[],
          },
        });
      }
      if (req.url.path == '/v3/assistant/inputtips') {
        tipsUri = req.url;
        return _jsonOk({
          'status': '1',
          'infocode': '10000',
          'tips': [
            {
              'id': <Object?>[],
              'name': '宁波站',
              'location': <Object?>[],
              'district': <Object?>[],
              'address': <Object?>[],
            },
            {
              'id': 'B023E0YC7M',
              'name': '宁波站',
              'location': '121.536631,29.861949',
              'district': '浙江省宁波市海曙区',
              'address': '南站东路19号',
              'adcode': '330203',
              'typecode': '150200',
            },
          ],
        });
      }
      if (req.url.path == '/v5/direction/driving') {
        capturedOriginParam ??= qp['origin'];
        capturedDestId ??= qp['destination_id'];
        if (qp['strategy'] == '32' && !qp.containsKey('avoidpolygons')) {
          return _jsonOk({
            'status': '1',
            'infocode': '10000',
            'route': {
              'paths': [
                _pathJson(
                  distanceM: 155000,
                  durationS: 7200,
                  tolls: 68,
                  road: 'G92',
                  cities: ['杭州', '宁波'],
                  points: const [
                    LngLat(120.212346, 30.290780),
                    LngLat(121.536631, 29.861949),
                  ],
                ),
              ],
            },
          });
        }
        return _jsonOk({
          'status': '1',
          'infocode': '10000',
          'route': {'paths': <Map<String, dynamic>>[]},
        });
      }
      throw StateError('Unexpected ${req.url.path}');
    });

    final locationProvider = _FakeLocationProvider(
      onGetPosition: (_, __) async => const DevicePosition(
        wgs84: LngLat(120.2078, 30.2932),
        accuracyM: 15,
      ),
    );
    AmapApi buildApi(String key) =>
        AmapApi(AmapClient(key: key, httpClient: mock, sleep: (_) async {}));

    await tester.pumpWidget(
      MaterialApp(
        home: HomePage(
          store: store,
          apiFactory: buildApi,
          plannerFactory: (key, config) => TripPlanner(
            buildApi(key),
            config: config,
            now: () => DateTime(2026, 12, 31, 10, 0),
          ),
          locationProvider: locationProvider,
          tipDebounceDuration: const Duration(milliseconds: 50),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Startup auto-locate populated origin field cleanly.
    final fromField =
        tester.widget<TextField>(find.widgetWithText(TextField, '起点'));
    expect(fromField.controller?.text, '杭州东站');
    expect(find.text('已自动定位当前位置'), findsOneWidget);

    // Focus destination and type partial query -> triggers debounced inputtips with city/location bias.
    await tester.tap(find.widgetWithText(TextField, '终点'));
    await tester.pump();
    await tester.enterText(find.widgetWithText(TextField, '终点'), '宁波');
    await tester.pump(const Duration(milliseconds: 80));
    await tester.pumpAndSettle();

    expect(tipsUri?.queryParameters['city'], '0571');
    expect(tipsUri?.queryParameters['location'], '120.212346,30.290780');
    expect(find.text('宁波站'), findsOneWidget);
    expect(find.text('浙江省宁波市海曙区 · 南站东路19号'), findsOneWidget);
    expect(find.textContaining('km'), findsWidgets);

    // Select suggestion and run search -> skips /v3/geocode/geo completely.
    await tester.tap(find.text('宁波站'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('开始比价'));
    await tester.pumpAndSettle();

    expect(seenPaths.where((p) => p == '/v3/geocode/geo'), isEmpty);
    expect(capturedOriginParam, '120.212346,30.290780');
    expect(capturedDestId, 'B023E0YC7M');
    expect(find.textContaining('高德默认最优基准：总里程 155.0 km | 总过路费 ¥68'), findsOneWidget);
  });

  testWidgets('swap preserves location tag and manual locate errors offer settings actions', (tester) async {
    SharedPreferences.setMockInitialValues({
      'amap_web_api_key': 'test-web-key',
      'hourly_rate': 60.0,
    });
    final store = SettingsStore();

    var phase = 0;
    final locationProvider = _FakeLocationProvider(
      onGetPosition: (_, __) async {
        phase++;
        if (phase == 1) {
          return const DevicePosition(wgs84: LngLat(120.2078, 30.2932));
        }
        if (phase == 2) {
          throw const DeviceLocationException(
            DeviceLocationErrorCode.serviceDisabled,
            '系统定位服务未开启',
          );
        }
        throw const DeviceLocationException(
          DeviceLocationErrorCode.permissionDeniedForever,
          '定位权限已被拒绝，请在系统设置中开启',
        );
      },
    );

    final mock = MockClient((req) async {
      if (req.url.path == '/v3/assistant/coordinate/convert') {
        return _jsonOk({
          'status': '1',
          'infocode': '10000',
          'locations': '120.212346,30.290780',
        });
      }
      if (req.url.path == '/v3/geocode/regeo') {
        return _jsonOk({
          'status': '1',
          'infocode': '10000',
          'regeocode': {
            'formatted_address': '浙江省杭州市上城区杭州东站',
            'addressComponent': {
              'province': '浙江省',
              'city': '杭州市',
              'citycode': '0571',
              'district': '上城区',
              'township': '彭埠街道',
              'adcode': '330102',
              'streetNumber': {'street': '天城路', 'number': '1号'},
              'building': {'name': <Object?>[], 'type': <Object?>[]},
              'neighborhood': {'name': <Object?>[], 'type': <Object?>[]},
            },
            'aois': [
              {'id': 'B023B08WDR', 'name': '杭州东站', 'distance': '0'}
            ],
            'pois': <Object?>[],
          },
        });
      }
      return _jsonOk({'status': '1', 'infocode': '10000', 'tips': <Object?>[]});
    });

    await tester.pumpWidget(
      MaterialApp(
        home: HomePage(
          store: store,
          apiFactory: (key) => AmapApi(
            AmapClient(key: key, httpClient: mock, sleep: (_) async {}),
          ),
          locationProvider: locationProvider,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('已自动定位当前位置'), findsOneWidget);

    // Swap moves located origin to destination.
    await tester.tap(find.byTooltip('交换起终点'));
    await tester.pumpAndSettle();

    final fromField =
        tester.widget<TextField>(find.widgetWithText(TextField, '起点'));
    final toField =
        tester.widget<TextField>(find.widgetWithText(TextField, '终点'));
    expect(fromField.controller?.text, '');
    expect(toField.controller?.text, '杭州东站');
    expect(find.text('已自动定位当前位置'), findsOneWidget);

    // Manual locate when service disabled -> shows 去开启 action.
    await tester.tap(find.byTooltip('定位当前位置'));
    await tester.pumpAndSettle();
    expect(find.text('系统定位服务未开启'), findsOneWidget);
    await tester.tap(find.text('去开启'));
    await tester.pumpAndSettle();
    expect(locationProvider.openedLocationSettings, 1);

    // Manual locate when permission denied forever -> shows 去设置 action.
    await tester.tap(find.byTooltip('定位当前位置'));
    await tester.pumpAndSettle();
    expect(find.text('定位权限已被拒绝，请在系统设置中开启'), findsOneWidget);
    await tester.tap(find.text('去设置'));
    await tester.pumpAndSettle();
    expect(locationProvider.openedAppSettings, 1);
  });

  testWidgets('PlanCard renders 含城区高架 badge and 途经点 copy for expressway anchor', (tester) async {
    final hybridPath = RoutePath(
      strategy: DrivingStrategy.recommended,
      fromExpresswayProbe: true,
      distanceM: 396000,
      durationS: 16560,
      tolls: 155,
      tollDistanceM: 263500,
      steps: const [
        RouteStep(
          roadName: '金城快速路',
          distanceM: 12000,
          tolls: 0,
          cities: ['苏州市', '无锡市', '常州市', '无锡市', '常州市', '滁州市'],
          points: [LngLat(121.0, 31.5), LngLat(117.6, 32.2)],
        ),
      ],
    );
    const expressVia = ServiceArea(
      id: 'EXP:120.452524,31.552734',
      name: '金城快速路(主线)',
      location: LngLat(120.452524, 31.552734),
      address: '金城快速路',
      isExpresswayAnchor: true,
    );
    final plan = PlanResult(
      Evaluation(
        path: hybridPath,
        savedYuan: 102,
        savedTollYuan: 89,
        extraEnergyYuan: -13,
        extraMinutes: 5,
        generalizedCost: 560,
        verdict: Verdict.worthIt,
      ),
      Pinned(const [expressVia], hybridPath),
    );

    final launched = <Uri>[];
    final launcher = AmapLauncher(
      canLaunch: (uri) async => uri.scheme == 'amapuri',
      launch: (uri) async {
        launched.add(uri);
        return true;
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PlanCard(
              index: 1,
              plan: plan,
              origin: const Place('沙溪古镇', LngLat(121.063683, 31.565122)),
              destination: const Place('三甲村', LngLat(117.608013, 32.279739)),
              launcher: launcher,
              onFeedback: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('含城区高架'), findsOneWidget);
    expect(find.textContaining('策略「高架混跑」'), findsOneWidget);
    expect(find.text('走廊：苏州市 → 无锡市 → 常州市 → 滁州市'), findsOneWidget);
    expect(find.text('途经点：金城快速路(主线)'), findsOneWidget);
    expect(find.text('复制途经点'), findsOneWidget);

    await tester.tap(find.text('拉起高德导航'));
    await tester.pumpAndSettle();
    expect(launched, hasLength(1));
    expect(launched.single.queryParameters['vianames'], '金城快速路(主线)');
  });
}
