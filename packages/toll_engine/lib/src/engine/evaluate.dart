import '../route.dart';

/// 一条路线相对基准路线的结论。
enum Verdict {
  /// 省钱且不比基准慢。
  fasterAndCheaper,

  /// 省钱但更慢，折合时薪不低于用户时薪。
  worthIt,

  /// 不省钱，或者折合时薪低于用户时薪。
  notWorth,
}

final class Evaluation {
  const Evaluation({
    required this.path,
    required this.savedYuan,
    required this.extraMinutes,
    required this.generalizedCost,
    required this.verdict,
  });

  final RoutePath path;

  /// 基准过路费减本路线过路费，负数表示更贵。
  final double savedYuan;

  /// 本路线耗时减基准耗时，负数表示更快。
  final double extraMinutes;

  /// `过路费 + 分钟数 × 时薪 ÷ 60`，排序只看这一个数。
  final double generalizedCost;
  final Verdict verdict;

  /// 折合时薪 `省下金额 ÷ 多花分钟 × 60`。不更慢时为 null。
  double? get yuanPerHour =>
      extraMinutes > 0 ? savedYuan / extraMinutes * 60 : null;
}

/// 按 [RoutePath.fingerprint] 去重，保留最先出现的。
List<RoutePath> dedupe(Iterable<RoutePath> routes) => throw UnimplementedError();

/// 评估 [routes] 里除基准和免费路线以外的每条路线，按综合成本升序返回。
///
/// [routes] 应已去重。和 [baseline] 指纹相同的路线、过路费为 0 的路线不在结果里。
List<Evaluation> evaluate({
  required RoutePath baseline,
  required Iterable<RoutePath> routes,
  required double hourlyRate,
}) =>
    throw UnimplementedError();
