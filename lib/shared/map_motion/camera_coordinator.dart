import 'dart:math' as math;
import 'dart:ui';

import '../models/lat_lng.dart';
import 'camera_tracking_state.dart';
import 'dynamic_zoom_policy.dart';
import 'geo_math.dart';
import 'heading_interpolator.dart';
import 'map_animation_config.dart';
import 'map_viewport_calculator.dart';
import 'native_update_governor.dart';
import 'tracking_log.dart';
import 'vehicle_motion_controller.dart';

/// The only thing allowed to move the live-tracking camera.
abstract class MapCameraDriver {
  /// Instant camera change. Completes when the native map applied it.
  Future<void> moveTo(CameraPose pose);

  Future<void> animateTo(CameraPose pose, Duration duration);

  /// Screen position in logical pixels of the map widget, or null when the
  /// platform cannot answer.
  Future<Offset?> screenPoint(LatLng point);
}

/// What the camera may need to show this frame.
class TrackingScene {
  const TrackingScene({
    required this.vehicle,
    required this.remainingRoute,
    required this.stageTarget,
    required this.remainingMeters,
    required this.vehicleTravelling,
    this.previewRoute = const <LatLng>[],
  });

  final VehiclePose? vehicle;
  final List<LatLng> remainingRoute;

  /// Pickup before the ride starts, destination after.
  final LatLng? stageTarget;
  final double remainingMeters;

  /// The captain has really started moving (not GPS jitter).
  final bool vehicleTravelling;

  /// Context line shown but not tracked (the trip route while the captain
  /// is still coming to the pickup). Included in the overview framing.
  final List<LatLng> previewRoute;

  bool get hasRoute => remainingRoute.length >= 2;
  bool get hasAnyRoute => hasRoute || previewRoute.length >= 2;

  List<LatLng> get framePoints => <LatLng>[
    ?vehicle?.position,
    ...remainingRoute,
    ...previewRoute,
    ?stageTarget,
  ];
}

class _Blend {
  _Blend(this.from, this.start, this.durationMs);
  final CameraPose from;
  final DateTime start;
  final int durationMs;
}

/// Central camera state machine for live tracking.
///
/// * Initial fit waits for controller, measured layout, route and positions,
///   then places the camera with one instant move and verifies the result on
///   screen.
/// * Follow mode moves the camera every governed frame from the same rendered
///   vehicle pose that draws the marker, so they cannot drift apart.
/// * Zoom and bearing are eased; transitions are blended by this class, so no
///   native animations overlap with per-frame moves.
/// * Manual gestures come from pointer events, never from camera callbacks,
///   so programmatic moves cannot be mistaken for gestures.
class CameraCoordinator {
  CameraCoordinator({
    DynamicZoomPolicy? zoomPolicy,
    NativeUpdateGovernor? governor,
    this.onStateChanged,
  }) : zoomPolicy = zoomPolicy ?? DynamicZoomPolicy(),
       governor = governor ?? NativeUpdateGovernor();

  final DynamicZoomPolicy zoomPolicy;
  final NativeUpdateGovernor governor;
  final void Function(CameraTrackingState state)? onStateChanged;

  CameraTrackingState _state = CameraTrackingState.initializing;
  MapCameraDriver? _driver;
  MapViewport? _viewport;
  bool _layoutSettled = false;
  CameraPose? _camera;
  bool _busy = false;

  DateTime? _attachedAt;
  bool _initialFitComplete = false;
  bool _initialFitHadVehicle = false;
  bool _autoOverview = true;
  bool _overviewDirty = false;
  DateTime? _overviewSince;
  DateTime? _lastOverviewCheck;

  _Blend? _blend;
  double? _zoom;
  double? _bearing;
  bool _rotating = false;
  double _zoomBias = 0;
  DateTime? _lastFollowFrame;
  bool _followSettled = false;

  CameraTrackingState get state => _state;
  CameraPose? get camera => _camera;
  MapViewport? get viewport => _viewport;
  bool get initialFitComplete => _initialFitComplete;
  bool get busy => _busy;

  /// Whether the widget must keep ticking for the camera's sake.
  bool get needsFrames {
    switch (_state) {
      case CameraTrackingState.initializing:
      case CameraTrackingState.routeOverview:
      case CameraTrackingState.recenter:
        return true;
      case CameraTrackingState.liveFollow:
        return _blend != null || !_followSettled;
      case CameraTrackingState.manualInteraction:
      case CameraTrackingState.rideCompleted:
        return false;
    }
  }

  void attach(MapCameraDriver driver, DateTime now) {
    _driver = driver;
    _attachedAt = now;
  }

  void detach() {
    _driver = null;
  }

  /// [settled] is false while the bottom sheet is still moving.
  void setViewport(MapViewport viewport, {required bool settled}) {
    final MapViewport? previous = _viewport;
    _viewport = viewport;
    _layoutSettled = settled;
    if (previous != viewport && settled) {
      TrackingLog.event('viewport', <String, Object?>{
        'viewport': viewport.toString(),
        'state': _state.name,
      });
      if (_state == CameraTrackingState.routeOverview) _overviewDirty = true;
      _followSettled = false;
    }
  }

  /// Route replaced or ride stage changed: overview frames it again once.
  void sceneChanged() {
    if (_state == CameraTrackingState.routeOverview) _overviewDirty = true;
    _followSettled = false;
  }

  /// Camera position reported by the native map (any source).
  void onCameraReported(CameraPose pose) {
    if (_busy) return;
    _camera = pose;
  }

  void userGesture() {
    if (_state == CameraTrackingState.initializing ||
        _state == CameraTrackingState.rideCompleted ||
        _state == CameraTrackingState.manualInteraction) {
      return;
    }
    _blend = null;
    _setState(CameraTrackingState.manualInteraction, 'gesture');
  }

  void recenter(TrackingScene scene, DateTime now) {
    if (_state == CameraTrackingState.rideCompleted) return;
    _zoomBias = 0;
    if (!_initialFitComplete || scene.vehicle == null) {
      _autoOverview = true;
      _overviewDirty = true;
      _setState(CameraTrackingState.routeOverview, 'recenter-no-vehicle');
      return;
    }
    _beginFollow(
      now,
      MapAnimationConfig.recenterTransitionMs,
      CameraTrackingState.recenter,
      'recenter',
    );
  }

  void showRouteOverview() {
    if (_state == CameraTrackingState.rideCompleted || !_initialFitComplete) {
      return;
    }
    _blend = null;
    _autoOverview = false;
    _overviewDirty = true;
    _overviewSince = DateTime.now();
    _setState(CameraTrackingState.routeOverview, 'overview-button');
  }

  /// Zoom buttons. In follow mode they bias the automatic zoom; elsewhere
  /// they zoom the camera and leave automatic framing.
  Future<void> zoomBy(double delta) async {
    if (_state == CameraTrackingState.rideCompleted) return;
    if (_state == CameraTrackingState.liveFollow ||
        _state == CameraTrackingState.recenter) {
      _zoomBias = (_zoomBias + delta).clamp(-4, 3).toDouble();
      _followSettled = false;
      TrackingLog.event('camera', <String, Object?>{
        'trigger': 'zoom-button',
        'bias': _zoomBias,
      });
      return;
    }
    final MapCameraDriver? driver = _driver;
    final CameraPose? cam = _camera;
    if (driver == null || cam == null || _busy) return;
    if (_state == CameraTrackingState.routeOverview) {
      _setState(CameraTrackingState.manualInteraction, 'zoom-button');
    }
    final CameraPose next = CameraPose(
      target: cam.target,
      zoom: (cam.zoom + delta).clamp(3, 21).toDouble(),
      bearing: cam.bearing,
      tilt: cam.tilt,
    );
    _busy = true;
    try {
      await driver.animateTo(next, const Duration(milliseconds: 250));
      _camera = next;
    } catch (_) {
      // Map disposed mid-animation.
    } finally {
      _busy = false;
    }
  }

  void complete() {
    _blend = null;
    _setState(CameraTrackingState.rideCompleted, 'ride-ended');
  }

  /// Called by the frame loop at the governed native rate.
  Future<void> onFrame(TrackingScene scene, DateTime now) async {
    final MapCameraDriver? driver = _driver;
    final MapViewport? vp = _viewport;
    if (driver == null || vp == null || !vp.isValid || _busy) return;
    switch (_state) {
      case CameraTrackingState.initializing:
        await _tryInitialFit(driver, vp, scene, now);
      case CameraTrackingState.routeOverview:
        if (!_initialFitComplete) {
          await _tryInitialFit(driver, vp, scene, now);
          return;
        }
        if (!_initialFitHadVehicle && scene.vehicle != null) {
          _initialFitHadVehicle = true;
          _overviewDirty = true;
        }
        final DateTime since = _overviewSince ?? now;
        if (_autoOverview &&
            scene.vehicle != null &&
            (scene.vehicleTravelling ||
                MapAnimationConfig.followWithoutMovement) &&
            now.difference(since) >= MapAnimationConfig.minOverviewTime) {
          _beginFollow(
            now,
            MapAnimationConfig.followTransitionMs,
            CameraTrackingState.liveFollow,
            'movement-started',
          );
          await _followFrame(driver, vp, scene, now);
          return;
        }
        await _maintainOverview(driver, vp, scene, now);
      case CameraTrackingState.liveFollow:
      case CameraTrackingState.recenter:
        await _followFrame(driver, vp, scene, now);
      case CameraTrackingState.manualInteraction:
      case CameraTrackingState.rideCompleted:
        return;
    }
  }

  Future<void> _tryInitialFit(
    MapCameraDriver driver,
    MapViewport vp,
    TrackingScene scene,
    DateTime now,
  ) async {
    final Duration waited = now.difference(_attachedAt ?? now);
    // The sheet normally settles within a few hundred ms. If it keeps
    // moving, frame with the current measurement rather than never.
    if (!_layoutSettled && waited < MapAnimationConfig.initialLayoutWait) {
      return;
    }
    if (scene.stageTarget == null &&
        waited < MapAnimationConfig.initialDataWait) {
      return;
    }
    if (!scene.hasAnyRoute && waited < MapAnimationConfig.initialRouteWait) {
      // Give the route a moment so the first frame already shows it. Without
      // one (no route for this leg yet) the captain and the pin are framed.
      return;
    }
    if (scene.vehicle == null && waited < MapAnimationConfig.initialDataWait) {
      // Captain GPS not in yet. Wait a little, then frame the route alone
      // and reframe once the captain appears.
      return;
    }
    final List<LatLng> points = scene.framePoints;
    final bool ok;
    if (points.length >= 2) {
      ok = await _fit(driver, vp, points, animate: false, trigger: 'initial');
    } else if (points.length == 1) {
      ok = await _centerOn(driver, vp, points.single);
    } else {
      return;
    }
    if (!ok) return;
    _initialFitComplete = true;
    _initialFitHadVehicle = scene.vehicle != null;
    _autoOverview = true;
    _overviewDirty = false;
    _overviewSince = now;
    _lastOverviewCheck = now;
    _setState(CameraTrackingState.routeOverview, 'initial-fit');
  }

  Future<void> _maintainOverview(
    MapCameraDriver driver,
    MapViewport vp,
    TrackingScene scene,
    DateTime now,
  ) async {
    final DateTime? last = _lastOverviewCheck;
    if (!_overviewDirty &&
        last != null &&
        now.difference(last) < MapAnimationConfig.overviewCheckInterval) {
      return;
    }
    _lastOverviewCheck = now;
    final List<LatLng> points = scene.framePoints;
    final CameraPose? cam = _camera;
    if (points.length < 2 || cam == null) return;
    final CameraPose ideal = MapViewportCalculator.fit(
      points,
      vp,
      marginPx: MapAnimationConfig.overviewMarginPx,
      maxZoom: MapAnimationConfig.maxTrackingZoom,
    );
    final bool outside = !MapViewportCalculator.allVisible(
      points,
      cam,
      vp,
      tolerance: 2,
    );
    final bool canZoomIn =
        ideal.zoom - cam.zoom >= MapAnimationConfig.overviewZoomInThreshold;
    final bool dirty = _overviewDirty;
    if (!dirty && !outside && !canZoomIn) return;
    _overviewDirty = false;
    await _fit(
      driver,
      vp,
      points,
      animate: true,
      trigger: dirty
          ? 'overview-refresh'
          : (outside ? 'route-outside' : 'zoom-in'),
    );
  }

  Future<bool> _fit(
    MapCameraDriver driver,
    MapViewport vp,
    List<LatLng> points, {
    required bool animate,
    required String trigger,
  }) async {
    if (points.length < 2) return false;
    CameraPose pose = MapViewportCalculator.fit(
      points,
      vp,
      marginPx: MapAnimationConfig.overviewMarginPx,
      maxZoom: MapAnimationConfig.maxTrackingZoom,
    );
    _busy = true;
    try {
      for (int attempt = 0; attempt < 3; attempt++) {
        if (animate) {
          await driver.animateTo(
            pose,
            const Duration(
              milliseconds: MapAnimationConfig.overviewAnimationMs,
            ),
          );
          _camera = pose;
          _log(
            trigger,
            pose,
            vp,
            extra: <String, Object?>{'points': points.length},
          );
          return true;
        }
        await driver.moveTo(pose);
        _camera = pose;
        final _Check check = await _verify(driver, vp, points);
        _log(
          trigger,
          pose,
          vp,
          extra: <String, Object?>{
            'attempt': attempt,
            'points': points.length,
            'verified': check.verified,
            'allVisible': check.allInside,
            'worst': check.worst,
          },
        );
        if (check.allInside) return true;
        pose = CameraPose(target: pose.target, zoom: pose.zoom - 0.3);
      }
      return true;
    } catch (error) {
      TrackingLog.event('camera-error', <String, Object?>{
        'trigger': trigger,
        'error': error.toString(),
      });
      return false;
    } finally {
      _busy = false;
    }
  }

  Future<bool> _centerOn(
    MapCameraDriver driver,
    MapViewport vp,
    LatLng point,
  ) async {
    final CameraPose pose = CameraPose(
      target: point,
      zoom: MapAnimationConfig.defaultTrackingZoom,
    );
    _busy = true;
    try {
      await driver.moveTo(pose);
      _camera = pose;
      _log('initial-single-point', pose, vp);
      return true;
    } catch (error) {
      TrackingLog.event('camera-error', <String, Object?>{
        'trigger': 'initial-single-point',
        'error': error.toString(),
      });
      return false;
    } finally {
      _busy = false;
    }
  }

  Future<_Check> _verify(
    MapCameraDriver driver,
    MapViewport vp,
    List<LatLng> points,
  ) async {
    final Rect box = vp.unobstructed.inflate(2);
    Offset? worst;
    for (final LatLng p in MapViewportCalculator.sample(points)) {
      final Offset? o = await driver.screenPoint(p);
      if (o == null) return const _Check(verified: false, allInside: true);
      if (!box.contains(o)) {
        worst = o;
        return _Check(verified: true, allInside: false, worst: worst);
      }
    }
    return const _Check(verified: true, allInside: true);
  }

  void _beginFollow(
    DateTime now,
    int durationMs,
    CameraTrackingState next,
    String trigger,
  ) {
    final CameraPose? from = _camera;
    _blend = from == null ? null : _Blend(from, now, durationMs);
    _zoom = null;
    _bearing = null;
    _followSettled = false;
    _lastFollowFrame = null;
    zoomPolicy.reset();
    _setState(next, trigger);
  }

  Future<void> _followFrame(
    MapCameraDriver driver,
    MapViewport vp,
    TrackingScene scene,
    DateTime now,
  ) async {
    final VehiclePose? vehicle = scene.vehicle;
    if (vehicle == null) {
      _setState(CameraTrackingState.routeOverview, 'no-vehicle');
      return;
    }
    final DateTime? last = _lastFollowFrame;
    _lastFollowFrame = now;
    final double dt = last == null
        ? 1 / 30
        : (now.difference(last).inMicroseconds / 1e6).clamp(0, 0.25).toDouble();

    final double zoomTarget =
        (zoomPolicy.update(
                  remainingMeters: scene.remainingMeters,
                  speedMps: vehicle.speedMps,
                  latitude: vehicle.position.latitude,
                  viewport: vp,
                  now: now,
                ) +
                _zoomBias)
            .clamp(3, 21)
            .toDouble();
    final double zoom = _zoom == null
        ? zoomTarget
        : _approach(_zoom!, zoomTarget, dt, MapAnimationConfig.zoomTauSeconds);
    _zoom = zoom;

    double bearing = _bearing ?? vehicle.headingDegrees;
    final bool travelling =
        vehicle.moving ||
        vehicle.speedMps >= MapAnimationConfig.stationarySpeedMps;
    if (travelling) {
      final double delta = HeadingInterpolator.shortestDelta(
        bearing,
        vehicle.headingDegrees,
      );
      if (_rotating ||
          delta.abs() >= MapAnimationConfig.cameraBearingDeadbandDeg) {
        double step =
            delta *
            (1 - math.exp(-dt / MapAnimationConfig.cameraBearingTauSeconds));
        final double cap =
            MapAnimationConfig.maxCameraBearingRateDegPerSec * dt;
        step = step.clamp(-cap, cap).toDouble();
        bearing = HeadingInterpolator.normalize(bearing + step);
        _rotating = delta.abs() > 0.3;
      }
    } else {
      _rotating = false;
    }
    _bearing = bearing;

    final CameraPose desired = CameraPose(
      target: MapViewportCalculator.followTarget(
        vehicle: vehicle.position,
        bearing: bearing,
        zoom: zoom,
        viewport: vp,
        belowCenter: MapAnimationConfig.followBelowCenter,
      ),
      zoom: zoom,
      bearing: bearing,
      tilt: MapAnimationConfig.followTilt,
    );

    CameraPose pose = desired;
    final _Blend? blend = _blend;
    if (blend != null) {
      final double t =
          (now.difference(blend.start).inMilliseconds / blend.durationMs)
              .clamp(0, 1)
              .toDouble();
      pose = blend.from.lerp(desired, HeadingInterpolator.ease(t));
      if (t >= 1) {
        _blend = null;
        if (_state == CameraTrackingState.recenter) {
          _setState(CameraTrackingState.liveFollow, 'recenter-done');
        }
      }
    }

    final CameraPose? cam = _camera;
    if (cam != null && _blend == null && _closeEnough(cam, pose)) {
      _followSettled =
          !vehicle.moving && !_rotating && (zoomTarget - zoom).abs() < 0.01;
      return;
    }
    _followSettled = false;

    _busy = true;
    final Stopwatch watch = Stopwatch()..start();
    try {
      await driver.moveTo(pose);
      governor.recordRoundTrip(watch.elapsed);
      _camera = pose;
    } catch (error) {
      TrackingLog.event('camera-error', <String, Object?>{
        'trigger': 'follow',
        'error': error.toString(),
      });
    } finally {
      _busy = false;
    }
    TrackingLog.sampled('follow', const Duration(seconds: 1), 'camera', () {
      return <String, Object?>{
        'state': _state.name,
        'trigger': blend != null ? 'transition' : 'follow',
        'target': pose.target,
        'zoom': pose.zoom,
        'zoomTarget': zoomTarget,
        'bearing': pose.bearing,
        'tilt': pose.tilt,
        'vehicle': vehicle.position,
        'vehicleHeading': vehicle.headingDegrees,
        'remainingM': scene.remainingMeters,
        'moveRoundTripMs': governor.roundTripMs,
      };
    });
  }

  bool _closeEnough(CameraPose a, CameraPose b) {
    final double mpp = MapViewportCalculator.metersPerPixel(
      b.zoom,
      b.target.latitude,
    );
    final double px = GeoMath.meters(a.target, b.target) / math.max(mpp, 1e-6);
    return px < 0.25 &&
        (a.zoom - b.zoom).abs() < 0.003 &&
        HeadingInterpolator.shortestDelta(a.bearing, b.bearing).abs() < 0.1 &&
        (a.tilt - b.tilt).abs() < 0.1;
  }

  static double _approach(double from, double to, double dt, double tau) {
    final double k = 1 - math.exp(-dt / tau);
    final double next = from + (to - from) * k;
    return (to - next).abs() < 0.002 ? to : next;
  }

  void _setState(CameraTrackingState next, String trigger) {
    if (_state == next) return;
    final CameraTrackingState previous = _state;
    _state = next;
    if (next == CameraTrackingState.routeOverview) {
      _overviewSince ??= DateTime.now();
    }
    TrackingLog.event('camera-state', <String, Object?>{
      'from': previous.name,
      'to': next.name,
      'trigger': trigger,
    });
    onStateChanged?.call(next);
  }

  void _log(
    String trigger,
    CameraPose pose,
    MapViewport vp, {
    Map<String, Object?> extra = const <String, Object?>{},
  }) {
    TrackingLog.event('camera', <String, Object?>{
      'state': _state.name,
      'trigger': trigger,
      'target': pose.target,
      'zoom': pose.zoom,
      'bearing': pose.bearing,
      'tilt': pose.tilt,
      'viewport': vp.toString(),
      ...extra,
    });
  }
}

class _Check {
  const _Check({required this.verified, required this.allInside, this.worst});
  final bool verified;
  final bool allInside;
  final Offset? worst;
}
