import 'dart:async';

enum VpnStatus { disconnected, connecting, connected, disconnecting }

/// Сервер для списка выбора (адрес намеренно не показываем).
class ServerEntry {
  const ServerEntry(this.name, this.type);

  final String name;
  final String type;
}

/// Всё, что нужно интерфейсу от VPN-движка. Настоящая реализация —
/// платформенный код (Android VpnService, iOS NetworkExtension и т.д.)
/// плюс ядро (sing-box, Xray и т.п.), подключённое через platform channel / FFI.
abstract class VpnEngine {
  Stream<VpnStatus> get status;
  Stream<String> get errors;
  String? get serverName;
  Future<String> readLog();
  Future<List<ServerEntry>> listServers(String input);
  Future<void> connect(String subscriptionUrl, {String? serverName});
  Future<void> disconnect();
  void dispose();
}

/// Заглушка, чтобы разрабатывать интерфейс без реального VPN.
class FakeVpnEngine implements VpnEngine {
  final _controller = StreamController<VpnStatus>.broadcast();

  @override
  Stream<VpnStatus> get status => _controller.stream;

  @override
  Stream<String> get errors => const Stream.empty();

  @override
  String? get serverName => null;

  @override
  Future<String> readLog() async => '(демо-режим, журнала нет)';

  @override
  Future<List<ServerEntry>> listServers(String input) async => const [
        ServerEntry('Демо-сервер 1', 'VLESS · Reality'),
        ServerEntry('Демо-сервер 2', 'Hysteria2'),
      ];

  @override
  Future<void> connect(String subscriptionUrl, {String? serverName}) async {
    _controller.add(VpnStatus.connecting);
    await Future<void>.delayed(const Duration(seconds: 2));
    _controller.add(VpnStatus.connected);
  }

  @override
  Future<void> disconnect() async {
    _controller.add(VpnStatus.disconnecting);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    _controller.add(VpnStatus.disconnected);
  }

  @override
  void dispose() => _controller.close();
}
