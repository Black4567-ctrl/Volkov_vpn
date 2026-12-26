/// Один сервер из подписки.
class ProxyNode {
  ProxyNode({
    required this.name,
    required this.server,
    required this.port,
    required this.outbound,
  });

  final String name;
  final String server;
  final int port;

  /// Исходящее подключение в формате sing-box (без поля tag).
  final Map<String, dynamic> outbound;
}

/// Понятная пользователю ошибка разбора ссылки или подписки.
class UnsupportedLinkException implements Exception {
  UnsupportedLinkException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Результат разбора подписки: подходящие серверы и пропущенные (с причиной).
class ParseResult {
  ParseResult(this.nodes, this.skipped);

  final List<ProxyNode> nodes;
  final List<String> skipped;
}
