import 'dart:math' as math;

import '../models/lat_lng.dart';
import 'camera_coordinator.dart';
import 'geo_math.dart';
import 'location_sample.dart';
import 'map_animation_config.dart';
import 'route_deviation_detector.dart';
import 'route_progress_controller.dart';
import 'tracking_log.dart';
import 'vehicle_motion_controller.dart';

/// Ride stage as the map needs it.
enum TrackingStage {
  /// Captain assigned / on the way: track captain → pickup.
  toPickup,

  /// Captain at pickup, waiting for OTP.
  atPickup,

  /// Ride started: track captain → destination.
  toDestination,
  completed,
  cancelled;

  bool get ended =>
      this == TrackingStage.completed || this == TrackingStage.cancelled;
  bool get showsPickup =>
      this == TrackingStage.toPickup || this == TrackingStage.atPickup;
  bool get showsDestination => this == TrackingStage.toDestination;
}

class TrackingProgress {
  const TrackingProgress({
    required this.remainingMeters,
    required this.totalMeters,
    required this.hasRoute,
  });

  final double remainingMeters;
  final double totalMeters;
  final bool hasRoute;

  /// Share of the route still ahead, for scaling a route-based ETA.
  double get remainingFraction => totalMeters <= 0
      ? 1
      : (remainingMeters / totalMeters).clamp(0, 1).toDouble();
}

/// One live-tracking session for one ride: owns route progress, vehicle
/// motion, deviation detection and the camera, and tears them all down when
/// the ride ends.
class TrackingSessionManager {
  TrackingSessionManager({CameraCoordinator? camera})
    : camera = camera ?? CameraCoordinator() {
    motion = VehicleMotionController(route);
  }

  final RouteProgressController route = RouteProgressController();
  final RouteDeviationDetector deviation = RouteDeviationDetector();
  final CameraCoordinator camera;
  late final VehicleMotionController motion;

  TrackingStage _stage = TrackingStage.toPickup;
  LatLng? pickup;
  LatLng? destination;
  LocationSample? _lastSample;
  LatLng? _travelAnchor;
  int _fastSamples = 0;
  bool _travelling = false;
  bool _disposed = false;

  TrackingStage get stage => _stage;
  bool get vehicleTravelling => _travelling;
  bool get disposed => _disposed;

  LatLng? get stageTarget => _stage.showsDestination ? destination : pickup;

  /// Returns true when the stage changed.
  bool setStage(TrackingStage next) {
    if (next == _stage) return false;
    final TrackingStage previous = _stage;
    _stage = next;
    TrackingLog.event('stage', <String, Object?>{
      'from': previous.name,
      'to': next.name,
    });
    if (next.ended) {
      motion.freeze();
      camera.complete();
    } else {
      camera.sceneChanged();
    }
    return true;
  }

  /// Returns true when the route changed.
  bool setRoute(List<LatLng> points) {
    final bool changed = route.replace(points, vehicle: motion.pose?.position);
    if (!changed) return false;
    motion.onRouteReplaced();
    deviation.reset();
    camera.sceneChanged();
    TrackingLog.event('route', <String, Object?>{
      'points': points.length,
      'lengthM': route.totalMeters,
      'progressM': route.progressMeters,
    });
    return true;
  }

  /// Feeds an accepted fix. Returns true when a reroute should be requested.
  bool ingest(LocationSample sample, DateTime now) {
    if (_disposed || _stage.ended) return false;
    if (_lastSample == sample) return false;
    _lastSample = sample;
    final RouteMatch? match = motion.ingest(sample, now);
    _updateTravelling(sample);
    if (match == null) return false;
    if (!match.onRoute) {
      TrackingLog.event('deviation', <String, Object?>{
        'offRouteM': match.offRouteMeters,
        'consecutive': deviation.consecutiveOffRoute + 1,
      });
    }
    return deviation.offer(match, now);
  }

  bool tick(DateTime now) => !_disposed && motion.tick(now);

  double get remainingMeters {
    final VehiclePose? pose = motion.pose;
    if (route.hasRoute) {
      final double along = pose?.alongMeters ?? route.progressMeters;
      return math.max(0, route.totalMeters - along);
    }
    final LatLng? target = stageTarget;
    if (pose == null || target == null) return 0;
    return GeoMath.meters(pose.position, target);
  }

  /// Remaining polyline, starting just behind the rendered bike.
  List<LatLng> remainingRoute() {
    if (!route.hasRoute) return const <LatLng>[];
    final double along = motion.pose?.alongMeters ?? route.progressMeters;
    return route.remainingFrom(
      math.max(0, along - MapAnimationConfig.trimBehindMeters),
    );
  }

  TrackingProgress progress() => TrackingProgress(
    remainingMeters: remainingMeters,
    totalMeters: route.totalMeters,
    hasRoute: route.hasRoute,
  );

  /// Untracked context line (see [TrackingScene.previewRoute]).
  List<LatLng> previewRoute = const <LatLng>[];

  TrackingScene scene() => TrackingScene(
    previewRoute: previewRoute,
    vehicle: motion.pose,
    remainingRoute: remainingRoute(),
    stageTarget: stageTarget,
    remainingMeters: remainingMeters,
    vehicleTravelling: _travelling,
  );

  void _updateTravelling(LocationSample s) {
    if (_travelling) return;
    final LatLng anchor = _travelAnchor ??= s.position;
    final double moved = GeoMath.meters(anchor, s.position);
    final double speed = s.speedMps ?? 0;
    _fastSamples = speed >= MapAnimationConfig.followStartSpeedMps
        ? _fastSamples + 1
        : 0;
    // Indoor GPS wanders by tens of metres; that is not the captain riding.
    final double needed = math.max(
      MapAnimationConfig.followStartMeters,
      s.accuracyMeters * 2,
    );
    if (moved >= needed || _fastSamples >= 3) {
      _travelling = true;
      TrackingLog.event('movement-started', <String, Object?>{
        'movedM': moved,
        'speed': speed,
      });
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    motion.freeze();
    camera.complete();
    camera.detach();
  }
}
