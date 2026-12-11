import 'package:http/http.dart' as http;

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
  }) {
    throw UnimplementedError();
  }

  final Duration minInterval;
  final Duration retryDelay;
  final int maxRetries;
  final ResponseRecorder? recorder;

  /// 实际发出的 HTTP 请求数，重试也计入。
  int get requestCount => throw UnimplementedError();

  /// 发出 GET 请求，返回 `status` 为 `"1"` 的 JSON。
  ///
  /// [path] 形如 `/v5/direction/driving`。失败时抛出 `AmapError`。
  Future<Map<String, dynamic>> get(String path, Map<String, String> query) =>
      throw UnimplementedError();

  void close() => throw UnimplementedError();
}
