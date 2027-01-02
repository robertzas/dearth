import 'dart:async';

import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/grown_up.dart';

/// The way out of a full-screen kid surface (SPEC §11.10.6): hold for 3 s,
/// then a fresh grown-up PIN. A tap does nothing, and a cached unlock doesn't
/// let little hands leave a board, routine or the sticker book.
class KidExitButton extends ConsumerWidget {
  const KidExitButton({super.key, required this.id, required this.reason, required this.onExit});

  final String id;
  final String reason;
  final VoidCallback onExit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final size = t.space.touchDense;
    return DHoldToActivate(
      id: id,
      semanticLabel: 'Close. Hold for a grown-up',
      onActivated: () => unawaited(() async {
        if (!await ensureGrownUp(context, ref, reason: reason, freshPin: true)) return;
        if (!context.mounted) return;
        onExit();
      }()),
      child: SizedBox.square(
        dimension: size,
        child: Icon(Icons.close_rounded, size: size * 0.5, color: t.colors.inkSecondary),
      ),
    );
  }
}
