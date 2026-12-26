import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import 'theme.dart';

class LogPage extends StatefulWidget {
  const LogPage(this.s, {super.key});
  final AppState s;

  @override
  State<LogPage> createState() => _LogPageState();
}

class _LogPageState extends State<LogPage> {
  static const _sizes = [2048, 4096, 6144, 8192];
  int _netMb = 6144;
  int _streams = 1;
  int _diskMb = 6144;

  Widget _sizeDrop(int v, ValueChanged<int> on) => DropdownButton<int>(
        value: v,
        underline: const SizedBox.shrink(),
        items: [
          for (final m in _sizes) DropdownMenuItem(value: m, child: Text('${m ~/ 1024} GB')),
        ],
        onChanged: (x) {
          if (x != null) on(x);
        },
      );

  Widget _hint(String t) => Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 2),
        child: Text(t, style: const TextStyle(color: kMuted, fontSize: 12.5)),
      );

  Widget _diagCard(AppState s) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      decoration: cardDecoration(),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          leading: const Icon(Icons.bug_report_rounded, color: kAccent),
          title: const Text('Teşhis ve testler', style: TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(
            s.testBusy || s.testInfo.isNotEmpty ? s.testInfo : 'Takılmanın nedenini bulmak için',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: kMuted, fontSize: 12.5),
          ),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _hint('1) Ağ testi: PC\'den çalıştırın (PC → seçili cihaz). Disk ve dosya kullanmaz. '
                'Hız zamanla çöküyorsa sorun ağdadır.'),
            Wrap(
              spacing: 10,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _sizeDrop(_netMb, (v) => setState(() => _netMb = v)),
                DropdownButton<int>(
                  value: _streams,
                  underline: const SizedBox.shrink(),
                  items: const [
                    DropdownMenuItem(value: 1, child: Text('1 akış')),
                    DropdownMenuItem(value: 4, child: Text('4 akış')),
                  ],
                  onChanged: (v) => setState(() => _streams = v ?? 1),
                ),
                FilledButton(
                  onPressed: s.testBusy ? null : () => s.runNetTest(_netMb, _streams),
                  child: const Text('Ağ testi'),
                ),
              ],
            ),
            _hint('2) Disk yazma testi: TELEFONDA çalıştırın. Kayıt klasörüne yazma hızını ölçer.'),
            Wrap(
              spacing: 10,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _sizeDrop(_diskMb, (v) => setState(() => _diskMb = v)),
                FilledButton(
                  onPressed: s.testBusy ? null : () => s.runDiskTest(_diskMb),
                  child: const Text('Disk yazma testi'),
                ),
              ],
            ),
            _hint('3) Dosya okuma testi: PC\'de, gönderdiğiniz büyük dosyayı seçin.'),
            Wrap(
              spacing: 10,
              runSpacing: 4,
              children: [
                FilledButton(
                  onPressed: s.testBusy ? null : s.runReadTest,
                  child: const Text('Dosya okuma testi'),
                ),
                OutlinedButton(onPressed: s.logSystem, child: const Text('Sistem bilgisi')),
                if (s.testBusy)
                  OutlinedButton(onPressed: s.testStop, child: const Text('Durdur')),
              ],
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Aktarım sırasında ekranı açık tut'),
              value: s.keepScreenOn,
              onChanged: s.setKeepScreen,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.s;
    final lines = s.logs.reversed.toList();
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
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
        ),
        SliverToBoxAdapter(child: _diagCard(s)),
        if (lines.isEmpty)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.all(36),
              child: Center(child: Text('Kayıt yok', style: TextStyle(color: kMuted))),
            ),
          ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, i) => Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: SelectableText(
                  lines[i],
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5),
                ),
              ),
              childCount: lines.length,
            ),
          ),
        ),
      ],
    );
  }
}
