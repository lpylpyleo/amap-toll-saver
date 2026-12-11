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
}) {
  return RoutePath(
    strategy: strategy,
    distanceM: distanceM,
    durationS: durationMin * 60,
    tolls: tolls,
    tollDistanceM: tollDistanceM ?? (tolls == 0 ? 0 : distanceM),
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
      strategy: DrivingStrategy.costFirst,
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
      strategy: DrivingStrategy.costFirst,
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

  test('rankServiceAreas filters off-route/shared points and puts right side first', () {
    final baseline = Polyline(const [LngLat(120.0, 30.0), LngLat(120.5, 30.0)]);
    final candidate = Polyline(const [LngLat(120.0, 30.05), LngLat(120.5, 30.05)]);

    final areas = [
      const ServiceArea(
        id: 'left_closer',
        name: '左近服务区',
        location: LngLat(120.25, 30.051), // ~111 m north (left of eastbound)
        address: '',
      ),
      const ServiceArea(
        id: 'right_farther',
        name: '右远服务区',
        location: LngLat(120.25, 30.047), // ~333 m south (right of eastbound)
        address: '',
      ),
      const ServiceArea(
        id: 'too_far',
        name: '太远服务区',
        location: LngLat(120.25, 30.06), // > 800 m off candidate
        address: '',
      ),
      const ServiceArea(
        id: 'left_closer',
        name: '重复ID',
        location: LngLat(120.25, 30.051),
        address: '',
      ),
    ];

    final ranked = rankServiceAreas(
      areas,
      candidate: candidate,
      baseline: baseline,
    );
    expect(ranked.map((a) => a.id), ['right_farther', 'left_closer']);
  });

  test('reproduces checks distance <= 5 km and tolls <= 10 yuan', () {
    final target = _makeRoute(distanceM: 606900, durationMin: 400, tolls: 239, roads: ['A']);
    final ok = _makeRoute(distanceM: 611900, durationMin: 405, tolls: 249, roads: ['A']);
    final badDist = _makeRoute(distanceM: 611901, durationMin: 405, tolls: 239, roads: ['A']);
    final badTolls = _makeRoute(distanceM: 606900, durationMin: 405, tolls: 250, roads: ['A']);

    expect(reproduces(ok, target), isTrue);
    expect(reproduces(badDist, target), isFalse);
    expect(reproduces(badTolls, target), isFalse);
  });
}
