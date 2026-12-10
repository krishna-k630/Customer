import 'dart:async';

import 'package:flutter/foundation.dart';

import '../app_logger.dart';
import '../shared/map_motion/geo_math.dart';
import '../shared/map_motion/location_sample.dart';
import '../shared/map_motion/location_stream_manager.dart';
import '../shared/map_motion/map_animation_config.dart';
import '../shared/map_motion/tracking_session_manager.dart';
import '../shared/models/lat_lng.dart';
import 'payload.dart';
import 'route_api.dart';
import 'tracking_socket.dart';

/// Maps the backend order status to what the map shows. The road route is
/// pickup → delivery, so the bike is tracked along it until delivered.
TrackingStage stageForStatus(String? status) {
  final String s = (status ?? '').toLowerCase();
  if (s.contains('cancel')) return TrackingStage.cancelled;
  if (s.contains('deliver') && !s.contains('out')) {
    return TrackingStage.completed;
  }
  if (s.contains('complete')) return TrackingStage.completed;
  return TrackingStage.toDestination;
}

/// All customer tracking state. The socket and the route API feed it; the
/// screen listens. Every partner fix passes [LocationStreamManager] before
/// the map sees it (order filter, duplicates, out-of-order, accuracy, jumps).
class TrackingController extends ChangeNotifier {
  TrackingController({
    required this.orderId,
    required this.socket,
    required this.routeApi,
  }) : _gate = LocationStreamManager(expectedRideId: orderId);

  final String orderId;
  final TrackingSocket socket;
  final RouteApi routeApi;
  final LocationStreamManager _gate;
  final List<StreamSubscription<dynamic>> _subs =
      <StreamSubscription<dynamic>>[];
  Timer? _clock;

  LinkStatus link = LinkStatus.connecting;
  LatLng? pickup;
  String? pickupName;
  LatLng? destination;
  String? destinationName;
  String? partnerId;
  String? status;
  TrackingStage stage = TrackingStage.toDestination;
  List<LatLng> route = const <LatLng>[];
  int? routeDistanceMeters;
  int? routeDurationSeconds;
  LocationSample? sample;
  DateTime? lastUpdateAt;
  String? error;
  bool _routeLoading = false;
  DateTime? _lastRerouteAt;
  bool _disposed = false;

  Duration? get age =>
      lastUpdateAt == null ? null : DateTime.now().difference(lastUpdateAt!);
  bool get stale => age != null && age! > MapAnimationConfig.staleAfter;

  void start() {
    _subs
      ..add(
        socket.status.listen((LinkStatus s) {
          link = s;
          _notify();
        }),
      )
      ..add(socket.snapshots.listen(_onSnapshot))
      ..add(socket.locations.listen(_onLocation))
      ..add(
        socket.errors.listen((String e) {
          error = e;
          _notify();
        }),
      );
    socket.connect();
    // Refreshes the "last update" label and the stale state.
    _clock = Timer.periodic(const Duration(seconds: 1), (_) => _notify());
  }

  void _onSnapshot(dynamic data) {
    final OrderSnapshot snap = OrderSnapshot.parse(data, orderId: orderId);
    pickup = snap.pickup ?? pickup;
    pickupName = snap.pickupName ?? pickupName;
    destination = snap.destination ?? destination;
    destinationName = snap.destinationName ?? destinationName;
    partnerId = snap.partnerId ?? partnerId;
    _setStatus(snap.status);
    // Reconnect snapshots repeat the latest fix; the gate drops anything
    // that is not newer than what is already on the map.
    if (partnerId != null) _gate.expectedCaptainId = partnerId;
    final LocationSample? latest = snap.latest;
    if (latest != null) _offer(latest);
    unawaited(_loadRoute());
    _notify();
  }

  void _onLocation(dynamic data) {
    final Map<String, dynamic>? root = asMap(data);
    if (root == null) return;
    final String? remoteOrder = root['orderId']?.toString();
    if (remoteOrder != null &&
        remoteOrder.isNotEmpty &&
        remoteOrder != orderId) {
      return;
    }
    _setStatus(root['status']?.toString());
    final LocationSample? s = readLocation(
      root['latestLocation'] ?? root['location'] ?? root,
      orderId: orderId,
      partnerId: root['deliveryPartnerId']?.toString() ?? partnerId,
    );
    if (s != null) _offer(s);
    _notify();
  }

  void _offer(LocationSample s) {
    final SampleRejection? why = _gate.offer(s);
    if (why != null) {
      AppLogger.i('Gps', 'dropped: ${why.name}');
      return;
    }
    sample = s;
    lastUpdateAt = s.receivedAt.toLocal();
  }

  void _setStatus(String? next) {
    if (next == null || next.isEmpty) return;
    status = next;
    stage = stageForStatus(next);
  }

  Future<void> _loadRoute() async {
    if (route.length >= 2 || _routeLoading) return;
    _routeLoading = true;
    try {
      final RoadRoute r = await routeApi.generate(orderId: orderId);
      route = r.points;
      routeDistanceMeters = r.distanceMeters;
      routeDurationSeconds = r.durationSeconds;
      // The order route runs pickup → delivery; use its ends when the
      // snapshot had no coordinates.
      pickup ??= r.points.first;
      destination ??= r.points.last;
    } catch (e) {
      AppLogger.e('Route', 'generate-route failed', e);
      error = 'Route unavailable. Showing pins only.';
    } finally {
      _routeLoading = false;
      _notify();
    }
  }

  /// The partner left the road route for a while: try a route from where
  /// they are. Used only if it still ends at the delivery location.
  Future<void> reroute(LatLng from) async {
    final DateTime now = DateTime.now();
    if (_lastRerouteAt != null &&
        now.difference(_lastRerouteAt!) < const Duration(seconds: 20)) {
      return;
    }
    _lastRerouteAt = now;
    try {
      final RoadRoute r = await routeApi.generate(
        orderId: orderId,
        origin: from,
      );
      final LatLng? end = destination;
      if (end != null && GeoMath.meters(r.points.last, end) > 300) return;
      route = r.points;
      routeDistanceMeters = r.distanceMeters;
      routeDurationSeconds = r.durationSeconds;
      _notify();
    } catch (e) {
      AppLogger.e('Route', 'reroute failed', e);
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _clock?.cancel();
    for (final StreamSubscription<dynamic> s in _subs) {
      s.cancel();
    }
    socket.dispose();
    super.dispose();
  }
}
