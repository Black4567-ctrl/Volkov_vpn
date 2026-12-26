import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'link_parser.dart';
import 'proxy_node.dart';

/// [input] — ссылка на подписку (http/https) или одна/несколько ссылок vless:// и hysteria2://.
Future<ParseResult> loadNodes(String input) async {
  final text = input.trim();
  final isUrl = text.startsWith('http://') || text.startsWith('https://');
  if (!isUrl) return parseSubscription(text);

  final d = await _download(text);
  final r = parseSubscription(d.body);
  final info = _parseUserInfo(d.userInfo);
  return ParseResult(
    r.nodes,
    r.skipped,
    title: d.title,
    used: (info['upload'] ?? 0) + (info['download'] ?? 0),
    total: info['total'] ?? 0,
    expire: info['expire'] ?? 0,
  );
}

class _Download {
  _Download(this.body, this.userInfo, this.title);

  final String body;
  final String? userInfo;
  final String title;
}

/// Заголовок subscription-userinfo: upload=…; download=…; total=…; expire=…
Map<String, int> _parseUserInfo(String? header) {
  final result = <String, int>{};
  if (header == null) return result;
  for (final part in header.split(';')) {
    final kv = part.trim().split('=');
    if (kv.length != 2) continue;
    final raw = kv[1].trim();
    final value = int.tryParse(raw) ?? double.tryParse(raw)?.toInt();
    if (value != null) result[kv[0].trim().toLowerCase()] = value;
  }
  return result;
}

String _titleFrom(String? raw) {
  if (raw == null) return '';
  var t = raw.trim();
  if (t.startsWith('base64:')) {
    try {
      t = utf8.decode(base64.decode(base64.normalize(t.substring(7))));
    } catch (_) {
      return '';
    }
  } else {
    try {
      t = Uri.decodeComponent(t);
    } catch (_) {}
  }
  return t.trim();
}

ParseResult parseSubscription(String body) {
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
  final skipped = <String>[];
  for (final line in const LineSplitter().convert(text)) {
    final l = line.trim();
    if (l.isEmpty || !l.contains('://')) continue;
    try {
      nodes.add(parseLink(l));
    } catch (e) {
      final reason = e is UnsupportedLinkException ? e.message : 'не удалось разобрать ссылку';
      skipped.add('${_nameOf(l)} — $reason');
    }
  }
  if (nodes.isEmpty) {
    throw UnsupportedLinkException(
      skipped.isEmpty
          ? 'В подписке нет серверов VLESS или Hysteria2'
          : 'Ни один сервер не подходит. Например: ${skipped.first}',
    );
  }
  return ParseResult(nodes, skipped);
}

String _nameOf(String link) {
  final i = link.indexOf('#');
  if (i < 0) return link.split('://').first;
  final raw = link.substring(i + 1);
  try {
    return Uri.decodeComponent(raw);
  } catch (_) {
    return raw;
  }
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

Future<_Download> _download(String url) async {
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
    String? userInfo;
    String title = '';
    try {
      userInfo = res.headers.value('subscription-userinfo');
      title = _titleFrom(res.headers.value('profile-title'));
    } catch (_) {}
    final body = await res.transform(utf8.decoder).join();
    return _Download(body, userInfo, title);
  } on IOException catch (e) {
    throw UnsupportedLinkException('Не удалось загрузить подписку: $e');
  } on TimeoutException {
    throw UnsupportedLinkException('Сервер подписки не ответил вовремя');
  } finally {
    client.close(force: true);
  }
}
