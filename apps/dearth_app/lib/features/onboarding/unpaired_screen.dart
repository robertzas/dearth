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
    if (_busy) return;
    // It leaves this household's screens for onboarding: a grown-up's call.
    // The token is revoked, so verify against local PIN hashes only; restricted
    // roles have no hashes and use the hold path below.
    if (!await ensureGrownUp(context, ref, reason: 'Pairing again needs a grown-up', localOnly: true)) return;
    await _finishPairAgain();
  }

  Future<void> _pairAgainHeld() async {
    if (_busy) return;
    await _finishPairAgain(erase: true);
  }

  Future<void> _finishPairAgain({bool erase = false}) async {
    if (!mounted) return;
    setState(() => _busy = true);
    try {
      await ref.read(sessionProvider.notifier).pairAgain(erase: erase);
    } on Object {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final hub = Uri.tryParse(ref.watch(sessionProvider.select((s) => s.hubUrl)) ?? '')?.authority;
    final restricted = ref.watch(pinHashesHiddenProvider);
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
                  message: restricted
                      ? '$who no longer knows this $thing: it was removed from Hub & devices, '
                          'or the Hub was set up again. Restricted displays don’t keep a grown-up PIN here, '
                          'so hold the button below as a grown-up to erase the local copy and pair it again; the family’s data comes back from the Hub.'
                      : '$who no longer knows this $thing: it was removed from Hub & devices, '
                          'or the Hub was set up again. Pair it again to carry on; the family’s data comes back from the Hub.',
                  action: restricted
                      ? Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'This display’s restricted role keeps no PIN on the device.',
                              style: t.text.caption,
                              textAlign: TextAlign.center,
                            ),
                            SizedBox(height: t.space.md),
                            DHoldToActivate(
                              id: 'unpaired.hold',
                              semanticLabel: 'Hold for 3 seconds to erase this display and pair it again',
                              ringColor: t.colors.danger,
                              onActivated: _pairAgainHeld,
                              child: Container(
                                padding: EdgeInsets.symmetric(horizontal: t.space.lg, vertical: t.space.md),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(color: t.colors.danger, borderRadius: t.radius.pill),
                                child: Text(
                                  _busy ? 'Pairing…' : 'Hold to erase and pair again',
                                  style: t.text.label.copyWith(color: t.colors.onDanger, fontWeight: FontWeight.w800),
                                ),
                              ),
                            ),
                          ],
                        )
                      : DButton(label: 'Pair again', id: 'unpaired.pair', size: DButtonSize.lg, busy: _busy, onPressed: _busy ? null : _pairAgain),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
