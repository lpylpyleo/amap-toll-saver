import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:toll_engine/toll_engine.dart';

void main() {
  test('serializes concurrent calls with minInterval and injects key', () async {
    var clock = DateTime.utc(2026, 1, 1, 0, 0, 0);
    final starts = <DateTime>[];
    final recorded = <(String, Map<String, String>)>[];

    final mock = MockClient((request) async {
      expect(request.url.queryParameters['key'], 'secret-key');
      starts.add(clock);
      return http.Response('{"status":"1","infocode":"10000"}', 200);
    });

    final client = AmapClient(
      key: 'secret-key',
      httpClient: mock,
      minInterval: const Duration(milliseconds: 400),
      now: () => clock,
      sleep: (d) async {
        clock = clock.add(d);
      },
      recorder: (path, query, _) => recorded.add((path, query)),
    );

    await Future.wait([
      client.get('/v3/geocode/geo', {'address': 'A'}),
      client.get('/v3/geocode/geo', {'address': 'B'}),
      client.get('/v3/geocode/geo', {'address': 'C'}),
    ]);

    expect(client.requestCount, 3);
    expect(starts[1].difference(starts[0]), const Duration(milliseconds: 400));
    expect(starts[2].difference(starts[1]), const Duration(milliseconds: 400));
    expect(recorded, hasLength(3));
    expect(recorded.first.$2.containsKey('key'), isFalse);
  });

  test('retries RateLimited infocodes up to maxRetries then succeeds', () async {
    var clock = DateTime.utc(2026, 1, 1);
    final sleeps = <Duration>[];
    var calls = 0;

    final mock = MockClient((_) async {
      calls++;
      if (calls == 1) {
        return http.Response(
          jsonEncode({'status': '0', 'infocode': '10021', 'info': 'QPS 超限'}),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      if (calls == 2) {
        return http.Response(
          jsonEncode({'status': '0', 'infocode': '10004', 'info': '频次超限'}),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      return http.Response('{"status":"1","infocode":"10000"}', 200);
    });

    final client = AmapClient(
      key: 'k',
      httpClient: mock,
      minInterval: const Duration(milliseconds: 400),
      retryDelay: const Duration(milliseconds: 1500),
      maxRetries: 2,
      now: () => clock,
      sleep: (d) async {
        sleeps.add(d);
        clock = clock.add(d);
      },
    );

    final res = await client.get('/v5/direction/driving', {'strategy': '32'});
    expect(res['status'], '1');
    expect(client.requestCount, 3);
    expect(sleeps, const [
      Duration(milliseconds: 1500),
      Duration(milliseconds: 1500),
    ]);
  });

  test('throws QuotaExceeded and InvalidKey immediately without retrying', () async {
    for (final entry in {
      '10003': QuotaExceeded,
      '10044': QuotaExceeded,
      '10001': InvalidKey,
      '10009': InvalidKey,
      '10999': AmapFailure,
    }.entries) {
      var calls = 0;
      final client = AmapClient(
        key: 'k',
        httpClient: MockClient((_) async {
          calls++;
          return http.Response(
            jsonEncode({'status': '0', 'infocode': entry.key, 'info': 'err'}),
            200,
          );
        }),
        sleep: (_) async {},
      );

      await expectLater(
        client.get('/v3/geocode/geo', {}),
        throwsA(predicate((e) => e.runtimeType == entry.value)),
      );
      expect(calls, 1, reason: 'infocode ${entry.key} should not retry');
    }
  });

  test('throws NetworkFailure on non-200 or malformed JSON', () async {
    final badStatus = AmapClient(
      key: 'k',
      httpClient: MockClient((_) async => http.Response('bad gateway', 502)),
    );
    await expectLater(
      badStatus.get('/v3/geocode/geo', {}),
      throwsA(isA<NetworkFailure>()),
    );

    final badJson = AmapClient(
      key: 'k',
      httpClient: MockClient((_) async => http.Response('not json', 200)),
    );
    await expectLater(
      badJson.get('/v3/geocode/geo', {}),
      throwsA(isA<NetworkFailure>()),
    );
  });
}
