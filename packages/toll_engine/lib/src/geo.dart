import 'dart:math' as math;

/// 高德坐标（GCJ-02）。
final class LngLat {
  const LngLat(this.lng, this.lat);

  /// 解析高德接口返回的 `lng,lat` 字符串。
  factory LngLat.parse(String text) {
    final parsed = tryParse(text);
    if (parsed == null) {
      throw FormatException('坐标格式应为 lng,lat', text);
    }
    return parsed;
  }

  /// 解析失败时返回 null，适合过滤高德接口中可能为空数组或格式异常的坐标字段。
  static LngLat? tryParse(String text) {
    final parts = text.split(',');
    if (parts.length != 2) return null;
    final lng = double.tryParse(parts[0].trim());
    final lat = double.tryParse(parts[1].trim());
    if (lng == null || lat == null || !lng.isFinite || !lat.isFinite) {
      return null;
    }
    return LngLat(lng, lat);
  }

  final double lng;
  final double lat;

  /// 高德接口要求经纬度小数点后不超过 6 位。
  String toAmap() => '${lng.toStringAsFixed(6)},${lat.toStringAsFixed(6)}';

  @override
  bool operator ==(Object other) =>
      other is LngLat && other.lng == lng && other.lat == lat;

  @override
  int get hashCode => Object.hash(lng, lat);

  @override
  String toString() => toAmap();
}

const _earthRadiusM = 6371000.0;
const _metersPerDegLat = 111194.92664455873;

/// 两点间的球面距离，单位米。
double distanceM(LngLat a, LngLat b) {
  double rad(double deg) => deg * math.pi / 180;
  final dLat = rad(b.lat - a.lat);
  final dLng = rad(b.lng - a.lng);
  final rawH = math.pow(math.sin(dLat / 2), 2) +
      math.cos(rad(a.lat)) *
          math.cos(rad(b.lat)) *
          math.pow(math.sin(dLng / 2), 2);
  final h = rawH.clamp(0.0, 1.0);
  return 2 * _earthRadiusM * math.asin(math.sqrt(h));
}

/// 带累计里程的折线。
///
/// 一条 600 km 的路线有上万个点，[nearest] 用空间网格索引，避免逐点扫描。
final class Polyline {
  Polyline(List<LngLat> points) : points = List.unmodifiable(points) {
    final cum = List<double>.filled(this.points.length, 0.0);
    for (var i = 1; i < this.points.length; i++) {
      cum[i] = cum[i - 1] + distanceM(this.points[i - 1], this.points[i]);
    }
    _cumulativeM = List<double>.unmodifiable(cum);

    var minCx = 0;
    var maxCx = 0;
    var minCy = 0;
    var maxCy = 0;
    var hasBounds = false;

    for (var i = 0; i < this.points.length - 1; i++) {
      final a = this.points[i];
      final b = this.points[i + 1];
      final x0 = _cellIndex(math.min(a.lng, b.lng));
      final x1 = _cellIndex(math.max(a.lng, b.lng));
      final y0 = _cellIndex(math.min(a.lat, b.lat));
      final y1 = _cellIndex(math.max(a.lat, b.lat));

      if (!hasBounds) {
        minCx = x0;
        maxCx = x1;
        minCy = y0;
        maxCy = y1;
        hasBounds = true;
      } else {
        if (x0 < minCx) minCx = x0;
        if (x1 > maxCx) maxCx = x1;
        if (y0 < minCy) minCy = y0;
        if (y1 > maxCy) maxCy = y1;
      }

      for (var cx = x0; cx <= x1; cx++) {
        for (var cy = y0; cy <= y1; cy++) {
          (_grid[(cx, cy)] ??= <int>[]).add(i);
        }
      }
    }

    _minCx = minCx;
    _maxCx = maxCx;
    _minCy = minCy;
    _maxCy = maxCy;
  }

  static const double _cellDeg = 0.02;

  final List<LngLat> points;
  late final List<double> _cumulativeM;
  final Map<(int, int), List<int>> _grid = {};
  late final int _minCx;
  late final int _maxCx;
  late final int _minCy;
  late final int _maxCy;

  static int _cellIndex(double deg) => (deg / _cellDeg).floor();

  /// 与 [points] 等长，第 i 项是从起点到 `points[i]` 的累计里程（米）。
  List<double> get cumulativeM => _cumulativeM;

  double get lengthM => points.isEmpty ? 0.0 : _cumulativeM.last;

  /// 沿折线走 [alongM] 米处的点，超出范围时取端点。
  LngLat pointAt(double alongM) {
    if (points.isEmpty) {
      throw StateError('折线为空');
    }
    if (points.length == 1 || alongM <= 0) {
      return points.first;
    }
    if (alongM >= lengthM) {
      return points.last;
    }

    var lo = 0;
    var hi = points.length - 1;
    while (lo + 1 < hi) {
      final mid = (lo + hi) >> 1;
      if (_cumulativeM[mid] <= alongM) {
        lo = mid;
      } else {
        hi = mid;
      }
    }

    final segStart = _cumulativeM[lo];
    final segEnd = _cumulativeM[lo + 1];
    final segLen = segEnd - segStart;
    if (segLen <= 0) {
      return points[lo];
    }
    final t = ((alongM - segStart) / segLen).clamp(0.0, 1.0);
    final a = points[lo];
    final b = points[lo + 1];
    return LngLat(a.lng + (b.lng - a.lng) * t, a.lat + (b.lat - a.lat) * t);
  }

  /// 点到折线的最近距离（米），以及最近线段的起点下标。
  ({double distanceM, int index}) nearest(LngLat p) {
    if (points.isEmpty) {
      throw StateError('折线为空');
    }
    if (points.length == 1) {
      return (distanceM: distanceM(p, points.first), index: 0);
    }

    final cosLat = math.cos(p.lat * math.pi / 180).abs();
    final metersPerDegLng = _metersPerDegLat * math.max(cosLat, 1e-6);
    final minCellSpanM = _cellDeg * math.min(_metersPerDegLat, metersPerDegLng);

    final pCx = _cellIndex(p.lng);
    final pCy = _cellIndex(p.lat);

    final maxGridRadius = [
      (pCx - _minCx).abs(),
      (pCx - _maxCx).abs(),
      (pCy - _minCy).abs(),
      (pCy - _maxCy).abs(),
    ].reduce(math.max);

    var bestDist = double.infinity;
    var bestIndex = 0;
    final seenSegments = <int>{};
    var fallbackToScan = false;

    void checkSegment(int i) {
      final d = _segmentDistanceM(p, points[i], points[i + 1], metersPerDegLng);
      if (d < bestDist) {
        bestDist = d;
        bestIndex = i;
      }
    }

    for (var r = 0; r <= maxGridRadius; r++) {
      if (bestDist.isFinite && r >= 1 && (r - 1) * minCellSpanM >= bestDist) {
        break;
      }
      if ((2 * r + 1) > 64) {
        fallbackToScan = true;
        break;
      }

      final xStart = math.max(_minCx, pCx - r);
      final xEnd = math.min(_maxCx, pCx + r);
      final yStart = math.max(_minCy, pCy - r);
      final yEnd = math.min(_maxCy, pCy + r);

      for (var cx = xStart; cx <= xEnd; cx++) {
        for (var cy = yStart; cy <= yEnd; cy++) {
          if (r > 0 &&
              (cx - pCx).abs() < r &&
              (cy - pCy).abs() < r) {
            continue;
          }
          final bucket = _grid[(cx, cy)];
          if (bucket == null) continue;
          for (final segIdx in bucket) {
            if (seenSegments.add(segIdx)) {
              checkSegment(segIdx);
            }
          }
        }
      }
    }

    if (fallbackToScan || !bestDist.isFinite) {
      for (var i = 0; i < points.length - 1; i++) {
        if (seenSegments.add(i)) {
          checkSegment(i);
        }
      }
    }

    return (distanceM: bestDist, index: bestIndex);
  }

  static double _segmentDistanceM(
    LngLat p,
    LngLat a,
    LngLat b,
    double metersPerDegLng,
  ) {
    final ax = (a.lng - p.lng) * metersPerDegLng;
    final ay = (a.lat - p.lat) * _metersPerDegLat;
    final bx = (b.lng - p.lng) * metersPerDegLng;
    final by = (b.lat - p.lat) * _metersPerDegLat;
    final dx = bx - ax;
    final dy = by - ay;
    final lenSq = dx * dx + dy * dy;
    if (lenSq == 0) {
      return math.sqrt(ax * ax + ay * ay);
    }
    final t = (-(ax * dx + ay * dy) / lenSq).clamp(0.0, 1.0);
    final px = ax + t * dx;
    final py = ay + t * dy;
    return math.sqrt(px * px + py * py);
  }

  /// 点在行进方向右侧时返回 true。中国靠右行驶，同向服务区在右侧。
  bool isOnRight(LngLat p) {
    if (points.length < 2) {
      return false;
    }
    final idx = nearest(p).index;
    var a = points[idx];
    var b = points[idx + 1];

    if (a == b) {
      for (var j = idx + 1; j < points.length; j++) {
        if (points[j] != a) {
          b = points[j];
          break;
        }
      }
      if (a == b) {
        for (var j = idx - 1; j >= 0; j--) {
          if (points[j] != b) {
            a = points[j];
            break;
          }
        }
      }
      if (a == b) {
        return false;
      }
    }

    final cosLat = math.cos(a.lat * math.pi / 180);
    final cross = (b.lng - a.lng) * cosLat * (p.lat - a.lat) -
        (b.lat - a.lat) * (p.lng - a.lng) * cosLat;
    return cross < 0;
  }
}
