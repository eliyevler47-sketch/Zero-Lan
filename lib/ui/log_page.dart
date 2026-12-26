import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import 'theme.dart';

class LogPage extends StatelessWidget {
  const LogPage(this.s, {super.key});
  final AppState s;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              const Expanded(
                child: Text('Günlük',
                    style: TextStyle(
                        fontSize: 17, fontWeight: FontWeight.w700)),
              ),
              OutlinedButton.icon(
                onPressed: s.logs.isEmpty
                    ? null
                    : () {
                        Clipboard.setData(
                            ClipboardData(text: s.logs.join('\n')));
                        s.message('Günlük kopyalandı');
                      },
                icon: const Icon(Icons.copy_rounded, size: 18),
                label: const Text('Kopyala'),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: s.logs.isEmpty ? null : s.clearLogs,
                icon: const Icon(Icons.delete_sweep_rounded, size: 18),
                label: const Text('Temizle'),
              ),
            ],
          ),
        ),
        Expanded(
          child: Container(
            margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            decoration: cardDecoration(),
            child: s.logs.isEmpty
                ? const Center(
                    child: Text('Henüz günlük yok.',
                        style: TextStyle(color: kMuted, fontSize: 13)),
                  )
                : ListView.builder(
                    reverse: true,
                    padding: const EdgeInsets.all(12),
                    itemCount: s.logs.length,
                    itemBuilder: (_, i) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: SelectableText(
                        s.logs[s.logs.length - 1 - i],
                        style: const TextStyle(fontSize: 12, height: 1.4),
                      ),
                    ),
                  ),
          ),
        ),
      ],
    );
  }
}
