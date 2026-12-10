import 'dart:math' as math;

import '../models/lat_lng.dart';

abstract final class GeoMath {
  static const double _earth = 6371000;

  static double meters(LatLng a, LatLng b) {
    final double dLat = _rad(b.latitude - a.latitude);
    final double dLon = _rad(b.longitude - a.longitude);
    final double lat1 = _rad(a.latitude);
    final double lat2 = _rad(b.latitude);
    final double h =
        math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1) *
            math.cos(lat2) *
            math.sin(dLon / 2) *
            math.sin(dLon / 2);
    return 2 * _earth * math.asin(math.sqrt(h.clamp(0, 1)));
  }

  /// Degrees clockwise from north. 0 is north, 90 is east.
  static double bearing(LatLng from, LatLng to) {
    final double lat1 = _rad(from.latitude);
    final double lat2 = _rad(to.latitude);
    final double dLon = _rad(to.longitude - from.longitude);
    final double y = math.sin(dLon) * math.cos(lat2);
    final double x =
        math.cos(lat1) * math.sin(lat2) -
        math.sin(lat1) * math.cos(lat2) * math.cos(dLon);
    return (math.atan2(y, x) * 180 / math.pi + 360) % 360;
  }

  /// Moves [origin] [meters] along [bearingDegrees].
  static LatLng offset(LatLng origin, double bearingDegrees, double meters) {
    final double br = _rad(bearingDegrees);
    final double dLat = (meters * math.cos(br)) / 110540;
    final double cosLat = math.cos(_rad(origin.latitude)).abs().clamp(0.2, 1);
    final double dLng = (meters * math.sin(br)) / (111320 * cosLat);
    return LatLng(origin.latitude + dLat, origin.longitude + dLng);
  }

  /// Local east/north metres of [p] relative to [origin]. Accurate for the
  /// few-kilometre spans used by route projection.
  static (double, double) localMeters(LatLng origin, LatLng p) {
    final double cosLat = math.cos(_rad(origin.latitude)).abs().clamp(0.01, 1);
    final double x = (p.longitude - origin.longitude) * 111320 * cosLat;
    final double y = (p.latitude - origin.latitude) * 110540;
    return (x, y);
  }

  static double _rad(double degrees) => degrees * math.pi / 180;
}
