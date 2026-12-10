import 'dart:math' as math;

import '../models/lat_lng.dart';
import 'geo_math.dart';
import 'heading_interpolator.dart';
import 'location_sample.dart';
import 'map_animation_config.dart';
import 'route_progress_controller.dart';
import 'tracking_log.dart';

/// The rendered vehicle. Marker, camera and route trimming all read this one
/// value, so they can never disagree.
class VehiclePose {
  const VehiclePose({
    required this.position,
    required this.headingDegrees,
    required this.moving,
    required this.speedMps,
    this.alongMeters,
  });

  final LatLng position;
  final double headingDegrees;
  final bool moving;
  final double speedMps;

  /// Distance along the active route, or null while off-route.
  final double? alongMeters;
}

typedef _Ease = double Function(double t);

class _Glide {
  _Glide({
    required this.fromPos,
    required this.toPos,
    required this.start,
    required this.durationMs,
    required this.ease,
    this.fromAlong,
    this.toAlong,
  });

  final LatLng fromPos;
  final LatLng toPos;
  final double? fromAlong;
  final double? toAlong;
  final DateTime start;
  final int durationMs;
  final _Ease ease;

  bool get alongRoute => fromAlong != null && toAlong != null;
}

/// Frame-based vehicle interpolation.
///
/// * Each fix starts a glide from the current rendered position, so a fix
///   that arrives mid-glide never causes a jump.
/// * On the route the bike moves by distance-along, so it follows corners
///   instead of cutting the chord between two fixes.
/// * Glide time follows the measured fix interval, so the bike keeps moving
///   between fixes and stops only after the last real fix.
class VehicleMotionController {
  VehicleMotionController(this.route);

  final RouteProgressController route;

  LatLng? _pos;
  double _heading = 0;
  double _headingTarget = 0;
  double? _along;
  double _speed = 0;
  _Glide? _glide;
  DateTime? _lastReceive;
  DateTime? _lastTick;
  LocationSample? _lastSample;
  double _intervalEmaMs = MapAnimationConfig.defaultSampleIntervalMs.toDouble();
  bool _intervalMeasured = false;

  bool get hasPosition => _pos != null;
  bool get isGliding => _glide != null;
  double get measuredIntervalMs => _intervalEmaMs;
  int get currentGlideMs => _glide?.durationMs ?? 0;

  bool get needsFrames =>
      _glide != null ||
      HeadingInterpolator.shortestDelta(_heading, _headingTarget).abs() > 0.05;

  VehiclePose? get pose {
    final LatLng? p = _pos;
    if (p == null) return null;
    return VehiclePose(
      position: p,
      headingDegrees: _heading,
      moving: _glide != null,
      speedMps: _speed,
      alongMeters: _along,
    );
  }

  /// Feeds one accepted fix. Returns the route match for deviation checks.
  RouteMatch? ingest(LocationSample s, DateTime now) {
    final DateTime? lastReceive = _lastReceive;
    if (lastReceive != null) {
      final double gap = now.difference(lastReceive).inMilliseconds.toDouble();
      if (gap >= 250 && gap <= MapAnimationConfig.maxMeasuredGapMs) {
        _intervalEmaMs = _intervalMeasured
            ? _intervalEmaMs * 0.7 + gap * 0.3
            : gap;
        _intervalMeasured = true;
      }
    }
    _lastReceive = now;

    final LocationSample? previous = _lastSample;
    final double secondsSinceLast = previous == null
        ? 2
        : (s.timestamp.difference(previous.timestamp).inMilliseconds / 1000)
              .clamp(0.2, 60)
              .toDouble();
    final double derived = previous == null
        ? 0
        : GeoMath.meters(previous.position, s.position) / secondsSinceLast;
    // Browser and some phone GPS report ~0 speed while moving. The parked
    // test trusts the reported speed (derived speed is noisy at rest), but
    // the glide uses the larger one so a moving bike never eases to a stop
    // between fixes.
    final double reported = s.speedMps ?? derived;
    final double parkedSpeed = reported.isFinite ? math.max(0, reported) : 0;
    final double speed = math.max(s.speedMps ?? 0, derived);
    _speed = speed.isFinite ? math.max(0, speed) : 0;
    _lastSample = s;

    final RouteMatch? match = route.hasRoute
        ? route.match(
            s.position,
            accuracyMeters: s.accuracyMeters,
            speedMps: _speed,
            secondsSinceLast: secondsSinceLast,
          )
        : null;
    final bool onRoute = match?.onRoute ?? false;
    final LatLng target = onRoute ? match!.point : s.position;

    final LatLng? current = _pos;
    if (current == null) {
      _pos = target;
      _along = onRoute ? match!.alongMeters : null;
      if (_along != null) route.commit(_along!);
      _heading = _initialHeading(s);
      _headingTarget = _heading;
      _log('first-fix', s, target, 0);
      return match;
    }

    final LatLng end = _glide?.toPos ?? current;
    final double displacement = GeoMath.meters(end, target);
    final bool parked =
        parkedSpeed < MapAnimationConfig.stationarySpeedMps &&
        displacement <
            math.max(
              MapAnimationConfig.stationaryMeters,
              s.accuracyMeters * 0.4,
            );
    if (parked) {
      // Finish the glide in progress; never invent movement from jitter.
      _log('parked', s, target, 0);
      return match;
    }

    final double jump = GeoMath.meters(current, target);
    if (jump > MapAnimationConfig.teleportMeters ||
        (secondsSinceLast > 30 && jump > 150)) {
      _pos = target;
      _along = onRoute ? match!.alongMeters : null;
      if (_along != null) route.commit(_along!);
      _glide = null;
      _headingTarget = _travelHeading(s, current, target, onRoute);
      _heading = _headingTarget;
      _log('teleport', s, target, 0);
      return match;
    }

    final bool stopping = _speed < MapAnimationConfig.stationarySpeedMps;
    final bool fromRest = _glide == null;
    final _Ease ease = stopping
        ? _easeOutCubic
        : (fromRest ? _easeInLinear : _linear);
    // Normally the glide spans the fix interval. When a publisher holds one
    // position and then catches up in a big step, the bike would cover that
    // step in a couple of seconds; instead it travels it at a believable
    // speed so the catch-up still looks like riding, not a jump.
    // Only when the publisher itself says it is (nearly) stopped: a real
    // fast vehicle reports its speed and keeps the normal interval glide.
    final bool lowReportedSpeed =
        s.speedMps != null &&
        s.speedMps! < MapAnimationConfig.catchUpBelowSpeedMps;
    final double catchUpMs = lowReportedSpeed
        ? jump / MapAnimationConfig.maxCatchUpSpeedMps * 1000
        : 0;
    final int duration = math
        .max(_intervalEmaMs * MapAnimationConfig.glideStretch, catchUpMs)
        .round()
        .clamp(MapAnimationConfig.minGlideMs, MapAnimationConfig.maxGlideMs)
        .toInt();

    final double? fromAlong = _along;
    if (onRoute && fromAlong != null) {
      final double toAlong = math.max(match!.alongMeters, fromAlong);
      _glide = _Glide(
        fromPos: current,
        toPos: route.geometry!.pointAt(toAlong),
        fromAlong: fromAlong,
        toAlong: toAlong,
        start: now,
        durationMs: duration,
        ease: ease,
      );
    } else {
      _glide = _Glide(
        fromPos: current,
        toPos: target,
        toAlong: onRoute ? match!.alongMeters : null,
        start: now,
        durationMs: duration,
        ease: ease,
      );
      _headingTarget = _travelHeading(s, current, target, false);
    }
    _log('glide', s, target, duration);
    return match;
  }

  /// Advances the rendered pose. Returns true when it changed.
  bool tick(DateTime now) {
    final DateTime? last = _lastTick;
    _lastTick = now;
    final double dt = last == null
        ? 1 / 60
        : (now.difference(last).inMicroseconds / 1e6).clamp(0, 0.1).toDouble();
    bool changed = false;

    final _Glide? g = _glide;
    if (g != null) {
      final double raw = (now.difference(g.start).inMilliseconds / g.durationMs)
          .clamp(0, 1)
          .toDouble();
      final double e = g.ease(raw);
      final RouteGeometry? geometry = route.geometry;
      if (g.alongRoute && geometry != null) {
        final double a = g.fromAlong! + (g.toAlong! - g.fromAlong!) * e;
        _pos = geometry.pointAt(a);
        _along = a;
        route.commit(a);
        if (g.toAlong! - g.fromAlong! > 0.5) {
          _headingTarget = geometry.bearingAt(
            a,
            lookAhead: MapAnimationConfig.headingLookAheadMeters,
          );
        }
      } else {
        _pos = g.fromPos.lerp(g.toPos, e);
      }
      if (raw >= 1) {
        _pos = g.toPos;
        if (!g.alongRoute) {
          _along = g.toAlong;
          if (_along != null) route.commit(_along!);
        }
        _glide = null;
      }
      changed = true;
    }

    final double delta = HeadingInterpolator.shortestDelta(
      _heading,
      _headingTarget,
    );
    if (delta.abs() > 0.05) {
      double step =
          delta * (1 - math.exp(-dt / MapAnimationConfig.headingTauSeconds));
      final double cap = MapAnimationConfig.maxHeadingRateDegPerSec * dt;
      step = step.clamp(-cap, cap).toDouble();
      if (step.abs() < 0.02) step = delta;
      _heading = HeadingInterpolator.normalize(_heading + step);
      changed = true;
    }
    return changed;
  }

  /// Call after [RouteProgressController.replace]. Keeps the bike where it is
  /// and re-anchors it on the new route.
  void onRouteReplaced() {
    final LatLng? p = _pos;
    final _Glide? g = _glide;
    if (g != null && g.alongRoute) {
      _glide = _Glide(
        fromPos: p ?? g.fromPos,
        toPos: g.toPos,
        start: DateTime.now(),
        durationMs: math.max(
          MapAnimationConfig.minGlideMs,
          g.durationMs - DateTime.now().difference(g.start).inMilliseconds,
        ),
        ease: g.ease,
      );
    }
    _along = null;
    final RouteGeometry? geometry = route.geometry;
    if (p != null && geometry != null) {
      final RouteProjection hit = geometry.project(p);
      if (hit.distanceMeters <= MapAnimationConfig.maxOnRouteToleranceMeters) {
        _along = hit.alongMeters;
        route.commit(hit.alongMeters);
      }
    }
  }

  /// Ride ended: finish nothing further and hold the last pose.
  void freeze() {
    final _Glide? g = _glide;
    if (g != null) _pos = _pos ?? g.toPos;
    _glide = null;
    _headingTarget = _heading;
  }

  void reset() {
    _pos = null;
    _glide = null;
    _along = null;
    _lastSample = null;
    _lastReceive = null;
    _lastTick = null;
    _intervalMeasured = false;
    _intervalEmaMs = MapAnimationConfig.defaultSampleIntervalMs.toDouble();
  }

  double _initialHeading(LocationSample s) {
    final RouteGeometry? g = route.geometry;
    if (_along != null && g != null) {
      return g.bearingAt(
        _along!,
        lookAhead: MapAnimationConfig.headingLookAheadMeters,
      );
    }
    if (s.hasHeading) return HeadingInterpolator.normalize(s.headingDegrees!);
    return 0;
  }

  double _travelHeading(
    LocationSample s,
    LatLng from,
    LatLng to,
    bool onRoute,
  ) {
    final RouteGeometry? g = route.geometry;
    if (onRoute && _along != null && g != null) {
      return g.bearingAt(
        _along!,
        lookAhead: MapAnimationConfig.headingLookAheadMeters,
      );
    }
    // GPS course is reliable only while really moving.
    if (s.hasHeading && _speed >= 1.5 && s.headingDegrees != 0) {
      return HeadingInterpolator.normalize(s.headingDegrees!);
    }
    if (GeoMath.meters(from, to) >= 6) return GeoMath.bearing(from, to);
    return _headingTarget;
  }

  void _log(String kind, LocationSample s, LatLng target, int durationMs) {
    TrackingLog.event('motion', <String, Object?>{
      'kind': kind,
      'raw': s.position,
      'snapped': target,
      'rendered': _pos,
      'accuracy': s.accuracyMeters,
      'speed': _speed,
      'intervalEmaMs': _intervalEmaMs.round(),
      'glideMs': durationMs,
      'along': _along,
    });
  }
}

double _linear(double t) => t;

double _easeOutCubic(double t) {
  final double u = 1 - t;
  return 1 - u * u * u;
}

/// Gentle start from rest, then constant speed.
double _easeInLinear(double t) {
  const double k = 0.25;
  if (t >= k) return (t - k / 2) / (1 - k / 2);
  return (t * t / (2 * k)) / (1 - k / 2);
}
