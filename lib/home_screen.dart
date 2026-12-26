import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'profiles.dart';
import 'qr_scanner.dart';
import 'storage.dart';
import 'theme.dart';
import 'vpn_engine.dart';
import 'wolf_mark.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.engine});

  final VpnEngine engine;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen>
    with SingleTickerProviderStateMixin {
  final _profileStore = ProfileStore(AppStorage());
  late final AnimationController _awake;
  late final StreamSubscription<VpnStatus> _sub;
  late final StreamSubscription<String> _errSub;

  VpnStatus _status = VpnStatus.disconnected;
  List<Profile> _profiles = [];
  String? _activeId;
  bool _adding = false;
  bool _refreshing = false;
  bool _loadingServers = false;

  Profile? get _active {
    for (final p in _profiles) {
      if (p.id == _activeId) return p;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _awake = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 700),
    );
    _errSub = widget.engine.errors.listen(_showError);
    _sub = widget.engine.status.listen((s) {
      setState(() => _status = s);
      switch (s) {
        case VpnStatus.connecting:
          _awake.animateTo(0.5);
        case VpnStatus.connected:
          _awake.forward();
        case VpnStatus.disconnecting:
        case VpnStatus.disconnected:
          _awake.reverse();
      }
    });
    _loadProfiles();
  }

  @override
  void dispose() {
    _sub.cancel();
    _errSub.cancel();
    _awake.dispose();
    widget.engine.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------ данные

  Future<void> _loadProfiles() async {
    final (list, active) = await _profileStore.load();
    if (!mounted) return;
    setState(() {
      _profiles = list;
      _activeId = active;
    });
  }

  Future<void> _persist() => _profileStore.save(_profiles, _activeId);

  void _snack(String message, {int seconds = 4}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: Duration(seconds: seconds)),
    );
  }

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 8),
        action: SnackBarAction(label: 'Журнал', onPressed: _showLog),
      ),
    );
  }

  String _plural(int n, String one, String few, String many) {
    final m10 = n % 10;
    final m100 = n % 100;
    if (m10 == 1 && m100 != 11) return one;
    if (m10 >= 2 && m10 <= 4 && (m100 < 10 || m100 >= 20)) return few;
    return many;
  }

  String _countLabel(int n) => '$n ${_plural(n, 'подписка', 'подписки', 'подписок')}';

  bool get _busy =>
      _status == VpnStatus.connecting || _status == VpnStatus.disconnecting;

  String get _label => switch (_status) {
        VpnStatus.disconnected => 'Не подключено',
        VpnStatus.connecting => 'Подключаемся…',
        VpnStatus.connected => 'Защищено',
        VpnStatus.disconnecting => 'Отключаемся…',
      };

  // ------------------------------------------------------------ подписки

  Future<void> _addProfile(String source, {String name = ''}) async {
    final text = source.trim();
    if (text.isEmpty) {
      _snack('Ссылка пустая');
      return;
    }
    final same = _profiles.where((p) => p.source == text).toList();
    if (same.isNotEmpty) {
      if (_status == VpnStatus.disconnected) {
        setState(() => _activeId = same.first.id);
        await _persist();
      }
      _snack('Эта подписка уже добавлена: «${same.first.name}»');
      return;
    }

    setState(() => _adding = true);
    try {
      final info = await widget.engine.checkSubscription(text);
      final title = name.trim().isNotEmpty
          ? name.trim()
          : (info.title.isNotEmpty ? info.title : defaultName(text));
      final profile = Profile(
        id: newId(),
        name: title,
        source: text,
        used: info.used,
        total: info.total,
        expire: info.expire,
      );
      if (!mounted) return;
      final switchNow = _status == VpnStatus.disconnected;
      setState(() {
        _profiles = [..._profiles, profile];
        if (switchNow) _activeId = profile.id;
      });
      await _persist();
      _snack(
        switchNow
            ? 'Добавлено: $title (серверов: ${info.servers})'
            : 'Добавлено: $title. Переключиться можно после отключения.',
      );
    } catch (e) {
      _showError(e.toString());
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  Future<void> _showAddSheet() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: VolkovColors.pine,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.content_paste),
              title: const Text('Из буфера обмена'),
              subtitle: const Text('Скопируйте ссылку подписки и нажмите сюда'),
              onTap: () => Navigator.pop(ctx, 'clipboard'),
            ),
            ListTile(
              leading: const Icon(Icons.qr_code_scanner),
              title: const Text('Сканировать QR-код'),
              onTap: () => Navigator.pop(ctx, 'qr'),
            ),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Ввести вручную'),
              onTap: () => Navigator.pop(ctx, 'manual'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (choice) {
      case 'clipboard':
        await _addFromClipboard();
      case 'qr':
        await _addFromQr();
      case 'manual':
        await _addManual();
    }
  }

  Future<void> _addFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      _snack('Буфер обмена пуст. Сначала скопируйте ссылку подписки.');
      return;
    }
    await _addProfile(text);
  }

  Future<void> _addFromQr() async {
    final code = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const QrScannerScreen()),
    );
    if (code == null || !mounted) return;
    await _addProfile(code);
  }

  Future<void> _addManual() async {
    final nameController = TextEditingController();
    final linkController = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: VolkovColors.pine,
        title: const Text('Новая подписка'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameController,
              decoration: const InputDecoration(hintText: 'Название (необязательно)'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: linkController,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                hintText: 'Ссылка на подписку или vless://…',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Добавить'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _addProfile(linkController.text, name: nameController.text);
  }

  Future<void> _selectProfile(Profile p) async {
    if (p.id == _activeId) return;
    if (_status != VpnStatus.disconnected) {
      _snack('Сначала отключитесь');
      return;
    }
    setState(() => _activeId = p.id);
    await _persist();
  }

  Future<void> _refreshProfile(Profile p) async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      final info = await widget.engine.checkSubscription(p.source);
      p.used = info.used;
      p.total = info.total;
      p.expire = info.expire;
      if (info.title.isNotEmpty && p.name == defaultName(p.source)) {
        p.name = info.title;
      }
      await _persist();
      _snack('Подписка обновлена (серверов: ${info.servers})');
    } catch (e) {
      _showError(e.toString());
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _renameProfile(Profile p) async {
    final controller = TextEditingController(text: p.name);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: VolkovColors.pine,
        title: const Text('Название подписки'),
        content: TextField(controller: controller, autofocus: true),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
    final name = controller.text.trim();
    if (ok != true || name.isEmpty || !mounted) return;
    setState(() => p.name = name);
    await _persist();
  }

  Future<void> _deleteProfile(Profile p) async {
    if (p.id == _activeId && _status != VpnStatus.disconnected) {
      _snack('Сначала отключитесь');
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: VolkovColors.pine,
        title: Text('Удалить «${p.name}»?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _profiles = _profiles.where((x) => x.id != p.id).toList();
      if (_activeId == p.id) {
        _activeId = _profiles.isEmpty ? null : _profiles.first.id;
      }
    });
    await _persist();
  }

  Future<void> _profileAction(String action, Profile p) async {
    switch (action) {
      case 'rename':
        await _renameProfile(p);
      case 'refresh':
        await _refreshProfile(p);
      case 'delete':
        await _deleteProfile(p);
    }
  }

  Future<void> _showProfiles() async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: VolkovColors.pine,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.7),
          child: ListView(
            shrinkWrap: true,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                child: Text(
                  'Подписки: ${_countLabel(_profiles.length)}',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
              ),
              for (final p in _profiles)
                ListTile(
                  leading: Icon(
                    p.id == _activeId
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    color: p.id == _activeId ? VolkovColors.amber : VolkovColors.ash,
                  ),
                  title: Text(p.name, overflow: TextOverflow.ellipsis),
                  subtitle: Text('${_usageText(p)} · ${_expiryText(p)}'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _selectProfile(p);
                  },
                  trailing: PopupMenuButton<String>(
                    onSelected: (action) {
                      Navigator.pop(ctx);
                      _profileAction(action, p);
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'rename', child: Text('Переименовать')),
                      PopupMenuItem(value: 'refresh', child: Text('Обновить')),
                      PopupMenuItem(value: 'delete', child: Text('Удалить')),
                    ],
                  ),
                ),
              ListTile(
                leading: const Icon(Icons.add, color: VolkovColors.amber),
                title: const Text('Добавить подписку'),
                onTap: () {
                  Navigator.pop(ctx);
                  _showAddSheet();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------ серверы и журнал

  Future<void> _pickServer() async {
    final p = _active;
    if (p == null) {
      _snack('Сначала добавьте подписку кнопкой «+»');
      return;
    }
    setState(() => _loadingServers = true);
    List<ServerEntry>? servers;
    try {
      servers = await widget.engine.listServers(p.source);
    } catch (e) {
      _showError(e.toString());
    } finally {
      if (mounted) setState(() => _loadingServers = false);
    }
    if (servers == null || !mounted) return;
    final list = servers;

    final picked = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: VolkovColors.pine,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.7),
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                leading: const Icon(Icons.auto_awesome, color: VolkovColors.amber),
                title: const Text('Авто — первый рабочий'),
                onTap: () => Navigator.pop(ctx, -1),
              ),
              for (var i = 0; i < list.length; i++)
                ListTile(
                  title: Text(list[i].name),
                  subtitle: Text(list[i].type),
                  onTap: () => Navigator.pop(ctx, i),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked == null || !mounted) return;
    setState(() => p.server = picked < 0 ? null : list[picked].name);
    await _persist();
  }

  Future<void> _showLog() async {
    final log = await widget.engine.readLog();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: VolkovColors.pine,
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.85,
        builder: (_, controller) => ListView(
          controller: controller,
          padding: const EdgeInsets.all(16),
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text('Журнал', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                ),
                TextButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: log));
                    _snack('Журнал скопирован');
                  },
                  icon: const Icon(Icons.copy, size: 18),
                  label: const Text('Копировать'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SelectableText(
              log,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _toggle() async {
    if (_busy) return;
    if (_status == VpnStatus.connected) {
      await widget.engine.disconnect();
      return;
    }
    final p = _active;
    if (p == null) {
      _snack('Сначала добавьте подписку кнопкой «+»');
      return;
    }
    await widget.engine.connect(p.source, serverName: p.server);
  }

  // ------------------------------------------------------------ оформление

  String _gb(int bytes) => (bytes / 1073741824).toStringAsFixed(1);

  String _usageText(Profile p) {
    if (p.total <= 0) return p.used > 0 ? '${_gb(p.used)} ГБ · ∞' : '∞ ГБ';
    return '${_gb(p.used)} / ${_gb(p.total)} ГБ';
  }

  String _expiryText(Profile p) {
    if (p.expire <= 0) return 'Без срока';
    final d = DateTime.fromMillisecondsSinceEpoch(p.expire * 1000);
    if (d.isBefore(DateTime.now())) return 'Срок истёк';
    String two(int v) => v.toString().padLeft(2, '0');
    return 'до ${two(d.day)}.${two(d.month)}.${d.year}';
  }

  Widget _header(TextTheme text) {
    return Row(
      children: [
        ClipOval(
          child: Image.asset(
            'assets/avatar.png',
            width: 34,
            height: 34,
            fit: BoxFit.cover,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            'Volkov_VPN',
            style: text.titleLarge?.copyWith(
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
            ),
          ),
        ),
        IconButton(
          tooltip: 'Журнал',
          onPressed: _showLog,
          icon: const Icon(Icons.article_outlined),
          color: VolkovColors.ash,
        ),
        if (_adding)
          const Padding(
            padding: EdgeInsets.all(12),
            child: SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          )
        else
          IconButton(
            tooltip: 'Добавить подписку',
            onPressed: _showAddSheet,
            icon: const Icon(Icons.add),
            color: VolkovColors.amber,
          ),
      ],
    );
  }

  Widget _profileCard(TextTheme text, Profile? p) {
    final radius = BorderRadius.circular(16);
    return Material(
      color: VolkovColors.pine,
      borderRadius: radius,
      child: InkWell(
        borderRadius: radius,
        onTap: p == null ? _showAddSheet : _showProfiles,
        child: Container(
          decoration: BoxDecoration(
            border: Border.all(color: VolkovColors.moss),
            borderRadius: radius,
          ),
          padding: const EdgeInsets.fromLTRB(8, 8, 12, 12),
          child: p == null
              ? const Padding(
                  padding: EdgeInsets.fromLTRB(8, 8, 0, 4),
                  child: Row(
                    children: [
                      Icon(Icons.add_circle_outline, color: VolkovColors.amber),
                      SizedBox(width: 12),
                      Expanded(
                        child: Text('Добавить подписку: буфер обмена, QR или вручную'),
                      ),
                    ],
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        IconButton(
                          tooltip: 'Обновить подписку',
                          onPressed: _refreshing ? null : () => _refreshProfile(p),
                          icon: _refreshing
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.sync),
                          color: VolkovColors.ash,
                        ),
                        Expanded(
                          child: Text(
                            p.name,
                            overflow: TextOverflow.ellipsis,
                            style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                        Text(
                          _countLabel(_profiles.length),
                          style: text.bodySmall?.copyWith(color: VolkovColors.ash),
                        ),
                        const Icon(Icons.arrow_drop_down, color: VolkovColors.ash),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: p.total > 0 ? (p.used / p.total).clamp(0.0, 1.0).toDouble() : 0.0,
                          minHeight: 6,
                          color: VolkovColors.amber,
                          backgroundColor: VolkovColors.moss,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: Row(
                        children: [
                          Text(
                            _usageText(p),
                            style: text.bodySmall?.copyWith(color: VolkovColors.ash),
                          ),
                          const Spacer(),
                          Text(
                            _expiryText(p),
                            style: text.bodySmall?.copyWith(color: VolkovColors.ash),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final active = _active;
    final wolfSize = MediaQuery.of(context).size.height < 700 ? 190.0 : 240.0;
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _header(text),
              const SizedBox(height: 14),
              _profileCard(text, active),
              const Spacer(),
              Center(
                child: GestureDetector(
                  onTap: _toggle,
                  child: AnimatedBuilder(
                    animation: _awake,
                    builder: (_, __) => WolfMark(awake: _awake.value, size: wolfSize),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Center(
                child: Text(
                  _label,
                  style: text.headlineSmall?.copyWith(
                    color: _status == VpnStatus.connected
                        ? VolkovColors.amber
                        : VolkovColors.ash,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              if (_status == VpnStatus.connected && widget.engine.serverName != null)
                Center(
                  child: Text(
                    'Сервер: ${widget.engine.serverName}',
                    style: text.bodyMedium?.copyWith(color: VolkovColors.frost),
                  ),
                ),
              Center(
                child: Text(
                  _status == VpnStatus.connected
                      ? 'Нажмите на волка, чтобы отключиться'
                      : 'Нажмите на волка, чтобы подключиться',
                  style: text.bodyMedium?.copyWith(color: VolkovColors.ash),
                ),
              ),
              const Spacer(),
              OutlinedButton.icon(
                onPressed: active != null &&
                        _status == VpnStatus.disconnected &&
                        !_loadingServers
                    ? _pickServer
                    : null,
                icon: _loadingServers
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.dns_outlined, size: 18),
                label: Text(
                  active?.server ?? 'Сервер: авто (нажмите, чтобы выбрать)',
                  overflow: TextOverflow.ellipsis,
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: VolkovColors.frost,
                  side: const BorderSide(color: VolkovColors.moss),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
