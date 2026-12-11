import 'dart:math' as math;

import '../amap/amap_api.dart';
import '../amap/amap_error.dart';
import '../route.dart';
import 'divergence.dart';
import 'evaluate.dart';
import 'pinning.dart';

final class PlannerConfig {
  const PlannerConfig({
    this.hourlyRate = 60,
    this.maxPlans = 3,
    this.maxVerifyAttempts = 3,
    this.searchRadiusM = 50000,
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
    required this.nonHighwayReference,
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

  /// 最快的非高速路线，只作「不走高速要多花多久」的参考。
  final RoutePath? nonHighwayReference;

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
  TripPlanner(
    this.api, {
    this.config = const PlannerConfig(),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final AmapApi api;
  final PlannerConfig config;
  final DateTime Function() _now;

  /// 先定位 [from] 和 [to]，再调用 [planBetween]。
  Future<TripReport> plan(
    String from,
    String to, {
    ProgressCallback? onProgress,
  }) async {
    final startCount = api.client.requestCount;
    onProgress?.call('正在定位起点与终点...');
    final origin = await api.locate(from);
    final destination = await api.locate(to);
    return _planBetween(
      origin,
      destination,
      startCount: startCount,
      onProgress: onProgress,
    );
  }

  Future<TripReport> planBetween(
    Place origin,
    Place destination, {
    ProgressCallback? onProgress,
  }) {
    return _planBetween(
      origin,
      destination,
      startCount: api.client.requestCount,
      onProgress: onProgress,
    );
  }

  Future<TripReport> _planBetween(
    Place origin,
    Place destination, {
    required int startCount,
    ProgressCallback? onProgress,
  }) async {
    final strategies = DrivingStrategy.values;
    final allPaths = <RoutePath>[];
    var recommendedPaths = const <RoutePath>[];

    for (var i = 0; i < strategies.length; i++) {
      final strategy = strategies[i];
      onProgress?.call('正在枚举策略 ${i + 1}/${strategies.length}（${strategy.label}）...');
      final paths = await api.driving(origin.location, destination.location, strategy);
      if (strategy == DrivingStrategy.recommended) {
        recommendedPaths = paths;
      }
      allPaths.addAll(paths);
    }

    if (recommendedPaths.isEmpty) {
      throw const AmapFailure('', '未找到驾车路线');
    }

    final baseline = recommendedPaths.first;
    final deduped = dedupe(allPaths);

    final nonHighwayCandidates = deduped
        .where((p) => p.isNonHighway && p.fingerprint != baseline.fingerprint)
        .toList()
      ..sort((a, b) => a.durationS.compareTo(b.durationS));
    final nonHighwayReference =
        nonHighwayCandidates.isEmpty ? null : nonHighwayCandidates.first;

    final selected = evaluate(
      baseline: baseline,
      routes: deduped,
      hourlyRate: config.hourlyRate,
    )
        .where((e) => e.verdict != Verdict.notWorth)
        .take(config.maxPlans)
        .toList();

    final plans = <PlanResult>[];
    for (var i = 0; i < selected.length; i++) {
      final eval = selected[i];
      final pinning = await _pinPlan(
        origin: origin,
        destination: destination,
        baseline: baseline,
        target: eval.path,
        planIndex: i + 1,
        planTotal: selected.length,
        onProgress: onProgress,
      );
      plans.add(PlanResult(eval, pinning));
    }

    return TripReport(
      origin: origin,
      destination: destination,
      baseline: baseline,
      plans: plans,
      nonHighwayReference: nonHighwayReference,
      requestCount: api.client.requestCount - startCount,
      computedAt: _now(),
    );
  }

  Future<Pinning> _pinPlan({
    required Place origin,
    required Place destination,
    required RoutePath baseline,
    required RoutePath target,
    required int planIndex,
    required int planTotal,
    ProgressCallback? onProgress,
  }) async {
    onProgress?.call('正在为方案 $planIndex/$planTotal 搜索分歧段服务区...');
    final segments = divergentSegments(target.polyline, baseline.polyline);
    final rankedPerSegment = <List<ServiceArea>>[];

    for (final segment in segments) {
      final samples = samplePoints(target.polyline, segment);
      final rawAreas = <ServiceArea>[];
      for (final sample in samples) {
        final found = await api.serviceAreasAround(
          sample,
          radiusM: config.searchRadiusM,
        );
        rawAreas.addAll(found);
      }
      final ranked = rankServiceAreas(
        rawAreas,
        candidate: target.polyline,
        baseline: baseline.polyline,
      );
      if (ranked.isNotEmpty) {
        rankedPerSegment.add(ranked);
      }
    }

    if (rankedPerSegment.isEmpty) {
      return const NoServiceArea();
    }

    final maxRankedLen = rankedPerSegment.map((l) => l.length).reduce(math.max);
    final maxRounds = math.min(config.maxVerifyAttempts, maxRankedLen);
    final triedTuples = <String>{};
    var attemptsMade = 0;

    for (var round = 0; round < maxRounds; round++) {
      final seenIds = <String>{};
      final vias = <ServiceArea>[];
      for (final ranked in rankedPerSegment) {
        final pick = ranked[round < ranked.length ? round : ranked.length - 1];
        if (seenIds.add(pick.id)) {
          vias.add(pick);
        }
      }
      vias.sort((a, b) => target.polyline
          .nearest(a.location)
          .index
          .compareTo(target.polyline.nearest(b.location).index));

      final tupleKey = vias.map((v) => v.id).join(',');
      if (!triedTuples.add(tupleKey)) {
        continue;
      }

      attemptsMade++;
      onProgress?.call('正在回环验证方案 $planIndex/$planTotal（第 $attemptsMade 次）...');
      final verifyPaths = await api.driving(
        origin.location,
        destination.location,
        DrivingStrategy.recommended,
        waypoints: [for (final v in vias) v.location],
      );

      if (verifyPaths.isNotEmpty && reproduces(verifyPaths.first, target)) {
        return Pinned(vias, verifyPaths.first);
      }
    }

    return VerifyFailed(attemptsMade);
  }
}
