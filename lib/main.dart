import 'package:flutter/material.dart';

import 'app_state.dart';
import 'models.dart';
import 'ui/home_page.dart';
import 'ui/log_page.dart';
import 'ui/theme.dart';
import 'ui/transfers_page.dart';

final navKey = GlobalKey<NavigatorState>();
final messengerKey = GlobalKey<ScaffoldMessengerState>();

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final state = AppState();
  state.onMessage = (m) => messengerKey.currentState?.showSnackBar(SnackBar(content: Text(m)));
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
        scaffoldMessengerKey: messengerKey,
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        home: Shell(state),
      );
}

class Shell extends StatefulWidget {
  const Shell(this.s, {super.key});
  final AppState s;

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int _i = 0;

  static const _labels = ['Cihazlar', 'Gönderme', 'Alma', 'Günlük'];
  static const _icons = [
    Icons.devices_rounded,
    Icons.upload_rounded,
    Icons.download_rounded,
    Icons.receipt_long_rounded,
  ];

  Widget _icon(int i) {
    final s = widget.s;
    final n = i == 1 ? s.openCount(false) : (i == 2 ? s.openCount(true) : 0);
    final ic = Icon(_icons[i]);
    return n > 0 ? Badge(label: Text('$n'), child: ic) : ic;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.s,
      builder: (context, _) {
        final s = widget.s;
        if (!s.ready) {
          return const Scaffold(body: Center(child: CircularProgressIndicator()));
        }
        final pages = <Widget>[
          HomePage(s),
          TransfersPage(s, incoming: false),
          TransfersPage(s, incoming: true),
          LogPage(s),
        ];
        final body = Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 980),
            child: IndexedStack(index: _i, children: pages),
          ),
        );
        final appBar = AppBar(
          title: Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  gradient: const LinearGradient(colors: [kAccent, kInfo]),
                ),
                child: const Icon(Icons.bolt_rounded, color: Colors.black, size: 20),
              ),
              const SizedBox(width: 10),
              const Text('Zero-Lan', style: TextStyle(fontWeight: FontWeight.w800)),
            ],
          ),
        );
        final wide = MediaQuery.sizeOf(context).width >= 820;
        if (wide) {
          return Scaffold(
            appBar: appBar,
            body: Row(
              children: [
                NavigationRail(
                  selectedIndex: _i,
                  labelType: NavigationRailLabelType.all,
                  onDestinationSelected: (v) => setState(() => _i = v),
                  destinations: [
                    for (var i = 0; i < 4; i++)
                      NavigationRailDestination(icon: _icon(i), label: Text(_labels[i])),
                  ],
                ),
                const VerticalDivider(width: 1),
                Expanded(child: body),
              ],
            ),
          );
        }
        return Scaffold(
          appBar: appBar,
          body: body,
          bottomNavigationBar: NavigationBar(
            selectedIndex: _i,
            onDestinationSelected: (v) => setState(() => _i = v),
            destinations: [
              for (var i = 0; i < 4; i++)
                NavigationDestination(icon: _icon(i), label: _labels[i]),
            ],
          ),
        );
      },
    );
  }
}
