import 'package:material_ui/material_ui.dart';

import '../app_colors.dart';
import '../config.dart';
import '../data/route_api.dart';
import '../data/tracking_controller.dart';
import '../data/tracking_socket.dart';
import '../shared/map_motion/tracking_session_manager.dart';
import '../shared/models/lat_lng.dart';
import '../shared/widgets/map/live_tracking_map.dart';

class TrackingScreen extends StatefulWidget {
  const TrackingScreen({super.key});

  @override
  State<TrackingScreen> createState() => _TrackingScreenState();
}

class _TrackingScreenState extends State<TrackingScreen> {
  late final TrackingController _c;
  final GlobalKey _topKey = GlobalKey();
  final GlobalKey _bottomKey = GlobalKey();
  final ValueNotifier<TrackingProgress?> _progress =
      ValueNotifier<TrackingProgress?>(null);
  EdgeInsets _obstructions = EdgeInsets.zero;
  bool _layoutSettled = false;

  @override
  void initState() {
    super.initState();
    _c = TrackingController(
      orderId: DemoConfig.orderId,
      socket: TrackingSocket(
        baseUrl: DemoConfig.baseUrl,
        orderId: DemoConfig.orderId,
      ),
      routeApi: RouteApi(DemoConfig.baseUrl),
    )..start();
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
  }

  /// Map area hidden by the top cards and the bottom panel, so the camera
  /// frames the route inside what the user can actually see.
  void _measure() {
    if (!mounted) return;
    final RenderObject? stack = context.findRenderObject();
    final RenderObject? top = _topKey.currentContext?.findRenderObject();
    final RenderObject? bottom = _bottomKey.currentContext?.findRenderObject();
    if (stack is! RenderBox || top is! RenderBox || bottom is! RenderBox) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
      return;
    }
    final double topEdge =
        top.localToGlobal(Offset.zero, ancestor: stack).dy + top.size.height;
    final double bottomEdge =
        stack.size.height -
        bottom.localToGlobal(Offset.zero, ancestor: stack).dy;
    final EdgeInsets next = EdgeInsets.fromLTRB(
      12,
      topEdge + 8,
      68,
      bottomEdge,
    );
    if (next != _obstructions || !_layoutSettled) {
      setState(() {
        _obstructions = next;
        _layoutSettled = true;
      });
    }
  }

  @override
  void dispose() {
    _c.dispose();
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: AnimatedBuilder(
        animation: _c,
        builder: (BuildContext context, _) {
          // No fixed fallback location: the map is created once the order
          // gives a real position (partner, pickup or delivery).
          final LatLng? start =
              _c.sample?.position ?? _c.pickup ?? _c.destination;
          return Stack(
            children: <Widget>[
              Positioned.fill(
                child: start == null
                    ? const _Connecting()
                    : LiveTrackingMap(
                        route: _c.route,
                        stage: _c.stage,
                        initialTarget: start,
                        sample: _c.sample,
                        pickup: _c.pickup,
                        pickupLabel: _c.pickupName ?? 'Pickup',
                        destination: _c.destination,
                        destinationLabel: _c.destinationName ?? 'Delivery',
                        obstructions: _obstructions,
                        layoutSettled: _layoutSettled,
                        onProgress: (TrackingProgress p) => _progress.value = p,
                        onRerouteNeeded: _c.reroute,
                      ),
              ),
              SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                  child: Column(
                    key: _topKey,
                    // Must wrap its content: its height is the map area
                    // hidden at the top. A full-height column made the
                    // visible map area empty, so the camera never framed
                    // the route.
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      _StatusBar(controller: _c),
                      const SizedBox(height: 8),
                      _EtaCard(controller: _c, progress: _progress),
                    ],
                  ),
                ),
              ),
              Align(
                alignment: Alignment.bottomCenter,
                child: _BottomPanel(key: _bottomKey, controller: _c),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _Connecting extends StatelessWidget {
  const _Connecting();

  @override
  Widget build(BuildContext context) {
    return const ColoredBox(
      color: Color(0xFFF0F1F6),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            CircularProgressIndicator(color: AppColors.primary),
            SizedBox(height: 12),
            Text('Loading order…'),
          ],
        ),
      ),
    );
  }
}

class _StatusBar extends StatelessWidget {
  const _StatusBar({required this.controller});
  final TrackingController controller;

  @override
  Widget build(BuildContext context) {
    final TrackingController c = controller;
    final String title = switch (c.stage) {
      TrackingStage.completed => 'Delivered',
      TrackingStage.cancelled => 'Order cancelled',
      _ =>
        c.sample == null
            ? 'Waiting for partner location'
            : 'Partner on the way',
    };
    final (String label, Color color) = switch (c.link) {
      LinkStatus.connected when c.stale => ('Delayed', AppColors.warning),
      LinkStatus.connected => ('Live', AppColors.success),
      LinkStatus.connecting => ('Connecting', AppColors.warning),
      LinkStatus.reconnecting => ('Reconnecting', AppColors.warning),
      LinkStatus.offline => ('Offline', AppColors.error),
    };
    return Row(
      children: <Widget>[
        Expanded(
          child: _Pill(
            child: Text(
              title,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: AppColors.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        _Pill(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.circle, size: 8, color: color),
              const SizedBox(width: 6),
              Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
            ],
          ),
        ),
      ],
    );
  }
}

class _EtaCard extends StatelessWidget {
  const _EtaCard({required this.controller, required this.progress});
  final TrackingController controller;
  final ValueNotifier<TrackingProgress?> progress;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<TrackingProgress?>(
      valueListenable: progress,
      builder: (BuildContext context, TrackingProgress? p, _) {
        final TrackingController c = controller;
        final Duration? age = c.age;
        String? eta;
        String? dist;
        if (p != null && p.hasRoute && c.sample != null) {
          final int total = c.routeDurationSeconds ?? 0;
          final int secs = (total * p.remainingFraction).round();
          eta = secs <= 0 ? '< 1 min' : '${(secs / 60).ceil()} min';
          final double m = p.remainingMeters;
          dist = m < 1000
              ? '${m.round()} m away'
              : '${(m / 1000).toStringAsFixed(1)} km away';
        } else if (c.routeDistanceMeters != null) {
          dist =
              'Route ${(c.routeDistanceMeters! / 1000).toStringAsFixed(1)} km';
        }
        return _Pill(
          radius: 14,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (eta != null)
                Text(
                  eta,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              if (dist != null)
                Text(dist, style: const TextStyle(color: Colors.black54)),
              Text(
                age == null
                    ? 'No partner location yet'
                    : c.stale
                    ? 'Location delayed · ${age.inSeconds}s ago'
                    : 'Updated ${age.inSeconds}s ago',
                style: TextStyle(
                  fontSize: 12,
                  color: c.stale ? AppColors.error : Colors.black54,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _BottomPanel extends StatelessWidget {
  const _BottomPanel({super.key, required this.controller});
  final TrackingController controller;

  @override
  Widget build(BuildContext context) {
    final TrackingController c = controller;
    return Material(
      elevation: 12,
      color: Colors.white,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  const CircleAvatar(
                    backgroundColor: Color(0xFFEDE9FE),
                    child: Icon(Icons.two_wheeler, color: AppColors.primary),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          'Delivery partner ${c.partnerId ?? ''}'.trim(),
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        Text(
                          'Order ${DemoConfig.orderId}',
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            color: Colors.black54,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _Place(
                icon: Icons.storefront,
                color: Colors.black87,
                title: 'Pickup',
                name: c.pickupName,
              ),
              const SizedBox(height: 6),
              _Place(
                icon: Icons.location_on,
                color: AppColors.error,
                title: 'Delivery',
                name: c.destinationName,
              ),
              if (c.error != null) ...<Widget>[
                const SizedBox(height: 8),
                Text(
                  c.error!,
                  style: const TextStyle(fontSize: 12, color: AppColors.error),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _Place extends StatelessWidget {
  const _Place({
    required this.icon,
    required this.color,
    required this.title,
    this.name,
  });
  final IconData icon;
  final Color color;
  final String title;
  final String? name;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Icon(icon, size: 18, color: color),
        const SizedBox(width: 8),
        Text('$title: ', style: const TextStyle(fontWeight: FontWeight.w600)),
        Expanded(child: Text(name ?? '—', overflow: TextOverflow.ellipsis)),
      ],
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.child, this.radius = 22});
  final Widget child;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      elevation: 3,
      borderRadius: BorderRadius.circular(radius),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: child,
      ),
    );
  }
}
