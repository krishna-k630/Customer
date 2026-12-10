import 'package:equatable/equatable.dart';

import '../models/lat_lng.dart';

/// One captain GPS fix as received from the socket.
///
/// [timestamp] is the captain device's GPS time and is only compared with
/// other samples from the same captain (same clock). [receivedAt] is this
/// phone's clock and drives staleness and animation pacing.
class LocationSample extends Equatable {
  const LocationSample({
    required this.position,
    required this.timestamp,
    required this.receivedAt,
    this.rideId,
    this.captainId,
    this.headingDegrees,
    this.speedMps,
    this.accuracyMeters = 0,
    this.sequence,
  });

  final LatLng position;
  final DateTime timestamp;
  final DateTime receivedAt;
  final String? rideId;
  final String? captainId;

  /// Null when the captain device reported no usable heading.
  final double? headingDegrees;

  /// Null when unknown. m/s.
  final double? speedMps;

  /// 0 when unknown.
  final double accuracyMeters;

  /// Publisher sequence number, when the captain app sends one.
  final int? sequence;

  bool get hasHeading {
    final double? h = headingDegrees;
    return h != null && h.isFinite && h >= 0 && h <= 360;
  }

  @override
  List<Object?> get props => [
    position,
    timestamp,
    receivedAt,
    rideId,
    captainId,
    headingDegrees,
    speedMps,
    accuracyMeters,
    sequence,
  ];
}
