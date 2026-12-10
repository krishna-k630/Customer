import 'dart:math' as math;

import 'map_animation_config.dart';
import 'tracking_log.dart';

/// Paces marker and camera updates sent to the native map.
///
/// Flutter can tick at 60–120 Hz, but every marker or camera change is a
/// platform-channel call that the native map applies on its own thread.
/// The governor measures how long camera moves really take on this device
/// and spaces updates so calls never queue up (which shows as stutter).
class NativeUpdateGovernor {
  double _roundTripEmaMs = 8;
  int _intervalMs = MapAnimationConfig.minNativeIntervalMs;
  DateTime? _lastPush;
  int _pushes = 0;
  DateTime? _windowStart;
  double _measuredHz = 0;

  int get intervalMs => _intervalMs;
  double get measuredHz => _measuredHz;
  double get roundTripMs => _roundTripEmaMs;

  bool due(DateTime now) {
    final DateTime? last = _lastPush;
    return last == null || now.difference(last).inMilliseconds >= _intervalMs;
  }

  void markPushed(DateTime now) {
    _lastPush = now;
    _pushes += 1;
    final DateTime start = _windowStart ??= now;
    final int elapsed = now.difference(start).inMilliseconds;
    if (elapsed >= 2000) {
      _measuredHz = _pushes * 1000 / elapsed;
      TrackingLog.event('native-rate', <String, Object?>{
        'markerCameraHz': _measuredHz,
        'intervalMs': _intervalMs,
        'cameraRoundTripMs': _roundTripEmaMs,
      });
      _pushes = 0;
      _windowStart = now;
    }
  }

  /// Records how long an awaited native camera move took.
  void recordRoundTrip(Duration d) {
    final double ms = d.inMicroseconds / 1000;
    _roundTripEmaMs = _roundTripEmaMs * 0.8 + ms * 0.2;
    _intervalMs = math
        .max(
          MapAnimationConfig.minNativeIntervalMs,
          (_roundTripEmaMs * 2).round(),
        )
        .clamp(
          MapAnimationConfig.minNativeIntervalMs,
          MapAnimationConfig.maxNativeIntervalMs,
        )
        .toInt();
  }
}
