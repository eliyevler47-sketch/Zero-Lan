import 'dart:io';

import 'package:flutter/material.dart';

import 'app_state.dart';
import 'models.dart';

final navKey = GlobalKey<NavigatorState>();

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final state = AppState();
  state.onAsk = (from, name, size) async {
    final ctx = navKey.currentState?.overlay?.context;
    if (ctx == null) return false;
    final ok = await showDialog<bool>(
      context: ctx,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        title: const Text('Gelen dosya'),
        content: Text('$from\n$name (${fmtBytes(size)})'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Reddet')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Kabul')),
        ],
      ),
    );
    return ok ?? false;
  };
  runApp(ZeroLanApp(state));
  state.init();
}

class ZeroLanApp extends StatelessWidget {
  const ZeroLanApp(this.state, {super.key});
  final AppState state;

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Zero-Lan',
        navigatorKey: navKey,
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          useMaterial3: true,
          colorSchemeSeed: Colors.teal,
          brightness: Brightness.dark,
        ),
        home: HomePage(state),
      );
}

class HomePage extends StatelessWidget {
  const HomePage(this.state, {super.key});
  final AppState state;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: state,
        builder: (context, _) {
          if (!state.ready) {
            return const Scaffold(body: Center(child: CircularProgressIndicator()));
          }
          return Scaffold(
            appBar: AppBar(title: const Text('Zero-Lan')),
            body: ListView(
              padding: const EdgeInsets.all(12),
              children: [
                _self(),
                const SizedBox(height: 12),
                _devices(context),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: state.selected == null ? null : state.pickAndSend,
                  icon: const Icon(Icons.upload_file),
                  label: Text(state.selected == null
                      ? 'Once bir cihaz secin'
                      : 'Dosya sec ve ${state.selected!.name} cihazina gonder'),
                ),
                const SizedBox(height: 16),
                if (state.transfers.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: Text('Henuz transfer yok')),
                  ),
                for (final t in state.transfers) _tile(t),
              ],
            ),
          );
        },
      );

  Widget _self() => Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(state.selfName, style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              Text('IP: ${state.ips.isEmpty ? '-' : state.ips.join(' · ')}   Port: $kPort'),
              Text('Kayit klasoru: ${state.receiveDir}'),
              if (state.status != null)
                Text(state.status!, style: const TextStyle(color: Colors.redAccent)),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Gelen dosyalari otomatik kabul et'),
                value: state.autoAccept,
                onChanged: (v) {
                  state.autoAccept = v;
                  state.changed();
                },
              ),
            ],
          ),
        ),
      );

  Widget _devices(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text('Cihazlar', style: TextStyle(fontWeight: FontWeight.bold)),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _addIp(context),
                    icon: const Icon(Icons.add),
                    label: const Text('IP ile ekle'),
                  ),
                ],
              ),
              if (state.peers.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text('Cihaz aranıyor… Bulunamazsa IP ile ekleyin.'),
                ),
              for (final p in state.peers.values)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(p.platform == 'android' ? Icons.smartphone : Icons.computer),
                  title: Text(p.name),
                  subtitle: Text('${p.ip}:${p.port}'),
                  trailing: state.selected?.id == p.id
                      ? const Icon(Icons.check_circle, color: Colors.tealAccent)
                      : null,
                  onTap: () {
                    state.selected = p;
                    state.changed();
                  },
                ),
            ],
          ),
        ),
      );

  Future<void> _addIp(BuildContext context) async {
    final ctrl = TextEditingController();
    final ip = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('IP ile ekle'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(hintText: '192.168.1.20'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Vazgec')),
          FilledButton(onPressed: () => Navigator.pop(c, ctrl.text), child: const Text('Ekle')),
        ],
      ),
    );
    if (ip == null || ip.trim().isEmpty) return;
    final err = await state.addManualPeer(ip);
    if (err != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
    }
  }

  Widget _tile(Transfer t) {
    final label = switch (t.state) {
      TState.waiting => 'bekliyor',
      TState.active => 'aktarılıyor',
      TState.retrying => 'yeniden bağlanıyor',
      TState.done => 'tamamlandı',
      TState.failed => 'hata',
      TState.canceled => 'iptal',
    };
    final running = t.state == TState.active ||
        t.state == TState.waiting ||
        t.state == TState.retrying;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text('${t.incoming ? '↓' : '↑'} ${t.name}',
                      maxLines: 2, overflow: TextOverflow.ellipsis),
                ),
                if (!t.incoming && running)
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () {
                      t.cancelRequested = true;
                      state.changed();
                    },
                  ),
              ],
            ),
            LinearProgressIndicator(value: t.progress),
            const SizedBox(height: 6),
            Text('${fmtBytes(t.done)} / ${fmtBytes(t.size)}  •  ${fmtBytes(t.speed)}/s'
                '${t.incoming && t.state == TState.active ? '  •  disk %${(t.diskShare * 100).round()}' : ''}'),
            Text('${t.peerName} • $label'
                '${t.retries > 0 ? ' • yeniden bağlanma: ${t.retries}' : ''}'),
            if (t.note.isNotEmpty)
              Text(t.note, style: const TextStyle(fontSize: 12, color: Colors.white70)),
          ],
        ),
      ),
    );
  }
}
