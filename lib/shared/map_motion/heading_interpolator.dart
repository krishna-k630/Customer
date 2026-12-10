/// Shortest-angle heading blend. 359° → 0° turns +1°, not the long way.
abstract final class HeadingInterpolator {
  static double normalize(double degrees) {
    if (degrees.isNaN) return 0;
    final double wrapped = degrees % 360;
    return wrapped < 0 ? wrapped + 360 : wrapped;
  }

  static double shortestDelta(double from, double to) {
    final double delta = normalize(to) - normalize(from);
    if (delta > 180) return delta - 360;
    if (delta < -180) return delta + 360;
    return delta;
  }

  static double lerp(double from, double to, double t) {
    final double clamped = t.clamp(0, 1);
    return normalize(normalize(from) + shortestDelta(from, to) * clamped);
  }

  /// Smoothstep used for rotation and camera feel. Movement stays linear.
  static double ease(double t) {
    final double x = t.clamp(0, 1);
    return x * x * (3 - 2 * x);
  }
}
