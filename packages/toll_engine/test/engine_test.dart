import 'package:test/test.dart';
import 'package:toll_engine/toll_engine.dart';

RoutePath _makeRoute({
  DrivingStrategy strategy = DrivingStrategy.recommended,
  required int distanceM,
  int? tollDistanceM,
  required int durationMin,
  required double tolls,
  required List<String> roads,
  List<LngLat> points = const [LngLat(120.0, 30.0), LngLat(121.0, 30.0)],
  bool restricted = false,
}) {
  return RoutePath(
    strategy: strategy,
    distanceM: distanceM,
    durationS: durationMin * 60,
    tolls: tolls,
    tollDistanceM: tollDistanceM ?? (tolls == 0 ? 0 : distanceM),
    restricted: restricted,
    steps: [
      for (final road in roads)
        RouteStep(
          roadName: road,
          distanceM: distanceM ~/ roads.length,
          tolls: tolls / roads.length,
          cities: const ['杭州'],
          points: points,
        ),
    ],
  );
}

void main() {
  test('dedupe keeps first route per fingerprint', () {
    final first = _makeRoute(
      strategy: DrivingStrategy.recommended,
      distanceM: 600000,
      durationMin: 360,
      tolls: 300,
      roads: ['G25', '', 'G25', 'G50'],
    );
    final dup = _makeRoute(
      strategy: DrivingStrategy.highwayFirst,
      distanceM: 600100,
      durationMin: 365,
      tolls: 300,
      roads: ['G25', 'G50'],
    );
    final other = _makeRoute(
      strategy: DrivingStrategy.lessToll,
      distanceM: 605000,
      durationMin: 380,
      tolls: 200,
      roads: ['G25', 'S1'],
    );

    final out = dedupe([first, dup, other]);
    expect(out, [first, other]);
  });

  test('evaluate excludes baseline and toll-free routes and sorts by generalizedCost', () {
    final baseline = _makeRoute(
      distanceM: 600000,
      durationMin: 360,
      tolls: 342,
      roads: ['G25'],
    );
    final fasterCheaper = _makeRoute(
      strategy: DrivingStrategy.highwayFirst,
      distanceM: 598000,
      durationMin: 355,
      tolls: 300,
      roads: ['G50'],
    );
    final worthIt = _makeRoute(
      strategy: DrivingStrategy.lessToll,
      distanceM: 606000,
      durationMin: 379,
      tolls: 239,
      roads: ['S1'],
    );
    final notWorth = _makeRoute(
      strategy: DrivingStrategy.lessToll,
      distanceM: 620000,
      durationMin: 420,
      tolls: 322,
      roads: ['S2'],
    );
    final tollFree = _makeRoute(
      strategy: DrivingStrategy.noHighway,
      distanceM: 610000,
      durationMin: 600,
      tolls: 0,
      roads: ['G104'],
    );

    final results = evaluate(
      baseline: baseline,
      routes: [baseline, notWorth, worthIt, fasterCheaper, tollFree],
      hourlyRate: 60,
    );

    expect(results.map((r) => r.path), [worthIt, fasterCheaper, notWorth]);
    expect(results[0].verdict, Verdict.worthIt);
    expect(results[0].yuanPerHour, closeTo(103 / 19 * 60, 1e-6));
    expect(results[1].verdict, Verdict.fasterAndCheaper);
    expect(results[1].yuanPerHour, isNull);
    expect(results[2].verdict, Verdict.notWorth);
  });

  test('evaluate accounts for energyCostPerKm in net savings and generalizedCost', () {
    final baseline = _makeRoute(
      distanceM: 600000,
      durationMin: 360,
      tolls: 340,
      roads: ['G25'],
    );
    // Saves 30 yuan toll, but +50 km (+30 yuan fuel at 0.6/km) -> net 0 -> notWorth!
    final longDetour = _makeRoute(
      strategy: DrivingStrategy.lessToll,
      distanceM: 650000,
      durationMin: 380,
      tolls: 310,
      roads: ['S1'],
    );
    // Saves 10 yuan toll and is 40 km shorter (-24 yuan fuel) -> net 34 yuan saved!
    final shortCorridor = _makeRoute(
      strategy: DrivingStrategy.highwayFirst,
      distanceM: 560000,
      durationMin: 370,
      tolls: 330,
      roads: ['S2'],
    );

    final results = evaluate(
      baseline: baseline,
      routes: [baseline, longDetour, shortCorridor],
      hourlyRate: 60,
      energyCostPerKm: 0.6,
    );

    expect(results.first.path, shortCorridor);
    expect(results.first.savedTollYuan, closeTo(10, 1e-6));
    expect(results.first.extraEnergyYuan, closeTo(-24, 1e-6));
    expect(results.first.savedYuan, closeTo(34, 1e-6));
    expect(results.first.verdict, Verdict.worthIt);

    expect(results.last.path, longDetour);
    expect(results.last.savedTollYuan, closeTo(30, 1e-6));
    expect(results.last.extraEnergyYuan, closeTo(30, 1e-6));
    expect(results.last.savedYuan, closeTo(0, 1e-6));
    expect(results.last.verdict, Verdict.notWorth);
  });

  test('evaluate excludes restricted routes only when baseline is unrestricted', () {
    final openBaseline = _makeRoute(
      distanceM: 600000,
      durationMin: 360,
      tolls: 340,
      roads: ['G25'],
      restricted: false,
    );
    final restrictedBaseline = _makeRoute(
      distanceM: 600000,
      durationMin: 360,
      tolls: 340,
      roads: ['G25'],
      restricted: true,
    );
    final restrictedCheaper = _makeRoute(
      strategy: DrivingStrategy.lessToll,
      distanceM: 600000,
      durationMin: 365,
      tolls: 260,
      roads: ['S1'],
      restricted: true,
    );

    expect(
      evaluate(
        baseline: openBaseline,
        routes: [openBaseline, restrictedCheaper],
        hourlyRate: 60,
      ),
      isEmpty,
    );

    final whenBothRestricted = evaluate(
      baseline: restrictedBaseline,
      routes: [restrictedBaseline, restrictedCheaper],
      hourlyRate: 60,
    );
    expect(whenBothRestricted, hasLength(1));
    expect(whenBothRestricted.single.path, restrictedCheaper);
  });

  test('evaluate excludes national-road routes (<10% tollDistance) even with bridge toll and low rate', () {
    final baseline = _makeRoute(
      distanceM: 420401,
      durationMin: 284,
      tolls: 204,
      roads: ['G25'],
    );
    final nationalWithBridgeToll = _makeRoute(
      strategy: DrivingStrategy.noHighway,
      distanceM: 425887,
      tollDistanceM: 91,
      durationMin: 500,
      tolls: 20,
      roads: ['G104'],
    );

    expect(nationalWithBridgeToll.isNonHighway, isTrue);
    final results = evaluate(
      baseline: baseline,
      routes: [baseline, nationalWithBridgeToll],
      hourlyRate: 30,
    );
    expect(results, isEmpty);
  });

  test('divergentSegments ignores shared trunk and short detours < 2 km', () {
    // Baseline goes straight east along lat=30.0 from lng 120.0 to 120.5 (~48 km).
    final baseline = Polyline([
      for (var i = 0; i <= 50; i++) LngLat(120.0 + i * 0.01, 30.0),
    ]);

    // Candidate shares 0..0.1, splits 0.12..0.28 (~15 km), rejoins,
    // then makes a tiny 0.01 deg (~960 m) wiggle at 0.35.
    final candPts = <LngLat>[];
    for (var i = 0; i <= 50; i++) {
      final lng = 120.0 + i * 0.01;
      var lat = 30.0;
      if (i >= 12 && i <= 28) {
        lat = 30.02; // ~2.2 km north
      } else if (i == 35) {
        lat = 30.01; // single point (~960 m span < 2 km)
      }
      candPts.add(LngLat(lng, lat));
    }
    final candidate = Polyline(candPts);

    final segs = divergentSegments(candidate, baseline);
    expect(segs, hasLength(1));
    expect(segs.first.lengthM, greaterThan(10000));

    final samples = samplePoints(candidate, segs.first);
    expect(samples, hasLength(1));
    expect(samples.first.lat, closeTo(30.02, 1e-4));

    final longSamples = samplePoints(
      candidate,
      const Segment(0, 100000),
      spacingM: 40000,
      maxSamples: 3,
    );
    expect(longSamples, hasLength(3));
  });

  test('rankServiceAreas puts right side first and balances mainline closeness vs baseline separation', () {
    final baseline = Polyline(const [LngLat(120.0, 30.0), LngLat(120.5, 30.0)]);
    // Candidate angles northward from ~1.8 km to ~12 km away from baseline.
    final candidate = Polyline(const [LngLat(120.0, 30.016), LngLat(120.5, 30.11)]);

    final areas = [
      const ServiceArea(
        id: 'left_closer',
        name: '左近服务区',
        location: LngLat(120.25, 30.064), // north of eastbound (left)
        address: '',
      ),
      const ServiceArea(
        id: 'near_fork_mainline',
        name: '近分叉主线服务区',
        location: LngLat(120.02, 30.019), // right side, ~80m off cand, ~2.1km from base
        address: '',
      ),
      const ServiceArea(
        id: 'deep_corridor_mainline',
        name: '走廊深处主线服务区',
        location: LngLat(120.45, 30.0992), // right side, ~150m off cand, ~11km from base
        address: '',
      ),
      const ServiceArea(
        id: 'off_road_far_from_base',
        name: '偏离主线服务区',
        location: LngLat(120.45, 30.0942), // right side, ~700m off cand, ~10.5km from base
        address: '',
      ),
      const ServiceArea(
        id: 'too_far',
        name: '太远服务区',
        location: LngLat(120.25, 30.08), // > 800 m off candidate
        address: '',
      ),
      const ServiceArea(
        id: 'left_closer',
        name: '重复ID',
        location: LngLat(120.25, 30.064),
        address: '',
      ),
    ];

    final ranked = rankServiceAreas(
      areas,
      candidate: candidate,
      baseline: baseline,
    );
    expect(
      ranked.map((a) => a.id),
      [
        'deep_corridor_mainline',
        'near_fork_mainline',
        'off_road_far_from_base',
        'left_closer',
      ],
    );
  });

  test('reproduces checks distance, dynamic toll tolerance, trajectory, and non-highway/restriction guards', () {
    final baselinePts = [
      for (var i = 0; i <= 50; i++) LngLat(120.0 + i * 0.01, 30.0),
    ];
    final targetPts = [
      for (var i = 0; i <= 50; i++)
        LngLat(120.0 + i * 0.01, (i >= 10 && i <= 40) ? 30.05 : 30.0),
    ];
    // Verify with a 3 km urban street difference near origin (i=1..3) but exact match on highway split.
    final verifyMinorCityDiffPts = [
      for (var i = 0; i <= 50; i++)
        LngLat(
          120.0 + i * 0.01,
          (i >= 10 && i <= 40)
              ? 30.05
              : (i >= 1 && i <= 3)
                  ? 30.01
                  : 30.0,
        ),
    ];

    final baseline = _makeRoute(
      distanceM: 606600,
      durationMin: 380,
      tolls: 342,
      roads: ['G25'],
      points: baselinePts,
    );
    final target = _makeRoute(
      distanceM: 606900,
      durationMin: 400,
      tolls: 239,
      roads: ['S1'],
      points: targetPts,
    );
    final ok = _makeRoute(
      distanceM: 611900,
      durationMin: 405,
      tolls: 249,
      roads: ['S1'],
      points: verifyMinorCityDiffPts,
    );
    final badDist = _makeRoute(
      distanceM: 611901,
      durationMin: 405,
      tolls: 239,
      roads: ['S1'],
      points: targetPts,
    );
    final badTolls = _makeRoute(
      distanceM: 606900,
      durationMin: 405,
      tolls: 250,
      roads: ['S1'],
      points: targetPts,
    );
    final wrongTrajectory = _makeRoute(
      distanceM: 606900,
      durationMin: 400,
      tolls: 239,
      roads: ['G25'],
      points: baselinePts,
    );
    final nonHighwayVerify = _makeRoute(
      distanceM: 606900,
      tollDistanceM: 1000,
      durationMin: 500,
      tolls: 239,
      roads: ['G104'],
      points: targetPts,
    );
    final restrictedVerify = _makeRoute(
      distanceM: 606900,
      durationMin: 400,
      tolls: 239,
      roads: ['S1'],
      points: targetPts,
      restricted: true,
    );

    expect(reproduces(ok, target, baseline: baseline), isTrue);
    expect(reproduces(badDist, target, baseline: baseline), isFalse);
    expect(reproduces(badTolls, target, baseline: baseline), isFalse);
    expect(reproduces(wrongTrajectory, target, baseline: baseline), isFalse);
    expect(reproduces(nonHighwayVerify, target, baseline: baseline), isFalse);
    expect(reproduces(restrictedVerify, target, baseline: baseline), isFalse);

    // Small savings (8 yuan): dynamic toll tolerance tightens to 4 yuan, and falling back to baseline fails.
    final smallSaveBase = _makeRoute(
      distanceM: 300000,
      durationMin: 180,
      tolls: 100,
      roads: ['G25'],
      points: baselinePts,
    );
    final smallSaveTarget = _makeRoute(
      distanceM: 300500,
      durationMin: 182,
      tolls: 92,
      roads: ['S1'],
      points: targetPts,
    );
    final smallSaveOk = _makeRoute(
      distanceM: 300500,
      durationMin: 182,
      tolls: 95,
      roads: ['S1'],
      points: targetPts,
    );
    final smallSaveTooCloseToBase = _makeRoute(
      distanceM: 300500,
      durationMin: 182,
      tolls: 97, // diff 5 > 8/2=4
      roads: ['S1'],
      points: targetPts,
    );
    final smallSaveBackToBase = _makeRoute(
      distanceM: 300500,
      durationMin: 182,
      tolls: 100,
      roads: ['S1'],
      points: targetPts,
    );

    expect(reproduces(smallSaveOk, smallSaveTarget, baseline: smallSaveBase), isTrue);
    expect(
      reproduces(smallSaveTooCloseToBase, smallSaveTarget, baseline: smallSaveBase),
      isFalse,
    );
    expect(
      reproduces(smallSaveBackToBase, smallSaveTarget, baseline: smallSaveBase),
      isFalse,
    );
  });

  test('rankServiceAreas prefers full service areas over parking areas on the same side', () {
    final baseline = Polyline(const [LngLat(120.0, 30.0), LngLat(121.0, 30.0)]);
    final candidate = Polyline(const [LngLat(120.0, 30.1), LngLat(121.0, 30.1)]);

    final areas = [
      const ServiceArea(
        id: 'PARKING_CLOSER',
        name: '界牌停车区(重庆方向)',
        typecode: '180302',
        location: LngLat(120.4, 30.0992), // ~90 m south (right)
        address: 'G50',
      ),
      const ServiceArea(
        id: 'FULL_SERVICE_AREA',
        name: '广德服务区(重庆方向)',
        typecode: '180300',
        location: LngLat(120.5, 30.0980), // ~220 m south (right)
        address: 'G50',
      ),
    ];

    final ranked = rankServiceAreas(
      areas,
      candidate: candidate,
      baseline: baseline,
    );
    expect(ranked.map((a) => a.id), ['FULL_SERVICE_AREA', 'PARKING_CLOSER']);
  });

  test('buildCorridorBarrier and buildCombinedBarrier respect distance threshold, endpoint clearance, and polygon limits', () {
    // < 50 km route yields no barrier.
    final shortLine = Polyline(const [LngLat(120.0, 30.0), LngLat(120.2, 30.0)]);
    expect(buildCorridorBarrier(shortLine), isEmpty);

    // ~192 km eastbound baseline + parallel alternative diverging by ~11 km.
    final origin = const LngLat(120.0, 30.0);
    final dest = const LngLat(122.0, 30.0);
    final baseline = Polyline([
      for (var i = 0; i <= 100; i++) LngLat(120.0 + i * 0.02, 30.0),
    ]);
    final alt = Polyline([
      origin,
      for (var i = 10; i <= 90; i++) LngLat(120.0 + i * 0.02, 30.1),
      dest,
    ]);

    final probe1 = buildCorridorBarrier(
      baseline,
      origin: origin,
      destination: dest,
    );
    expect(probe1, hasLength(3));
    for (final poly in probe1) {
      expect(poly, hasLength(4));
      // Verify side length is well under Amap 9 km (81 km^2) max.
      final sideM = distanceM(poly[0], poly[1]);
      expect(sideM, inInclusiveRange(2900, 6200));
      for (final corner in poly) {
        expect(distanceM(corner, origin), greaterThan(2500));
        expect(distanceM(corner, dest), greaterThan(2500));
      }
    }

    final probe2 = buildCombinedBarrier(
      baseline: baseline,
      alternatives: [alt],
      origin: origin,
      destination: dest,
    );
    expect(probe2, hasLength(5)); // 3 on baseline + 2 on alt's divergent segment
    expect(probe2.length, lessThanOrEqualTo(maxAvoidPolygons));
  });

  test('cityChain collapses administrative border oscillation while preserving origin and destination', () {
    final route1 = RoutePath(
      strategy: DrivingStrategy.recommended,
      distanceM: 400000,
      durationS: 18000,
      tolls: 193,
      tollDistanceM: 340000,
      steps: const [
        RouteStep(
          roadName: 'G42沪蓉高速',
          distanceM: 200000,
          tolls: 100,
          cities: ['苏州市', '无锡市', '常州市', '无锡市', '常州市', '镇江市', '南京市', '滁州市'],
          points: [LngLat(121.0, 31.5), LngLat(118.0, 32.1)],
        ),
      ],
    );
    expect(
      route1.cityChain,
      ['苏州市', '无锡市', '常州市', '镇江市', '南京市', '滁州市'],
    );

    final route2 = RoutePath(
      strategy: DrivingStrategy.highwayFirst,
      distanceM: 410000,
      durationS: 17500,
      tolls: 175,
      tollDistanceM: 330000,
      steps: const [
        RouteStep(
          roadName: 'G40沪陕高速',
          distanceM: 200000,
          tolls: 100,
          cities: ['苏州市', '无锡市', '常州市', '镇江市', '南京市', '滁州市', '合肥市', '滁州市'],
          points: [LngLat(121.0, 31.5), LngLat(117.6, 32.2)],
        ),
      ],
    );
    expect(
      route2.cityChain,
      ['苏州市', '无锡市', '常州市', '镇江市', '南京市', '合肥市', '滁州市'],
    );
  });

  test('isUrbanExpresswayMainline and extractExpresswayAnchors filter ramps, tolled highways, and baseline overlap', () {
    expect(isUrbanExpresswayMainline('金城快速路'), isTrue);
    expect(isUrbanExpresswayMainline('长虹高架入口', stepDistanceM: 11500), isTrue);
    expect(isUrbanExpresswayMainline('长虹高架入口', stepDistanceM: 600), isFalse);
    expect(isUrbanExpresswayMainline('金城快速路辅路', stepDistanceM: 5000), isFalse);
    expect(isUrbanExpresswayMainline('南京绕城高速', stepDistanceM: 15000), isFalse);

    final origin = const LngLat(120.0, 30.0);
    final dest = const LngLat(122.0, 30.0);
    final baseline = Polyline([
      for (var i = 0; i <= 100; i++) LngLat(120.0 + i * 0.02, 30.0),
    ]);

    final noHighwayRoute = RoutePath(
      strategy: DrivingStrategy.noHighway,
      distanceM: 200000,
      durationS: 16000,
      tolls: 0,
      tollDistanceM: 0,
      steps: const [
        // Overlaps baseline -> should be ignored
        RouteStep(
          roadName: '秋石高架路',
          distanceM: 12000,
          tolls: 0,
          cities: ['杭州市'],
          points: [LngLat(120.2, 30.001), LngLat(120.32, 30.001)],
        ),
        // Separate free elevated expressway #1 (longest)
        RouteStep(
          roadName: '东内环快速路',
          distanceM: 18000,
          tolls: 0,
          cities: ['无锡市'],
          points: [LngLat(120.5, 30.15), LngLat(120.7, 30.15)],
        ),
        // Short ramp connector (<= 400 m) inside same corridor
        RouteStep(
          roadName: '东内环快速路出口',
          distanceM: 300,
          tolls: 0,
          cities: ['无锡市'],
          points: [LngLat(120.7, 30.15), LngLat(120.703, 30.15)],
        ),
        // Intercity normal road separating the two metro expressways
        RouteStep(
          roadName: '312国道',
          distanceM: 25000,
          tolls: 0,
          cities: ['常州市'],
          points: [LngLat(120.703, 30.15), LngLat(121.2, 30.15)],
        ),
        // Separate free elevated expressway #2 (>20 km away)
        RouteStep(
          roadName: '长虹高架入口',
          distanceM: 11000,
          tolls: 0,
          cities: ['常州市'],
          points: [LngLat(121.2, 30.15), LngLat(121.35, 30.15)],
        ),
      ],
    );

    final anchors = extractExpresswayAnchors(
      [noHighwayRoute],
      baseline: baseline,
      origin: origin,
      destination: dest,
    );
    expect(anchors, hasLength(2));
    expect(anchors[0].roadName, '东内环快速路');
    expect(anchors[1].roadName, '长虹高架');
    final via = anchors[0].toVia();
    expect(via.isExpresswayAnchor, isTrue);
    expect(via.name, '东内环快速路(主线)');
    expect(via.asPlace.poiId, isNull);
  });

  test('selectBaseline chooses best generalized-cost unrestricted highway in strategy=32', () {
    final priceyFirst = _makeRoute(
      distanceM: 433000,
      durationMin: 272,
      tolls: 244,
      roads: ['G40'],
    );
    final betterSecond = _makeRoute(
      distanceM: 416000,
      durationMin: 260,
      tolls: 193,
      roads: ['G42'],
    );
    final restrictedCheaper = _makeRoute(
      distanceM: 410000,
      durationMin: 255,
      tolls: 150,
      roads: ['S1'],
      restricted: true,
    );
    final tollFree = _makeRoute(
      distanceM: 396000,
      durationMin: 439,
      tolls: 0,
      roads: ['G312'],
    );

    final chosen = selectBaseline(
      [priceyFirst, betterSecond, restrictedCheaper, tollFree],
      hourlyRate: 60,
      energyCostPerKm: 0.35,
    );
    expect(chosen, betterSecond);

    // Falls back to first when all strategy=32 routes are non-highway.
    expect(selectBaseline([tollFree], hourlyRate: 60), tollFree);
  });
}
