import 'dart:async';

import 'package:flutter/material.dart';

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
  final _link = TextEditingController();
  late final AnimationController _awake;
  late final StreamSubscription<VpnStatus> _sub;
  late final StreamSubscription<String> _errSub;
  VpnStatus _status = VpnStatus.disconnected;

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
  }

  @override
  void dispose() {
    _sub.cancel();
    _errSub.cancel();
    _awake.dispose();
    _link.dispose();
    widget.engine.dispose();
    super.dispose();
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
            const Text('Журнал', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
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

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 6)),
    );
  }

  bool get _busy =>
      _status == VpnStatus.connecting || _status == VpnStatus.disconnecting;

  String get _label => switch (_status) {
        VpnStatus.disconnected => 'Не подключено',
        VpnStatus.connecting => 'Подключаемся…',
        VpnStatus.connected => 'Защищено',
        VpnStatus.disconnecting => 'Отключаемся…',
      };

  Future<void> _toggle() async {
    if (_busy) return;
    if (_status == VpnStatus.connected) {
      await widget.engine.disconnect();
      return;
    }
    final url = _link.text.trim();
    if (url.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Вставьте ссылку на подписку')),
      );
      return;
    }
    await widget.engine.connect(url);
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Volkov_VPN',
                      style: text.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.4,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _showLog,
                    icon: const Icon(Icons.article_outlined, size: 18),
                    label: const Text('Журнал'),
                    style: TextButton.styleFrom(foregroundColor: VolkovColors.ash),
                  ),
                ],
              ),
              const Spacer(),
              Center(
                child: GestureDetector(
                  onTap: _toggle,
                  child: AnimatedBuilder(
                    animation: _awake,
                    builder: (_, __) => WolfMark(awake: _awake.value, size: 240),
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
              TextField(
                controller: _link,
                enabled: _status == VpnStatus.disconnected,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  hintText: 'Ссылка на подписку или vless:// / hysteria2://',
                  prefixIcon: Icon(Icons.link, color: VolkovColors.ash),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
