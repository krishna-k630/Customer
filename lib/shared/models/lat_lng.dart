import 'package:equatable/equatable.dart';

/// Lightweight coordinate model. Ready to swap for google_maps_flutter LatLng.
class LatLng extends Equatable {
  const LatLng(this.latitude, this.longitude);

  final double latitude;
  final double longitude;

  LatLng lerp(LatLng other, double t) {
    return LatLng(
      latitude + (other.latitude - latitude) * t,
      longitude + (other.longitude - longitude) * t,
    );
  }

  @override
  List<Object?> get props => [latitude, longitude];

  @override
  String toString() => 'LatLng($latitude, $longitude)';
}
