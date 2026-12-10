import 'dart:async';

import 'package:socket_io_client/socket_io_client.dart' as io;

import '../app_logger.dart';

enum LinkStatus { connecting, connected, reconnecting, offline }

/// Customer side of the tracking backend:
/// emit `order:track:join {orderId}`, listen `tracking:snapshot`,
/// `location:update` and `error`.
class TrackingSocket {
  TrackingSocket({required this.baseUrl, required this.orderId});

  final String baseUrl;
  final String orderId;

  final StreamController<dynamic> _snapshots =
      StreamController<dynamic>.broadcast();
  final StreamController<dynamic> _locations =
      StreamController<dynamic>.broadcast();
  final StreamController<LinkStatus> _status =
      StreamController<LinkStatus>.broadcast();
  final StreamController<String> _errors = StreamController<String>.broadcast();

  Stream<dynamic> get snapshots => _snapshots.stream;
  Stream<dynamic> get locations => _locations.stream;
  Stream<LinkStatus> get status => _status.stream;
  Stream<String> get errors => _errors.stream;

  io.Socket? _socket;
  bool _closing = false;

  void connect() {
    _closing = false;
    final String url = baseUrl.trim().replaceAll(RegExp(r'/$'), '');
    _status.add(LinkStatus.connecting);
    AppLogger.i('Socket', 'connecting $url order=$orderId');
    final io.Socket socket = io.io(
      url,
      io.OptionBuilder()
          .setTransports(const <String>['websocket'])
          .enableForceNew()
          .enableReconnection()
          .setReconnectionAttempts(1 << 30)
          .setReconnectionDelay(1000)
          .setReconnectionDelayMax(5000)
          .disableAutoConnect()
          .build(),
    );
    _socket = socket;

    // `connect` also fires after every reconnect, so this rejoins the room.
    socket.onConnect((_) {
      AppLogger.i('Socket', 'connected id=${socket.id}');
      _status.add(LinkStatus.connected);
      socket.emit('order:track:join', <String, String>{'orderId': orderId});
    });
    socket.on('tracking:snapshot', (dynamic data) {
      AppLogger.i('Socket', 'tracking:snapshot');
      _snapshots.add(data);
    });
    socket.on('location:update', (dynamic data) => _locations.add(data));
    socket.on('error', (dynamic data) {
      AppLogger.e('Socket', 'server error', data);
      _errors.add(data?.toString() ?? 'Server error');
    });
    socket.onConnectError((dynamic e) {
      AppLogger.e('Socket', 'connect error', e);
      if (!_closing) _status.add(LinkStatus.reconnecting);
    });
    socket.onReconnectAttempt((_) {
      if (!_closing) _status.add(LinkStatus.reconnecting);
    });
    socket.onDisconnect((dynamic reason) {
      AppLogger.i('Socket', 'disconnected $reason');
      if (_closing) {
        _status.add(LinkStatus.offline);
        return;
      }
      _status.add(LinkStatus.reconnecting);
      // A server-side disconnect does not auto-reconnect in socket.io.
      if (reason == 'io server disconnect') socket.connect();
    });
    socket.connect();
  }

  void dispose() {
    _closing = true;
    _socket?.dispose();
    _socket = null;
    _snapshots.close();
    _locations.close();
    _status.close();
    _errors.close();
  }
}
