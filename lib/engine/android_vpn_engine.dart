import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../vpn_engine.dart';
import 'config_builder.dart';
import 'proxy_node.dart';
import 'subscription.dart';

/// Связывает интерфейс с нативным Android-сервисом (VpnService + sing-box).
/// Пробует серверы из подписки по очереди: после подключения проверяет, что
/// интернет через туннель действительно работает, иначе берёт следующий.
class AndroidVpnEngine implements VpnEngine {
  AndroidVpnEngine() {
    _events = _eventChannel.receiveBroadcastStream().listen(_onEvent);
  }

  static const _method = MethodChannel('volkov/vpn');
  static const _eventChannel = EventChannel('volkov/vpn/events');
  static const _maxNodes = 5;

  final _status = StreamController<VpnStatus>.broadcast();
  final _errors = StreamController<String>.broadcast();
  final _raw = StreamController<VpnStatus>.broadcast();
  final _notes = <String>[];
  late final StreamSubscription<dynamic> _events;

  VpnStatus _current = VpnStatus.disconnected;
  VpnStatus _rawCurrent = VpnStatus.disconnected;
  bool _switching = false;
  String? _serverName;

  @override
  String? get serverName => _serverName;

  @override
  Stream<VpnStatus> get status async* {
    yield _current;
    yield* _status.stream;
  }

  @override
  Stream<String> get errors => _errors.stream;

  void _note(String line) {
    _notes.add(line);
    if (_notes.length > 200) _notes.removeAt(0);
  }

  void _onEvent(dynamic event) {
    final map = Map<String, dynamic>.from(event as Map);
    final s = map['status'] as String?;
    if (s != null) {
      final parsed = switch (s) {
        'connecting' => VpnStatus.connecting,
        'connected' => VpnStatus.connected,
        'disconnecting' => VpnStatus.disconnecting,
        _ => VpnStatus.disconnected,
      };
      _rawCurrent = parsed;
      _raw.add(parsed);
      if (!_switching) {
        if (parsed == VpnStatus.disconnected) _serverName = null;
        _current = parsed;
        _status.add(parsed);
      }
    }
    final e = map['error'] as String?;
    if (e != null) {
      _note('Ядро: $e');
      if (!_switching) _errors.add(e);
    }
  }

  Future<VpnStatus?> _waitFor(Set<VpnStatus> targets, Duration timeout) async {
    if (targets.contains(_rawCurrent)) return _rawCurrent;
    try {
      return await _raw.stream.firstWhere(targets.contains).timeout(timeout);
    } on TimeoutException {
      return null;
    }
  }

  @override
  Future<void> connect(String subscriptionUrl) async {
    _notes.clear();
    _serverName = null;
    _switching = true;
    _current = VpnStatus.connecting;
    _status.add(_current);
    try {
      final nodes = await loadNodes(subscriptionUrl);
      final candidates = nodes.take(_maxNodes).toList();
      _note('Серверов в подписке: ${nodes.length}, проверяю ${candidates.length}');
      for (var i = 0; i < candidates.length; i++) {
        final node = candidates[i];
        final label = '${i + 1}/${candidates.length} «${node.name}» (${node.outbound['type']})';
        if (await _tryNode(node, label)) {
          _serverName = node.name;
          _switching = false;
          _current = VpnStatus.connected;
          _status.add(_current);
          return;
        }
        await _stopAndWait();
      }
      _fail('Ни один сервер из подписки не работает. Откройте «Журнал».');
    } on PlatformException catch (e) {
      _note('Платформа: ${e.message ?? e.code}');
      await _stopAndWait();
      _fail(e.message ?? e.code);
    } catch (e) {
      _note('Ошибка: $e');
      await _stopAndWait();
      _fail(e.toString());
    }
  }

  Future<bool> _tryNode(ProxyNode node, String label) async {
    _note('Пробую $label');
    _rawCurrent = VpnStatus.connecting;
    await _method.invokeMethod<void>('start', {
      'config': buildSingBoxConfig(node),
      'name': node.name,
    });
    final result = await _waitFor(
      {VpnStatus.connected, VpnStatus.disconnected},
      const Duration(seconds: 25),
    );
    if (result != VpnStatus.connected) {
      _note('  не поднялся (${result == null ? 'таймаут' : 'ошибка ядра'})');
      return false;
    }
    for (var attempt = 1; attempt <= 2; attempt++) {
      if (await _probe()) {
        _note('  интернет через сервер работает');
        return true;
      }
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    _note('  туннель поднят, но интернет через него не идёт');
    return false;
  }

  Future<bool> _probe() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await client.getUrl(Uri.parse('https://cp.cloudflare.com/generate_204'));
      final res = await req.close().timeout(const Duration(seconds: 8));
      await res.drain<void>();
      return res.statusCode == 204;
    } catch (e) {
      _note('  проверка: $e');
      return false;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _stopAndWait() async {
    if (_rawCurrent != VpnStatus.disconnected) {
      try {
        await _method.invokeMethod<void>('stop');
      } catch (_) {}
      await _waitFor({VpnStatus.disconnected}, const Duration(seconds: 10));
    }
    // Даём сервису Android полностью завершиться перед следующим запуском.
    await Future<void>.delayed(const Duration(milliseconds: 1500));
  }

  void _fail(String message) {
    _switching = false;
    _errors.add(message);
    _current = VpnStatus.disconnected;
    _status.add(_current);
  }

  @override
  Future<void> disconnect() async {
    await _method.invokeMethod<void>('stop');
  }

  @override
  Future<String> readLog() async {
    var core = '';
    try {
      core = await _method.invokeMethod<String>('readLog') ?? '';
    } catch (_) {}
    final buf = StringBuffer()
      ..writeln(_notes.isEmpty ? '(попыток подключения ещё не было)' : _notes.join('\n'))
      ..writeln()
      ..writeln('--- журнал ядра (последнее подключение) ---')
      ..writeln(core.isEmpty ? '(пусто)' : core);
    return buf.toString();
  }

  @override
  void dispose() {
    _events.cancel();
    _status.close();
    _errors.close();
    _raw.close();
  }
}
