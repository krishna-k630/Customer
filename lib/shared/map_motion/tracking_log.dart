import 'package:flutter/foundation.dart';

import '../models/lat_lng.dart';

/// Development-only structured tracking logs.
///
/// Disabled in release builds, so precise locations never reach production
/// logs. Profile builds keep them for physical-device measurement. Filter a
/// device log with `RideX][Track`.
abstract final class TrackingLog {
  static bool enabled = !kReleaseMode;

  static final Map<String, DateTime> _lastByKey = <String, DateTime>{};

  static void event(String category, Map<String, Object?> fields) {
    if (!enabled) return;
    final StringBuffer line = StringBuffer('[RideX][Track:$category]');
    fields.forEach((String key, Object? value) {
      line
        ..write(' ')
        ..write(key)
        ..write('=')
        ..write(_format(value));
    });
    debugPrint(line.toString());
  }

  /// Like [event], at most once per [every] for [key]. For per-frame values.
  static void sampled(
    String key,
    Duration every,
    String category,
    Map<String, Object?> Function() fields,
  ) {
    if (!enabled) return;
    final DateTime now = DateTime.now();
    final DateTime? last = _lastByKey[key];
    if (last != null && now.difference(last) < every) return;
    _lastByKey[key] = now;
    event(category, fields());
  }

  static String _format(Object? value) {
    if (value == null) return '-';
    if (value is LatLng) {
      return '${value.latitude.toStringAsFixed(6)},'
          '${value.longitude.toStringAsFixed(6)}';
    }
    if (value is double) {
      if (!value.isFinite) return value.toString();
      return value.toStringAsFixed(value.abs() >= 100 ? 1 : 3);
    }
    return value.toString();
  }
}
