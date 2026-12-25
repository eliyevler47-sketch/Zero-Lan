import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../models.dart';
import 'theme.dart';

/// Üzerine gelince bulanır, çekince düzelir, tıklayınca gizlenir (tekrar tıkla: aç).
class PrivacyText extends StatefulWidget {
  const PrivacyText(this.text, {super.key, this.style});
  final String text;
  final TextStyle? style;

  @override
  State<PrivacyText> createState() => _PrivacyTextState();
}

class _PrivacyTextState extends State<PrivacyText> {
  bool _hover = false;
  bool _hidden = false;

  @override
  Widget build(BuildContext context) {
    final target = _hidden ? 9.0 : (_hover ? 6.0 : 0.0);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _hidden = !_hidden),
        child: Tooltip(
          message: _hidden ? 'Göstermek için tıkla' : 'Gizlemek için tıkla',
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: target),
            duration: const Duration(milliseconds: 160),
            builder: (context, v, _) {
              final t = Text(widget.text, style: widget.style);
              if (v < 0.1) return t;
              return ImageFiltered(
                imageFilter: ImageFilter.blur(sigmaX: v, sigmaY: v, tileMode: TileMode.decal),
                child: t,
              );
            },
          ),
        ),
      ),
    );
  }
}

class StatusChip extends StatelessWidget {
  const StatusChip(this.label, this.color, {super.key});
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: color.withAlpha(35),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(label,
            style: TextStyle(fontSize: 11.5, color: color, fontWeight: FontWeight.w600)),
      );
}

IconData fileIcon(String name) {
  final e = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  if (const {'mp4', 'mkv', 'avi', 'mov', 'wmv', 'webm', 'm4v', '3gp'}.contains(e)) {
    return Icons.movie_rounded;
  }
  if (const {'jpg', 'jpeg', 'png', 'gif', 'webp', 'heic', 'bmp'}.contains(e)) {
    return Icons.image_rounded;
  }
  if (const {'mp3', 'wav', 'flac', 'm4a', 'ogg', 'aac'}.contains(e)) {
    return Icons.audiotrack_rounded;
  }
  if (const {'zip', 'rar', '7z', 'tar', 'gz', 'iso'}.contains(e)) {
    return Icons.folder_zip_rounded;
  }
  if (const {'pdf', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'txt'}.contains(e)) {
    return Icons.description_rounded;
  }
  if (e == 'apk') return Icons.android_rounded;
  return Icons.insert_drive_file_rounded;
}

Color stateColor(Transfer t) => switch (t.state) {
      TState.active => kAccent,
      TState.retrying => kWarn,
      TState.waiting => kInfo,
      TState.queued => kMuted,
      TState.paused => kInfo,
      TState.done => kOk,
      TState.failed => kBad,
      TState.canceled => kMuted,
    };

String stateLabel(Transfer t) => switch (t.state) {
      TState.active => t.incoming ? 'Alınıyor' : 'Gönderiliyor',
      TState.retrying => 'Yeniden bağlanıyor',
      TState.waiting => 'Bekliyor',
      TState.queued => 'Sırada',
      TState.paused => 'Duraklatıldı',
      TState.done => t.incoming ? 'İndirildi' : 'Gönderildi',
      TState.failed => 'Hata',
      TState.canceled => 'İptal edildi',
    };

class TransferCard extends StatelessWidget {
  const TransferCard({
    super.key,
    required this.t,
    required this.onPause,
    required this.onResume,
    required this.onCancel,
    required this.onRemove,
  });

  final Transfer t;
  final VoidCallback onPause, onResume, onCancel, onRemove;

  Widget _btn(IconData i, String tip, VoidCallback f) =>
      IconButton(icon: Icon(i), tooltip: tip, onPressed: f, visualDensity: VisualDensity.compact);

  Widget _stat(IconData i, String text) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(i, size: 14, color: kMuted),
          const SizedBox(width: 4),
          Text(text, style: const TextStyle(fontSize: 12.5, color: kMuted)),
        ],
      );

  List<Widget> _actions() {
    final a = <Widget>[];
    if (!t.incoming) {
      if (t.state == TState.active ||
          t.state == TState.retrying ||
          t.state == TState.waiting ||
          t.state == TState.queued) {
        a.add(_btn(Icons.pause_rounded, 'Duraklat', onPause));
      }
      if (t.state == TState.paused) {
        a.add(_btn(Icons.play_arrow_rounded, 'Devam et', onResume));
      }
    }
    if (!t.finished) {
      a.add(_btn(Icons.close_rounded, 'İptal', onCancel));
    } else {
      if (Platform.isWindows &&
          t.incoming &&
          t.state == TState.done &&
          t.savedPath != null) {
        a.add(_btn(Icons.folder_open_rounded, 'Konumu aç', () {
          Process.start('explorer.exe', ['/select,', t.savedPath!]);
        }));
      }
      a.add(_btn(Icons.delete_outline_rounded, 'Listeden kaldır', onRemove));
    }
    return a;
  }

  @override
  Widget build(BuildContext context) {
    final c = stateColor(t);
    final open = !t.finished;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: cardDecoration(border: t.state == TState.active ? c.withAlpha(110) : null),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: c.withAlpha(30),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(fileIcon(t.name), color: c),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(t.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Icon(t.incoming ? Icons.south_west_rounded : Icons.north_east_rounded,
                            size: 14, color: kMuted),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(t.peerName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12.5, color: kMuted)),
                        ),
                        const SizedBox(width: 8),
                        StatusChip(stateLabel(t), c),
                      ],
                    ),
                  ],
                ),
              ),
              ..._actions(),
            ],
          ),
          if (open) ...[
            const SizedBox(height: 12),
            LinearProgressIndicator(
              value: t.progress,
              minHeight: 8,
              borderRadius: BorderRadius.circular(8),
              color: c,
              backgroundColor: c.withAlpha(40),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 16,
              runSpacing: 4,
              children: [
                Text('%${(t.progress * 100).toStringAsFixed(1)}',
                    style: TextStyle(fontSize: 12.5, color: c, fontWeight: FontWeight.w700)),
                _stat(Icons.data_usage_rounded, '${fmtBytes(t.done)} / ${fmtBytes(t.size)}'),
                _stat(Icons.speed_rounded, '${fmtBytes(t.speed)}/sn'),
                _stat(Icons.timer_outlined, 'Kalan: ${t.etaText}'),
              ],
            ),
            if (t.note.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(t.note,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: kMuted)),
              ),
          ] else ...[
            const SizedBox(height: 8),
            Text(
              t.state == TState.done && t.savedPath != null
                  ? '${fmtBytes(t.size)} • ${t.savedPath}'
                  : '${fmtBytes(t.size)} • ${t.note}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: kMuted),
            ),
          ],
        ],
      ),
    );
  }
}
