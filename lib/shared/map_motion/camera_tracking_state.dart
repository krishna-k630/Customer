/// Who owns the live-tracking camera right now.
enum CameraTrackingState {
  /// Waiting for map controller, layout, route and positions.
  initializing,

  /// Whole remaining route visible, north-up.
  routeOverview,

  /// Camera follows the rendered bike, heading-up.
  liveFollow,

  /// The user is exploring. No automatic camera movement.
  manualInteraction,

  /// Smooth return from manual/overview into [liveFollow].
  recenter,

  /// Ride finished. Camera and animations stopped.
  rideCompleted,
}
