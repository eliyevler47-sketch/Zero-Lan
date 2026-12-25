import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models.dart';
import 'theme.dart';
import 'widgets.dart';

class TransfersPage extends StatefulWidget {
  const TransfersPage(this.s, {super.key, required this.incoming});
  final AppState s;
  final bool incoming;

  @override
  State<TransfersPage> createState() => _TransfersPageState();
}

class _TransfersPageState extends State<TransfersPage> {
  TFilter _f = TFilter.all;

  String _label(TFilter f) => switch (f) {
        TFilter.all => 'Tümü',
        TFilter.running => 'Devam eden',
        TFilter.completed => widget.incoming ? 'İndirilenler' : 'Gönderilenler',
        TFilter.stopped => 'İptal / hatalı',
      };

  @override
  Widget build(BuildContext context) {
    final s = widget.s;
    final inc = widget.incoming;
    final list = s.listFor(inc, _f);
    final active = s.transfers.where((t) => t.incoming == inc && t.state == TState.active).length;
    final queued = s.transfers
        .where((t) => t.incoming == inc && (t.state == TState.queued || t.state == TState.waiting))
        .length;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: cardDecoration(),
          child: Row(
            children: [
              Icon(inc ? Icons.download_rounded : Icons.upload_rounded, color: kAccent),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(inc ? 'Alma' : 'Gönderme',
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 2),
                    Text('Aktif: $active  •  Sırada/bekleyen: $queued  •  Hız: ${fmtBytes(s.totalSpeed(inc))}/sn',
                        style: const TextStyle(color: kMuted, fontSize: 12.5)),
                  ],
                ),
              ),
              TextButton.icon(
                onPressed: () => s.clearFinished(inc),
                icon: const Icon(Icons.cleaning_services_rounded, size: 18),
                label: const Text('Temizle'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final f in TFilter.values)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text('${_label(f)} (${s.listFor(inc, f).length})'),
                    selected: _f == f,
                    onSelected: (_) => setState(() => _f = f),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (list.isEmpty)
          const Padding(
            padding: EdgeInsets.all(36),
            child: Center(
              child: Text('Bu bölümde transfer yok', style: TextStyle(color: kMuted)),
            ),
          ),
        for (final t in list)
          TransferCard(
            key: ValueKey(t.id + t.createdAt.microsecondsSinceEpoch.toString()),
            t: t,
            onPause: () => s.pauseTransfer(t),
            onResume: () => s.resumeTransfer(t),
            onCancel: () => s.cancelTransfer(t),
            onRemove: () => s.removeTransfer(t),
          ),
      ],
    );
  }
}
