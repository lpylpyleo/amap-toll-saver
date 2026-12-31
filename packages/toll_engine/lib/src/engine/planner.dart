import 'dart:math' as math;

import '../amap/amap_api.dart';
import '../amap/amap_error.dart';
import '../geo.dart';
import '../route.dart';
import 'divergence.dart';
import 'evaluate.dart';
import 'pinning.dart';
import 'probe.dart';

final class PlannerConfig {
  const PlannerConfig({
    this.hourlyRate = 60,
    this.energyCostPerKm = 0,
    this.carType = CarType.fuel,
    this.plate,
    this.enableAvoidProbe = true,
    this.enableExpresswayProbe = true,
    this.maxPlans = 3,
    this.maxVerifyAttempts = 4,
    this.searchRadiusM = 50000,
  });

  /// 用户时薪（元/小时）。
  final double hourlyRate;

  /// 每公里油/电成本（元/公里）。为 0 时仅比较过路费与耗时。
  final double energyCostPerKm;

  /// 车辆类型，透传给高德 `cartype`。
  final CarType carType;

  /// 可选车牌号，透传给高德 `plate` 用于判断限行。
  final String? plate;

  /// 是否在基础策略枚举后追加至多 2 次 `avoidpolygons` 主动探测，挖掘被去重隐藏的平行高速走廊。
  final bool enableAvoidProbe;

  /// 是否从 `strategy=35/36` 中提取免费城区高架/城市快速路，试算至多 2 次「高架 + 高速」混跑方案。
  final bool enableExpresswayProbe;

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
    this.recommendedFirst,
    required this.plans,
    required this.nonHighwayReference,
    required this.requestCount,
    required this.computedAt,
  });

  final Place origin;
  final Place destination;

  /// `strategy=32`（高德推荐）的高速备选中按综合成本选出的默认最优基准。
  final RoutePath baseline;

  /// `strategy=32` 原始返回的 `paths[0]`（当与 [baseline] 不同时可用于界面说明）。
  final RoutePath? recommendedFirst;

  /// 判定为 [Verdict.fasterAndCheaper] 或 [Verdict.worthIt] 的方案，按综合成本升序，最多
  /// [PlannerConfig.maxPlans] 个。空列表表示高德默认最优已经最划算。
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
/// 分歧段可能有多个。首次验证从每个有服务区的分歧段各取排名第 1 的服务区；若验证失败，
/// 且当前途经点已锚住自身区段、候选池里存在落在未覆盖分歧段内的备用服务区，则先补点再验证；
/// 否则轮换替换为下一档排名的服务区，避免反方向或非主线途经点拖累。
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
  }) =>
      planEndpoints(
        from: from,
        to: to,
        onProgress: onProgress,
      );

  /// 起终点可各自传入已定位/补全选中的 [Place]，未传入的一侧回退文本定位。
  Future<TripReport> planEndpoints({
    Place? origin,
    String? from,
    Place? destination,
    String? to,
    ProgressCallback? onProgress,
  }) async {
    final startCount = api.client.requestCount;
    final Place resolvedOrigin;
    final Place resolvedDestination;
    if (origin == null && destination == null) {
      onProgress?.call('正在定位起点与终点...');
      resolvedOrigin = await api.locate(from ?? '');
      resolvedDestination = await api.locate(to ?? '');
    } else {
      if (origin != null) {
        resolvedOrigin = origin;
      } else {
        onProgress?.call('正在定位起点...');
        resolvedOrigin = await api.locate(from ?? '');
      }
      if (destination != null) {
        resolvedDestination = destination;
      } else {
        onProgress?.call('正在定位终点...');
        resolvedDestination = await api.locate(to ?? '');
      }
    }
    return _planBetween(
      resolvedOrigin,
      resolvedDestination,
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
      final paths = await api.driving(
        origin.location,
        destination.location,
        strategy,
        originId: origin.poiId,
        destinationId: destination.poiId,
        carType: config.carType,
        plate: config.plate,
      );
      if (strategy == DrivingStrategy.recommended) {
        recommendedPaths = paths;
      }
      allPaths.addAll(paths);
    }

    if (recommendedPaths.isEmpty) {
      throw const AmapFailure('', '未找到驾车路线');
    }

    final recommendedFirst = recommendedPaths.first;
    final baseline = selectBaseline(
      recommendedPaths,
      hourlyRate: config.hourlyRate,
      energyCostPerKm: config.energyCostPerKm,
    );

    if (config.enableAvoidProbe && baseline.distanceM >= minProbeDistanceM) {
      await _probeParallelCorridors(
        origin: origin,
        destination: destination,
        baseline: baseline,
        allPaths: allPaths,
        onProgress: onProgress,
      );
    }

    if (config.enableExpresswayProbe) {
      await _probeUrbanExpressways(
        origin: origin,
        destination: destination,
        baseline: baseline,
        allPaths: allPaths,
        onProgress: onProgress,
      );
    }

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
      energyCostPerKm: config.energyCostPerKm,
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
      recommendedFirst: recommendedFirst.fingerprint == baseline.fingerprint
          ? null
          : recommendedFirst,
      plans: plans,
      nonHighwayReference: nonHighwayReference,
      requestCount: api.client.requestCount - startCount,
      computedAt: _now(),
    );
  }

  Future<void> _probeUrbanExpressways({
    required Place origin,
    required Place destination,
    required RoutePath baseline,
    required List<RoutePath> allPaths,
    ProgressCallback? onProgress,
  }) async {
    final sourceRoutes = allPaths.where(
      (p) =>
          p.strategy == DrivingStrategy.noHighway ||
          p.strategy == DrivingStrategy.lessToll,
    );
    final anchors = extractExpresswayAnchors(
      sourceRoutes,
      baseline: baseline.polyline,
      origin: origin.location,
      destination: destination.location,
      maxAnchors: 2,
    );
    for (final anchor in anchors) {
      onProgress?.call('正在探测城区高架混跑（${anchor.roadName}）...');
      try {
        final anchorVia = anchor.toVia();
        final paths = await api.driving(
          origin.location,
          destination.location,
          DrivingStrategy.recommended,
          waypoints: [anchor.location],
          fromExpresswayProbe: true,
          probeVia: anchorVia,
          originId: origin.poiId,
          destinationId: destination.poiId,
          carType: config.carType,
          plate: config.plate,
        );
        allPaths.addAll(paths);
      } on AmapFailure {
        // 单个高架锚点若因限行/施工无法通行，跳过而不中断主流程。
      }
    }
  }

  Future<void> _probeParallelCorridors({
    required Place origin,
    required Place destination,
    required RoutePath baseline,
    required List<RoutePath> allPaths,
    ProgressCallback? onProgress,
  }) async {
    Future<void> runProbe(List<List<LngLat>> polygons, String label) async {
      if (polygons.isEmpty) return;
      onProgress?.call('正在主动探测平行高速（$label）...');
      try {
        final paths = await api.driving(
          origin.location,
          destination.location,
          DrivingStrategy.highwayFirst,
          avoidPolygons: polygons,
          fromAvoidProbe: true,
          originId: origin.poiId,
          destinationId: destination.poiId,
          carType: config.carType,
          plate: config.plate,
        );
        allPaths.addAll(paths);
      } on AmapFailure {
        // 避让区域可能封死全部通道导致单次探测无路，跳过该探测而不中断主流程。
      }
    }

    final probe1 = buildCorridorBarrier(
      baseline.polyline,
      origin: origin.location,
      destination: destination.location,
    );
    await runProbe(probe1, '封锁首推走廊');

    final baselineFp = baseline.fingerprint;
    final altPolylines = dedupe(allPaths)
        .where((p) => !p.isNonHighway && p.fingerprint != baselineFp)
        .map((p) => p.polyline)
        .toList();
    if (altPolylines.isEmpty) return;

    final probe2 = buildCombinedBarrier(
      baseline: baseline.polyline,
      alternatives: altPolylines,
      origin: origin.location,
      destination: destination.location,
    );
    if (probe2.length > probe1.length) {
      await runProbe(probe2, '联合封锁前排走廊');
    }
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
    onProgress?.call('正在为方案 $planIndex/$planTotal 搜索分歧段途经点...');
    final segments = divergentSegments(target.polyline, baseline.polyline);
    final rankedPerSegment = <List<ServiceArea>>[];
    final allRawAreas = <ServiceArea>[];
    final allExpresswayVias = <ServiceArea>[];

    final probeVia = target.probeVia;
    double? probeViaAlongM;
    if (probeVia != null && target.polyline.points.length >= 2) {
      final nearest = target.polyline.nearest(probeVia.location);
      if (nearest.distanceM <= 1500) {
        probeViaAlongM = target.polyline.cumulativeM[nearest.index];
      }
    }
    var probeViaAssigned = false;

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
      allRawAreas.addAll(rawAreas);
      final ranked = rankServiceAreas(
        rawAreas,
        candidate: target.polyline,
        baseline: baseline.polyline,
      );
      final expressVias = extractExpresswayViasForSegment(
        target,
        segment,
        baseline: baseline.polyline,
      );
      allExpresswayVias.addAll(expressVias);

      final segmentHasProbeVia = probeVia != null &&
          probeViaAlongM != null &&
          probeViaAlongM >= segment.startM - 1000 &&
          probeViaAlongM <= segment.endM + 1000;

      final combined = <ServiceArea>[];
      final seenSeg = <String>{};
      void addVia(ServiceArea v) {
        if (seenSeg.add(v.id)) combined.add(v);
      }

      if (segmentHasProbeVia) {
        // 路线本就是由该高架锚点探测出的，优先拿它做首轮验真，再备选高速服务区与其他高架锚点。
        addVia(probeVia);
        probeViaAssigned = true;
      }
      for (final area in ranked) {
        addVia(area);
      }
      for (final exp in expressVias) {
        addVia(exp);
      }
      if (combined.isNotEmpty) {
        rankedPerSegment.add(combined);
      }
    }

    if (probeVia != null && !probeViaAssigned && probeViaAlongM != null) {
      rankedPerSegment.insert(0, [probeVia]);
    }

    if (rankedPerSegment.isEmpty) {
      return const NoServiceArea();
    }

    final seenAllIds = <String>{};
    final allRanked = <ServiceArea>[];
    for (final area in rankServiceAreas(
      allRawAreas,
      candidate: target.polyline,
      baseline: baseline.polyline,
    )) {
      if (seenAllIds.add(area.id)) {
        allRanked.add(area);
      }
    }
    if (probeVia != null && seenAllIds.add(probeVia.id)) {
      allRanked.add(probeVia);
    }
    for (final exp in allExpresswayVias) {
      if (seenAllIds.add(exp.id)) {
        allRanked.add(exp);
      }
    }
    final alongCache = <String, double>{};
    double alongOf(ServiceArea area) => alongCache.putIfAbsent(area.id, () {
          final nearest = target.polyline.nearest(area.location);
          return target.polyline.cumulativeM[nearest.index];
        });

    final maxRankedLen = rankedPerSegment.map((l) => l.length).reduce(math.max);
    final triedTuples = <String>{};
    var attemptsMade = 0;
    var replacementRound = 0;

    List<ServiceArea>? buildReplacementTuple(int round) {
      if (round >= maxRankedLen) return null;
      final seenIds = <String>{};
      final vias = <ServiceArea>[];
      for (final ranked in rankedPerSegment) {
        final pick = ranked[round < ranked.length ? round : ranked.length - 1];
        if (seenIds.add(pick.id)) {
          vias.add(pick);
        }
      }
      vias.sort((a, b) => alongOf(a).compareTo(alongOf(b)));
      return vias;
    }

    List<ServiceArea>? nextReplacement() {
      while (replacementRound < maxRankedLen) {
        final candidate = buildReplacementTuple(replacementRound++);
        if (candidate == null) return null;
        final key = candidate.map((v) => v.id).join(',');
        if (!triedTuples.contains(key)) {
          return candidate;
        }
      }
      return null;
    }

    List<ServiceArea>? tryAdditivePatch(
      List<ServiceArea> currentVias,
      RoutePath verify,
    ) {
      if (currentVias.length >= 16) return null;
      final missed = divergentSegments(
        target.polyline,
        verify.polyline,
        offRouteM: 500,
        minLengthM: 2000,
      );
      if (missed.isEmpty) return null;

      // 若已有途经点本身位于未覆盖段附近（±5 km，如停车区诱发出口调头/改走旧线），说明该点不可靠，应走替换。
      for (final via in currentVias) {
        final viaAlong = alongOf(via);
        for (final seg in missed) {
          if (viaAlong >= seg.startM - 5000 && viaAlong <= seg.endM + 5000) {
            return null;
          }
        }
      }

      final sortedMissed = [...missed]
        ..sort((a, b) => b.lengthM.compareTo(a.lengthM));
      final currentIds = {for (final v in currentVias) v.id};

      for (final seg in sortedMissed) {
        for (final candidate in allRanked) {
          if (currentIds.contains(candidate.id)) continue;
          final candAlong = alongOf(candidate);
          if (candAlong < seg.startM || candAlong > seg.endM) continue;
          final tooClose = currentVias.any(
            (v) => (alongOf(v) - candAlong).abs() < 5000,
          );
          if (tooClose) continue;

          final next = [...currentVias, candidate]
            ..sort((a, b) => alongOf(a).compareTo(alongOf(b)));
          final key = next.map((v) => v.id).join(',');
          if (!triedTuples.contains(key)) {
            return next;
          }
        }
      }
      return null;
    }

    var currentVias = nextReplacement();
    while (currentVias != null && attemptsMade < config.maxVerifyAttempts) {
      final tupleKey = currentVias.map((v) => v.id).join(',');
      triedTuples.add(tupleKey);

      attemptsMade++;
      onProgress?.call('正在回环验证方案 $planIndex/$planTotal（第 $attemptsMade 次）...');
      final verifyPaths = await api.driving(
        origin.location,
        destination.location,
        DrivingStrategy.recommended,
        waypoints: [for (final v in currentVias) v.location],
        originId: origin.poiId,
        destinationId: destination.poiId,
        carType: config.carType,
        plate: config.plate,
      );

      if (verifyPaths.isNotEmpty &&
          reproduces(verifyPaths.first, target, baseline: baseline)) {
        return Pinned(currentVias, verifyPaths.first);
      }

      currentVias = (verifyPaths.isNotEmpty
              ? tryAdditivePatch(currentVias, verifyPaths.first)
              : null) ??
          nextReplacement();
    }

    return VerifyFailed(attemptsMade);
  }
}
