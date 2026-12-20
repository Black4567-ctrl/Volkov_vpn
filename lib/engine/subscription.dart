import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'link_parser.dart';
import 'proxy_node.dart';

/// [input] — ссылка на подписку (http/https) или одна/несколько ссылок vless:// и hysteria2://.
Future<List<ProxyNode>> loadNodes(String input) async {
  final text = input.trim();
  final isUrl = text.startsWith('http://') || text.startsWith('https://');
  return parseSubscription(isUrl ? await _download(text) : text);
}

List<ProxyNode> parseSubscription(String body) {
  var text = body.trim();
  if (text.startsWith('{') || text.startsWith('[')) {
    throw UnsupportedLinkException(
      'Этот формат подписки не поддерживается. Нужен список ссылок vless:// и hysteria2://.',
    );
  }
  if (!text.contains('://')) {
    text = _tryBase64(text) ?? text;
  }

  final nodes = <ProxyNode>[];
  String? firstError;
  for (final line in const LineSplitter().convert(text)) {
    final l = line.trim();
    if (l.isEmpty || !l.contains('://')) continue;
    try {
      nodes.add(parseLink(l));
    } on UnsupportedLinkException catch (e) {
      firstError ??= e.message;
    }
  }
  if (nodes.isEmpty) {
    throw UnsupportedLinkException(
      firstError ?? 'В подписке нет серверов VLESS или Hysteria2',
    );
  }
  return nodes;
}

String? _tryBase64(String s) {
  try {
    final cleaned = s
        .replaceAll(RegExp(r'\s'), '')
        .replaceAll('-', '+')
        .replaceAll('_', '/');
    return utf8.decode(base64.decode(base64.normalize(cleaned)));
  } catch (_) {
    return null;
  }
}

Future<String> _download(String url) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    final req = await client.getUrl(Uri.parse(url));
    req.headers.set(HttpHeaders.userAgentHeader, 'Volkov_VPN/0.1');
    final res = await req.close().timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) {
      throw UnsupportedLinkException(
        'Сервер подписки ответил кодом ${res.statusCode}',
      );
    }
    return await res.transform(utf8.decoder).join();
  } on IOException catch (e) {
    throw UnsupportedLinkException('Не удалось загрузить подписку: $e');
  } on TimeoutException {
    throw UnsupportedLinkException('Сервер подписки не ответил вовремя');
  } finally {
    client.close(force: true);
  }
}
