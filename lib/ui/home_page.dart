import 'dart:io';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models.dart';
import 'diag_card.dart';
import 'theme.dart';
import 'widgets.dart';

class HomePage extends StatelessWidget {
  const HomePage(this.s, {super.key});
  final AppState s;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
      children: [
        _selfCard(context),
        const SizedBox(height: 18),
        Row(
          children: [
            const Expanded(
              child: Text('Cihazlar',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            ),
            OutlinedButton.icon(
              onPressed: () => _addIp(context),
              icon: const Icon(Icons.add_rounded),
              label: const Text('IP ile ekle'),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (s.peers.isEmpty)
          Container(
            padding: const EdgeInsets.all(22),
            decoration: cardDecoration(),
            child: const Column(
              children: [
                Icon(Icons.wifi_find_rounded, size: 34, color: kMuted),
                SizedBox(height: 8),
                Text('Cihaz aranıyor…', style: TextStyle(fontWeight: FontWeight.w600)),
                SizedBox(height: 4),
                Text('Diğer cihazda Zero-Lan açık ve aynı ağda olmalı. Bulunamazsa "IP ile ekle" kullanın.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: kMuted, fontSize: 13)),
              ],
            ),
          ),
        for (final p in s.peers.values) _peerCard(p),
        const SizedBox(height: 18),
        FilledButton.icon(
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: 18),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          ),
          onPressed: s.selected == null ? null : s.pickAndSend,
          icon: const Icon(Icons.upload_file_rounded),
          label: Text(
            s.selected == null
                ? 'Önce bir cihaz seçin'
                : 'Dosya seç ve ${s.selected!.name} cihazına gönder',
          ),
        ),
        const SizedBox(height: 18),
        DiagCard(s),
      ],
    );
  }

  Widget _selfCard(BuildContext context) {
    final android = Platform.isAndroid;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: kAccent.withAlpha(30),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(android ? Icons.smartphone_rounded : Icons.computer_rounded,
                    color: kAccent),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(s.selfName,
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 2),
                    const Row(
                      children: [
                        Icon(Icons.circle, size: 9, color: kOk),
                        SizedBox(width: 6),
                        Text('Alıcı açık', style: TextStyle(color: kMuted, fontSize: 12.5)),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              const Icon(Icons.lan_outlined, size: 16, color: kMuted),
              const SizedBox(width: 8),
              Flexible(
                child: PrivacyText(
                  'IP: ${s.ips.isEmpty ? '-' : s.ips.join('  ·  ')}     Port: $kPort',
                  style: const TextStyle(fontSize: 13.5),
                ),
              ),
            ],
          ),
          if (s.status != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(s.status!, style: const TextStyle(color: kBad, fontSize: 12.5)),
            ),
          const Divider(height: 26),
          Row(
            children: [
              const Icon(Icons.folder_rounded, size: 18, color: kWarn),
              const SizedBox(width: 8),
              Expanded(
                child: Text(s.receiveDir,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13)),
              ),
              TextButton(onPressed: s.chooseFolder, child: const Text('Değiştir')),
              if (s.hasCustomFolder)
                IconButton(
                  tooltip: 'Varsayılana dön',
                  icon: const Icon(Icons.restart_alt_rounded, size: 20),
                  onPressed: s.resetFolder,
                ),
            ],
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Gelen dosyaları otomatik kabul et'),
            value: s.autoAccept,
            onChanged: s.setAutoAccept,
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Kurtarma modu'),
            subtitle: const Text(
                'Okunamayan veya 30 sn üzeri 64 KB\'lık parçalar sıfırla doldurulup atlanır; dosya o noktada bozuk olabilir.',
                style: TextStyle(fontSize: 12, color: kMuted)),
            value: s.rescueMode,
            onChanged: s.setRescueMode,
          ),
          if (Platform.isWindows)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Önbelleksiz okuma (deneysel)'),
              subtitle: const Text(
                  'Büyük dosyalarda Windows önbelleğini kullanmaz. Açılışta doğrulanır, olmazsa normal okumaya döner.',
                  style: TextStyle(fontSize: 12, color: kMuted)),
              value: s.unbuffered,
              onChanged: s.setUnbuffered,
            ),
          Row(
            children: [
              const Icon(Icons.speed_rounded, size: 18, color: kMuted),
              const SizedBox(width: 8),
              const Expanded(child: Text('Gönderme hız sınırı')),
              DropdownButton<int>(
                value: s.speedLimitMB,
                underline: const SizedBox.shrink(),
                items: const [
                  DropdownMenuItem(value: 0, child: Text('Sınırsız')),
                  DropdownMenuItem(value: 10, child: Text('10 MB/s')),
                  DropdownMenuItem(value: 8, child: Text('8 MB/s')),
                  DropdownMenuItem(value: 6, child: Text('6 MB/s')),
                  DropdownMenuItem(value: 4, child: Text('4 MB/s')),
                  DropdownMenuItem(value: 2, child: Text('2 MB/s')),
                ],
                onChanged: (v) => s.setSpeedLimit(v ?? 0),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _peerCard(Peer p) {
    final sel = s.selected?.id == p.id;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: () {
          s.selected = p;
          s.changed();
        },
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: cardDecoration(border: sel ? kAccent : null),
          child: Row(
            children: [
              Icon(p.platform == 'android' ? Icons.smartphone_rounded : Icons.computer_rounded,
                  color: sel ? kAccent : kMuted),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(p.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    PrivacyText('${p.ip}:${p.port}',
                        style: const TextStyle(color: kMuted, fontSize: 12.5)),
                  ],
                ),
              ),
              if (sel) const Icon(Icons.check_circle_rounded, color: kAccent),
            ],
          ),
        ),
      ),
    );
  }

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
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Vazgeç')),
          FilledButton(onPressed: () => Navigator.pop(c, ctrl.text), child: const Text('Ekle')),
        ],
      ),
    );
    if (ip == null || ip.trim().isEmpty) return;
    final err = await s.addManualPeer(ip);
    if (err != null) s.message(err);
  }
}
