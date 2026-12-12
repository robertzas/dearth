import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/grown_up.dart';
import '../../core/providers.dart';

/// The Hub turned this device's token away (SPEC §9.2): it was removed from
/// Hub & devices, or the Hub was set up again. Every Hub call would fail, so
/// instead of each button showing the Hub's error the app says it once here,
/// with the one way forward: pair again (Hub address, name and role kept).
class UnpairedScreen extends ConsumerStatefulWidget {
  const UnpairedScreen({super.key});

  @override
  ConsumerState<UnpairedScreen> createState() => _UnpairedScreenState();
}

class _UnpairedScreenState extends ConsumerState<UnpairedScreen> {
  bool _busy = false;

  Future<void> _pairAgain() async {
    // It leaves this household's screens for onboarding: a grown-up's call.
    if (!await ensureGrownUp(context, ref, reason: 'Pairing again needs a grown-up')) return;
    if (!mounted) return;
    setState(() => _busy = true);
    await ref.read(sessionProvider.notifier).pairAgain();
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final hub = Uri.tryParse(ref.watch(sessionProvider.select((s) => s.hubUrl)) ?? '')?.authority;
    const thing = kIsWeb ? 'browser' : 'device';
    final who = hub == null || hub.isEmpty ? 'The Hub' : 'The Hub at $hub';
    return screenTid(
      'screen.unpaired',
      Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: EdgeInsets.all(t.space.xl),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: 640 * t.scale),
                child: DEmptyState(
                  id: 'unpaired',
                  emoji: '🔌',
                  title: 'This $thing isn’t paired with the Hub anymore',
                  message: '$who no longer knows this $thing: it was removed from Hub & devices, '
                      'or the Hub was set up again. Pair it again to carry on; the family’s data comes back from the Hub.',
                  action: DButton(label: 'Pair again', id: 'unpaired.pair', size: DButtonSize.lg, busy: _busy, onPressed: _busy ? null : _pairAgain),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
