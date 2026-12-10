import 'package:flutter_test/flutter_test.dart';
import 'package:ridex_customer_demo/shared/map_motion/geo_math.dart';
import 'package:ridex_customer_demo/shared/map_motion/heading_interpolator.dart';
import 'package:ridex_customer_demo/shared/map_motion/location_sample.dart';
import 'package:ridex_customer_demo/shared/map_motion/location_stream_manager.dart';
import 'package:ridex_customer_demo/shared/map_motion/route_deviation_detector.dart';
import 'package:ridex_customer_demo/shared/map_motion/route_progress_controller.dart';
import 'package:ridex_customer_demo/shared/map_motion/vehicle_motion_controller.dart';
import 'package:ridex_customer_demo/shared/models/lat_lng.dart';

import 'test_helpers.dart';

void main() {
  final DateTime t0 = DateTime.utc(2026, 12, 10, 6);
  DateTime at(int ms) => t0.add(Duration(milliseconds: ms));

  group('heading interpolation', () {
    test('takes the short turn across north', () {
      expect(HeadingInterpolator.shortestDelta(359, 0), closeTo(1, 1e-9));
      expect(HeadingInterpolator.shortestDelta(10, 350), closeTo(-20, 1e-9));
      expect(HeadingInterpolator.lerp(350, 10, 0.5), closeTo(0, 1e-9));
    });

    test('marker heading eases across 359°→0° without spinning', () {
      final RouteProgressController route = RouteProgressController();
      final VehicleMotionController motion = VehicleMotionController(route);
      motion.ingest(
        sample(const LatLng(17.44, 78.38), at: at(0), heading: 355, speed: 5),
        at(0),
      );
      motion.ingest(
        sample(
          const LatLng(17.4402, 78.38001),
          at: at(1000),
          heading: 5,
          speed: 5,
        ),
        at(1000),
      );
      double maxStep = 0;
      double previous = motion.pose!.headingDegrees;
      for (int ms = 1016; ms <= 2500; ms += 16) {
        motion.tick(at(ms));
        final double h = motion.pose!.headingDegrees;
        maxStep = maxStep > HeadingInterpolator.shortestDelta(previous, h).abs()
            ? maxStep
            : HeadingInterpolator.shortestDelta(previous, h).abs();
        previous = h;
      }
      // Ends pointing roughly north (bearing of the move), never via 180°.
      expect(
        HeadingInterpolator.shortestDelta(
          motion.pose!.headingDegrees,
          2.6,
        ).abs(),
        lessThan(3),
      );
      expect(maxStep, lessThan(6));
    });
  });

  group('vehicle motion', () {
    test('10 s publisher reporting ~0 speed: bike never pauses', () {
      final VehicleMotionController motion = VehicleMotionController(
        RouteProgressController(),
      );
      // ~8 m/s north, one fix every 10 s, speed field near zero as the web
      // GPS page sends it.
      for (int i = 0; i <= 3; i++) {
        final DateTime t = at(i * 10000);
        motion.ingest(
          sample(LatLng(17.4400 + i * 0.00072, 78.38), at: t, speed: 0.15),
          t,
        );
        if (i == 3) break;
        double last = motion.pose!.position.latitude;
        int stalled = 0;
        for (int ms = 100; ms < 10000; ms += 100) {
          motion.tick(t.add(Duration(milliseconds: ms)));
          final double lat = motion.pose!.position.latitude;
          if (i >= 1 && lat - last < 1e-7) stalled += 1;
          last = lat;
        }
        // After the interval is measured the bike moves on every frame.
        expect(stalled, 0, reason: 'segment $i');
      }
      expect(motion.measuredIntervalMs, closeTo(10000, 1));
    });

    test('glides between fixes and stops at the last real fix', () {
      final VehicleMotionController motion = VehicleMotionController(
        RouteProgressController(),
      );
      const LatLng a = LatLng(17.4400, 78.3800);
      const LatLng b = LatLng(17.4402, 78.3800);
      motion.ingest(sample(a, at: at(0)), at(0));
      motion.ingest(sample(b, at: at(1000)), at(1000));
      final int glide = motion.currentGlideMs;
      motion.tick(at(1000 + glide ~/ 2));
      final double mid = motion.pose!.position.latitude;
      expect(mid, greaterThan(17.4400));
      expect(mid, lessThan(17.4402));
      motion.tick(at(1000 + glide));
      expect(motion.pose!.position.latitude, closeTo(17.4402, 1e-9));
      motion.tick(at(20000));
      expect(motion.pose!.position.latitude, closeTo(17.4402, 1e-9));
      expect(motion.isGliding, isFalse);
    });

    test('glide time adapts to the measured publish interval', () {
      final VehicleMotionController motion = VehicleMotionController(
        RouteProgressController(),
      );
      for (int i = 0; i < 6; i++) {
        motion.ingest(
          sample(LatLng(17.44 + i * 0.0001, 78.38), at: at(i * 1000)),
          at(i * 1000),
        );
      }
      expect(motion.measuredIntervalMs, closeTo(1000, 1));
      expect(motion.currentGlideMs, closeTo(1100, 1));
    });

    test('a fix arriving mid-glide continues from the rendered position', () {
      final VehicleMotionController motion = VehicleMotionController(
        RouteProgressController(),
      );
      motion.ingest(sample(const LatLng(17.4400, 78.38), at: at(0)), at(0));
      motion.ingest(
        sample(const LatLng(17.4402, 78.38), at: at(1000)),
        at(1000),
      );
      motion.tick(at(1500));
      final LatLng rendered = motion.pose!.position;
      motion.ingest(
        sample(const LatLng(17.4404, 78.38), at: at(1500)),
        at(1500),
      );
      motion.tick(at(1500));
      expect(GeoMath.meters(rendered, motion.pose!.position), lessThan(0.01));
    });

    test('jitter while parked does not move the bike', () {
      final VehicleMotionController motion = VehicleMotionController(
        RouteProgressController(),
      );
      motion.ingest(
        sample(const LatLng(17.44, 78.38), at: at(0), speed: 0),
        at(0),
      );
      motion.ingest(
        sample(const LatLng(17.44001, 78.38001), at: at(1000), speed: 0.1),
        at(1000),
      );
      expect(motion.isGliding, isFalse);
      expect(motion.pose!.position, const LatLng(17.44, 78.38));
    });

    test('a huge jump is placed directly instead of gliding across town', () {
      final VehicleMotionController motion = VehicleMotionController(
        RouteProgressController(),
      );
      motion.ingest(sample(const LatLng(17.44, 78.38), at: at(0)), at(0));
      motion.ingest(sample(const LatLng(17.46, 78.38), at: at(1000)), at(1000));
      expect(motion.isGliding, isFalse);
      expect(motion.pose!.position, const LatLng(17.46, 78.38));
    });

    test('follows the road around a corner instead of cutting it', () {
      final RouteProgressController route = RouteProgressController()
        ..replace(cornerRoad);
      final VehicleMotionController motion = VehicleMotionController(route);
      motion.ingest(sample(const LatLng(17.4420, 78.38), at: at(0)), at(0));
      // Next fix is past the corner, on the eastbound leg.
      motion.ingest(
        sample(const LatLng(17.4427, 78.3808), at: at(1000)),
        at(1000),
      );
      final int glide = motion.currentGlideMs;
      double worst = 0;
      for (int ms = 1000; ms <= 1000 + glide; ms += 16) {
        motion.tick(at(ms));
        final RouteProjection p = route.geometry!.project(
          motion.pose!.position,
        );
        if (p.distanceMeters > worst) worst = p.distanceMeters;
      }
      expect(worst, lessThan(0.5));
    });
  });

  group('route progress', () {
    test('never moves backward when GPS jitters behind the bike', () {
      final RouteProgressController route = RouteProgressController()
        ..replace(northRoad());
      final RouteMatch ahead = route.match(const LatLng(17.4445, 78.38));
      route.commit(ahead.alongMeters);
      final double before = route.progressMeters;
      final RouteMatch behind = route.match(const LatLng(17.4440, 78.38));
      route.commit(behind.alongMeters);
      expect(route.progressMeters, before);
      expect(behind.alongMeters, before);
    });

    test('an overlapping later leg does not capture the bike early', () {
      // Out 400 m north and back south on the same road.
      const List<LatLng> outAndBack = <LatLng>[
        LatLng(17.4400, 78.3800),
        LatLng(17.4436, 78.3800),
        LatLng(17.4436, 78.38001),
        LatLng(17.4400, 78.38001),
      ];
      final RouteProgressController route = RouteProgressController()
        ..replace(outAndBack);
      final RouteMatch m = route.match(const LatLng(17.4410, 78.3800));
      // ~111 m along the outbound leg, not ~690 m on the return leg.
      expect(m.alongMeters, lessThan(200));
    });

    test('far off the road is reported as off-route', () {
      final RouteProgressController route = RouteProgressController()
        ..replace(northRoad());
      final RouteMatch m = route.match(const LatLng(17.4420, 78.3830));
      expect(m.onRoute, isFalse);
      expect(m.offRouteMeters, greaterThan(250));
    });

    test('remaining route starts exactly at the rendered bike', () {
      final RouteProgressController route = RouteProgressController()
        ..replace(northRoad());
      final List<LatLng> rest = route.remainingFrom(150);
      expect(
        GeoMath.meters(rest.first, route.geometry!.pointAt(150)),
        lessThan(0.01),
      );
      expect(rest.last, northRoad().last);
    });
  });

  group('deviation', () {
    test(
      'one noisy fix never triggers a reroute, sustained deviation does',
      () {
        final RouteDeviationDetector d = RouteDeviationDetector();
        const RouteMatch off = RouteMatch(
          onRoute: false,
          alongMeters: 0,
          offRouteMeters: 60,
          point: LatLng(0, 0),
        );
        const RouteMatch on = RouteMatch(
          onRoute: true,
          alongMeters: 0,
          offRouteMeters: 3,
          point: LatLng(0, 0),
        );
        expect(d.offer(off, at(0)), isFalse);
        expect(d.offer(on, at(1000)), isFalse);
        expect(d.offer(off, at(2000)), isFalse);
        expect(d.offer(off, at(3000)), isFalse);
        expect(d.offer(off, at(4000)), isTrue);
        // Rate limited afterwards.
        expect(d.offer(off, at(5000)), isFalse);
      },
    );
  });

  group('location stream manager', () {
    test(
      'drops duplicate and out-of-order fixes, keeps chronological order',
      () {
        final LocationStreamManager gate = LocationStreamManager(
          expectedRideId: 'r1',
        );
        expect(
          gate.offer(sample(const LatLng(17.44, 78.38), at: at(1000), seq: 5)),
          isNull,
        );
        expect(
          gate.offer(sample(const LatLng(17.44, 78.38), at: at(1000), seq: 5)),
          SampleRejection.duplicate,
        );
        expect(
          gate.offer(sample(const LatLng(17.4401, 78.38), at: at(500), seq: 4)),
          SampleRejection.outOfOrder,
        );
        expect(
          gate.offer(sample(const LatLng(17.4401, 78.38), at: at(500))),
          SampleRejection.outOfOrder,
        );
        expect(
          gate.offer(
            sample(const LatLng(17.4402, 78.38), at: at(2000), seq: 6),
          ),
          isNull,
        );
        expect(gate.latest!.sequence, 6);
      },
    );

    test('a delayed fix that is still the newest is accepted', () {
      final LocationStreamManager gate = LocationStreamManager();
      gate.offer(sample(const LatLng(17.44, 78.38), at: at(0)));
      final LocationSample late = sample(
        const LatLng(17.4402, 78.38),
        at: at(1000),
        received: at(4000),
      );
      expect(gate.offer(late), isNull);
    });

    test('only the assigned ride and captain pass', () {
      final LocationStreamManager gate = LocationStreamManager(
        expectedRideId: 'r1',
        expectedCaptainId: 'DP_1',
      );
      expect(
        gate.offer(sample(const LatLng(17.44, 78.38), at: at(0), rideId: 'r2')),
        SampleRejection.wrongRide,
      );
      expect(
        gate.offer(
          sample(
            const LatLng(17.44, 78.38),
            at: at(0),
            rideId: 'r1',
            captainId: 'DP_9',
          ),
        ),
        SampleRejection.wrongCaptain,
      );
      expect(
        gate.offer(
          sample(
            const LatLng(17.44, 78.38),
            at: at(0),
            rideId: 'r1',
            captainId: 'DP_1',
          ),
        ),
        isNull,
      );
    });

    test('inaccurate, invalid and impossible fixes are dropped', () {
      final LocationStreamManager gate = LocationStreamManager();
      expect(
        gate.offer(sample(const LatLng(0, 0), at: at(0))),
        SampleRejection.invalidCoordinates,
      );
      expect(gate.offer(sample(const LatLng(17.44, 78.38), at: at(0))), isNull);
      expect(
        gate.offer(
          sample(const LatLng(17.4401, 78.38), at: at(1000), accuracy: 120),
        ),
        SampleRejection.inaccurate,
      );
      expect(
        gate.offer(sample(const LatLng(17.60, 78.38), at: at(2000))),
        SampleRejection.unrealisticJump,
      );
      // A second fix that agrees with the new place confirms a real relocation.
      expect(
        gate.offer(sample(const LatLng(17.6001, 78.38), at: at(3000))),
        isNull,
      );
    });

    test(
      'reconnect: an older snapshot fix never replaces a newer live fix',
      () {
        final LocationStreamManager gate = LocationStreamManager();
        gate.offer(sample(const LatLng(17.4405, 78.38), at: at(5000)));
        final SampleRejection? snapshot = gate.offer(
          sample(const LatLng(17.4400, 78.38), at: at(3000)),
        );
        expect(snapshot, SampleRejection.outOfOrder);
        expect(gate.latest!.position, const LatLng(17.4405, 78.38));
        expect(gate.isStale(at(5000 + 26000)), isTrue);
        expect(gate.isStale(at(5000 + 11000)), isFalse);
        expect(gate.isStale(at(5000 + 2000)), isFalse);
      },
    );
  });
}
