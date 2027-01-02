import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/errors.dart';

/// Shown instead of a black/splash screen when startup fails before the app
/// can render (corrupt database, failed migration, storage plugin error): an
/// on-device diagnosis with retry, diagnostics copy, and a clearly destructive
/// grown-up-guarded start-over path (OPS-5).
class BootErrorApp extends StatefulWidget {
  const BootErrorApp({super.key, required this.error, required this.stack, this.onRetry, this.onReset, this.lastError});
  final Object error;
  final StackTrace stack;
  final String? lastError;
  final Future<void> Function()? onRetry;
  final Future<void> Function()? onReset;

  @override
  State<BootErrorApp> createState() => _BootErrorAppState();
}

class _BootErrorAppState extends State<BootErrorApp> {
  String? _note;
  bool _busy = false;

  ThemeData get _theme => buildThemeData(DTheme(colors: DColors.light, scale: 1, displayClass: DisplayClass.tablet, policy: TierPolicy.of(PerfTier.t2)));

  Future<void> _retry() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.onRetry?.call();
    } on Object catch (e) {
      if (mounted) setState(() => _note = 'Still failing: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copy() async {
    final text = 'Dearth startup failed: ${widget.error}\n\n${widget.stack}\n\nRecent errors:\n${recentErrorsText()}';
    await Clipboard.setData(ClipboardData(text: text.length > 8000 ? text.substring(0, 8000) : text));
    if (mounted) setState(() => _note = 'Diagnostics copied');
  }

  /// [context] is below the MaterialApp's Navigator (a Builder), so the
  /// dialog has Material localizations even though this screen is shown
  /// before the main app mounts.
  Future<void> _reset(BuildContext context) async {
    if (_busy) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) {
        final t = DTheme.of(dialog);
        return AlertDialog(
          title: const Text('Start over?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'This erases this device’s local copy and pairing. Do this only as a grown-up, after trying again or copying diagnostics. '
                'When the database itself is broken a PIN can’t be checked here, so confirm with a 3-second hold.',
              ),
              SizedBox(height: t.space.lg),
              DHoldToActivate(
                id: 'boot.reset.hold',
                semanticLabel: 'Hold for 3 seconds to erase this device and start over',
                ringColor: t.colors.danger,
                onActivated: () => Navigator.of(dialog).pop(true),
                child: Container(
                  padding: EdgeInsets.symmetric(horizontal: t.space.lg, vertical: t.space.md),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: t.colors.danger, borderRadius: t.radius.pill),
                  child: Text('Hold to erase and start over', style: t.text.label.copyWith(color: t.colors.onDanger, fontWeight: FontWeight.w800)),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialog).pop(false), child: const Text('Cancel')),
          ],
        );
      },
    );
    if (ok != true || _busy) return;
    setState(() => _busy = true);
    try {
      await widget.onReset?.call();
    } on Object catch (e) {
      if (mounted) setState(() => _note = 'Couldn’t start over: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme(colors: DColors.light, scale: 1, displayClass: DisplayClass.tablet, policy: TierPolicy.of(PerfTier.t2));
    return MaterialApp(
      title: 'Dearth',
      debugShowCheckedModeBanner: false,
      theme: _theme,
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en', 'US'), Locale('en')],
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Dearth couldn’t start', style: t.text.h1, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    Text('The local data could not be opened. Your Hub copy (if any) is safe; try again, or start over on this device.',
                        style: t.text.body.copyWith(color: t.colors.inkSecondary), textAlign: TextAlign.center),
                    const SizedBox(height: 16),
                    Text('${widget.error}', style: t.text.caption, textAlign: TextAlign.center),
                    if (widget.lastError != null) ...[
                      const SizedBox(height: 8),
                      Text('Previous failure: ${widget.lastError!.split('\n').first}', style: t.text.caption, textAlign: TextAlign.center),
                    ],
                    if (_note != null) ...[const SizedBox(height: 8), Text(_note!, style: t.text.label, textAlign: TextAlign.center)],
                    const SizedBox(height: 20),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        FilledButton(onPressed: _busy ? null : _retry, child: const Text('Try again')),
                        OutlinedButton(onPressed: _busy ? null : _copy, child: const Text('Copy diagnostics')),
                        TextButton(onPressed: _busy ? null : () => _reset(context), child: const Text('Start over / re-pair')),
                      ],
                    ),
                    const SizedBox(height: 24),
                    Text('Recent errors (also sent to the Hub):\n${recentErrorsText()}', style: t.text.caption),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
