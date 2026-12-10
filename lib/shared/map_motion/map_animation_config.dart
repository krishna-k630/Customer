import '../widgets/map/map_vehicle_kind.dart';

/// Tuning for live tracking. Every live-tracking class reads its limits from
/// here, so device tuning happens in one place.
abstract final class MapAnimationConfig {
  // ---- Location filtering (customer side) ----

  /// Fixes worse than this are dropped once a usable fix is known.
  static const double maxAcceptedAccuracyMeters = 80;

  /// The first fix of a session may be coarser, so the bike can appear at all.
  static const double maxFirstFixAccuracyMeters = 150;

  /// Implied speed above this (≈ 200 km/h) is treated as a GPS jump.
  static const double maxPlausibleSpeedMps = 55;

  /// Small moves are allowed even at high implied speed (two fixes 1 ms apart).
  static const double jumpFloorMeters = 100;

  /// No sample for this long shows the stale-location indicator. Some
  /// publishers (the web GPS page) send every ~10 s, so this sits well above
  /// that to avoid flashing "delayed" between normal fixes.
  static const Duration staleAfter = Duration(seconds: 25);

  // ---- Vehicle motion ----

  /// Starting guess for the publish interval until real gaps are measured.
  static const int defaultSampleIntervalMs = 2000;
  static const int minGlideMs = 350;

  /// Long enough to cover a 10 s publisher: the bike keeps moving until the
  /// next fix instead of stopping after 3 s and waiting.
  static const int maxGlideMs = 12000;

  /// A catch-up step is never drawn faster than this (≈ 54 km/h).
  static const double maxCatchUpSpeedMps = 15;

  /// Catch-up pacing applies when the fix reports a speed below this.
  static const double catchUpBelowSpeedMps = 3;

  /// Receive gaps inside this range update the measured interval.
  static const int maxMeasuredGapMs = 20000;

  /// The glide lasts slightly longer than the measured gap, so the next fix
  /// normally arrives while the bike is still moving (no stop-start pauses).
  static const double glideStretch = 1.1;

  /// Below this speed with a small displacement the captain is parked.
  static const double stationarySpeedMps = 0.6;
  static const double stationaryMeters = 4;

  /// A jump bigger than this is placed directly. Gliding across a city would
  /// be fake movement.
  static const double teleportMeters = 500;

  /// Heading smoothing time constant and the fastest marker rotation.
  static const double headingTauSeconds = 0.18;
  static const double maxHeadingRateDegPerSec = 240;

  /// Road bearing is sampled this far ahead of the bike on the route.
  static const double headingLookAheadMeters = 10;

  // ---- Route progress ----

  /// Off-road distance tolerated before a fix counts as off-route.
  static const double onRouteToleranceMeters = 35;
  static const double maxOnRouteToleranceMeters = 80;

  /// Small backward projection is ignored (forward-only progress).
  static const double backwardToleranceMeters = 25;

  /// Polyline trimming stays this far behind the bike so the line always
  /// reaches under the icon.
  static const double trimBehindMeters = 2;

  // ---- Deviation / reroute ----

  static const int deviationSamples = 3;
  static const double deviationMeters = 45;
  static const double hardDeviationMeters = 150;
  static const Duration minRerouteInterval = Duration(seconds: 20);

  // ---- Camera ----

  /// Initial / overview frame margin inside the unobstructed viewport.
  static const double overviewMarginPx = 28;

  /// Overview shown for at least this long before auto-follow takes over.
  /// Initial fit: longest wait for the bottom sheet to settle.
  static const Duration initialLayoutWait = Duration(milliseconds: 2500);

  /// Initial fit: longest wait for the road route before framing the
  /// captain and the pin alone.
  static const Duration initialRouteWait = Duration(seconds: 3);

  /// Initial fit: longest wait for the captain's first fix.
  static const Duration initialDataWait = Duration(seconds: 6);

  static const Duration minOverviewTime = Duration(milliseconds: 2500);

  /// Demo: after showing the whole route briefly, zoom in and follow the
  /// bike straight away instead of waiting for it to start moving.
  static const bool followWithoutMovement = true;

  /// Movement needed before the first switch to follow.
  static const double followStartMeters = 30;
  static const double followStartSpeedMps = 2;

  /// Overview maintenance runs at most this often.
  static const Duration overviewCheckInterval = Duration(seconds: 3);

  /// Overview zooms in when the remaining route allows this much more zoom.
  static const double overviewZoomInThreshold = 0.6;

  /// Bike sits this share of the visible height below the visible centre.
  static const double followBelowCenter = 0.18;

  /// Optional navigation tilt in follow mode (0–30). Flat by default.
  static const double followTilt = 0;

  static const double cameraBearingTauSeconds = 0.5;
  static const double maxCameraBearingRateDegPerSec = 70;
  static const double cameraBearingDeadbandDeg = 3;

  static const double zoomTauSeconds = 1.1;
  static const double zoomHysteresis = 0.4;
  static const Duration minZoomTargetInterval = Duration(seconds: 2);

  static const int followTransitionMs = 1400;
  static const int recenterTransitionMs = 900;
  static const int overviewAnimationMs = 700;

  static const double minTrackingZoom = 11.5;
  static const double maxTrackingZoom = 18;

  /// Camera position before the first real fit (hidden behind a loader).
  static const double defaultTrackingZoom = 15.5;

  // ---- Native update frequency ----

  /// Fastest and slowest marker/camera push rate to the native map.
  static const int minNativeIntervalMs = 33;
  static const int maxNativeIntervalMs = 100;

  /// Remaining-route polyline is resent at most this often.
  static const int polylineIntervalMs = 250;

  // ---- Drawing ----

  static const int routeWidth = 7;
  static const int routeOutlineWidth = 11;

  static const MapVehicleKind defaultVehicle = MapVehicleKind.bike;
}
