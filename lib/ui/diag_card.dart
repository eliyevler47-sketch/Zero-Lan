import 'dart:io';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../diag.dart';
import '../models.dart';
import 'theme.dart';

class DiagCard extends StatelessWidget {
  const DiagCard(this.s, {super.key});
  final AppState s;

  Color _c(DiskSample x) {
    if (x.slow) return kBad;
    if (x.mbps < 20) return kWarn;
    return kOk;
  }

  Widget _legend(Color c, String t) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 11,
            height: 11,
            decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(3)),
          ),
          const SizedBox(width: 5),
          Text(t, style: const TextStyle(fontSize: 11.5, color: kMuted)),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final m = s.diskMap;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.biotech_rounded, size: 18, color: kInfo),
              SizedBox(width: 8),
              Text('Tanılama', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            ],
          ),
          const SizedBox(height: 4),
          const Text('Takılmanın ağdan mı, diskten mi geldiğini ölçer.',
              style: TextStyle(color: kMuted, fontSize: 12.5)),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: s.diagBusy || s.selected == null ? null : s.runNetTest,
                icon: const Icon(Icons.network_check_rounded),
                label: const Text('Ağ testi (512 MB)'),
              ),
              if (Platform.isWindows)
                OutlinedButton.icon(
                  onPressed: s.diagBusy ? null : s.runDiskMap,
                  icon: const Icon(Icons.grid_view_rounded),
                  label: const Text('Kaynak disk haritası'),
                ),
              if (s.diagBusy)
                TextButton(onPressed: s.cancelDiag, child: const Text('Durdur')),
            ],
          ),
          if (s.diagStatus != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Row(
                children: [
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: Text(s.diagStatus!, style: const TextStyle(fontSize: 13))),
                ],
              ),
            ),
          if (s.netResult != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(s.netResult!,
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
            ),
          if (m != null) ...[
            const SizedBox(height: 14),
            Wrap(
              spacing: 3,
              runSpacing: 3,
              children: [
                for (final x in m.samples)
                  Tooltip(
                    message:
                        '${fmtBytes(x.offset)} • ${x.timedOut ? 'zaman aşımı' : '${x.mbps.toStringAsFixed(1)} MB/s'}',
                    child: Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        color: _c(x),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 14,
              runSpacing: 4,
              children: [
                _legend(kOk, '20 MB/s üzeri'),
                _legend(kWarn, '5–20 MB/s'),
                _legend(kBad, '5 MB/s altı / zaman aşımı'),
              ],
            ),
            const SizedBox(height: 10),
            Text(m.verdict(), style: const TextStyle(fontSize: 13.5)),
          ],
          const SizedBox(height: 6),
          Theme(
            data: ThemeData(dividerColor: Colors.transparent),
            child: const ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: Text('Disk yavaşsa ne yapmalı', style: TextStyle(fontSize: 13.5)),
              childrenPadding: EdgeInsets.only(bottom: 8),
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '• Yavaş bölge çıkarsa: dosyayı Explorer ile aynı diskte başka bir klasöre '
                    'kopyalayın veya SSD\'ye taşıyın (parçalanmayı giderir).\n'
                    '• Zayıf sektör şüphesi: yedek aldıktan sonra yönetici CMD\'de '
                    '"chkdsk D: /r" çalıştırın (uzun sürer).\n'
                    '• Hepsi yavaşsa: Görev Yöneticisi > Disk. Etkin süre %100, aktarım KB/s ise '
                    'Kaynak İzleyicisi > Disk sekmesinden diski kullanan işlemi bulun.\n'
                    '• "Önbelleksiz okuma" anahtarını açıp haritayı tekrar çalıştırın ve karşılaştırın.\n'
                    '• Okunamayan veya 30 sn üzeri parça hatası alırsanız "Kurtarma modu"nu açın.',
                    style: TextStyle(fontSize: 12.5, color: kMuted),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
