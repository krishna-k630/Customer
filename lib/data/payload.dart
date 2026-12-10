import '../shared/map_motion/location_sample.dart';
import '../shared/models/lat_lng.dart';

/// Tolerant readers for the backend payloads.

Map<String, dynamic>? asMap(dynamic v) {
  if (v is Map<String, dynamic>) return v;
  if (v is Map) return v.map((k, val) => MapEntry(k.toString(), val));
  if (v is List && v.isNotEmpty) return asMap(v.first);
  return null;
}

double? toDouble(dynamic v) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v);
  return null;
}

/// Reads a point from `{lat,lng}`, `{latitude,longitude}`,
/// `{coordinates:[lng,lat]}` (GeoJSON) or `{location:{...}}`.
LatLng? readPoint(dynamic v) {
  final Map<String, dynamic>? m = asMap(v);
  if (m == null) {
    if (v is List && v.length >= 2) {
      final double? a = toDouble(v[0]);
      final double? b = toDouble(v[1]);
      if (a != null && b != null) return _valid(b, a);
    }
    return null;
  }
  final double? lat = toDouble(m['lat'] ?? m['latitude']);
  final double? lng = toDouble(m['lng'] ?? m['lon'] ?? m['longitude']);
  if (lat != null && lng != null) return _valid(lat, lng);
  final dynamic coords = m['coordinates'];
  if (coords is List && coords.length >= 2) {
    final double? x = toDouble(coords[0]);
    final double? y = toDouble(coords[1]);
    if (x != null && y != null) return _valid(y, x);
  }
  for (final String key in <String>[
    'location',
    'coords',
    'position',
    'point',
  ]) {
    if (m[key] != null) {
      final LatLng? p = readPoint(m[key]);
      if (p != null) return p;
    }
  }
  return null;
}

LatLng? _valid(double lat, double lng) {
  if (!lat.isFinite || !lng.isFinite) return null;
  if (lat.abs() > 90 || lng.abs() > 180 || (lat == 0 && lng == 0)) return null;
  return LatLng(lat, lng);
}

String? readName(dynamic v) {
  final Map<String, dynamic>? m = asMap(v);
  if (m == null) return null;
  final dynamic n = m['name'] ?? m['title'] ?? m['label'] ?? m['address'];
  return n?.toString();
}

DateTime? readTime(dynamic v) {
  if (v == null) return null;
  if (v is num) {
    final int n = v.toInt();
    // Seconds or milliseconds since epoch.
    return DateTime.fromMillisecondsSinceEpoch(
      n < 100000000000 ? n * 1000 : n,
      isUtc: true,
    );
  }
  if (v is String) {
    final int? n = int.tryParse(v);
    if (n != null) return readTime(n);
    return DateTime.tryParse(v)?.toUtc();
  }
  return null;
}

class OrderSnapshot {
  const OrderSnapshot({
    this.pickup,
    this.pickupName,
    this.destination,
    this.destinationName,
    this.partnerId,
    this.status,
    this.latest,
  });

  final LatLng? pickup;
  final String? pickupName;
  final LatLng? destination;
  final String? destinationName;
  final String? partnerId;
  final String? status;
  final LocationSample? latest;

  static OrderSnapshot parse(dynamic data, {required String orderId}) {
    final Map<String, dynamic> m = asMap(data) ?? <String, dynamic>{};
    final Map<String, dynamic> root =
        asMap(m['order']) ?? asMap(m['data']) ?? m;
    final dynamic source =
        root['source'] ?? root['pickup'] ?? root['pickupLocation'];
    final dynamic dest =
        root['destination'] ??
        root['drop'] ??
        root['deliveryLocation'] ??
        root['customerLocation'];
    final String? partner = (root['deliveryPartnerId'] ?? root['partnerId'])
        ?.toString();
    return OrderSnapshot(
      pickup: readPoint(source),
      pickupName: readName(source),
      destination: readPoint(dest),
      destinationName: readName(dest),
      partnerId: partner,
      status: root['status']?.toString(),
      latest: readLocation(
        root['latestLocation'],
        orderId: orderId,
        partnerId: partner,
      ),
    );
  }
}

/// `latestLocation` from `tracking:snapshot` / `location:update`.
LocationSample? readLocation(
  dynamic data, {
  required String orderId,
  String? partnerId,
  DateTime? arrivedAt,
}) {
  final Map<String, dynamic>? m = asMap(data);
  if (m == null) return null;
  final LatLng? p = readPoint(m);
  if (p == null) return null;
  final DateTime arrived = arrivedAt ?? DateTime.now().toUtc();
  final DateTime ts =
      readTime(m['timestamp']) ?? readTime(m['receivedAt']) ?? arrived;
  final double? heading = toDouble(m['heading']);
  final double? speed = toDouble(m['speed']);
  return LocationSample(
    position: p,
    timestamp: ts,
    receivedAt: arrived,
    rideId: orderId,
    captainId: partnerId ?? m['deliveryPartnerId']?.toString(),
    headingDegrees: heading != null && heading.isFinite && heading >= 0
        ? heading % 360
        : null,
    speedMps: speed != null && speed.isFinite && speed >= 0 ? speed : null,
    accuracyMeters: toDouble(m['accuracy']) ?? 20,
    sequence: (m['sequence'] ?? m['seq']) is num
        ? ((m['sequence'] ?? m['seq']) as num).toInt()
        : null,
  );
}

/// Google encoded polyline.
List<LatLng> decodePolyline(String encoded) {
  final List<LatLng> points = <LatLng>[];
  int index = 0, lat = 0, lng = 0;
  while (index < encoded.length) {
    int shift = 0, result = 0, b;
    do {
      b = encoded.codeUnitAt(index++) - 63;
      result |= (b & 0x1f) << shift;
      shift += 5;
    } while (b >= 0x20 && index < encoded.length);
    lat += (result & 1) != 0 ? ~(result >> 1) : (result >> 1);
    shift = 0;
    result = 0;
    do {
      b = encoded.codeUnitAt(index++) - 63;
      result |= (b & 0x1f) << shift;
      shift += 5;
    } while (b >= 0x20 && index < encoded.length);
    lng += (result & 1) != 0 ? ~(result >> 1) : (result >> 1);
    points.add(LatLng(lat / 1e5, lng / 1e5));
  }
  return points;
}
