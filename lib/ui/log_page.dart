import 'dart:async';
import 'dart:io';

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
                child: Text('Günlük ve Teşhis',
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
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: cardDecoration(),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (s.testBusy) ...[
                  Row(
                    children: [
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(s.testInfo,
                            style: const TextStyle(fontSize: 12.5, color: kAccent)),
                      ),
                      TextButton.icon(
                        onPressed: s.testStop,
                        icon: const Icon(Icons.stop_rounded, color: kBad, size: 18),
                        label: const Text('Durdur', style: TextStyle(color: kBad)),
                      ),
                    ],
                  ),
                ] else ...[
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => unawaited(s.runNetTest(5120, 1)),
                        icon: const Icon(Icons.network_check_rounded, size: 17),
                        label: const Text('Ağ testi (5 GB)'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => unawaited(s.runDiskTest(5120)),
                        icon: const Icon(Icons.storage_rounded, size: 17),
                        label: const Text('Disk yazma (5 GB)'),
                      ),
                      if (!Platform.isAndroid)
                        OutlinedButton.icon(
                          onPressed: () => unawaited(s.runReadTest()),
                          icon: const Icon(Icons.file_open_rounded, size: 17),
                          label: const Text('Dosya okuma'),
                        ),
                      OutlinedButton.icon(
                        onPressed: () => unawaited(s.logSystem()),
                        icon: const Icon(Icons.info_outline_rounded, size: 17),
                        label: const Text('Sistem bilgisi'),
                      ),
                    ],
                  ),
                ],
              ],
            ),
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
