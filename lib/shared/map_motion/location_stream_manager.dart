import 'geo_math.dart';
import 'location_sample.dart';
import 'map_animation_config.dart';
import 'tracking_log.dart';

enum SampleRejection {
  invalidCoordinates,
  wrongRide,
  wrongCaptain,
  inaccurate,
  duplicate,
  outOfOrder,
  unrealisticJump,
}

/// Single gate for captain fixes on the customer side.
///
/// Only the assigned captain's fixes for the active ride pass. Fixes are
/// processed in GPS-time order: duplicates, late (out-of-order) and stale
/// fixes are dropped, because only the newest valid position is rendered.
class LocationStreamManager {
  LocationStreamManager({this.expectedRideId, this.expectedCaptainId});

  String? expectedRideId;
  String? expectedCaptainId;

  LocationSample? _latest;
  LocationSample? _jumpCandidate;
  int accepted = 0;
  final Map<SampleRejection, int> rejected = <SampleRejection, int>{};

  LocationSample? get latest => _latest;

  /// Clears history, for a new ride.
  void reset({String? rideId, String? captainId}) {
    expectedRideId = rideId;
    expectedCaptainId = captainId;
    _latest = null;
    _jumpCandidate = null;
    accepted = 0;
    rejected.clear();
  }

  /// How long since the last accepted fix arrived, on this phone's clock.
  Duration? age(DateTime now) {
    final LocationSample? last = _latest;
    if (last == null) return null;
    return now.difference(last.receivedAt);
  }

  bool isStale(DateTime now) {
    final Duration? a = age(now);
    return a != null && a > MapAnimationConfig.staleAfter;
  }

  /// Returns null when [sample] is accepted, otherwise why it was dropped.
  SampleRejection? offer(LocationSample sample) {
    final SampleRejection? reason = _check(sample);
    if (reason == null) {
      _latest = sample;
      _jumpCandidate = null;
      accepted += 1;
    } else {
      rejected[reason] = (rejected[reason] ?? 0) + 1;
      TrackingLog.event('gps-rejected', <String, Object?>{
        'reason': reason.name,
        'seq': sample.sequence,
        'accuracy': sample.accuracyMeters,
        'ts': sample.timestamp.millisecondsSinceEpoch,
      });
    }
    return reason;
  }

  SampleRejection? _check(LocationSample s) {
    final double lat = s.position.latitude;
    final double lng = s.position.longitude;
    if (!lat.isFinite ||
        !lng.isFinite ||
        lat.abs() > 90 ||
        lng.abs() > 180 ||
        (lat == 0 && lng == 0)) {
      return SampleRejection.invalidCoordinates;
    }

    final String? ride = s.rideId?.trim();
    final String? expectedRide = expectedRideId?.trim();
    if (ride != null &&
        ride.isNotEmpty &&
        expectedRide != null &&
        expectedRide.isNotEmpty &&
        ride != expectedRide) {
      return SampleRejection.wrongRide;
    }

    final String? captain = s.captainId?.trim();
    final String? expectedCaptain = expectedCaptainId?.trim();
    if (captain != null &&
        captain.isNotEmpty &&
        expectedCaptain != null &&
        expectedCaptain.isNotEmpty &&
        captain != expectedCaptain) {
      return SampleRejection.wrongCaptain;
    }

    final LocationSample? last = _latest;
    final double limit = last == null
        ? MapAnimationConfig.maxFirstFixAccuracyMeters
        : MapAnimationConfig.maxAcceptedAccuracyMeters;
    if (s.accuracyMeters > limit) return SampleRejection.inaccurate;

    if (last == null) return null;

    final int dtMs = s.timestamp.difference(last.timestamp).inMilliseconds;
    final int? seq = s.sequence;
    final int? lastSeq = last.sequence;
    if (seq != null && lastSeq != null && seq > 0 && lastSeq > 0 && dtMs <= 0) {
      // GPS time decides order. A smaller sequence with a newer GPS time
      // means the captain app restarted its counter, so it is accepted.
      if (seq == lastSeq) return SampleRejection.duplicate;
      if (seq < lastSeq) return SampleRejection.outOfOrder;
    }
    if (dtMs == 0) return SampleRejection.duplicate;
    if (dtMs < 0) return SampleRejection.outOfOrder;

    final double meters = GeoMath.meters(last.position, s.position);
    final double slack =
        MapAnimationConfig.jumpFloorMeters +
        last.accuracyMeters +
        s.accuracyMeters;
    final double implied = meters / (dtMs / 1000);
    if (meters > slack && implied > MapAnimationConfig.maxPlausibleSpeedMps) {
      // Accept a new location only once a second fix agrees with it.
      final LocationSample? candidate = _jumpCandidate;
      if (candidate != null) {
        final int cDt = s.timestamp
            .difference(candidate.timestamp)
            .inMilliseconds;
        final double cMeters = GeoMath.meters(candidate.position, s.position);
        final bool agrees =
            cDt > 0 &&
            (cMeters <= slack ||
                cMeters / (cDt / 1000) <=
                    MapAnimationConfig.maxPlausibleSpeedMps);
        if (agrees) return null;
      }
      _jumpCandidate = s;
      return SampleRejection.unrealisticJump;
    }
    return null;
  }
}
