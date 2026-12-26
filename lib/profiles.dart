import 'dart:convert';

import 'storage.dart';

/// Сохранённая подписка (или набор прямых ссылок).
class Profile {
  Profile({
    required this.id,
    required this.name,
    required this.source,
    this.server,
    this.used = 0,
    this.total = 0,
    this.expire = 0,
  });

  final String id;
  String name;
  final String source;

  /// Выбранный сервер, null = авто.
  String? server;

  /// Использовано и всего, в байтах (total = 0 — без лимита).
  int used;
  int total;

  /// Срок окончания, unix-секунды (0 — без срока).
  int expire;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'source': source,
        'server': server,
        'used': used,
        'total': total,
        'expire': expire,
      };

  static Profile? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['id'];
    final source = j['source'];
    if (id is! String || source is! String) return null;
    return Profile(
      id: id,
      name: (j['name'] as String?) ?? 'Подписка',
      source: source,
      server: j['server'] as String?,
      used: (j['used'] as num?)?.toInt() ?? 0,
      total: (j['total'] as num?)?.toInt() ?? 0,
      expire: (j['expire'] as num?)?.toInt() ?? 0,
    );
  }
}

class ProfileStore {
  ProfileStore(this._storage);

  final AppStorage _storage;

  Future<(List<Profile>, String?)> load() async {
    final list = <Profile>[];
    final raw = await _storage.load('profiles');
    if (raw != null && raw.isNotEmpty) {
      try {
        for (final item in jsonDecode(raw) as List) {
          final p = Profile.fromJson(item);
          if (p != null) list.add(p);
        }
      } catch (_) {}
    }

    String? active = await _storage.load('active_profile');
    if (list.isEmpty) {
      // Перенос из прошлой версии, где хранилась одна ссылка.
      final old = await _storage.load('subscription') ?? '';
      if (old.isNotEmpty) {
        final server = await _storage.load('server_name') ?? '';
        final p = Profile(
          id: newId(),
          name: defaultName(old),
          source: old,
          server: server.isEmpty ? null : server,
        );
        list.add(p);
        active = p.id;
        await _storage.save('subscription', '');
        await save(list, active);
      }
    }
    if (active == null || !list.any((p) => p.id == active)) {
      active = list.isEmpty ? null : list.first.id;
    }
    return (list, active);
  }

  Future<void> save(List<Profile> profiles, String? activeId) async {
    await _storage.save('profiles', jsonEncode([for (final p in profiles) p.toJson()]));
    await _storage.save('active_profile', activeId ?? '');
  }
}

String newId() => DateTime.now().microsecondsSinceEpoch.toString();

String defaultName(String source) {
  final s = source.trim();
  if (s.startsWith('http://') || s.startsWith('https://')) {
    final host = Uri.tryParse(s)?.host ?? '';
    if (host.isNotEmpty) return host;
  }
  return 'Подписка';
}
