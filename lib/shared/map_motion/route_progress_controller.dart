import 'dart:math' as math;

import '../models/lat_lng.dart';
import 'geo_math.dart';
import 'map_animation_config.dart';

/// Road polyline with cumulative distances, for distance-along queries.
class RouteGeometry {
  RouteGeometry._(this.points, this.cumulative);

  factory RouteGeometry(List<LatLng> input) {
    final List<LatLng> points = <LatLng>[];
    for (final LatLng p in input) {
      if (points.isEmpty || GeoMath.meters(points.last, p) > 0.05) {
        points.add(p);
      }
    }
    final List<double> cumulative = List<double>.filled(points.length, 0);
    for (int i = 1; i < points.length; i++) {
      cumulative[i] =
          cumulative[i - 1] + GeoMath.meters(points[i - 1], points[i]);
    }
    return RouteGeometry._(List<LatLng>.unmodifiable(points), cumulative);
  }

  final List<LatLng> points;
  final List<double> cumulative;

  bool get isUsable => points.length >= 2;
  double get length => cumulative.isEmpty ? 0 : cumulative.last;

  int _segmentAt(double along) {
    if (points.length < 2) return 0;
    if (along <= 0) return 0;
    if (along >= length) return points.length - 2;
    int lo = 0;
    int hi = points.length - 1;
    while (hi - lo > 1) {
      final int mid = (lo + hi) >> 1;
      if (cumulative[mid] <= along) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  LatLng pointAt(double along) {
    if (points.isEmpty) throw StateError('empty route');
    if (points.length == 1) return points.first;
    final double d = along.clamp(0, length).toDouble();
    final int i = _segmentAt(d);
    final double seg = cumulative[i + 1] - cumulative[i];
    final double t = seg <= 0 ? 0 : (d - cumulative[i]) / seg;
    return points[i].lerp(points[i + 1], t);
  }

  /// Road direction at [along], from a short look-ahead so tiny polyline
  /// kinks do not twitch the heading.
  double bearingAt(double along, {double lookAhead = 10}) {
    if (points.length < 2) return 0;
    final double from = along.clamp(0, length).toDouble();
    double to = math.min(length, from + lookAhead);
    double start = from;
    if (to - start < 0.5) start = math.max(0, to - lookAhead);
    if (to - start < 0.5) to = length;
    return GeoMath.bearing(pointAt(start), pointAt(to));
  }

  /// Nearest point on the route to [p], optionally inside an along-window.
  RouteProjection project(LatLng p, {double? fromAlong, double? toAlong}) {
    final double lo = fromAlong ?? 0;
    final double hi = toAlong ?? length;
    RouteProjection? best;
    for (int i = 0; i < points.length - 1; i++) {
      final double a0 = cumulative[i];
      final double a1 = cumulative[i + 1];
      if (a1 < lo || a0 > hi) continue;
      final (double bx, double by) = GeoMath.localMeters(
        points[i],
        points[i + 1],
      );
      final (double px, double py) = GeoMath.localMeters(points[i], p);
      final double len2 = bx * bx + by * by;
      double t = len2 <= 0 ? 0 : (px * bx + py * by) / len2;
      t = t.clamp(0, 1).toDouble();
      double along = a0 + (a1 - a0) * t;
      if (along < lo) along = lo;
      if (along > hi) along = hi;
      final double segT = a1 - a0 <= 0 ? 0 : (along - a0) / (a1 - a0);
      final LatLng onLine = points[i].lerp(points[i + 1], segT);
      final double distance = GeoMath.meters(p, onLine);
      if (best == null || distance < best.distanceMeters) {
        best = RouteProjection(
          alongMeters: along,
          distanceMeters: distance,
          point: onLine,
        );
      }
    }
    return best ??
        RouteProjection(
          alongMeters: lo.clamp(0, length).toDouble(),
          distanceMeters: double.infinity,
          point: points.isEmpty ? p : pointAt(lo),
        );
  }

  /// The route from [along] to the end. The first point is exactly on the road.
  List<LatLng> remainingFrom(double along) {
    if (points.length < 2) return List<LatLng>.from(points);
    final double d = along.clamp(0, length).toDouble();
    final int i = _segmentAt(d);
    return <LatLng>[pointAt(d), ...points.sublist(i + 1)];
  }
}

class RouteProjection {
  const RouteProjection({
    required this.alongMeters,
    required this.distanceMeters,
    required this.point,
  });

  final double alongMeters;
  final double distanceMeters;
  final LatLng point;
}

/// Result of matching a GPS fix to the active route.
class RouteMatch {
  const RouteMatch({
    required this.onRoute,
    required this.alongMeters,
    required this.offRouteMeters,
    required this.point,
  });

  final bool onRoute;

  /// Forward-only progress. Never smaller than committed progress.
  final double alongMeters;
  final double offRouteMeters;
  final LatLng point;
}

/// Authoritative route progress: forward-only matching with a search window,
/// so overlapping roads, U-turn loops and GPS jitter cannot pull progress
/// backward or snap the bike to a later part of the route.
class RouteProgressController {
  RouteGeometry? _geometry;
  double _progress = 0;

  RouteGeometry? get geometry => _geometry;
  bool get hasRoute => _geometry?.isUsable ?? false;
  double get progressMeters => _progress;
  double get totalMeters => _geometry?.length ?? 0;
  double get remainingMeters =>
      math.max(0, (_geometry?.length ?? 0) - _progress);

  /// Replaces the route. Returns false when the points are unchanged.
  bool replace(List<LatLng> points, {LatLng? vehicle}) {
    final RouteGeometry? current = _geometry;
    if (current != null && _samePoints(current.points, points)) return false;
    final RouteGeometry next = RouteGeometry(points);
    _geometry = next.isUsable ? next : null;
    _progress = 0;
    if (vehicle != null && next.isUsable) {
      final RouteProjection p = next.project(vehicle);
      if (p.distanceMeters <= MapAnimationConfig.maxOnRouteToleranceMeters) {
        _progress = p.alongMeters;
      }
    }
    return true;
  }

  void clear() {
    _geometry = null;
    _progress = 0;
  }

  /// Matches a fix. Does not commit; call [commit] with the rendered progress.
  RouteMatch match(
    LatLng p, {
    double accuracyMeters = 0,
    double speedMps = 0,
    double secondsSinceLast = 2,
  }) {
    final RouteGeometry? g = _geometry;
    if (g == null) {
      return RouteMatch(
        onRoute: false,
        alongMeters: 0,
        offRouteMeters: double.infinity,
        point: p,
      );
    }
    final double tolerance = math.min(
      MapAnimationConfig.maxOnRouteToleranceMeters,
      math.max(MapAnimationConfig.onRouteToleranceMeters, accuracyMeters * 1.5),
    );
    final double reach = math
        .max(250, speedMps * secondsSinceLast * 3 + 100)
        .toDouble();
    final RouteProjection local = g.project(
      p,
      fromAlong: math.max(
        0,
        _progress - MapAnimationConfig.backwardToleranceMeters,
      ),
      toAlong: _progress + reach,
    );
    if (local.distanceMeters <= tolerance) {
      final double along = math.max(local.alongMeters, _progress);
      return RouteMatch(
        onRoute: true,
        alongMeters: along,
        offRouteMeters: local.distanceMeters,
        point: g.pointAt(along),
      );
    }
    // Not near the expected stretch. A forward hit further along is a real
    // skip (missed fixes); a hit behind is ignored to keep progress forward.
    final RouteProjection global = g.project(p, fromAlong: _progress);
    if (global.distanceMeters <= tolerance) {
      return RouteMatch(
        onRoute: true,
        alongMeters: global.alongMeters,
        offRouteMeters: global.distanceMeters,
        point: global.point,
      );
    }
    return RouteMatch(
      onRoute: false,
      alongMeters: _progress,
      offRouteMeters: math.min(local.distanceMeters, global.distanceMeters),
      point: p,
    );
  }

  /// Commits rendered progress. Progress only moves forward.
  void commit(double along) {
    final double total = totalMeters;
    final double clamped = along.clamp(0, total).toDouble();
    if (clamped > _progress) _progress = clamped;
  }

  List<LatLng> remainingFrom(double along) =>
      _geometry?.remainingFrom(along) ?? const <LatLng>[];

  static bool _samePoints(List<LatLng> a, List<LatLng> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) {
      // RouteGeometry drops duplicate points, so compare loosely.
      if (b.isEmpty || a.isEmpty) return a.isEmpty && b.isEmpty;
      final RouteGeometry cleaned = RouteGeometry(b);
      if (cleaned.points.length != a.length) return false;
      b = cleaned.points;
    }
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
