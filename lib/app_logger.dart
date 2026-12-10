import 'package:flutter/foundation.dart';

/// Debug/profile logging only. Release builds print nothing.
abstract final class AppLogger {
  static void i(String tag, String message) {
    if (kReleaseMode) return;
    debugPrint('[Demo][$tag] $message');
  }

  static void e(String tag, String message, [Object? error]) {
    if (kReleaseMode) return;
    debugPrint('[Demo][$tag] ERROR $message ${error ?? ''}');
  }
}
