import 'map_animation_config.dart';
import 'route_progress_controller.dart';

/// Decides when the captain has really left the drawn route.
///
/// One noisy fix never triggers a reroute. Several consecutive off-route fixes
/// do, and reroutes are rate limited so the Routes backend is not called on
/// every GPS update.
class RouteDeviationDetector {
  int _offCount = 0;
  DateTime? _lastRequest;

  int get consecutiveOffRoute => _offCount;

  void reset() => _offCount = 0;

  /// True when a reroute should be requested now.
  bool offer(RouteMatch match, DateTime now) {
    if (match.onRoute) {
      _offCount = 0;
      return false;
    }
    _offCount += 1;
    final bool soft =
        _offCount >= MapAnimationConfig.deviationSamples &&
        match.offRouteMeters >= MapAnimationConfig.deviationMeters;
    final bool hard =
        _offCount >= 2 &&
        match.offRouteMeters >= MapAnimationConfig.hardDeviationMeters;
    if (!soft && !hard) return false;
    final DateTime? last = _lastRequest;
    if (last != null &&
        now.difference(last) < MapAnimationConfig.minRerouteInterval) {
      return false;
    }
    _lastRequest = now;
    return true;
  }
}
