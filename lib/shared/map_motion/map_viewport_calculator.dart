import 'dart:math' as math;
import 'dart:ui';

import 'package:equatable/equatable.dart';

import '../models/lat_lng.dart';
import 'geo_math.dart';
import 'heading_interpolator.dart';

/// Camera as the live-tracking code commands it.
class CameraPose extends Equatable {
  const CameraPose({
    required this.target,
    required this.zoom,
    this.bearing = 0,
    this.tilt = 0,
  });

  final LatLng target;
  final double zoom;
  final double bearing;
  final double tilt;

  CameraPose lerp(CameraPose to, double t) {
    return CameraPose(
      target: target.lerp(to.target, t),
      zoom: zoom + (to.zoom - zoom) * t,
      bearing: HeadingInterpolator.lerp(bearing, to.bearing, t),
      tilt: tilt + (to.tilt - tilt) * t,
    );
  }

  @override
  List<Object?> get props => [target, zoom, bearing, tilt];

  @override
  String toString() =>
      'CameraPose(${target.latitude.toStringAsFixed(6)},'
      '${target.longitude.toStringAsFixed(6)} z=${zoom.toStringAsFixed(2)} '
      'b=${bearing.toStringAsFixed(1)} t=${tilt.toStringAsFixed(0)})';
}

/// The map widget size and the parts covered by overlays (top cards, bottom
/// sheet, safe areas), in logical pixels.
///
/// The same insets are given to `GoogleMap.padding`, so the native camera
/// target sits at the centre of [unobstructed]. Nothing else adds padding,
/// so the bottom sheet is counted exactly once.
class MapViewport extends Equatable {
  const MapViewport({required this.size, required this.insets});

  final Size size;
  final EdgeInsetsLike insets;

  Rect get unobstructed => Rect.fromLTRB(
    insets.left,
    insets.top,
    size.width - insets.right,
    size.height - insets.bottom,
  );

  bool get isValid =>
      size.width >= 120 &&
      size.height >= 160 &&
      unobstructed.width >= 100 &&
      unobstructed.height >= 100;

  @override
  List<Object?> get props => [size, insets];

  @override
  String toString() =>
      'Viewport(${size.width.toStringAsFixed(0)}x${size.height.toStringAsFixed(0)} '
      'insets=$insets visible=${unobstructed.width.toStringAsFixed(0)}x'
      '${unobstructed.height.toStringAsFixed(0)})';
}

/// Plain left/top/right/bottom insets, so this file has no Flutter widget
/// dependency and stays unit-testable.
class EdgeInsetsLike extends Equatable {
  const EdgeInsetsLike({
    this.left = 0,
    this.top = 0,
    this.right = 0,
    this.bottom = 0,
  });

  static const EdgeInsetsLike zero = EdgeInsetsLike();

  final double left;
  final double top;
  final double right;
  final double bottom;

  bool closeTo(EdgeInsetsLike other, double tolerance) =>
      (left - other.left).abs() <= tolerance &&
      (top - other.top).abs() <= tolerance &&
      (right - other.right).abs() <= tolerance &&
      (bottom - other.bottom).abs() <= tolerance;

  @override
  List<Object?> get props => [left, top, right, bottom];

  @override
  String toString() =>
      'L${left.toStringAsFixed(0)} T${top.toStringAsFixed(0)} '
      'R${right.toStringAsFixed(0)} B${bottom.toStringAsFixed(0)}';
}

/// Web-Mercator camera maths matching the Google Maps mobile SDKs
/// (256-dp tiles). Used to choose zoom without `newLatLngBounds`, whose
/// result depends on native layout timing.
abstract final class MapViewportCalculator {
  static const double _tile = 256;

  static double _worldX(double lng) => (lng + 180) / 360 * _tile;

  static double _worldY(double lat) {
    final double clamped = lat.clamp(-85.05112878, 85.05112878).toDouble();
    final double s = math.sin(clamped * math.pi / 180);
    return (0.5 - math.log((1 + s) / (1 - s)) / (4 * math.pi)) * _tile;
  }

  static double _lngFromX(double x) => x / _tile * 360 - 180;

  static double _latFromY(double y) {
    final double n = math.pi - 2 * math.pi * y / _tile;
    return 180 / math.pi * math.atan(0.5 * (math.exp(n) - math.exp(-n)));
  }

  static double metersPerPixel(double zoom, double latitude) {
    return 156543.03392 *
        math.cos(latitude * math.pi / 180).abs() /
        math.pow(2, zoom);
  }

  /// Largest zoom that keeps every point inside the unobstructed area, minus
  /// [marginPx] on each side, north-up. The returned target centres the
  /// points inside the unobstructed area.
  static CameraPose fit(
    List<LatLng> points,
    MapViewport viewport, {
    double marginPx = 28,
    double minZoom = 3,
    double maxZoom = 18,
  }) {
    if (points.isEmpty) {
      throw ArgumentError('fit needs at least one point');
    }
    double minX = double.infinity, maxX = -double.infinity;
    double minY = double.infinity, maxY = -double.infinity;
    for (final LatLng p in points) {
      final double x = _worldX(p.longitude);
      final double y = _worldY(p.latitude);
      minX = math.min(minX, x);
      maxX = math.max(maxX, x);
      minY = math.min(minY, y);
      maxY = math.max(maxY, y);
    }
    final Rect box = viewport.unobstructed;
    final double w = math.max(1, box.width - marginPx * 2);
    final double h = math.max(1, box.height - marginPx * 2);
    final double spanX = maxX - minX;
    final double spanY = maxY - minY;
    double zoom = maxZoom;
    if (spanX > 0 || spanY > 0) {
      final double zx = spanX > 0 ? _log2(w / spanX) : maxZoom;
      final double zy = spanY > 0 ? _log2(h / spanY) : maxZoom;
      zoom = math.min(zx, zy);
    }
    zoom = zoom.clamp(minZoom, maxZoom).toDouble();
    final LatLng center = LatLng(
      _latFromY((minY + maxY) / 2),
      _lngFromX((minX + maxX) / 2),
    );
    return CameraPose(target: center, zoom: zoom);
  }

  /// Screen position (logical px, map widget coordinates) of [p] for
  /// [camera], with the camera target at the centre of the unobstructed area.
  /// Tilt is ignored (live tracking uses ≤ 30°; overview is flat).
  static Offset project(LatLng p, CameraPose camera, MapViewport viewport) {
    final double scale = math.pow(2, camera.zoom).toDouble();
    final double dx =
        (_worldX(p.longitude) - _worldX(camera.target.longitude)) * scale;
    final double dy =
        (_worldY(p.latitude) - _worldY(camera.target.latitude)) * scale;
    final double r = -camera.bearing * math.pi / 180;
    final double rx = dx * math.cos(r) - dy * math.sin(r);
    final double ry = dx * math.sin(r) + dy * math.cos(r);
    final Offset c = viewport.unobstructed.center;
    return Offset(c.dx + rx, c.dy + ry);
  }

  /// True when every point is inside the unobstructed area (± [tolerance]).
  static bool allVisible(
    List<LatLng> points,
    CameraPose camera,
    MapViewport viewport, {
    double tolerance = 0,
  }) {
    final Rect box = viewport.unobstructed.inflate(tolerance);
    for (final LatLng p in points) {
      if (!box.contains(project(p, camera, viewport))) return false;
    }
    return true;
  }

  /// Camera target that puts [vehicle] [belowCenter] × visible height below
  /// the visible centre, with the screen's "up" along [bearing].
  static LatLng followTarget({
    required LatLng vehicle,
    required double bearing,
    required double zoom,
    required MapViewport viewport,
    double belowCenter = 0.18,
  }) {
    final double px = viewport.unobstructed.height * belowCenter;
    final double meters = px * metersPerPixel(zoom, vehicle.latitude);
    return GeoMath.offset(vehicle, bearing, meters);
  }

  /// Representative points of a long polyline: the extremes plus an even
  /// sample, so verification calls stay few.
  static List<LatLng> sample(List<LatLng> points, {int max = 12}) {
    if (points.length <= max) return List<LatLng>.from(points);
    LatLng north = points.first, south = points.first;
    LatLng east = points.first, west = points.first;
    for (final LatLng p in points) {
      if (p.latitude > north.latitude) north = p;
      if (p.latitude < south.latitude) south = p;
      if (p.longitude > east.longitude) east = p;
      if (p.longitude < west.longitude) west = p;
    }
    final List<LatLng> out = <LatLng>[
      north,
      south,
      east,
      west,
      points.first,
      points.last,
    ];
    final int remaining = max - out.length;
    for (int i = 1; i <= remaining; i++) {
      out.add(points[(points.length - 1) * i ~/ (remaining + 1)]);
    }
    return out;
  }

  static double _log2(double v) => math.log(v) / math.ln2;
}
