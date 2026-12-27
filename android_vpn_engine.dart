import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../storage.dart';
import '../vpn_engine.dart';
import 'config_builder.dart';
import 'proxy_node.dart';
import 'subscription.dart';

/// Связывает интерфейс с нативным Android-сервисом (VpnService + sing-box).
/// Пробует серверы из подписки по очереди (или выбранный вручную): после
/// подключения проверяет, что интернет через туннель действительно работает.
class AndroidVpnEngine implements VpnEngine {
  AndroidVpnEngine() {
    _events = _eventChannel.receiveBroadcastStream().listen(_onEvent);
  }

  static const _method = MethodChannel('volkov/vpn');
  static const _eventChannel = EventChannel('volkov/vpn/events');
  static const _maxNodes = 12;

  final _store = AppStorage();
  final _status = StreamController<VpnStatus>.broadcast();
  final _errors = StreamController<String>.broadcast();
  final _raw = StreamController<VpnStatus>.broadcast();
  final _notes = <String>[];
  late final StreamSubscription<dynamic> _events;

  VpnStatus _current = VpnStatus.disconnected;
  VpnStatus _rawCurrent = VpnStatus.disconnected;
  bool _switching = false;
  bool _coreStarted = false;
  String? _serverName;
  List<String> _skipped = const [];
  final _secrets = <String>{};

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
    final n = map['note'] as String?;
    if (n != null) _note('Сервис: $n');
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

  // ------------------------------------------------------------ серверы

  Future<List<ProxyNode>> _load(String input) async {
    final result = await loadNodes(input);
    _skipped = result.skipped;
    return result.nodes;
  }

  String _describe(ProxyNode n) {
    final type = n.outbound['type'];
    final parts = <String>[
      switch (type) {
        'vless' => 'VLESS',
        'trojan' => 'Trojan',
        'vmess' => 'VMess',
        'shadowsocks' => 'Shadowsocks',
        _ => 'Hysteria2',
      },
    ];
    if (type == 'vless' || type == 'trojan' || type == 'vmess') {
      final transport = n.outbound['transport'];
      final kind = transport is Map ? transport['type'] : null;
      parts.add(switch (kind) {
        'ws' => 'WebSocket',
        'grpc' => 'gRPC',
        'httpupgrade' => 'HTTPUpgrade',
        'xhttp' => 'XHTTP',
        'http' => 'HTTP/2',
        _ => 'TCP',
      });
    }
    final tls = n.outbound['tls'];
    if (tls is Map && tls['reality'] != null) parts.add('Reality');
    return parts.join(' · ');
  }

  @override
  Future<SubscriptionInfo> checkSubscription(String input) async {
    final r = await loadNodes(input.trim());
    return SubscriptionInfo(
      title: r.title,
      servers: r.nodes.length,
      used: r.used,
      total: r.total,
      expire: r.expire,
    );
  }

  @override
  Future<List<ServerEntry>> listServers(String input) async {
    final nodes = await _load(input.trim());
    return [for (final n in nodes) ServerEntry(n.name, _describe(n))];
  }

  /// В авто-режиме сначала пробуем сервер, который работал в прошлый раз.
  Future<List<ProxyNode>> _autoOrder(List<ProxyNode> nodes) async {
    final list = [...nodes];
    final last = await _store.load('last_ok') ?? '';
    if (last.isNotEmpty) {
      final i = list.indexWhere((n) => n.name == last);
      if (i > 0) list.insert(0, list.removeAt(i));
    }
    return list.take(_maxNodes).toList();
  }

  // ------------------------------------------------------------ подключение

  @override
  Future<void> connect(String subscriptionUrl, {String? serverName}) async {
    _notes.clear();
    _serverName = null;
    _switching = true;
    _current = VpnStatus.connecting;
    _status.add(_current);
    try {
      final nodes = await _load(subscriptionUrl.trim());
      for (final s in _skipped) {
        _note('Пропущен: $s');
      }

      final wanted = serverName ?? '';
      final index = wanted.isEmpty ? -1 : nodes.indexWhere((n) => n.name == wanted);
      List<ProxyNode> candidates;
      if (index >= 0) {
        candidates = [nodes[index]];
      } else {
        if (wanted.isNotEmpty) {
          _note('Выбранный сервер «$wanted» не найден в подписке, перехожу на авто');
        }
        candidates = await _autoOrder(nodes);
      }
      _note('Подходящих серверов: ${nodes.length}, пробую: ${candidates.length}');

      for (var i = 0; i < candidates.length; i++) {
        final node = candidates[i];
        final label = '${i + 1}/${candidates.length} «${node.name}» (${_describe(node)})';
        if (await _tryNode(node, label)) {
          _serverName = node.name;
          await _store.save('last_ok', node.name);
          _switching = false;
          _current = VpnStatus.connected;
          _status.add(_current);
          return;
        }
        await _stopAndWait();
      }
      _fail('Сервер не отвечает. Откройте «Журнал» — там причина.');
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

  /// Заранее узнаём IP сервера обычным DNS телефона (пока VPN выключен),
  /// чтобы ядру не приходилось резолвить домен через DoH.
  Future<ProxyNode> _resolved(ProxyNode node) async {
    if (InternetAddress.tryParse(node.server) != null) return node;
    try {
      final found = await InternetAddress.lookup(node.server, type: InternetAddressType.IPv4)
          .timeout(const Duration(seconds: 6));
      if (found.isEmpty) return node;
      final ip = found.first.address;
      _note('  адрес сервера определён');
      return ProxyNode(
        name: node.name,
        server: ip,
        port: node.port,
        outbound: {...node.outbound, 'server': ip},
      );
    } catch (_) {
      _note('  адрес сервера не определился обычным DNS, оставляю домен');
      return node;
    }
  }

  /// Быстрая проверка, что порт сервера вообще отвечает (до запуска туннеля).
  /// Для UDP-протокола (Hysteria2) проверить нельзя.
  Future<bool> _tcpReachable(ProxyNode node) async {
    if (node.outbound['type'] == 'hysteria2') return true;
    try {
      final socket = await Socket.connect(
        node.server,
        node.port,
        timeout: const Duration(seconds: 4),
      );
      socket.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _tryNode(ProxyNode original, String label) async {
    _note('Пробую $label');
    final node = await _resolved(original);
    _secrets
      ..add(original.server)
      ..add(node.server);
    if (!await _tcpReachable(node)) {
      _note('  порт сервера не ответил напрямую за 4 с — всё равно пробую подключиться');
    }
    final tcpBased = node.outbound['type'] != 'hysteria2';
    final tls = node.outbound['tls'];
    final tlsName = (tls is Map && tls['enabled'] == true) ? '${tls['server_name'] ?? ''}' : '';
    final ipLiteral = InternetAddress.tryParse(node.server) != null;
    _rawCurrent = VpnStatus.connecting;
    _coreStarted = true;
    await _method.invokeMethod<void>('start', {
      'config': buildSingBoxConfig(node),
      'name': original.name,
      'probeHost': (tcpBased && ipLiteral) ? node.server : '',
      'probePort': node.port,
      'probeSni': tlsName,
    });
    final result = await _waitFor(
      {VpnStatus.connected, VpnStatus.disconnected},
      const Duration(seconds: 20),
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
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    _note('  туннель поднят, но интернет через него не идёт');
    return false;
  }

  Future<bool> _fetch(String url, bool Function(int) accept) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      final req = await client.getUrl(Uri.parse(url));
      final res = await req.close().timeout(const Duration(seconds: 5));
      await res.drain<void>();
      return accept(res.statusCode);
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  /// Проверяем и по IP (без DNS), и по имени (с DNS): так видно, в чём проблема.
  Future<bool> _probe() async {
    // Несколько независимых адресов: у части серверов отдельные сайты могут
    // быть недоступны, а сам туннель при этом работает.
    final checks = <String, Future<bool>>{
      '1.1.1.1 (IP)': _fetch('https://1.1.1.1/', (c) => c < 500),
      '8.8.8.8 (IP)': _fetch('https://8.8.8.8/', (c) => c < 500),
      'cloudflare': _fetch('https://cp.cloudflare.com/generate_204', (c) => c == 204),
      'google': _fetch('https://www.gstatic.com/generate_204', (c) => c == 204),
      'yandex': _fetch('https://ya.ru/', (c) => c < 500),
    };
    final results = await Future.wait(checks.values);
    final names = checks.keys.toList();
    final ok = <String>[];
    for (var i = 0; i < results.length; i++) {
      if (results[i]) ok.add(names[i]);
    }
    _note('  проверка: ${ok.isEmpty ? 'ничего не открылось' : 'открылось: ${ok.join(', ')}'}');
    return ok.isNotEmpty;
  }

  Future<void> _stopAndWait() async {
    if (!_coreStarted) return;
    if (_rawCurrent != VpnStatus.disconnected) {
      try {
        await _method.invokeMethod<void>('stop');
      } catch (_) {}
      await _waitFor({VpnStatus.disconnected}, const Duration(seconds: 10));
    }
    // Даём сервису Android полностью завершиться перед следующим запуском.
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    _coreStarted = false;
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
    var text = buf.toString();
    for (final secret in _secrets) {
      if (secret.isNotEmpty) text = text.replaceAll(secret, '<сервер>');
    }
    return text;
  }

  @override
  void dispose() {
    _events.cancel();
    _status.close();
    _errors.close();
    _raw.close();
  }
}
