import 'dart:math' as math;

import 'package:test/test.dart';
import 'package:toll_engine/toll_engine.dart';

void main() {
  group('LngLat', () {
    test('parse and toAmap format coordinates to 6 decimals', () {
      final p = LngLat.parse('120.2126, 30.2909');
      expect(p.lng, closeTo(120.2126, 1e-9));
      expect(p.lat, closeTo(30.2909, 1e-9));
      expect(p.toAmap(), '120.212600,30.290900');
    });

    test('parse throws FormatException on invalid input', () {
      expect(() => LngLat.parse('120.21'), throwsFormatException);
      expect(() => LngLat.parse('abc,30.2'), throwsFormatException);
    });

    test('tryParse returns null on empty or malformed coordinates', () {
      expect(LngLat.tryParse(''), isNull);
      expect(LngLat.tryParse('120.21'), isNull);
      expect(LngLat.tryParse('NaN,30.2'), isNull);
      expect(
        LngLat.tryParse('121.536631,29.861949'),
        const LngLat(121.536631, 29.861949),
      );
    });
  });

  group('distanceM', () {
    test('returns 0 for identical points without NaN', () {
      const p = LngLat(120.2126, 30.2909);
      final d = distanceM(p, p);
      expect(d, 0.0);
      expect(d.isNaN, isFalse);
    });

    test('matches known ~111 km per latitude degree', () {
      final d = distanceM(const LngLat(120.0, 30.0), const LngLat(120.0, 31.0));
      expect(d, closeTo(111195, 200));
    });
  });

  group('Polyline', () {
    test('pointAt interpolates and clamps at both ends', () {
      final line = Polyline(const [
        LngLat(120.0, 30.0),
        LngLat(120.0, 30.1),
        LngLat(120.1, 30.1),
      ]);
      expect(line.lengthM, greaterThan(15000));
      expect(line.pointAt(-100), const LngLat(120.0, 30.0));
      expect(line.pointAt(line.lengthM + 500), const LngLat(120.1, 30.1));

      final halfFirst = line.cumulativeM[1] / 2;
      final mid = line.pointAt(halfFirst);
      expect(mid.lng, closeTo(120.0, 1e-6));
      expect(mid.lat, closeTo(30.05, 1e-4));
    });

    test('nearest grid matches brute-force on a 5000-point curve', () {
      final pts = <LngLat>[];
      for (var i = 0; i < 5000; i++) {
        final t = i / 5000;
        pts.add(LngLat(118.0 + t * 2.5, 30.0 + math.sin(t * 20) * 0.25));
      }
      final line = Polyline(pts);

      final queries = [
        pts[1234],
        LngLat(pts[2500].lng + 0.005, pts[2500].lat - 0.003),
        const LngLat(117.0, 29.0), // far outside grid
      ];

      for (final q in queries) {
        final got = line.nearest(q);
        final brute = _bruteForceNearest(pts, q);
        expect(got.distanceM, closeTo(brute.distanceM, 1e-6));
        expect(got.index, brute.index);
      }
    });

    test('isOnRight distinguishes left and right in all 4 cardinal directions', () {
      // Northbound
      final north = Polyline(const [LngLat(120.0, 30.0), LngLat(120.0, 30.2)]);
      expect(north.isOnRight(const LngLat(120.005, 30.1)), isTrue);
      expect(north.isOnRight(const LngLat(119.995, 30.1)), isFalse);

      // Eastbound
      final east = Polyline(const [LngLat(120.0, 30.0), LngLat(120.2, 30.0)]);
      expect(east.isOnRight(const LngLat(120.1, 29.995)), isTrue);
      expect(east.isOnRight(const LngLat(120.1, 30.005)), isFalse);

      // Southbound
      final south = Polyline(const [LngLat(120.0, 30.2), LngLat(120.0, 30.0)]);
      expect(south.isOnRight(const LngLat(119.995, 30.1)), isTrue);
      expect(south.isOnRight(const LngLat(120.005, 30.1)), isFalse);

      // Westbound
      final west = Polyline(const [LngLat(120.2, 30.0), LngLat(120.0, 30.0)]);
      expect(west.isOnRight(const LngLat(120.1, 30.005)), isTrue);
      expect(west.isOnRight(const LngLat(120.1, 29.995)), isFalse);
    });
  });
}

({double distanceM, int index}) _bruteForceNearest(List<LngLat> pts, LngLat p) {
  const mLat = 111194.92664455873;
  final mLng = mLat * math.cos(p.lat * math.pi / 180).abs();
  var bestD = double.infinity;
  var bestI = 0;

  for (var i = 0; i < pts.length - 1; i++) {
    final a = pts[i];
    final b = pts[i + 1];
    final ax = (a.lng - p.lng) * mLng;
    final ay = (a.lat - p.lat) * mLat;
    final bx = (b.lng - p.lng) * mLng;
    final by = (b.lat - p.lat) * mLat;
    final dx = bx - ax;
    final dy = by - ay;
    final lenSq = dx * dx + dy * dy;
    final double d;
    if (lenSq == 0) {
      d = math.sqrt(ax * ax + ay * ay);
    } else {
      final t = (-(ax * dx + ay * dy) / lenSq).clamp(0.0, 1.0);
      final px = ax + t * dx;
      final py = ay + t * dy;
      d = math.sqrt(px * px + py * py);
    }
    if (d < bestD) {
      bestD = d;
      bestI = i;
    }
  }
  return (distanceM: bestD, index: bestI);
}
