import 'dart:ui';

import 'package:ridex_customer_demo/shared/map_motion/camera_coordinator.dart';
import 'package:ridex_customer_demo/shared/map_motion/location_sample.dart';
import 'package:ridex_customer_demo/shared/map_motion/map_viewport_calculator.dart';
import 'package:ridex_customer_demo/shared/models/lat_lng.dart';

/// Records native camera commands and answers screen-point queries with the
/// same Mercator maths the Google Maps SDK uses.
class FakeCameraDriver implements MapCameraDriver {
  FakeCameraDriver(this.viewport);

  MapViewport viewport;
  final List<CameraPose> moves = <CameraPose>[];
  final List<CameraPose> animations = <CameraPose>[];
  CameraPose? current;

  int get commands => moves.length + animations.length;

  @override
  Future<void> moveTo(CameraPose pose) async {
    moves.add(pose);
    current = pose;
  }

  @override
  Future<void> animateTo(CameraPose pose, Duration duration) async {
    animations.add(pose);
    current = pose;
  }

  @override
  Future<Offset?> screenPoint(LatLng point) async {
    final CameraPose? cam = current;
    if (cam == null) return null;
    return MapViewportCalculator.project(point, cam, viewport);
  }
}

const MapViewport phoneViewport = MapViewport(
  size: Size(392, 850),
  insets: EdgeInsetsLike(left: 12, top: 150, right: 68, bottom: 238),
);

/// A straight road heading north, about 1.1 km long.
List<LatLng> northRoad({int points = 12}) =>
    List<LatLng>.generate(points, (i) => LatLng(17.4400 + i * 0.0009, 78.3800));

/// An L-shaped road: 300 m north, then 300 m east.
const List<LatLng> cornerRoad = <LatLng>[
  LatLng(17.4400, 78.3800),
  LatLng(17.4427, 78.3800),
  LatLng(17.4427, 78.38283),
];

LocationSample sample(
  LatLng p, {
  required DateTime at,
  double? speed = 8,
  double? heading,
  double accuracy = 5,
  int? seq,
  String? rideId,
  String? captainId,
  DateTime? received,
}) {
  return LocationSample(
    position: p,
    timestamp: at,
    receivedAt: received ?? at,
    speedMps: speed,
    headingDegrees: heading,
    accuracyMeters: accuracy,
    sequence: seq,
    rideId: rideId,
    captainId: captainId,
  );
}
