import 'dart:convert';

import 'package:amap_toll_saver/amap_launcher.dart';
import 'package:amap_toll_saver/pages/home_page.dart';
import 'package:amap_toll_saver/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:toll_engine/toll_engine.dart';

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
                  _pathJson(
                    distanceM: 606900,
                    durationS: 24030,
                    tolls: 239,
                    road: 'S1',
                    cities: ['杭州', '宣城'],
                    points: plan1Pts,
                  ),
                ],
              '1' => [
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

    expect(find.textContaining('高德首推基准：总里程 606.6 km | 总过路费 ¥342'), findsOneWidget);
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
}
