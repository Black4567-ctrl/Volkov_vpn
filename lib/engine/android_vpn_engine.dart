import 'dart:async';

import 'package:flutter/services.dart';

import '../vpn_engine.dart';
import 'config_builder.dart';
import 'subscription.dart';

/// Связывает интерфейс с нативным Android-сервисом (VpnService + sing-box).
class AndroidVpnEngine implements VpnEngine {
  AndroidVpnEngine() {
    _events = _eventChannel.receiveBroadcastStream().listen(_onEvent);
  }

  static const _method = MethodChannel('volkov/vpn');
  static const _eventChannel = EventChannel('volkov/vpn/events');

  final _status = StreamController<VpnStatus>.broadcast();
  final _errors = StreamController<String>.broadcast();
  late final StreamSubscription<dynamic> _events;
  VpnStatus _current = VpnStatus.disconnected;

  @override
  Stream<VpnStatus> get status async* {
    yield _current;
    yield* _status.stream;
  }

  @override
  Stream<String> get errors => _errors.stream;

  void _onEvent(dynamic event) {
    final map = Map<String, dynamic>.from(event as Map);
    final s = map['status'] as String?;
    if (s != null) {
      _current = switch (s) {
        'connecting' => VpnStatus.connecting,
        'connected' => VpnStatus.connected,
        'disconnecting' => VpnStatus.disconnecting,
        _ => VpnStatus.disconnected,
      };
      _status.add(_current);
    }
    final e = map['error'] as String?;
    if (e != null) _errors.add(e);
  }

  @override
  Future<void> connect(String subscriptionUrl) async {
    _current = VpnStatus.connecting;
    _status.add(_current);
    try {
      final nodes = await loadNodes(subscriptionUrl);
      final node = nodes.first;
      await _method.invokeMethod<void>('start', {
        'config': buildSingBoxConfig(node),
        'name': node.name,
      });
    } on PlatformException catch (e) {
      _fail(e.message ?? e.code);
    } catch (e) {
      _fail(e.toString());
    }
  }

  void _fail(String message) {
    _errors.add(message);
    _current = VpnStatus.disconnected;
    _status.add(_current);
  }

  @override
  Future<void> disconnect() async {
    await _method.invokeMethod<void>('stop');
  }

  @override
  void dispose() {
    _events.cancel();
    _status.close();
    _errors.close();
  }
}
