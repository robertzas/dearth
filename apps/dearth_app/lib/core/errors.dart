
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// Recent errors for diagnostics and Hub telemetry (SPEC FR-ADM-03).
final List<String> recentErrors = [];

/// Records a diagnostic line in the bounded ring buffer (sent with telemetry
/// and shown on the boot error screen); never throws.
void recordError(String summary, Object error, [StackTrace? stack]) => _record(summary, error, stack);

void _record(String summary, Object error, StackTrace? stack) {
  final raw = '$summary: $error';
  final line = raw.length > 300 ? raw.substring(0, 300) : raw;
  recentErrors.add(line);
  if (recentErrors.length > 20) recentErrors.removeAt(0);
  // Release builds print nothing by default; displays must leave a trail.
  debugPrint('Dearth error — $line\n${stack ?? ''}');
}

String recentErrorsText() => recentErrors.isEmpty ? '(no recent errors)' : recentErrors.map((e) => '• $e').join('\n');

/// Installs global error handlers: everything is logged, nothing crashes the
/// shell, and a failed widget shows a calm "hiccup" card (SPEC §15.4).
void installErrorHandling() {
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    _record(details.context?.toDescription() ?? 'Flutter error', details.exception, details.stack);
    if (kDebugMode) previous?.call(details);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    _record('Uncaught', error, stack);
    return true;
  };
  ErrorWidget.builder = (details) => const _HiccupCard();
}

/// A failed subtree's calm replacement. It deliberately has no "Try again"
/// button: ErrorWidget.builder swaps only this leaf, so a local setState could
/// never rebuild the widget that threw; the next navigation or sync change
/// mounts it afresh.
class _HiccupCard extends StatelessWidget {
  const _HiccupCard();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(16),
        child: Text('This part hiccuped 🙈', textAlign: TextAlign.center, style: TextStyle(fontSize: 18, color: Color(0xFF8C8794))),
      ),
    );
  }
}


