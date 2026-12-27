import 'dart:convert';

import 'proxy_node.dart';

/// Разбирает ссылку vless://, trojan://, vmess://, ss://, hysteria2:// (hy2://)
/// в сервер для sing-box.
ProxyNode parseLink(String raw) {
  var link = raw.trim();
  var name = '';
  final hash = link.indexOf('#');
  if (hash >= 0) {
    name = _decode(link.substring(hash + 1));
    link = link.substring(0, hash);
  }

  final sep = link.indexOf('://');
  final scheme = sep > 0 ? link.substring(0, sep) : '';
  if (scheme == 'vmess') return _vmess(link, name);
  if (scheme == 'ss') return _shadowsocks(link, name);

  final Uri uri;
  try {
    uri = Uri.parse(link);
  } on FormatException {
    throw UnsupportedLinkException('Не удалось разобрать ссылку на сервер');
  }

  switch (uri.scheme) {
    case 'vless':
      return _vless(uri, name);
    case 'trojan':
      return _trojan(uri, name);
    case 'hysteria2':
    case 'hy2':
      return _hysteria2(uri, name);
    default:
      throw UnsupportedLinkException(
        'Протокол «${uri.scheme}» не поддерживается '
        '(нужны VLESS, Trojan, VMess, Shadowsocks или Hysteria2)',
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

String? _b64(String s) {
  try {
    final cleaned = s.trim().replaceAll('-', '+').replaceAll('_', '/');
    return utf8.decode(base64.decode(base64.normalize(cleaned)));
  } catch (_) {
    return null;
  }
}

/// Общие параметры ссылки (query) в виде обычной карты.
Map<String, String> _query(Uri uri) {
  try {
    return uri.queryParameters;
  } catch (_) {
    throw UnsupportedLinkException('В ссылке есть неверно закодированные символы');
  }
}

/// TLS-блок (tls или reality). Возвращает null, если шифрования транспорта нет.
Map<String, dynamic>? _tlsFrom(
  Map<String, String> q,
  String host, {
  required String security,
}) {
  if (security.isEmpty || security == 'none') return null;
  if (security != 'tls' && security != 'reality') {
    throw UnsupportedLinkException('Защита «$security» не поддерживается');
  }

  final sni = (q['sni'] ?? '').isNotEmpty ? q['sni']! : host;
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
    // Неизвестные ядру отпечатки (randomizednoalpn, golang и т.п.) заменяем на chrome.
    const known = {
      'chrome', 'firefox', 'safari', 'ios', 'android',
      'edge', '360', 'qq', 'random', 'randomized',
    };
    if (!known.contains(fp)) fp = 'chrome';
    tls['utls'] = {'enabled': true, 'fingerprint': fp};
  }
  return tls;
}

/// Транспорт (ws / grpc / httpupgrade / http). Для обычного TCP возвращает null.
Map<String, dynamic>? _transportFrom(Map<String, String> q, String host) {
  final type = (q['type'] ?? '').isEmpty ? 'tcp' : q['type']!;
  final hostParam = q['host'] ?? '';
  final path = q['path'] ?? '';
  // Если в ссылке нет host, используем sni или адрес сервера как заголовок Host.
  final hostHeader = hostParam.isNotEmpty
      ? hostParam
      : ((q['sni'] ?? '').isNotEmpty ? q['sni']! : host);

  switch (type) {
    case 'tcp':
      if ((q['headerType'] ?? 'none') == 'http') {
        throw UnsupportedLinkException('TCP с HTTP-маскировкой не поддерживается');
      }
      return null;
    case 'ws':
      var p = path.isEmpty ? '/' : path;
      final ws = <String, dynamic>{
        'type': 'ws',
        'headers': {'Host': hostHeader},
      };
      final ed = RegExp(r'[?&]ed=(\d+)').firstMatch(p);
      if (ed != null) {
        ws['max_early_data'] = int.parse(ed.group(1)!);
        ws['early_data_header_name'] = 'Sec-WebSocket-Protocol';
        p = p.replaceFirst(RegExp(r'[?&]ed=\d+'), '');
      }
      ws['path'] = p;
      return ws;
    case 'grpc':
      return {'type': 'grpc', 'service_name': q['serviceName'] ?? ''};
    case 'httpupgrade':
      return {
        'type': 'httpupgrade',
        'path': path.isEmpty ? '/' : path,
        'host': hostHeader,
      };
    case 'http':
    case 'h2':
      return {
        'type': 'http',
        'path': path.isEmpty ? '/' : path,
        if (hostParam.isNotEmpty) 'host': hostParam.split(','),
      };
    case 'xhttp':
    case 'splithttp':
      return _xhttp(q, hostHeader, path);
    default:
      throw UnsupportedLinkException('Транспорт «$type» не поддерживается');
  }
}

/// XHTTP (Xray «splithttp»). Поддерживается ядром-форком sing-box-lx.
Map<String, dynamic> _xhttp(Map<String, String> q, String hostHeader, String path) {
  final mode = q['mode'] ?? '';
  const modes = {'auto', 'packet-up', 'stream-up', 'stream-one'};
  if (mode == 'stream-down') {
    throw UnsupportedLinkException('XHTTP в режиме stream-down не поддерживается');
  }
  final t = <String, dynamic>{
    'type': 'xhttp',
    'path': path.isEmpty ? '/' : path,
    'host': hostHeader,
    'mode': modes.contains(mode) ? mode : 'auto',
  };

  final extraRaw = q['extra'] ?? '';
  if (extraRaw.isNotEmpty) {
    Object? extra;
    try {
      extra = jsonDecode(extraRaw);
    } catch (_) {}
    if (extra is Map) {
      if (extra['downloadSettings'] != null) {
        throw UnsupportedLinkException(
          'XHTTP с отдельным каналом загрузки (downloadSettings) не поддерживается',
        );
      }
      final pad = extra['xPaddingBytes'];
      if (pad is String && pad.isNotEmpty) {
        t['x_padding_bytes'] = pad;
      } else if (pad is num) {
        t['x_padding_bytes'] = pad.toString();
      } else if (pad is Map && pad['from'] != null && pad['to'] != null) {
        t['x_padding_bytes'] = '${pad['from']}-${pad['to']}';
      }
      if (extra['noGRPCHeader'] == true) t['no_grpc_header'] = true;
      final headers = extra['headers'];
      if (headers is Map && headers.isNotEmpty) {
        t['headers'] = {
          for (final e in headers.entries) e.key.toString(): e.value.toString(),
        };
      }
    }
  }
  return t;
}

(String, int) _hostPort(String s) {
  final t = s.trim();
  String host;
  String portText;
  if (t.startsWith('[')) {
    final end = t.indexOf(']');
    if (end < 0) throw UnsupportedLinkException('Неверный адрес сервера');
    host = t.substring(1, end);
    portText = t.substring(end + 1).replaceFirst(':', '');
  } else {
    final i = t.lastIndexOf(':');
    if (i < 0) throw UnsupportedLinkException('В ссылке нет порта сервера');
    host = t.substring(0, i);
    portText = t.substring(i + 1);
  }
  final port = int.tryParse(portText);
  if (host.isEmpty || port == null) {
    throw UnsupportedLinkException('Неверный адрес или порт сервера');
  }
  return (host, port);
}

// ------------------------------------------------------------------ VLESS

ProxyNode _vless(Uri uri, String name) {
  final q = _query(uri);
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

  var flow = q['flow'] ?? '';
  // Некоторые панели отдают xtls-rprx-vision-udp443, а ядро знает только xtls-rprx-vision.
  if (flow.startsWith('xtls-rprx-vision')) {
    flow = 'xtls-rprx-vision';
  } else if (flow.isNotEmpty) {
    throw UnsupportedLinkException('Flow «$flow» не поддерживается');
  }
  if (flow.isNotEmpty) out['flow'] = flow;

  final encryption = q['encryption'] ?? '';
  if (encryption.isNotEmpty && encryption != 'none') {
    throw UnsupportedLinkException('VLESS Encryption (постквантовое шифрование) не поддерживается');
  }

  final tls = _tlsFrom(q, uri.host, security: q['security'] ?? 'none');
  if (tls != null) out['tls'] = tls;
  final transport = _transportFrom(q, uri.host);
  if (transport != null) {
    out['transport'] = transport;
    // XHTTP несовместим с XTLS-Vision: flow в этом случае не нужен.
    if (transport['type'] == 'xhttp') out.remove('flow');
  }

  return ProxyNode(
    name: name.isEmpty ? uri.host : name,
    server: uri.host,
    port: port,
    outbound: out,
  );
}

// ------------------------------------------------------------------ Trojan

ProxyNode _trojan(Uri uri, String name) {
  final q = _query(uri);
  final password = _decode(uri.userInfo);
  if (password.isEmpty || uri.host.isEmpty) {
    throw UnsupportedLinkException('В ссылке Trojan нет пароля или адреса сервера');
  }
  final port = uri.hasPort ? uri.port : 443;

  final out = <String, dynamic>{
    'type': 'trojan',
    'server': uri.host,
    'server_port': port,
    'password': password,
  };
  final tls = _tlsFrom(q, uri.host, security: q['security'] ?? 'tls');
  if (tls != null) out['tls'] = tls;
  final transport = _transportFrom(q, uri.host);
  if (transport != null) out['transport'] = transport;

  return ProxyNode(
    name: name.isEmpty ? uri.host : name,
    server: uri.host,
    port: port,
    outbound: out,
  );
}

// ------------------------------------------------------------------ VMess

ProxyNode _vmess(String link, String name) {
  final text = _b64(link.substring('vmess://'.length));
  if (text == null) throw UnsupportedLinkException('Не удалось разобрать ссылку VMess');

  final Map<String, dynamic> j;
  try {
    j = Map<String, dynamic>.from(jsonDecode(text) as Map);
  } catch (_) {
    throw UnsupportedLinkException('Не удалось разобрать ссылку VMess');
  }
  String s(String k) => (j[k] ?? '').toString();

  final host = s('add');
  final port = int.tryParse(s('port')) ?? 0;
  final uuid = s('id');
  if (host.isEmpty || port == 0 || uuid.isEmpty) {
    throw UnsupportedLinkException('В ссылке VMess нет адреса, порта или UUID');
  }

  final out = <String, dynamic>{
    'type': 'vmess',
    'server': host,
    'server_port': port,
    'uuid': uuid,
    'security': s('scy').isEmpty ? 'auto' : s('scy'),
    'alter_id': int.tryParse(s('aid')) ?? 0,
  };

  final q = <String, String>{
    'type': s('net'),
    'host': s('host'),
    'path': s('path'),
    'serviceName': s('path'),
    'headerType': s('type'),
    'sni': s('sni'),
    'alpn': s('alpn'),
    'fp': s('fp'),
    'allowInsecure': s('allowInsecure') == '1' ? '1' : '',
  };
  final tls = _tlsFrom(q, host, security: s('tls') == 'tls' ? 'tls' : 'none');
  if (tls != null) out['tls'] = tls;
  final transport = _transportFrom(q, host);
  if (transport != null) out['transport'] = transport;

  final title = name.isEmpty ? s('ps') : name;
  return ProxyNode(
    name: title.isEmpty ? host : title,
    server: host,
    port: port,
    outbound: out,
  );
}

// ------------------------------------------------------------------ Shadowsocks

ProxyNode _shadowsocks(String link, String name) {
  var body = link.substring('ss://'.length);
  var query = '';
  final qi = body.indexOf('?');
  if (qi >= 0) {
    query = body.substring(qi + 1);
    body = body.substring(0, qi);
  }
  if (body.endsWith('/')) body = body.substring(0, body.length - 1);

  String userInfo;
  String hostPort;
  final at = body.lastIndexOf('@');
  if (at >= 0) {
    userInfo = body.substring(0, at);
    hostPort = body.substring(at + 1);
    if (userInfo.contains(':')) {
      userInfo = _decode(userInfo);
    } else {
      userInfo = _b64(userInfo) ?? '';
    }
  } else {
    final decoded = _b64(body);
    final i = decoded == null ? -1 : decoded.lastIndexOf('@');
    if (decoded == null || i < 0) {
      throw UnsupportedLinkException('Не удалось разобрать ссылку Shadowsocks');
    }
    userInfo = decoded.substring(0, i);
    hostPort = decoded.substring(i + 1);
  }

  final colon = userInfo.indexOf(':');
  if (colon <= 0) {
    throw UnsupportedLinkException('Не удалось разобрать ссылку Shadowsocks');
  }
  final method = userInfo.substring(0, colon);
  final password = userInfo.substring(colon + 1);

  if (query.isNotEmpty) {
    Map<String, String> q = const {};
    try {
      q = Uri.splitQueryString(query);
    } catch (_) {}
    if ((q['plugin'] ?? '').isNotEmpty) {
      throw UnsupportedLinkException('Плагины Shadowsocks не поддерживаются');
    }
  }

  final (host, port) = _hostPort(hostPort);
  return ProxyNode(
    name: name.isEmpty ? host : name,
    server: host,
    port: port,
    outbound: {
      'type': 'shadowsocks',
      'server': host,
      'server_port': port,
      'method': method,
      'password': password,
    },
  );
}

// ------------------------------------------------------------------ Hysteria2

ProxyNode _hysteria2(Uri uri, String name) {
  final q = _query(uri);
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
