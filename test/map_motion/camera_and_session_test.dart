import 'dart:async';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:ridex_customer_demo/shared/map_motion/camera_coordinator.dart';
import 'package:ridex_customer_demo/shared/map_motion/camera_tracking_state.dart';
import 'package:ridex_customer_demo/shared/map_motion/dynamic_zoom_policy.dart';
import 'package:ridex_customer_demo/shared/map_motion/geo_math.dart';
import 'package:ridex_customer_demo/shared/map_motion/heading_interpolator.dart';
import 'package:ridex_customer_demo/shared/map_motion/map_viewport_calculator.dart';
import 'package:ridex_customer_demo/shared/map_motion/tracking_session_manager.dart';
import 'package:ridex_customer_demo/shared/map_motion/vehicle_motion_controller.dart';
import 'package:ridex_customer_demo/shared/models/lat_lng.dart';

import 'test_helpers.dart';

final DateTime t0 = DateTime(2026, 12, 10, 9);
DateTime at(int ms) => t0.add(Duration(milliseconds: ms));

VehiclePose pose(
  LatLng p, {
  double heading = 0,
  bool moving = true,
  double speed = 8,
}) => VehiclePose(
  position: p,
  headingDegrees: heading,
  moving: moving,
  speedMps: speed,
);

TrackingScene scene({
  VehiclePose? vehicle,
  List<LatLng>? route,
  LatLng? target,
  bool travelling = false,
  double remaining = 1000,
}) {
  final List<LatLng> r = route ?? northRoad();
  return TrackingScene(
    vehicle: vehicle,
    remainingRoute: r,
    stageTarget: target ?? (r.isEmpty ? null : r.last),
    remainingMeters: remaining,
    vehicleTravelling: travelling,
  );
}

bool allInside(List<LatLng> points, CameraPose cam, MapViewport vp) {
  final Rect box = vp.unobstructed.inflate(2);
  return points.every(
    (p) => box.contains(MapViewportCalculator.project(p, cam, vp)),
  );
}

/// Runs the coordinator from [fromMs] to [toMs] at 30 fps.
Future<void> run(
  CameraCoordinator c,
  TrackingScene Function(int ms) sceneAt,
  int fromMs,
  int toMs,
) async {
  for (int ms = fromMs; ms <= toMs; ms += 33) {
    await c.onFrame(sceneAt(ms), at(ms));
  }
}

/// Coordinator that has done its initial fit with a vehicle on the road.
Future<(CameraCoordinator, FakeCameraDriver)> fitted() async {
  final CameraCoordinator c = CameraCoordinator();
  final FakeCameraDriver d = FakeCameraDriver(phoneViewport);
  c.attach(d, t0);
  c.setViewport(phoneViewport, settled: true);
  await c.onFrame(scene(vehicle: pose(northRoad().first)), t0);
  return (c, d);
}

void main() {
  group('initial fit', () {
    test('waits for settled layout, then one instant verified move', () async {
      final CameraCoordinator c = CameraCoordinator();
      final FakeCameraDriver d = FakeCameraDriver(phoneViewport);
      c.attach(d, t0);
      final TrackingScene s = scene(vehicle: pose(northRoad().first));

      c.setViewport(phoneViewport, settled: false);
      await c.onFrame(s, t0);
      expect(d.commands, 0);
      expect(c.state, CameraTrackingState.initializing);

      c.setViewport(phoneViewport, settled: true);
      await c.onFrame(s, at(33));
      expect(d.moves, hasLength(1));
      expect(d.animations, isEmpty);
      expect(c.state, CameraTrackingState.routeOverview);
      expect(c.initialFitComplete, isTrue);
      expect(allInside(s.framePoints, d.current!, phoneViewport), isTrue);
      // A 1.1 km route on a phone is framed close, not at city level.
      expect(d.current!.zoom, greaterThan(14));
      expect(d.current!.zoom, lessThanOrEqualTo(18));
    });

    test('waits for the route when it arrives late', () async {
      final CameraCoordinator c = CameraCoordinator();
      final FakeCameraDriver d = FakeCameraDriver(phoneViewport);
      c.attach(d, t0);
      c.setViewport(phoneViewport, settled: true);
      await c.onFrame(
        scene(vehicle: pose(northRoad().first), route: const <LatLng>[]),
        t0,
      );
      expect(d.commands, 0);
      await c.onFrame(scene(vehicle: pose(northRoad().first)), at(1500));
      expect(d.moves, hasLength(1));
      expect(c.state, CameraTrackingState.routeOverview);
    });

    test('does nothing until the map controller is attached', () async {
      final CameraCoordinator c = CameraCoordinator();
      final FakeCameraDriver d = FakeCameraDriver(phoneViewport);
      c.setViewport(phoneViewport, settled: true);
      final TrackingScene s = scene(vehicle: pose(northRoad().first));
      await c.onFrame(s, t0);
      expect(c.state, CameraTrackingState.initializing);
      c.attach(d, at(2000));
      await c.onFrame(s, at(2033));
      expect(d.moves, hasLength(1));
    });

    test('frames the route alone after 6 s without captain GPS, '
        'then reframes when the captain appears', () async {
      final CameraCoordinator c = CameraCoordinator();
      final FakeCameraDriver d = FakeCameraDriver(phoneViewport);
      c.attach(d, t0);
      c.setViewport(phoneViewport, settled: true);
      await c.onFrame(scene(), at(3000));
      expect(d.commands, 0);
      await c.onFrame(scene(), at(6100));
      expect(d.moves, hasLength(1));

      // Captain far south of the route: the overview must include him.
      const LatLng far = LatLng(17.425, 78.38);
      final TrackingScene withBike = scene(vehicle: pose(far, moving: false));
      await c.onFrame(withBike, at(6200));
      expect(d.animations, hasLength(1));
      expect(
        allInside(withBike.framePoints, d.current!, phoneViewport),
        isTrue,
      );
    });

    test(
      'without a route for this leg, frames the captain and the pin',
      () async {
        final CameraCoordinator c = CameraCoordinator();
        final FakeCameraDriver d = FakeCameraDriver(phoneViewport);
        c.attach(d, t0);
        c.setViewport(phoneViewport, settled: true);
        const LatLng pickup = LatLng(17.4500, 78.3900);
        final TrackingScene noRoute = scene(
          vehicle: pose(northRoad().first, moving: false),
          route: const <LatLng>[],
          target: pickup,
        );
        await c.onFrame(noRoute, at(1000));
        expect(d.commands, 0);
        await c.onFrame(noRoute, at(3100));
        expect(d.moves, hasLength(1));
        expect(c.state, CameraTrackingState.routeOverview);
        expect(
          allInside(noRoute.framePoints, d.current!, phoneViewport),
          isTrue,
        );

        // The captain → pickup route arrives: the overview reframes to it.
        const List<LatLng> approach = <LatLng>[
          LatLng(17.4400, 78.3800),
          LatLng(17.4400, 78.3950),
          LatLng(17.4500, 78.3950),
          LatLng(17.4500, 78.3900),
        ];
        c.sceneChanged();
        final TrackingScene withRoute = scene(
          vehicle: pose(northRoad().first, moving: false),
          route: approach,
          target: pickup,
        );
        await c.onFrame(withRoute, at(3500));
        expect(d.animations, hasLength(1));
        expect(
          allInside(withRoute.framePoints, d.current!, phoneViewport),
          isTrue,
        );
      },
    );

    test('a sheet that never reports settled still gets framed', () async {
      final CameraCoordinator c = CameraCoordinator();
      final FakeCameraDriver d = FakeCameraDriver(phoneViewport);
      c.attach(d, t0);
      c.setViewport(phoneViewport, settled: false);
      final TrackingScene s = scene(vehicle: pose(northRoad().first));
      await c.onFrame(s, at(1000));
      expect(d.commands, 0);
      await c.onFrame(s, at(2600));
      expect(d.moves, hasLength(1));
      expect(c.initialFitComplete, isTrue);
    });

    test(
      'a failed native move is retried and never blocks the camera',
      () async {
        final CameraCoordinator c = CameraCoordinator();
        final _FlakyDriver d = _FlakyDriver(phoneViewport, failures: 2);
        c.attach(d, t0);
        c.setViewport(phoneViewport, settled: true);
        final TrackingScene s = scene(vehicle: pose(northRoad().first));
        await c.onFrame(s, at(33));
        await c.onFrame(s, at(66));
        expect(c.initialFitComplete, isFalse);
        expect(c.busy, isFalse);
        await c.onFrame(s, at(99));
        expect(c.initialFitComplete, isTrue);
        expect(c.state, CameraTrackingState.routeOverview);
      },
    );

    test('falls back when the platform cannot report screen points', () async {
      final CameraCoordinator c = CameraCoordinator();
      final _NoScreenPointDriver d = _NoScreenPointDriver(phoneViewport);
      c.attach(d, t0);
      c.setViewport(phoneViewport, settled: true);
      await c.onFrame(scene(vehicle: pose(northRoad().first)), t0);
      expect(c.initialFitComplete, isTrue);
      expect(d.moves, hasLength(1));
    });
  });

  group('viewport', () {
    test('bottom sheet growth reframes the overview inside the new '
        'visible area', () async {
      final (CameraCoordinator c, FakeCameraDriver d) = await fitted();
      const MapViewport taller = MapViewport(
        size: Size(392, 850),
        insets: EdgeInsetsLike(left: 12, top: 150, right: 68, bottom: 460),
      );
      d.viewport = taller;
      c.setViewport(taller, settled: true);
      final TrackingScene s = scene(vehicle: pose(northRoad().first));
      await c.onFrame(s, at(500));
      expect(d.animations, hasLength(1));
      expect(allInside(s.framePoints, d.current!, taller), isTrue);
    });

    test('an unsettled sheet never triggers a camera move', () async {
      final (CameraCoordinator c, FakeCameraDriver d) = await fitted();
      final int before = d.commands;
      const MapViewport moving = MapViewport(
        size: Size(392, 850),
        insets: EdgeInsetsLike(left: 12, top: 150, right: 68, bottom: 400),
      );
      c.setViewport(moving, settled: false);
      await c.onFrame(scene(vehicle: pose(northRoad().first)), at(400));
      expect(d.commands, before);
    });
  });

  group('state machine', () {
    test('overview → live follow only after real movement and 2.5 s', () async {
      final (CameraCoordinator c, FakeCameraDriver d) = await fitted();
      final LatLng bike = northRoad()[1];
      await run(
        c,
        (_) => scene(vehicle: pose(bike), travelling: false),
        33,
        4000,
      );
      expect(c.state, CameraTrackingState.routeOverview);

      await c.onFrame(scene(vehicle: pose(bike), travelling: true), at(1000));
      expect(c.state, CameraTrackingState.routeOverview);

      await run(
        c,
        (_) => scene(vehicle: pose(bike), travelling: true),
        4033,
        6000,
      );
      expect(c.state, CameraTrackingState.liveFollow);

      // Bike sits below the centre of the visible map, inside it.
      final Offset o = MapViewportCalculator.project(
        bike,
        d.current!,
        phoneViewport,
      );
      final Rect vis = phoneViewport.unobstructed;
      expect(o.dy, greaterThan(vis.center.dy + 20));
      expect(vis.contains(o), isTrue);
      expect((o.dx - vis.center.dx).abs(), lessThan(2));
    });

    test('gesture → manual, no camera commands, recenter → follow', () async {
      final (CameraCoordinator c, FakeCameraDriver d) = await fitted();
      final LatLng bike = northRoad()[1];
      TrackingScene s(int _) => scene(vehicle: pose(bike), travelling: true);
      await run(c, s, 33, 4500);
      expect(c.state, CameraTrackingState.liveFollow);

      c.userGesture();
      expect(c.state, CameraTrackingState.manualInteraction);
      expect(c.needsFrames, isFalse);
      final int before = d.commands;
      await run(c, s, 4533, 8000);
      expect(d.commands, before);

      c.recenter(s(8000), at(8000));
      expect(c.state, CameraTrackingState.recenter);
      await run(c, s, 8033, 9200);
      expect(c.state, CameraTrackingState.liveFollow);
      expect(d.commands, greaterThan(before));
    });

    test('route overview button stays in overview while travelling', () async {
      final (CameraCoordinator c, _) = await fitted();
      TrackingScene s(int _) =>
          scene(vehicle: pose(northRoad()[1]), travelling: true);
      await run(c, s, 33, 4500);
      expect(c.state, CameraTrackingState.liveFollow);
      c.showRouteOverview();
      expect(c.state, CameraTrackingState.routeOverview);
      await run(c, s, 4533, 12000);
      expect(c.state, CameraTrackingState.routeOverview);
    });

    test(
      'zoom buttons bias follow zoom; in manual they zoom the map',
      () async {
        final (CameraCoordinator c, FakeCameraDriver d) = await fitted();
        TrackingScene s(int _) =>
            scene(vehicle: pose(northRoad()[1]), travelling: true);
        await run(c, s, 33, 8000);
        final double settled = d.current!.zoom;
        await c.zoomBy(1);
        await run(c, s, 8033, 14000);
        expect(d.current!.zoom, closeTo(settled + 1, 0.05));

        c.userGesture();
        final int animationsBefore = d.animations.length;
        await c.zoomBy(-1);
        expect(d.animations.length, animationsBefore + 1);
        expect(d.current!.zoom, closeTo(settled, 0.05));
      },
    );

    test('ride completion freezes the camera and ignores controls', () async {
      final (CameraCoordinator c, FakeCameraDriver d) = await fitted();
      TrackingScene s(int _) =>
          scene(vehicle: pose(northRoad()[1]), travelling: true);
      await run(c, s, 33, 4500);
      c.complete();
      expect(c.state, CameraTrackingState.rideCompleted);
      final int before = d.commands;
      c.userGesture();
      c.recenter(s(5000), at(5000));
      c.showRouteOverview();
      await c.zoomBy(1);
      await run(c, s, 5000, 6000);
      expect(c.state, CameraTrackingState.rideCompleted);
      expect(d.commands, before);
      expect(c.needsFrames, isFalse);
    });

    test('detached map receives no commands', () async {
      final (CameraCoordinator c, FakeCameraDriver d) = await fitted();
      c.detach();
      final int before = d.commands;
      await run(
        c,
        (_) => scene(vehicle: pose(northRoad()[1]), travelling: true),
        33,
        5000,
      );
      expect(d.commands, before);
    });
  });

  group('rotation', () {
    test(
      'turns through north by the shortest angle, eased and capped',
      () async {
        final (CameraCoordinator c, FakeCameraDriver d) = await fitted();
        final LatLng bike = northRoad()[1];
        await run(
          c,
          (_) => scene(vehicle: pose(bike, heading: 350), travelling: true),
          33,
          8000,
        );
        expect(
          HeadingInterpolator.shortestDelta(d.current!.bearing, 350).abs(),
          lessThan(1),
        );
        final List<double> bearings = <double>[];
        for (int ms = 8033; ms <= 11000; ms += 33) {
          await c.onFrame(
            scene(vehicle: pose(bike, heading: 10), travelling: true),
            at(ms),
          );
          bearings.add(d.current!.bearing);
        }
        for (final double b in bearings) {
          expect(b >= 349 || b <= 11, isTrue, reason: 'bearing $b');
        }
        for (int i = 1; i < bearings.length; i++) {
          final double step = HeadingInterpolator.shortestDelta(
            bearings[i - 1],
            bearings[i],
          );
          expect(step.abs(), lessThan(3.5)); // ≤ 70°/s at 30 fps
        }
        expect(
          HeadingInterpolator.shortestDelta(bearings.last, 10).abs(),
          lessThan(1),
        );
      },
    );

    test('a parked bike does not rotate the map', () async {
      final (CameraCoordinator c, FakeCameraDriver d) = await fitted();
      final LatLng bike = northRoad()[1];
      await run(
        c,
        (_) => scene(vehicle: pose(bike, heading: 0), travelling: true),
        33,
        6000,
      );
      final double before = d.current!.bearing;
      await run(
        c,
        (_) => scene(
          vehicle: pose(bike, heading: 120, moving: false, speed: 0),
          travelling: true,
        ),
        6033,
        8000,
      );
      expect(d.current!.bearing, closeTo(before, 0.01));
    });
  });

  group('DynamicZoomPolicy', () {
    test('bands follow remaining distance', () {
      expect(DynamicZoomPolicy.bandFor(150), (17, 18));
      expect(DynamicZoomPolicy.bandFor(400), (16.5, 17.5));
      expect(DynamicZoomPolicy.bandFor(800), (15.5, 17));
      expect(DynamicZoomPolicy.bandFor(2000), (14, 16));
      expect(DynamicZoomPolicy.bandFor(4000), (13, 15));
      final (double lo, double hi) = DynamicZoomPolicy.bandFor(9000);
      expect(hi, 14.5);
      expect(lo, lessThan(hi));
    });

    test('ideal zoom stays inside the band and zooms out when faster', () {
      for (final double remaining in <double>[
        100,
        400,
        900,
        2500,
        4500,
        8000,
      ]) {
        final (double lo, double hi) = DynamicZoomPolicy.bandFor(remaining);
        for (final double speed in <double>[0, 5, 12, 20]) {
          final double z = DynamicZoomPolicy.idealZoom(
            remainingMeters: remaining,
            speedMps: speed,
            latitude: 17.44,
            viewport: phoneViewport,
          );
          expect(z, inInclusiveRange(lo, hi));
        }
      }
      final double slow = DynamicZoomPolicy.idealZoom(
        remainingMeters: 900,
        speedMps: 4,
        latitude: 17.44,
        viewport: phoneViewport,
      );
      final double fast = DynamicZoomPolicy.idealZoom(
        remainingMeters: 900,
        speedMps: 20,
        latitude: 17.44,
        viewport: phoneViewport,
      );
      expect(fast, lessThan(slow));
    });

    test('hysteresis and minimum interval prevent oscillation', () {
      final DynamicZoomPolicy p = DynamicZoomPolicy();
      double ideal(double speed) => DynamicZoomPolicy.idealZoom(
        remainingMeters: 900,
        speedMps: speed,
        latitude: 17.44,
        viewport: phoneViewport,
      );
      double z(double speed, int ms) => p.update(
        remainingMeters: 900,
        speedMps: speed,
        latitude: 17.44,
        viewport: phoneViewport,
        now: at(ms),
      );
      // Small speed changes move the ideal zoom by less than the
      // hysteresis, so the target does not move.
      expect((ideal(20) - ideal(22)).abs(), lessThan(0.4));
      final double first = z(20, 0);
      expect(z(22, 3000), first);
      expect(z(20, 6000), first);
      // A real change is applied, but not sooner than 2 s after the last.
      final double slow = z(4, 7000);
      expect(slow, greaterThan(first + 0.4));
      expect(z(20, 7500), slow);
      expect(z(20, 9100), closeTo(first, 1e-9));
    });
  });

  group('TrackingSessionManager', () {
    test(
      'stage decides the target and completion freezes everything',
      () async {
        final TrackingSessionManager m = TrackingSessionManager();
        m.pickup = northRoad().last;
        m.destination = const LatLng(17.46, 78.39);
        m.setRoute(northRoad());
        expect(m.stageTarget, m.pickup);
        expect(m.setStage(TrackingStage.toDestination), isTrue);
        expect(m.stageTarget, m.destination);
        expect(m.setStage(TrackingStage.toDestination), isFalse);

        m.ingest(sample(northRoad()[1], at: t0, heading: 0), t0);
        m.setStage(TrackingStage.completed);
        expect(m.camera.state, CameraTrackingState.rideCompleted);
        expect(
          m.ingest(sample(northRoad()[2], at: at(1000)), at(1000)),
          isFalse,
        );
        m.dispose();
        expect(m.disposed, isTrue);
        expect(m.tick(at(2000)), isFalse);
        m.dispose(); // idempotent
      },
    );

    test('remaining route starts at the bike and only shrinks', () {
      final TrackingSessionManager m = TrackingSessionManager();
      final List<LatLng> road = northRoad();
      m.pickup = road.last;
      m.setRoute(road);
      final double full = m.remainingMeters;
      double last = full;
      for (int i = 1; i < 8; i++) {
        final DateTime t = at(i * 2000);
        m.ingest(sample(road[i], at: t, heading: 0, seq: i), t);
        for (int ms = 0; ms <= 2000; ms += 100) {
          m.tick(t.add(Duration(milliseconds: ms)));
        }
        final double now = m.remainingMeters;
        expect(now, lessThanOrEqualTo(last + 0.01));
        last = now;
        final List<LatLng> rest = m.remainingRoute();
        expect(
          GeoMath.meters(rest.first, m.motion.pose!.position),
          lessThan(5),
        );
      }
      expect(last, lessThan(full * 0.5));
      expect(m.vehicleTravelling, isTrue);
    });

    test('progress fraction drives ETA labels', () {
      const TrackingProgress p = TrackingProgress(
        remainingMeters: 250,
        totalMeters: 1000,
        hasRoute: true,
      );
      expect(p.remainingFraction, closeTo(0.25, 1e-9));
    });
  });
}

class _NoScreenPointDriver extends FakeCameraDriver {
  _NoScreenPointDriver(super.viewport);

  @override
  Future<Offset?> screenPoint(LatLng point) async => null;
}

class _FlakyDriver extends FakeCameraDriver {
  _FlakyDriver(super.viewport, {required this.failures});

  int failures;

  @override
  Future<void> moveTo(CameraPose pose) async {
    if (failures > 0) {
      failures -= 1;
      throw TimeoutException('moveCamera did not complete');
    }
    return super.moveTo(pose);
  }
}
