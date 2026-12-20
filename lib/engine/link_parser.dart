import 'proxy_node.dart';

/// Разбирает ссылку vless:// или hysteria2:// (hy2://) в сервер для sing-box.
ProxyNode parseLink(String raw) {
  var link = raw.trim();
  var name = '';
  final hash = link.indexOf('#');
  if (hash >= 0) {
    name = _decode(link.substring(hash + 1));
    link = link.substring(0, hash);
  }

  final Uri uri;
  try {
    uri = Uri.parse(link);
  } on FormatException {
    throw UnsupportedLinkException('Не удалось разобрать ссылку на сервер');
  }

  switch (uri.scheme) {
    case 'vless':
      return _vless(uri, name);
    case 'hysteria2':
    case 'hy2':
      return _hysteria2(uri, name);
    default:
      throw UnsupportedLinkException(
        'Протокол «${uri.scheme}» не поддерживается (нужны VLESS и Hysteria2)',
      );
  }
}

String _decode(String s) {
  try {
    return Uri.decodeComponent(s);
  } catch (_) {
    return s;
  }
}

ProxyNode _vless(Uri uri, String name) {
  final q = uri.queryParameters;
  final uuid = _decode(uri.userInfo);
  if (uuid.isEmpty || uri.host.isEmpty) {
    throw UnsupportedLinkException('В ссылке VLESS нет UUID или адреса сервера');
  }
  final port = uri.hasPort ? uri.port : 443;

  final out = <String, dynamic>{
    'type': 'vless',
    'server': uri.host,
    'server_port': port,
    'uuid': uuid,
    'packet_encoding': 'xudp',
  };

  final flow = q['flow'] ?? '';
  if (flow.isNotEmpty) out['flow'] = flow;

  final security = q['security'] ?? 'none';
  if (security == 'tls' || security == 'reality') {
    final sni = (q['sni'] ?? '').isNotEmpty ? q['sni']! : uri.host;
    final tls = <String, dynamic>{'enabled': true, 'server_name': sni};

    final alpn = (q['alpn'] ?? '').split(',').where((e) => e.isNotEmpty).toList();
    if (alpn.isNotEmpty) tls['alpn'] = alpn;

    var fp = q['fp'] ?? '';
    if (security == 'reality') {
      final pbk = q['pbk'] ?? '';
      if (pbk.isEmpty) {
        throw UnsupportedLinkException('В ссылке Reality нет публичного ключа (pbk)');
      }
      tls['reality'] = {
        'enabled': true,
        'public_key': pbk,
        'short_id': q['sid'] ?? '',
      };
      if (fp.isEmpty) fp = 'chrome';
    } else if (q['allowInsecure'] == '1' || q['insecure'] == '1') {
      tls['insecure'] = true;
    }
    if (fp.isNotEmpty) {
      tls['utls'] = {'enabled': true, 'fingerprint': fp};
    }
    out['tls'] = tls;
  } else if (security != 'none' && security.isNotEmpty) {
    throw UnsupportedLinkException('Защита «$security» не поддерживается');
  }

  final type = q['type'] ?? 'tcp';
  final host = q['host'] ?? '';
  final path = q['path'] ?? '';
  switch (type) {
    case 'tcp':
      if ((q['headerType'] ?? 'none') == 'http') {
        throw UnsupportedLinkException('TCP с HTTP-маскировкой не поддерживается');
      }
    case 'ws':
      out['transport'] = {
        'type': 'ws',
        'path': path.isEmpty ? '/' : path,
        if (host.isNotEmpty) 'headers': {'Host': host},
      };
    case 'grpc':
      out['transport'] = {'type': 'grpc', 'service_name': q['serviceName'] ?? ''};
    case 'httpupgrade':
      out['transport'] = {
        'type': 'httpupgrade',
        'path': path.isEmpty ? '/' : path,
        if (host.isNotEmpty) 'host': host,
      };
    case 'http':
    case 'h2':
      out['transport'] = {
        'type': 'http',
        'path': path.isEmpty ? '/' : path,
        if (host.isNotEmpty) 'host': host.split(','),
      };
    case 'xhttp':
    case 'splithttp':
      throw UnsupportedLinkException(
        'Транспорт XHTTP ядро sing-box не поддерживает. '
        'Нужен сервер с TCP, WebSocket, gRPC или HTTPUpgrade.',
      );
    default:
      throw UnsupportedLinkException('Транспорт «$type» не поддерживается');
  }

  return ProxyNode(
    name: name.isEmpty ? uri.host : name,
    server: uri.host,
    port: port,
    outbound: out,
  );
}

ProxyNode _hysteria2(Uri uri, String name) {
  final q = uri.queryParameters;
  final auth = _decode(uri.userInfo);
  if (auth.isEmpty || uri.host.isEmpty) {
    throw UnsupportedLinkException('В ссылке Hysteria2 нет пароля или адреса сервера');
  }
  if ((q['pinSHA256'] ?? '').isNotEmpty) {
    throw UnsupportedLinkException(
      'Закрепление сертификата (pinSHA256) не поддерживается. '
      'Нужен сервер с обычным сертификатом.',
    );
  }
  final port = uri.hasPort ? uri.port : 443;

  final tls = <String, dynamic>{
    'enabled': true,
    'server_name': (q['sni'] ?? '').isNotEmpty ? q['sni']! : uri.host,
    'alpn': ['h3'],
  };
  if (q['insecure'] == '1' || q['allowInsecure'] == '1') tls['insecure'] = true;

  final out = <String, dynamic>{
    'type': 'hysteria2',
    'server': uri.host,
    'server_port': port,
    'password': auth,
    'tls': tls,
  };

  final obfs = q['obfs'] ?? '';
  if (obfs == 'salamander') {
    out['obfs'] = {'type': 'salamander', 'password': q['obfs-password'] ?? ''};
  } else if (obfs.isNotEmpty && obfs != 'none') {
    throw UnsupportedLinkException('Обфускация «$obfs» не поддерживается');
  }

  final mport = q['mport'] ?? '';
  if (mport.isNotEmpty) {
    out.remove('server_port');
    out['server_ports'] = mport
        .split(',')
        .where((e) => e.isNotEmpty)
        .map((e) => e.contains('-') ? e.replaceFirst('-', ':') : '$e:$e')
        .toList();
  }

  return ProxyNode(
    name: name.isEmpty ? uri.host : name,
    server: uri.host,
    port: port,
    outbound: out,
  );
}
