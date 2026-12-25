import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import 'theme.dart';

class LogPage extends StatelessWidget {
  const LogPage(this.s, {super.key});
  final AppState s;

  @override
  Widget build(BuildContext context) {
    final lines = s.logs.reversed.toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Row(
            children: [
              const Expanded(
                child: Text('Günlük',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
              ),
              TextButton.icon(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: s.logs.join('\n')));
                  s.message('Günlük panoya kopyalandı');
                },
                icon: const Icon(Icons.copy_rounded, size: 18),
                label: const Text('Kopyala'),
              ),
              TextButton.icon(
                onPressed: s.clearLogs,
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                label: const Text('Temizle'),
              ),
            ],
          ),
        ),
        Expanded(
          child: lines.isEmpty
              ? const Center(child: Text('Kayıt yok', style: TextStyle(color: kMuted)))
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                  itemCount: lines.length,
                  itemBuilder: (_, i) => Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: SelectableText(
                      lines[i],
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5),
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}
