import 'dart:ui' as ui;

import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app_logger.dart';
import 'map_vehicle_kind.dart';

/// Crisp map pins. The captain bike is dark with a light ring so it stays
/// visible on top of the blue route line.
abstract final class MapMarkerIcons {
  static BitmapDescriptor? _bike;
  static BitmapDescriptor? _pickup;
  static BitmapDescriptor? _drop;
  static final Map<MapVehicleKind, BitmapDescriptor> _vehicles = {};
  static final Map<MapVehicleKind, Future<BitmapDescriptor>> _vehicleLoading =
      {};
  static Future<BitmapDescriptor>? _bikeLoading;
  static Future<BitmapDescriptor>? _pickupLoading;
  static Future<BitmapDescriptor>? _dropLoading;

  static const Color _ink = Color(0xFF1C1A17);
  static const Color _gold = Color(0xFFC4A574);

  static BitmapDescriptor get bikeOrFallback =>
      _bike ?? BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure);

  /// Cached top-view vehicle. The bitmap is built once per kind.
  static Future<BitmapDescriptor> vehicle(MapVehicleKind kind) {
    if (kind == MapVehicleKind.bike) return bike();
    final BitmapDescriptor? cached = _vehicles[kind];
    if (cached != null) return Future<BitmapDescriptor>.value(cached);
    return _vehicleLoading[kind] ??= _paintVehicle(kind)
        .then((icon) {
          _vehicles[kind] = icon;
          return icon;
        })
        .catchError((Object error, StackTrace stack) {
          AppLogger.e('Maps', 'Vehicle marker paint failed', error);
          _vehicleLoading.remove(kind);
          return bikeOrFallback;
        });
  }

  static Future<BitmapDescriptor> bike() {
    if (_bike != null) return Future<BitmapDescriptor>.value(_bike!);
    return _bikeLoading ??= _paintBike()
        .then((icon) {
          _bike = icon;
          AppLogger.i('Maps', 'Bike marker icon ready');
          return icon;
        })
        .catchError((Object error, StackTrace stack) {
          AppLogger.e('Maps', 'Bike marker paint failed', error);
          _bikeLoading = null;
          return BitmapDescriptor.defaultMarkerWithHue(
            BitmapDescriptor.hueAzure,
          );
        });
  }

  static Future<BitmapDescriptor> pickup() {
    if (_pickup != null) return Future<BitmapDescriptor>.value(_pickup!);
    return _pickupLoading ??= _paintPickup()
        .then((icon) {
          _pickup = icon;
          return icon;
        })
        .catchError((Object error, StackTrace stack) {
          AppLogger.e('Maps', 'Pickup marker paint failed', error);
          _pickupLoading = null;
          return BitmapDescriptor.defaultMarkerWithHue(
            BitmapDescriptor.hueAzure,
          );
        });
  }

  static Future<BitmapDescriptor> drop() {
    if (_drop != null) return Future<BitmapDescriptor>.value(_drop!);
    return _dropLoading ??= _paintDrop()
        .then((icon) {
          _drop = icon;
          return icon;
        })
        .catchError((Object error, StackTrace stack) {
          AppLogger.e('Maps', 'Drop marker paint failed', error);
          _dropLoading = null;
          return BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRed);
        });
  }

  /// Top-down bike. Nose points up so [Marker.rotation] matches heading.
  static Future<BitmapDescriptor> _paintBike() {
    return _raster(logical: 68, (canvas, size) {
      final Offset c = Offset(size / 2, size / 2);
      final Offset front = c.translate(0, -20);
      final Offset rear = c.translate(0, 18);

      canvas.drawOval(
        Rect.fromCenter(center: rear.translate(0, 8), width: 30, height: 12),
        Paint()..color = const Color(0x55000000),
      );

      void wheel(Offset at, double radius) {
        canvas.drawCircle(at, radius + 2.2, Paint()..color = Colors.white);
        canvas.drawCircle(at, radius, Paint()..color = _ink);
        canvas.drawCircle(
          at,
          radius * 0.55,
          Paint()..color = const Color(0xFF5C564C),
        );
        canvas.drawCircle(at, radius * 0.22, Paint()..color = _gold);
      }

      canvas.drawLine(
        front,
        rear,
        Paint()
          ..color = Colors.white
          ..strokeWidth = 16
          ..strokeCap = StrokeCap.round,
      );
      canvas.drawLine(
        front,
        rear,
        Paint()
          ..color = _ink
          ..strokeWidth = 11
          ..strokeCap = StrokeCap.round,
      );

      wheel(rear, 12);
      wheel(front, 9);

      canvas.drawLine(
        front.translate(-18, 3),
        front.translate(18, 3),
        Paint()
          ..color = Colors.white
          ..strokeWidth = 6
          ..strokeCap = StrokeCap.round,
      );
      canvas.drawLine(
        front.translate(-18, 3),
        front.translate(18, 3),
        Paint()
          ..color = _ink
          ..strokeWidth = 3.4
          ..strokeCap = StrokeCap.round,
      );

      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: c.translate(0, 8), width: 14, height: 16),
          const Radius.circular(5),
        ),
        Paint()..color = _gold,
      );
    });
  }

  static Future<BitmapDescriptor> _paintVehicle(MapVehicleKind kind) {
    final ({double width, double length, double cabin}) shape = switch (kind) {
      MapVehicleKind.auto => (width: 22.0, length: 30.0, cabin: 12.0),
      MapVehicleKind.miniCab => (width: 18.0, length: 34.0, cabin: 14.0),
      MapVehicleKind.sedan => (width: 18.0, length: 42.0, cabin: 16.0),
      MapVehicleKind.suv => (width: 22.0, length: 40.0, cabin: 18.0),
      MapVehicleKind.bike => (width: 12.0, length: 36.0, cabin: 10.0),
    };
    return _raster(logical: 72, (canvas, size) {
      final Offset c = Offset(size / 2, size / 2);
      canvas.drawOval(
        Rect.fromCenter(center: c.translate(0, 8), width: 34, height: 12),
        Paint()..color = const Color(0x55000000),
      );
      final RRect body = RRect.fromRectAndRadius(
        Rect.fromCenter(center: c, width: shape.width, height: shape.length),
        const Radius.circular(8),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: c,
            width: shape.width + 4,
            height: shape.length + 4,
          ),
          const Radius.circular(10),
        ),
        Paint()..color = Colors.white,
      );
      canvas.drawRRect(body, Paint()..color = _ink);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: c.translate(0, -shape.length * 0.18),
            width: shape.width * 0.72,
            height: shape.cabin,
          ),
          const Radius.circular(4),
        ),
        Paint()..color = _gold,
      );
      if (kind == MapVehicleKind.auto) {
        canvas.drawCircle(
          c.translate(0, -shape.length * 0.42),
          4,
          Paint()..color = _ink,
        );
      }
    });
  }

  static Future<BitmapDescriptor> _paintPickup() {
    return _raster(logical: 36, (canvas, size) {
      final Offset c = Offset(size / 2, size / 2);
      canvas.drawCircle(
        c.translate(0, 1),
        14,
        Paint()..color = const Color(0x33000000),
      );
      canvas.drawCircle(c, 13, Paint()..color = Colors.white);
      canvas.drawCircle(
        c,
        13,
        Paint()
          ..color = _ink
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.4,
      );
      canvas.drawCircle(c, 5, Paint()..color = _gold);
    });
  }

  static Future<BitmapDescriptor> _paintDrop() {
    return _raster(logical: 48, (canvas, size) {
      final Offset tip = Offset(size / 2, size - 4);
      final Path pin = Path()
        ..moveTo(tip.dx, tip.dy)
        ..quadraticBezierTo(4, size * 0.62, 4, size * 0.38)
        ..arcToPoint(
          Offset(size - 4, size * 0.38),
          radius: Radius.circular(size * 0.42),
          clockwise: true,
        )
        ..quadraticBezierTo(size - 4, size * 0.62, tip.dx, tip.dy)
        ..close();
      canvas.drawPath(
        pin.shift(const Offset(0, 1.5)),
        Paint()..color = const Color(0x44000000),
      );
      canvas.drawPath(pin, Paint()..color = _ink);
      canvas.drawCircle(
        Offset(size / 2, size * 0.36),
        6.5,
        Paint()..color = _gold,
      );
    });
  }

  static Future<BitmapDescriptor> _raster(
    void Function(Canvas canvas, double size) paint, {
    required double logical,
  }) async {
    const double pixelRatio = 3;
    final int pixels = (logical * pixelRatio).round();
    final ui.PictureRecorder recorder = ui.PictureRecorder();
    final Canvas canvas = Canvas(recorder);
    canvas.scale(pixelRatio);
    paint(canvas, logical);
    final ui.Image image = await recorder.endRecording().toImage(
      pixels,
      pixels,
    );
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (byteData == null) {
      throw StateError('Marker PNG encode failed');
    }
    return BitmapDescriptor.bytes(
      byteData.buffer.asUint8List(),
      width: logical,
      height: logical,
      imagePixelRatio: pixelRatio,
    );
  }
}
