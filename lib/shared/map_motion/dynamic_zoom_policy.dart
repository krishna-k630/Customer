import 'dart:math' as math;

import 'map_animation_config.dart';
import 'map_viewport_calculator.dart';

/// Follow-mode zoom from remaining distance, speed and the real viewport.
///
/// The geometric zoom shows the next stretch of road (longer when faster)
/// between the bike and the top of the visible map. It is then held inside a
/// band for the remaining distance. Hysteresis and a minimum interval stop
/// the zoom from oscillating; the camera eases toward the target.
class DynamicZoomPolicy {
  double? _target;
  DateTime? _changedAt;

  double? get target => _target;

  void reset() {
    _target = null;
    _changedAt = null;
  }

  /// Zoom band for the remaining distance (the product's starting ranges).
  static (double, double) bandFor(double remainingMeters) {
    if (remainingMeters < 200) return (17, 18);
    if (remainingMeters < 500) return (16.5, 17.5);
    if (remainingMeters < 1000) return (15.5, 17);
    if (remainingMeters < 3000) return (14, 16);
    if (remainingMeters < 5000) return (13, 15);
    return (MapAnimationConfig.minTrackingZoom, 14.5);
  }

  /// Unfiltered zoom for these conditions.
  static double idealZoom({
    required double remainingMeters,
    required double speedMps,
    required double latitude,
    required MapViewport viewport,
    double belowCenter = MapAnimationConfig.followBelowCenter,
  }) {
    final double lookAhead = math
        .min(math.max(150, speedMps * 25), math.max(60, remainingMeters))
        .clamp(60, 2500)
        .toDouble();
    // Pixels from the bike up to the top of the visible area, keeping a
    // little headroom.
    final double px = viewport.unobstructed.height * (0.5 + belowCenter) * 0.85;
    final double cosLat = math.cos(latitude * math.pi / 180).abs();
    final double geometric =
        math.log(156543.03392 * cosLat * px / lookAhead) / math.ln2;
    final (double lo, double hi) = bandFor(remainingMeters);
    return geometric
        .clamp(lo, hi)
        .clamp(
          MapAnimationConfig.minTrackingZoom,
          MapAnimationConfig.maxTrackingZoom,
        )
        .toDouble();
  }

  /// Target zoom with hysteresis. Changes only when the ideal zoom moved by
  /// at least [MapAnimationConfig.zoomHysteresis], and not too often.
  double update({
    required double remainingMeters,
    required double speedMps,
    required double latitude,
    required MapViewport viewport,
    required DateTime now,
  }) {
    final double ideal = idealZoom(
      remainingMeters: remainingMeters,
      speedMps: speedMps,
      latitude: latitude,
      viewport: viewport,
    );
    final double? current = _target;
    if (current == null) {
      _target = ideal;
      _changedAt = now;
      return ideal;
    }
    final DateTime? changed = _changedAt;
    final bool tooSoon =
        changed != null &&
        now.difference(changed) < MapAnimationConfig.minZoomTargetInterval;
    if (!tooSoon &&
        (ideal - current).abs() >= MapAnimationConfig.zoomHysteresis) {
      _target = ideal;
      _changedAt = now;
    }
    return _target!;
  }
}
