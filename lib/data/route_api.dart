import 'dart:convert';

import 'package:http/http.dart' as http;

import '../app_logger.dart';
import '../shared/models/lat_lng.dart';
import 'payload.dart';

class RoadRoute {
  const RoadRoute(this.points, this.distanceMeters, this.durationSeconds);
  final List<LatLng> points;
  final int distanceMeters;
  final int durationSeconds;
}

/// `POST /generate-route {orderId}` →
/// `{distanceMeters, duration, encodedPolyline}`.
class RouteApi {
  RouteApi(this.baseUrl, {http.Client? client})
    : _client = client ?? http.Client();

  final String baseUrl;
  final http.Client _client;

  Future<RoadRoute> generate({required String orderId, LatLng? origin}) async {
    final Uri uri = Uri.parse(
      '${baseUrl.replaceAll(RegExp(r'/$'), '')}/generate-route',
    );
    final http.Response res = await _client
        .post(
          uri,
          headers: const <String, String>{'Content-Type': 'application/json'},
          body: jsonEncode(<String, dynamic>{
            'orderId': orderId,
            if (origin != null)
              'origin': <String, double>{
                'lat': origin.latitude,
                'lng': origin.longitude,
              },
          }),
        )
        .timeout(const Duration(seconds: 20));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('generate-route HTTP ${res.statusCode}');
    }
    final Map<String, dynamic> root =
        asMap(jsonDecode(res.body)) ?? <String, dynamic>{};
    final Map<String, dynamic> body =
        asMap(root['route']) ?? asMap(root['data']) ?? root;
    final String encoded =
        (body['encodedPolyline'] ??
                asMap(body['polyline'])?['encodedPolyline'] ??
                '')
            .toString();
    final List<LatLng> points = decodePolyline(encoded);
    if (points.length < 2) throw Exception('generate-route: empty polyline');
    final int distance = toDouble(body['distanceMeters'])?.round() ?? 0;
    final int duration = _seconds(body['duration']);
    AppLogger.i('Route', 'points=${points.length} ${distance}m ${duration}s');
    return RoadRoute(points, distance, duration);
  }

  static int _seconds(dynamic v) {
    if (v is num) return v.round();
    if (v is String) {
      final String s = v.trim().replaceAll('s', '');
      return double.tryParse(s)?.round() ?? 0;
    }
    return 0;
  }
}
