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
    double? savedTollYuan,
    this.extraEnergyYuan = 0,
    required this.extraMinutes,
    required this.generalizedCost,
    required this.verdict,
  }) : savedTollYuan = savedTollYuan ?? savedYuan;

  final RoutePath path;

  /// 净省金额：`savedTollYuan - extraEnergyYuan`。未计油电成本时与 [savedTollYuan] 相同。
  final double savedYuan;

  /// 基准过路费减本路线过路费，负数表示过路费更贵。
  final double savedTollYuan;

  /// 相对基准多跑里程对应的油/电费（元），负数表示更短更省油电。
  final double extraEnergyYuan;

  /// 本路线耗时减基准耗时，负数表示更快。
  final double extraMinutes;

  /// `过路费 + 公里数 × 每公里能耗成本 + 分钟数 × 时薪 ÷ 60`，排序只看这一个数。
  final double generalizedCost;
  final Verdict verdict;

  /// 折合时薪 `净省金额 ÷ 多花分钟 × 60`。不更慢时为 null。
  double? get yuanPerHour =>
      extraMinutes > 0 ? savedYuan / extraMinutes * 60 : null;
}

/// 按 [RoutePath.fingerprint] 去重，保留最先出现的。
List<RoutePath> dedupe(Iterable<RoutePath> routes) {
  final seen = <String>{};
  final result = <RoutePath>[];
  for (final route in routes) {
    if (seen.add(route.fingerprint)) {
      result.add(route);
    }
  }
  return result;
}

/// 评估 [routes] 里除基准和非高速路线以外的每条路线，按综合成本升序返回。
///
/// [routes] 应已去重。和 [baseline] 指纹相同的路线、[RoutePath.isNonHighway] 为真的路线不在结果里。
/// 若基准路线没有无法规避的限行（`!baseline.restricted`），也会排除 `path.restricted` 路线。
List<Evaluation> evaluate({
  required RoutePath baseline,
  required Iterable<RoutePath> routes,
  required double hourlyRate,
  double energyCostPerKm = 0,
}) {
  final baselineFp = baseline.fingerprint;
  final energyRate = energyCostPerKm < 0 ? 0.0 : energyCostPerKm;
  final evals = <Evaluation>[];

  for (final path in routes) {
    if (path.isNonHighway || path.fingerprint == baselineFp) {
      continue;
    }
    if (!baseline.restricted && path.restricted) {
      continue;
    }
    final savedTollYuan = baseline.tolls - path.tolls;
    final extraEnergyYuan =
        (path.distanceM - baseline.distanceM) / 1000.0 * energyRate;
    final savedYuan = savedTollYuan - extraEnergyYuan;
    final extraMinutes = path.durationMin - baseline.durationMin;
    final generalizedCost = path.tolls +
        (path.distanceM / 1000.0) * energyRate +
        path.durationMin * hourlyRate / 60;

    final Verdict verdict;
    if (savedYuan > 0 && extraMinutes <= 0) {
      verdict = Verdict.fasterAndCheaper;
    } else if (savedYuan > 0 &&
        extraMinutes > 0 &&
        (savedYuan / extraMinutes * 60) >= hourlyRate) {
      verdict = Verdict.worthIt;
    } else {
      verdict = Verdict.notWorth;
    }

    evals.add(Evaluation(
      path: path,
      savedYuan: savedYuan,
      savedTollYuan: savedTollYuan,
      extraEnergyYuan: extraEnergyYuan,
      extraMinutes: extraMinutes,
      generalizedCost: generalizedCost,
      verdict: verdict,
    ));
  }

  evals.sort((a, b) {
    final byCost = a.generalizedCost.compareTo(b.generalizedCost);
    if (byCost != 0) return byCost;
    final bySaved = b.savedYuan.compareTo(a.savedYuan);
    if (bySaved != 0) return bySaved;
    return a.extraMinutes.compareTo(b.extraMinutes);
  });

  return evals;
}
