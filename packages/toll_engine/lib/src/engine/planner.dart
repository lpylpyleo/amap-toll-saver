import '../amap/amap_api.dart';
import '../route.dart';
import 'evaluate.dart';
import 'pinning.dart';

final class PlannerConfig {
  const PlannerConfig({
    this.hourlyRate = 60,
    this.maxPlans = 3,
    this.maxVerifyAttempts = 3,
    this.searchRadiusM = 5000,
  });

  /// 用户时薪（元/小时）。
  final double hourlyRate;

  /// 最多给几个省钱方案找服务区。
  final int maxPlans;

  /// 每个方案最多做几次回环验证。
  final int maxVerifyAttempts;
  final int searchRadiusM;
}

final class PlanResult {
  const PlanResult(this.evaluation, this.pinning);

  final Evaluation evaluation;
  final Pinning pinning;
}

final class TripReport {
  const TripReport({
    required this.origin,
    required this.destination,
    required this.baseline,
    required this.plans,
    required this.tollFreeReference,
    required this.requestCount,
    required this.computedAt,
  });

  final Place origin;
  final Place destination;

  /// `strategy=32` 的 `paths[0]`，等于高德 App 默认首推。
  final RoutePath baseline;

  /// 判定为 [Verdict.fasterAndCheaper] 或 [Verdict.worthIt] 的方案，按综合成本升序，最多
  /// [PlannerConfig.maxPlans] 个。空列表表示首推路线已经最划算。
  final List<PlanResult> plans;

  /// 最快的免费路线，只作「不走高速要多花多久」的参考。
  final RoutePath? tollFreeReference;

  /// 本次比价发出的 HTTP 请求数。
  final int requestCount;

  /// 计算时间。出发时路况变了，数字会和高德 App 对不上。
  final DateTime computedAt;
}

typedef ProgressCallback = void Function(String message);

/// 比价流水线，步骤见 docs/DEV_PLAN.md 的「流水线步骤」。
///
/// 分歧段可能有多个。第 k 次验证从每个有服务区的分歧段各取排名第 k 的服务区（不够时取最后一个），
/// 按行进顺序作途经点。
final class TripPlanner {
  TripPlanner(this.api, {this.config = const PlannerConfig(), DateTime Function()? now});

  final AmapApi api;
  final PlannerConfig config;

  /// 先定位 [from] 和 [to]，再调用 [planBetween]。
  Future<TripReport> plan(String from, String to, {ProgressCallback? onProgress}) =>
      throw UnimplementedError();

  Future<TripReport> planBetween(
    Place origin,
    Place destination, {
    ProgressCallback? onProgress,
  }) =>
      throw UnimplementedError();
}
