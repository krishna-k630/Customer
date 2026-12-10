import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' as gmaps;
import 'package:material_ui/material_ui.dart';

import '../../../app_colors.dart';
import '../../map_motion/camera_coordinator.dart';
import '../../map_motion/camera_tracking_state.dart';
import '../../map_motion/location_sample.dart';
import '../../map_motion/map_animation_config.dart';
import '../../map_motion/map_viewport_calculator.dart';
import '../../map_motion/tracking_log.dart';
import '../../map_motion/tracking_session_manager.dart';
import '../../map_motion/vehicle_motion_controller.dart';
import '../../models/lat_lng.dart';
import 'map_marker_icons.dart';
import 'map_vehicle_kind.dart';

/// The single live-tracking map for the customer app.
///
/// Owns the [TrackingSessionManager] (route progress, vehicle motion, camera
/// coordinator). The parent screen only passes data: the latest accepted
/// captain fix, the road route, the ride stage and the measured overlays.
/// Per-frame marker, polyline and camera work stays inside this widget, so
/// the screen does not rebuild for animation frames.
class LiveTrackingMap extends StatefulWidget {
  const LiveTrackingMap({
    super.key,
    required this.route,
    this.previewRoute = const <LatLng>[],
    required this.stage,
    required this.initialTarget,
    this.sample,
    this.pickup,
    this.destination,
    this.pickupLabel,
    this.destinationLabel,
    this.vehicleKind = MapVehicleKind.bike,
    this.obstructions = EdgeInsets.zero,
    this.layoutSettled = false,
    this.onProgress,
    this.onRerouteNeeded,
  });

  final List<LatLng> route;

  /// Shown for context only, never used for progress or bike matching: the
  /// trip route while the captain is still coming to the pickup.
  final List<LatLng> previewRoute;
  final TrackingStage stage;

  /// Where the hidden map starts before the first real fit.
  final LatLng initialTarget;

  /// Latest accepted captain fix (already filtered by the BLoC).
  final LocationSample? sample;
  final LatLng? pickup;
  final LatLng? destination;
  final String? pickupLabel;
  final String? destinationLabel;
  final MapVehicleKind vehicleKind;

  /// Map area covered by top cards, safe areas and the bottom sheet.
  final EdgeInsets obstructions;

  /// False while the bottom sheet is still moving.
  final bool layoutSettled;

  /// Remaining route distance from the rendered bike, about once a second.
  final ValueChanged<TrackingProgress>? onProgress;

  /// The captain left the route; the parent may fetch a new one from here.
  final ValueChanged<LatLng>? onRerouteNeeded;

  @override
  State<LiveTrackingMap> createState() => _LiveTrackingMapState();
}

class _Layers {
  const _Layers(this.markers, this.polylines);
  final Set<gmaps.Marker> markers;
  final Set<gmaps.Polyline> polylines;
}

class _LiveTrackingMapState extends State<LiveTrackingMap>
    with SingleTickerProviderStateMixin {
  late final TrackingSessionManager _session;
  late final Ticker _ticker;
  final ValueNotifier<_Layers> _layers = ValueNotifier<_Layers>(
    const _Layers(<gmaps.Marker>{}, <gmaps.Polyline>{}),
  );

  EdgeInsets _appliedPadding = EdgeInsets.zero;
  Size _mapSize = Size.zero;
  bool _revealed = false;
  bool _pendingPose = true;
  CameraTrackingState _cameraState = CameraTrackingState.initializing;

  gmaps.BitmapDescriptor? _vehicleIcon;
  gmaps.BitmapDescriptor? _pickupIcon;
  gmaps.BitmapDescriptor? _dropIcon;

  Set<gmaps.Polyline> _polylines = <gmaps.Polyline>{};
  DateTime? _lastPolylineAt;
  double? _polylineAlong;
  bool _routeDirty = true;
  DateTime? _lastProgressAt;
  int _markerPushes = 0;

  // Gesture detection from raw pointers, so programmatic camera moves can
  // never be mistaken for the user.
  final Map<int, Offset> _pointerDown = <int, Offset>{};
  DateTime? _lastPointerUp;
  bool _gestureReported = false;

  @override
  void initState() {
    super.initState();
    _session = TrackingSessionManager(
      camera: CameraCoordinator(onStateChanged: _onCameraState),
    );
    _session.pickup = widget.pickup;
    _session.destination = widget.destination;
    _session.setStage(widget.stage);
    _session.setRoute(widget.route);
    _session.previewRoute = widget.previewRoute;
    _appliedPadding = widget.obstructions;
    _ticker = createTicker(_onTick);
    final LocationSample? sample = widget.sample;
    if (sample != null) _ingest(sample);
    _loadIcons();
    Future<void>.delayed(const Duration(seconds: 8), () {
      if (mounted && !_revealed) {
        TrackingLog.event('reveal-timeout', <String, Object?>{
          'state': _session.camera.state.name,
        });
        setState(() => _revealed = true);
      }
    });
  }

  Future<void> _loadIcons() async {
    final List<gmaps.BitmapDescriptor> icons = await Future.wait(
      <Future<gmaps.BitmapDescriptor>>[
        MapMarkerIcons.vehicle(widget.vehicleKind),
        MapMarkerIcons.pickup(),
        MapMarkerIcons.drop(),
      ],
    );
    if (!mounted) return;
    _vehicleIcon = icons[0];
    _pickupIcon = icons[1];
    _dropIcon = icons[2];
    _pendingPose = true;
    _ensureTicking();
  }

  void _onCameraState(CameraTrackingState state) {
    if (!mounted) return;
    setState(() {
      _cameraState = state;
      if (_session.camera.initialFitComplete) _revealed = true;
    });
  }

  @override
  void didUpdateWidget(covariant LiveTrackingMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    _session.pickup = widget.pickup;
    _session.destination = widget.destination;
    if (widget.stage != oldWidget.stage) {
      _session.setStage(widget.stage);
      _pendingPose = true;
      if (widget.stage.ended) {
        _ticker.stop();
        _pushLayers(DateTime.now());
        return;
      }
    }
    if (!identical(widget.route, oldWidget.route) &&
        _session.setRoute(widget.route)) {
      _routeDirty = true;
      _pendingPose = true;
    }
    if (!identical(widget.previewRoute, oldWidget.previewRoute)) {
      _session.previewRoute = widget.previewRoute;
      _session.camera.sceneChanged();
      _routeDirty = true;
      _pendingPose = true;
    }
    if (widget.vehicleKind != oldWidget.vehicleKind) _loadIcons();
    final LocationSample? sample = widget.sample;
    if (sample != null && sample != oldWidget.sample) _ingest(sample);
    if (widget.layoutSettled &&
        (widget.obstructions - _appliedPadding).collapsedSize.longestSide >=
            0 &&
        !_closeInsets(widget.obstructions, _appliedPadding)) {
      _appliedPadding = widget.obstructions;
    }
    _updateViewport();
    _ensureTicking();
  }

  bool _closeInsets(EdgeInsets a, EdgeInsets b) =>
      (a.left - b.left).abs() < 4 &&
      (a.top - b.top).abs() < 4 &&
      (a.right - b.right).abs() < 4 &&
      (a.bottom - b.bottom).abs() < 4;

  void _ingest(LocationSample sample) {
    final DateTime now = DateTime.now();
    TrackingLog.event('gps-receive', <String, Object?>{
      'seq': sample.sequence,
      'raw': sample.position,
      'accuracy': sample.accuracyMeters,
      'speed': sample.speedMps,
      'heading': sample.headingDegrees,
      'latencyMs': now.difference(sample.timestamp.toLocal()).inMilliseconds,
    });
    final bool reroute = _session.ingest(sample, now);
    _pendingPose = true;
    _ensureTicking();
    if (reroute) {
      TrackingLog.event('reroute-request', <String, Object?>{
        'from': sample.position,
      });
      widget.onRerouteNeeded?.call(sample.position);
    }
  }

  void _updateViewport() {
    if (_mapSize.isEmpty) return;
    final MapViewport viewport = MapViewport(
      size: _mapSize,
      insets: EdgeInsetsLike(
        left: _appliedPadding.left,
        top: _appliedPadding.top,
        right: _appliedPadding.right,
        bottom: _appliedPadding.bottom,
      ),
    );
    _session.camera.setViewport(viewport, settled: widget.layoutSettled);
  }

  void _ensureTicking() {
    if (!mounted || _session.disposed || widget.stage.ended) return;
    if (!_ticker.isActive) _ticker.start();
  }

  void _onTick(Duration _) {
    if (!mounted) return;
    final DateTime now = DateTime.now();
    if (_session.tick(now)) _pendingPose = true;
    final CameraCoordinator camera = _session.camera;
    if (camera.governor.due(now)) {
      if (_pendingPose) {
        _pushLayers(now);
        _pendingPose = false;
      }
      camera.governor.markPushed(now);
      if (!camera.busy) unawaited(camera.onFrame(_session.scene(), now));
    }
    _emitProgress(now);
    if (!_pendingPose &&
        !_session.motion.needsFrames &&
        !camera.needsFrames &&
        !camera.busy) {
      _ticker.stop();
    }
  }

  void _emitProgress(DateTime now) {
    final DateTime? last = _lastProgressAt;
    if (last != null && now.difference(last) < const Duration(seconds: 1)) {
      return;
    }
    _lastProgressAt = now;
    widget.onProgress?.call(_session.progress());
  }

  void _pushLayers(DateTime now) {
    final VehiclePose? pose = _session.motion.pose;
    final Set<gmaps.Marker> markers = <gmaps.Marker>{};
    final LatLng? pickup = widget.pickup;
    // Demo: pickup and delivery pins are always shown.
    if (pickup != null && _pickupIcon != null) {
      markers.add(
        gmaps.Marker(
          markerId: const gmaps.MarkerId('pickup'),
          position: _g(pickup),
          icon: _pickupIcon!,
          anchor: const Offset(0.5, 0.5),
          zIndexInt: 2,
          infoWindow: gmaps.InfoWindow(
            title: 'Pickup',
            snippet: widget.pickupLabel,
          ),
        ),
      );
    }
    final LatLng? drop = widget.destination;
    if (drop != null && _dropIcon != null) {
      markers.add(
        gmaps.Marker(
          markerId: const gmaps.MarkerId('destination'),
          position: _g(drop),
          icon: _dropIcon!,
          anchor: const Offset(0.5, 0.92),
          zIndexInt: 3,
          infoWindow: gmaps.InfoWindow(
            title: 'Destination',
            snippet: widget.destinationLabel,
          ),
        ),
      );
    }
    if (pose != null && _vehicleIcon != null) {
      markers.add(
        gmaps.Marker(
          // One stable id: the native marker is moved, never recreated.
          markerId: const gmaps.MarkerId('vehicle'),
          position: _g(pose.position),
          icon: _vehicleIcon!,
          // Geographic heading on a flat marker. With a heading-up camera the
          // nose points up; there is no second rotation anywhere.
          rotation: pose.headingDegrees,
          flat: true,
          anchor: const Offset(0.5, 0.5),
          zIndexInt: 10,
          consumeTapEvents: true,
        ),
      );
    }

    final double along = pose?.alongMeters ?? _session.route.progressMeters;
    final DateTime? lastPoly = _lastPolylineAt;
    final bool polylineDue =
        _routeDirty ||
        lastPoly == null ||
        (now.difference(lastPoly).inMilliseconds >=
                MapAnimationConfig.polylineIntervalMs &&
            (along - (_polylineAlong ?? -1)).abs() >= 1.5);
    if (polylineDue) {
      _polylines = <gmaps.Polyline>{
        ..._buildPreview(_session.previewRoute),
        ..._buildPolylines(_session.remainingRoute()),
      };
      _polylineAlong = along;
      _lastPolylineAt = now;
      _routeDirty = false;
    }
    _layers.value = _Layers(markers, _polylines);
    _markerPushes += 1;
    TrackingLog.sampled('marker', const Duration(seconds: 1), 'marker', () {
      return <String, Object?>{
        'ids': markers.map((m) => m.markerId.value).join('|'),
        'rendered': pose?.position,
        'heading': pose?.headingDegrees,
        'glideMs': _session.motion.currentGlideMs,
        'gpsIntervalEmaMs': _session.motion.measuredIntervalMs.round(),
        'pushes': _markerPushes,
        'nativeHz': _session.camera.governor.measuredHz,
        'cameraState': _session.camera.state.name,
      };
    });
  }

  Set<gmaps.Polyline> _buildPreview(List<LatLng> points) {
    if (points.length < 2) return <gmaps.Polyline>{};
    return <gmaps.Polyline>{
      gmaps.Polyline(
        polylineId: const gmaps.PolylineId('preview_route'),
        points: points.map(_g).toList(growable: false),
        color: const Color(0x992563EB),
        width: MapAnimationConfig.routeWidth - 2,
        startCap: gmaps.Cap.roundCap,
        endCap: gmaps.Cap.roundCap,
        jointType: gmaps.JointType.round,
        zIndex: 0,
      ),
    };
  }

  Set<gmaps.Polyline> _buildPolylines(List<LatLng> points) {
    if (points.length < 2) return <gmaps.Polyline>{};
    final List<gmaps.LatLng> google = points.map(_g).toList(growable: false);
    return <gmaps.Polyline>{
      gmaps.Polyline(
        polylineId: const gmaps.PolylineId('route_outline'),
        points: google,
        color: const Color(0x6616325A),
        width: MapAnimationConfig.routeOutlineWidth,
        startCap: gmaps.Cap.roundCap,
        endCap: gmaps.Cap.roundCap,
        jointType: gmaps.JointType.round,
        zIndex: 1,
      ),
      gmaps.Polyline(
        polylineId: const gmaps.PolylineId('route'),
        points: google,
        color: const Color(0xFF2563EB),
        width: MapAnimationConfig.routeWidth,
        startCap: gmaps.Cap.roundCap,
        endCap: gmaps.Cap.roundCap,
        jointType: gmaps.JointType.round,
        zIndex: 2,
      ),
    };
  }

  static gmaps.LatLng _g(LatLng p) => gmaps.LatLng(p.latitude, p.longitude);

  void _onPointerDown(PointerDownEvent e) {
    final DateTime now = DateTime.now();
    final DateTime? lastUp = _lastPointerUp;
    _pointerDown[e.pointer] = e.position;
    final bool doubleTap =
        lastUp != null &&
        now.difference(lastUp) < const Duration(milliseconds: 300);
    if (_pointerDown.length >= 2 || doubleTap) _reportGesture('multi-touch');
  }

  void _onPointerMove(PointerMoveEvent e) {
    final Offset? down = _pointerDown[e.pointer];
    if (down != null && (e.position - down).distance > 8) {
      _reportGesture('drag');
    }
  }

  void _onPointerEnd(PointerEvent e) {
    _pointerDown.remove(e.pointer);
    if (_pointerDown.isEmpty) {
      _lastPointerUp = DateTime.now();
      _gestureReported = false;
    }
  }

  void _reportGesture(String kind) {
    if (_gestureReported) return;
    _gestureReported = true;
    TrackingLog.event('gesture', <String, Object?>{'kind': kind});
    _session.camera.userGesture();
  }

  void _recenter() {
    _session.camera.recenter(_session.scene(), DateTime.now());
    _ensureTicking();
  }

  void _overview() {
    _session.camera.showRouteOverview();
    _ensureTicking();
  }

  Future<void> _zoom(double delta) async {
    await _session.camera.zoomBy(delta);
    _ensureTicking();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _session.dispose();
    _layers.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final Size size = constraints.biggest;
        if (size != _mapSize) {
          _mapSize = size;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            _updateViewport();
            _ensureTicking();
          });
        }
        final bool following =
            _cameraState == CameraTrackingState.liveFollow ||
            _cameraState == CameraTrackingState.recenter;
        return Stack(
          children: <Widget>[
            Positioned.fill(
              child: Listener(
                behavior: HitTestBehavior.translucent,
                onPointerDown: _onPointerDown,
                onPointerMove: _onPointerMove,
                onPointerUp: _onPointerEnd,
                onPointerCancel: _onPointerEnd,
                child: ValueListenableBuilder<_Layers>(
                  valueListenable: _layers,
                  builder: (BuildContext context, _Layers layers, Widget? _) {
                    return gmaps.GoogleMap(
                      initialCameraPosition: gmaps.CameraPosition(
                        target: _g(widget.initialTarget),
                        zoom: MapAnimationConfig.defaultTrackingZoom,
                      ),
                      padding: _appliedPadding,
                      markers: layers.markers,
                      polylines: layers.polylines,
                      myLocationEnabled: false,
                      myLocationButtonEnabled: false,
                      zoomControlsEnabled: false,
                      compassEnabled: false,
                      mapToolbarEnabled: false,
                      tiltGesturesEnabled: false,
                      buildingsEnabled: true,
                      trafficEnabled: false,
                      minMaxZoomPreference: const gmaps.MinMaxZoomPreference(
                        3,
                        21,
                      ),
                      onMapCreated: _onMapCreated,
                      onCameraMove: (gmaps.CameraPosition p) {
                        _session.camera.onCameraReported(
                          CameraPose(
                            target: LatLng(
                              p.target.latitude,
                              p.target.longitude,
                            ),
                            zoom: p.zoom,
                            bearing: p.bearing,
                            tilt: p.tilt,
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
            ),
            if (!_revealed)
              const Positioned.fill(
                child: AbsorbPointer(
                  child: ColoredBox(
                    color: Color(0xFFF0F1F6),
                    child: Center(
                      child: CircularProgressIndicator(
                        color: AppColors.primary,
                      ),
                    ),
                  ),
                ),
              ),
            Positioned(
              right: 16,
              bottom: widget.obstructions.bottom + 16,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[
                  _MapButton(
                    icon: Icons.route_rounded,
                    tooltip: 'Show full route',
                    active: _cameraState == CameraTrackingState.routeOverview,
                    onPressed: _revealed ? _overview : null,
                  ),
                  const SizedBox(height: 10),
                  _ZoomButtons(
                    onZoomIn: _revealed ? () => _zoom(1) : null,
                    onZoomOut: _revealed ? () => _zoom(-1) : null,
                  ),
                  const SizedBox(height: 10),
                  _MapButton(
                    icon: following
                        ? Icons.navigation_rounded
                        : Icons.my_location_rounded,
                    tooltip: 'Recenter on captain',
                    active: following,
                    onPressed: _revealed ? _recenter : null,
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  void _onMapCreated(gmaps.GoogleMapController controller) {
    _session.camera.attach(
      _GoogleCameraDriver(controller, () {
        if (!mounted) return 1.0;
        return MediaQuery.devicePixelRatioOf(context);
      }),
      DateTime.now(),
    );
    TrackingLog.event('map-ready', <String, Object?>{
      'size':
          '${_mapSize.width.toStringAsFixed(0)}x${_mapSize.height.toStringAsFixed(0)}',
      'padding': _appliedPadding.toString(),
      'routePoints': widget.route.length,
    });
    _updateViewport();
    _pendingPose = true;
    _ensureTicking();
  }
}

/// Native camera calls for [CameraCoordinator].
class _GoogleCameraDriver implements MapCameraDriver {
  _GoogleCameraDriver(this._controller, this._pixelRatio);

  final gmaps.GoogleMapController _controller;
  final double Function() _pixelRatio;

  gmaps.CameraUpdate _update(CameraPose pose) =>
      gmaps.CameraUpdate.newCameraPosition(
        gmaps.CameraPosition(
          target: gmaps.LatLng(pose.target.latitude, pose.target.longitude),
          zoom: pose.zoom,
          bearing: pose.bearing,
          tilt: pose.tilt,
        ),
      );

  // Every native call has a timeout: a call that never completes (map not
  // laid out yet, platform view paused) must not freeze the camera forever.
  @override
  Future<void> moveTo(CameraPose pose) => _controller
      .moveCamera(_update(pose))
      .timeout(const Duration(milliseconds: 1500));

  @override
  Future<void> animateTo(CameraPose pose, Duration duration) => _controller
      .animateCamera(_update(pose), duration: duration)
      .timeout(duration + const Duration(milliseconds: 1500));

  @override
  Future<Offset?> screenPoint(LatLng point) async {
    try {
      final gmaps.ScreenCoordinate c = await _controller
          .getScreenCoordinate(gmaps.LatLng(point.latitude, point.longitude))
          .timeout(const Duration(milliseconds: 800));
      // Android reports physical pixels; iOS reports points.
      final double ratio = defaultTargetPlatform == TargetPlatform.android
          ? _pixelRatio()
          : 1;
      return Offset(c.x / ratio, c.y / ratio);
    } catch (_) {
      return null;
    }
  }
}

class _MapButton extends StatelessWidget {
  const _MapButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: isDark ? AppColors.darkSurface : Colors.white,
      shape: const CircleBorder(),
      elevation: 3,
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        icon: Icon(icon, color: active ? AppColors.primary : null),
      ),
    );
  }
}

class _ZoomButtons extends StatelessWidget {
  const _ZoomButtons({required this.onZoomIn, required this.onZoomOut});

  final VoidCallback? onZoomIn;
  final VoidCallback? onZoomOut;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: isDark ? AppColors.darkSurface : Colors.white,
      elevation: 3,
      borderRadius: BorderRadius.circular(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          IconButton(
            tooltip: 'Zoom in',
            onPressed: onZoomIn,
            icon: const Icon(Icons.add_rounded),
          ),
          const SizedBox(width: 28, child: Divider(height: 1)),
          IconButton(
            tooltip: 'Zoom out',
            onPressed: onZoomOut,
            icon: const Icon(Icons.remove_rounded),
          ),
        ],
      ),
    );
  }
}
