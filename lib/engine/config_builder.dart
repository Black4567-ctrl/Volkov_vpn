import 'dart:convert';
import 'dart:io';

import 'proxy_node.dart';

/// Конфиг sing-box 1.13 для Android: TUN-интерфейс + выбранный сервер.
String buildSingBoxConfig(ProxyNode node) {
  final serverIsIp = InternetAddress.tryParse(node.server) != null;

  final proxy = <String, dynamic>{
    ...node.outbound,
    'tag': 'proxy',
    // Адрес сервера-домена резолвим мимо туннеля.
    if (!serverIsIp) 'domain_resolver': 'dns-direct',
  };

  final config = <String, dynamic>{
    'log': {'level': 'warn', 'timestamp': true},
    'dns': {
      'servers': [
        {
          'type': 'https',
          'tag': 'dns-remote',
          'server': '1.1.1.1',
          'detour': 'proxy',
        },
        {'type': 'https', 'tag': 'dns-direct', 'server': '1.1.1.1'},
      ],
      'rules': [
        if (!serverIsIp)
          {
            'domain': [node.server],
            'action': 'route',
            'server': 'dns-direct',
          },
      ],
      'final': 'dns-remote',
      'strategy': 'prefer_ipv4',
    },
    'inbounds': [
      {
        'type': 'tun',
        'tag': 'tun-in',
        'address': ['172.19.0.1/30', 'fdfe:dcba:9876::1/126'],
        'auto_route': true,
      },
    ],
    'outbounds': [
      proxy,
      {'type': 'direct', 'tag': 'direct'},
    ],
    'route': {
      'rules': [
        {'action': 'sniff'},
        {'protocol': 'dns', 'action': 'hijack-dns'},
        // Android проверяет DNS-over-TLS на адресе туннеля; быстрый отказ вместо зависания на 5 с.
        {
          'ip_cidr': ['172.19.0.0/30'],
          'port': [853],
          'action': 'reject',
        },
        {'ip_is_private': true, 'action': 'route', 'outbound': 'direct'},
      ],
      'final': 'proxy',
      'auto_detect_interface': true,
      'default_domain_resolver': 'dns-direct',
    },
  };

  return const JsonEncoder.withIndent('  ').convert(config);
}
