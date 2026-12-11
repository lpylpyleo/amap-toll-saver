/// 和高德接口通信时的失败。只有 [RateLimited] 值得重试。
sealed class AmapError implements Exception {
  const AmapError(this.infocode, this.info);

  /// 按 `infocode` 分类。`10000` 表示成功，不应传进来。
  factory AmapError.fromInfocode(String infocode, String info) {
    return switch (infocode) {
      '10004' || '10014' || '10019' || '10020' || '10021' =>
        RateLimited(infocode, info),
      '10003' || '10010' || '10044' => QuotaExceeded(infocode, info),
      '10001' || '10009' || '10013' => InvalidKey(infocode, info),
      _ => AmapFailure(infocode, info),
    };
  }

  final String infocode;
  final String info;

  @override
  String toString() => '$runtimeType($infocode $info)';
}

/// 触发 QPS 限流，等待后重试。
final class RateLimited extends AmapError {
  const RateLimited(super.infocode, super.info);
}

/// 当日或当月额度用完，重试没有意义。
final class QuotaExceeded extends AmapError {
  const QuotaExceeded(super.infocode, super.info);
}

/// Key 无效、被回收，或者类型不是「Web 服务」。
final class InvalidKey extends AmapError {
  const InvalidKey(super.infocode, super.info);
}

/// 其余非成功的 `infocode`。
final class AmapFailure extends AmapError {
  const AmapFailure(super.infocode, super.info);
}

/// 网络不通、超时，或者返回的不是 JSON。[infocode] 为空字符串。
final class NetworkFailure extends AmapError {
  const NetworkFailure(String message) : super('', message);
}
