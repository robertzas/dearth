import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../core/providers.dart';

/// Multi-tap storm overlay state (SPEC §11.10 rule 3).
class LittleHandsController extends Notifier<bool> {
  @override
  bool build() => false;
  void show() => state = true;
  void dismiss() => state = false;
}

final littleHandsProvider = NotifierProvider<LittleHandsController, bool>(LittleHandsController.new);

/// Production enables the tap-storm detector; E2E and demo sessions turn it
/// off so rapid scripted taps don't trigger it (tests override this provider).
final tapStormEnabledProvider = Provider<bool>((ref) => !ref.watch(envProvider).e2e);

/// A gentle "Little hands detected 🐣" overlay offering the Toybox instead of
/// triggering anything underneath (SPEC §11.10).
class LittleHandsLayer extends ConsumerWidget {
  const LittleHandsLayer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    return BlockSemantics(
      child: Semantics(
        container: true,
        scopesRoute: true,
        namesRoute: true,
        explicitChildNodes: true,
        label: 'Little hands detected',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {},
          child: Material(
            type: MaterialType.transparency,
            child: ColoredBox(
              color: t.colors.surface,
              child: SafeArea(
                child: Center(
                  child: Padding(
                    padding: EdgeInsets.all(t.space.xl),
                    child: DEmptyState(
                      id: 'littlehands',
                      emoji: '🐣',
                      title: 'Little hands detected',
                      message: 'Shall we play in the Toybox instead?',
                      action: Wrap(
                        alignment: WrapAlignment.center,
                        spacing: t.space.sm,
                        runSpacing: t.space.sm,
                        children: [
                          DButton(
                            label: 'Keep going',
                            id: 'littlehands.dismiss',
                            tone: DButtonTone.ghost,
                            onPressed: () => ref.read(littleHandsProvider.notifier).dismiss(),
                          ),
                          DButton(
                            label: 'Open the Toybox',
                            emoji: '🧸',
                            id: 'littlehands.toybox',
                            onPressed: () {
                              ref.read(littleHandsProvider.notifier).dismiss();
                              context.go('/toybox');
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
