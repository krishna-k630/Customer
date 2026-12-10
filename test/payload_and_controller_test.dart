import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ridex_customer_demo/data/payload.dart';
import 'package:ridex_customer_demo/data/route_api.dart';
import 'package:ridex_customer_demo/data/tracking_controller.dart';
import 'package:ridex_customer_demo/data/tracking_socket.dart';
import 'package:ridex_customer_demo/shared/map_motion/tracking_session_manager.dart';
import 'package:ridex_customer_demo/shared/models/lat_lng.dart';

const String order = '846287r2tugjw32u4527425462424';

Map<String, dynamic> gps(double lat, double lng, int ts, {double acc = 10}) =>
    <String, dynamic>{
      'latitude': lat,
      'longitude': lng,
      'accuracy': acc,
      'heading': 89.96,
      'speed': 0.11,
      'timestamp': ts,
      'receivedAt': '2026-12-09T06:37:08.833Z',
    };

class FakeSocket implements TrackingSocket {
  final StreamController<dynamic> snap = StreamController<dynamic>.broadcast();
  final StreamController<dynamic> loc = StreamController<dynamic>.broadcast();
  final StreamController<LinkStatus> st =
      StreamController<LinkStatus>.broadcast();
  final StreamController<String> err = StreamController<String>.broadcast();
  bool connected = false;

  @override
  String get baseUrl => 'http://test';
  @override
  String get orderId => order;
  @override
  Stream<dynamic> get snapshots => snap.stream;
  @override
  Stream<dynamic> get locations => loc.stream;
  @override
  Stream<LinkStatus> get status => st.stream;
  @override
  Stream<String> get errors => err.stream;
  @override
  void connect() => connected = true;
  @override
  void dispose() {}
}

class FakeRoute extends RouteApi {
  FakeRoute() : super('http://test');
  int calls = 0;
  @override
  Future<RoadRoute> generate({required String orderId, LatLng? origin}) async {
    calls += 1;
    return const RoadRoute(
      <LatLng>[
        LatLng(17.49810, 78.38032),
        LatLng(17.49700, 78.38032),
        LatLng(17.49660, 78.37297),
      ],
      900,
      240,
    );
  }
}

Future<void> pump() => Future<void>.delayed(Duration.zero);

void main() {
  group('payload', () {
    test('reads the backend latestLocation exactly as sent', () {
      final s = readLocation(
        gps(17.498051, 78.3803256, 1796798228896),
        orderId: order,
      )!;
      expect(s.position, const LatLng(17.498051, 78.3803256));
      expect(s.timestamp.millisecondsSinceEpoch, 1796798228896);
      expect(s.accuracyMeters, 10);
      expect(s.speedMps, closeTo(0.11, 1e-9));
    });

    test('reads source/destination in common shapes', () {
      expect(readPoint({'lat': 17.1, 'lng': 78.2}), const LatLng(17.1, 78.2));
      expect(
        readPoint({'latitude': 17.1, 'longitude': 78.2}),
        const LatLng(17.1, 78.2),
      );
      expect(
        readPoint({
          'type': 'Point',
          'coordinates': [78.2, 17.1],
        }),
        const LatLng(17.1, 78.2),
      );
      expect(
        readPoint({
          'name': 'Spice Kitchen',
          'location': {'lat': '17.1', 'lng': '78.2'},
        }),
        const LatLng(17.1, 78.2),
      );
      expect(readPoint({'lat': 0, 'lng': 0}), isNull);
    });

    test('decodes a Google encoded polyline', () {
      final List<LatLng> p = decodePolyline('_p~iF~ps|U_ulLnnqC_mqNvxq`@');
      expect(p, hasLength(3));
      expect(p.first.latitude, closeTo(38.5, 1e-6));
      expect(p.last.longitude, closeTo(-126.453, 1e-6));
    });

    test('status maps to the map stage', () {
      expect(stageForStatus('assigned'), TrackingStage.toDestination);
      expect(stageForStatus('out_for_delivery'), TrackingStage.toDestination);
      expect(stageForStatus('delivered'), TrackingStage.completed);
      expect(stageForStatus('cancelled'), TrackingStage.cancelled);
    });
  });

  group('controller', () {
    late FakeSocket socket;
    late FakeRoute route;
    late TrackingController c;

    setUp(() {
      socket = FakeSocket();
      route = FakeRoute();
      c = TrackingController(orderId: order, socket: socket, routeApi: route)
        ..start();
    });
    tearDown(() => c.dispose());

    test(
      'snapshot sets pickup, delivery, partner and loads the route once',
      () async {
        expect(socket.connected, isTrue);
        socket.snap.add({
          'source': {'name': 'Spice Kitchen', 'lat': 17.49810, 'lng': 78.38032},
          'destination': {
            'name': 'Coffee shop',
            'lat': 17.49660,
            'lng': 78.37297,
          },
          'deliveryPartnerId': 'DP_101',
          'status': 'assigned',
          'latestLocation': gps(17.4981, 78.38032, 1796887175582),
        });
        await pump();
        await pump();
        expect(c.pickup, const LatLng(17.49810, 78.38032));
        expect(c.pickupName, 'Spice Kitchen');
        expect(c.destinationName, 'Coffee shop');
        expect(c.partnerId, 'DP_101');
        expect(c.route, hasLength(3));
        expect(c.sample, isNotNull);
        socket.snap.add({
          'source': {'lat': 17.49810, 'lng': 78.38032},
        });
        await pump();
        expect(route.calls, 1);
      },
    );

    test('every newer partner fix moves the bike; stale, duplicate and '
        'other-order fixes do not', () async {
      socket.snap.add({'deliveryPartnerId': 'DP_101'});
      await pump();
      int ts = 1796887175582;
      socket.loc.add({
        'orderId': order,
        'latestLocation': gps(17.49810, 78.38032, ts),
      });
      await pump();
      expect(c.sample!.position, const LatLng(17.49810, 78.38032));

      ts += 1000;
      socket.loc.add({
        'orderId': order,
        'latestLocation': gps(17.49800, 78.38032, ts),
      });
      await pump();
      expect(c.sample!.position, const LatLng(17.49800, 78.38032));

      // Same fix again (duplicate) and an older one (out of order).
      socket.loc.add({
        'orderId': order,
        'latestLocation': gps(17.49800, 78.38032, ts),
      });
      socket.loc.add({
        'orderId': order,
        'latestLocation': gps(17.49900, 78.38032, ts - 5000),
      });
      // Another order.
      socket.loc.add({
        'orderId': 'other',
        'latestLocation': gps(17.40000, 78.30000, ts + 1000),
      });
      await pump();
      expect(c.sample!.position, const LatLng(17.49800, 78.38032));
      expect(c.sample!.timestamp.millisecondsSinceEpoch, ts);
    });

    test('delivered status ends tracking', () async {
      socket.loc.add({
        'orderId': order,
        'status': 'delivered',
        'latestLocation': gps(17.49660, 78.37297, 1796887175582),
      });
      await pump();
      expect(c.stage, TrackingStage.completed);
    });
  });
}
