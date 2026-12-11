import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'amap_error.dart';

typedef Sleep = Future<void> Function(Duration duration);

/// 每次收到响应后调用。[query] 里不含 `key`。用于把真实响应存成测试样本。
typedef ResponseRecorder = void Function(
    String path, Map<String, String> query, String body);

/// 高德 Web 服务的 HTTP 客户端。
///
/// 所有请求串行发出，两次请求开始时间至少相隔 [minInterval]。
/// 限流错误等待 [retryDelay] 后重试，最多 [maxRetries] 次，其余错误直接抛出。
final class AmapClient {
  AmapClient({
    required String key,
    http.Client? httpClient,
    Uri? baseUri,
    this.minInterval = const Duration(milliseconds: 400),
    this.retryDelay = const Duration(milliseconds: 1500),
    this.maxRetries = 2,
    Sleep? sleep,
    DateTime Function()? now,
    this.recorder,
  })  : _key = key,
        _httpClient = httpClient ?? http.Client(),
        _ownsHttpClient = httpClient == null,
        _baseUri = baseUri ?? Uri.https('restapi.amap.com'),
        _sleep = sleep ?? Future<void>.delayed,
        _now = now ?? DateTime.now;

  final String _key;
  final http.Client _httpClient;
  final bool _ownsHttpClient;
  final Uri _baseUri;
  final Sleep _sleep;
  final DateTime Function() _now;

  final Duration minInterval;
  final Duration retryDelay;
  final int maxRetries;
  final ResponseRecorder? recorder;

  int _requestCount = 0;
  DateTime? _lastRequestAt;
  Future<void> _queue = Future<void>.value();

  /// 实际发出的 HTTP 请求数，重试也计入。
  int get requestCount => _requestCount;

  /// 发出 GET 请求，返回 `status` 为 `"1"` 的 JSON。
  ///
  /// [path] 形如 `/v5/direction/driving`。失败时抛出 `AmapError`。
  Future<Map<String, dynamic>> get(String path, Map<String, String> query) {
    final completer = Completer<Map<String, dynamic>>();
    _queue = _queue.then((_) async {
      try {
        completer.complete(await _executeWithRetry(path, query));
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<Map<String, dynamic>> _executeWithRetry(
    String path,
    Map<String, String> query,
  ) async {
    for (var attempt = 0; attempt <= maxRetries; attempt++) {
      final last = _lastRequestAt;
      if (last != null) {
        final elapsed = _now().difference(last);
        if (elapsed < minInterval) {
          await _sleep(minInterval - elapsed);
        }
      }

      _lastRequestAt = _now();
      _requestCount++;

      final cleanQuery = Map<String, String>.unmodifiable(query);
      final uri = _baseUri.replace(
        path: path,
        queryParameters: <String, String>{...cleanQuery, 'key': _key},
      );

      final http.Response response;
      try {
        response = await _httpClient
            .get(uri)
            .timeout(const Duration(seconds: 15));
      } catch (e) {
        throw NetworkFailure('$e');
      }

      if (response.statusCode != 200) {
        throw NetworkFailure('HTTP ${response.statusCode}');
      }

      final String body;
      try {
        body = utf8.decode(response.bodyBytes);
      } catch (_) {
        throw const NetworkFailure('响应不是合法 UTF-8 文本');
      }

      recorder?.call(path, cleanQuery, body);

      final Object? decoded;
      try {
        decoded = jsonDecode(body);
      } catch (e) {
        throw NetworkFailure('响应不是合法 JSON: $e');
      }
      if (decoded is! Map<String, dynamic>) {
        throw const NetworkFailure('响应不是合法 JSON 对象');
      }

      if (decoded['status']?.toString() == '1') {
        return decoded;
      }

      final infocode = decoded['infocode']?.toString() ?? '';
      final info = decoded['info']?.toString() ?? '未知错误';
      final error = AmapError.fromInfocode(infocode, info);

      if (error is RateLimited && attempt < maxRetries) {
        await _sleep(retryDelay);
        continue;
      }
      throw error;
    }
    throw const NetworkFailure('重试次数耗尽');
  }

  void close() {
    if (_ownsHttpClient) {
      _httpClient.close();
    }
  }
}
