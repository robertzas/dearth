import 'dart:async';
import 'dart:convert';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../app/grown_up.dart';
import '../../app/router.dart';
import '../../core/env.dart';
import '../../core/providers.dart';
import '../../core/solo/built_in_hub.dart';
import '../../core/sync/hub_api.dart';
import '../photos/art_pack.dart';

enum _Step { welcome, connect, pairing, toybox, solo }

/// Builds the Hub client onboarding pairs with; tests override it to hold a
/// pairing-status response while the user cancels (M7).
final onboardingHubApiProvider = Provider<HubApi Function(Uri base)>((ref) => HubApi.new);

/// First run (SPEC FR-SET-01): connect to a Hub (pair), run on this device
/// alone with the Hub built into the app (SPEC §7.2 "Solo mode"), explore
/// the demo, or set the device up as just a kid's Toybox (§7.2 "Toybox
/// only").
class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key});

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  _Step _step = _Step.welcome;
  final _hub = TextEditingController();
  final _name = TextEditingController();
  final _password = TextEditingController();
  final _code = TextEditingController();
  final _kid = TextEditingController();
  final _grownUp = TextEditingController();
  final _pin = TextEditingController();
  final _family = TextEditingController();
  int? _age;
  String _role = DeviceRole.kitchen;
  double _diagonalIn = 27.0;
  String _orientation = 'auto';
  String _viewingDistance = 'room';
  bool _busy = false;
  String? _error;
  bool _originIsHub = false;

  /// This device was paired before and the Hub turned it away (SPEC §9.2):
  /// the form starts filled in with its Hub, name and role.
  bool _again = false;
  HubApi? _api;
  PairingTicket? _ticket;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    final env = ref.read(envProvider);
    final before = ref.read(sessionProvider);
    _again = before.hubUrl != null;
    _hub.text = env.hubUrl ?? before.hubUrl ?? AppEnv.webOrigin ?? '';
    if (_again) {
      _step = _Step.connect;
      _name.text = before.deviceName ?? '';
      _role = before.role;
    }
    _probeOrigin();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_name.text.isEmpty) {
      final phone = MediaQuery.sizeOf(context).shortestSide < 600;
      _name.text = phone ? 'My phone' : 'Kitchen display';
      if (!_again) _role = phone ? DeviceRole.personal : DeviceRole.kitchen;
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    _hub.dispose();
    _name.dispose();
    _password.dispose();
    _code.dispose();
    _kid.dispose();
    _grownUp.dispose();
    _pin.dispose();
    _family.dispose();
    _api?.close();
    super.dispose();
  }

  /// On web, the page is usually served by the Hub itself.
  Future<void> _probeOrigin() async {
    final origin = AppEnv.webOrigin;
    if (origin == null) return;
    final api = HubApi(Uri.parse(origin));
    try {
      final h = await api.health();
      if (mounted && h['ok'] == true) setState(() => _originIsHub = true);
    } on Object {
      // Not a Hub (dev server, static hosting).
    } finally {
      api.close();
    }
  }

  Future<void> _demo() async {
    setState(() => _busy = true);
    await ref.read(sessionProvider.notifier).startDemo(role: MediaQuery.sizeOf(context).shortestSide < 600 ? DeviceRole.personal : null);
  }

  Future<void> _startToybox() async {
    final kid = _kid.text.trim();
    final pin = _pin.text.trim();
    final problem = kid.isEmpty
        ? 'Enter the child’s name: the Toybox greets them by it, and the name games use it.'
        : _age == null
            ? 'Pick their age, so the games that suit them come first.'
            : !RegExp(r'^\d{4,6}$').hasMatch(pin)
                ? 'Choose a grown-up PIN of 4–6 digits: the Toybox settings ask for it.'
                : null;
    setState(() => _error = problem);
    if (problem != null) return;
    setState(() => _busy = true);
    await ref.read(sessionProvider.notifier).startToybox(kid: kid, age: _age!, pin: pin, grownUp: _grownUp.text);
  }

  Future<void> _startSolo() async {
    final family = _family.text.trim();
    final grownUp = _grownUp.text.trim();
    final pin = _pin.text.trim();
    final problem = family.isEmpty
        ? 'Name your household: it shows at the top of the screen.'
        : grownUp.isEmpty
            ? 'Enter your name: you are the first grown-up.'
            : !RegExp(r'^\d{4,6}$').hasMatch(pin)
                ? 'Choose a grown-up PIN of 4–6 digits: settings and approvals ask for it.'
                : null;
    setState(() => _error = problem);
    if (problem != null) return;
    setState(() => _busy = true);
    final name = _name.text.trim().isEmpty ? 'This display' : _name.text.trim();
    try {
      await ref.read(sessionProvider.notifier).startSolo(family: family, grownUp: grownUp, pin: pin, role: _role, deviceName: name);
      if (!mounted) return;
      await _saveCalibration();
      if (!mounted) return;
      // Unlock grown-up mode as the adult who just set this PIN: settings is
      // routed to next and must open for them, not ask for the same PIN.
      try {
        await ref.read(builtInHubProvider.future);
        await ref.read(grownUpProvider.notifier).unlock(pin);
      } on Object {
        // Settings can still ask for the PIN if unlocking raced startup.
      }
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Dearth couldn’t start on this device: $e';
        });
      }
      return;
    }
    if (!mounted) return;
    // The forecast and sunrise need a place: that's the first thing to set.
    ref.read(routerProvider).go('/settings/household');
    ref.read(toastProvider).show('Now add where you live, for the weather', emoji: '📍');
  }

  Future<void> _connect() async {
    final base = HubApi.parseBase(_hub.text);
    if (base == null) {
      setState(() => _error = 'Enter the Hub’s address, like 10.0.1.20:8080');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final api = ref.read(onboardingHubApiProvider)(base);
    try {
      await api.health();
      final ticket = await api.startPairing(name: _name.text.trim().isEmpty ? 'Display' : _name.text.trim(), platform: AppEnv.platformName, role: _role);
      if (!mounted) {
        api.close();
        return;
      }
      _api?.close();
      _api = api;
      setState(() {
        _ticket = ticket;
        _step = _Step.pairing;
      });
      _poll?.cancel();
      _poll = Timer.periodic(const Duration(seconds: 2), (_) => _check());
      unawaited(_check());
    } on HubApiException catch (e) {
      api.close();
      if (mounted) setState(() => _error = e.friendly);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _check() async {
    final api = _api, ticket = _ticket;
    if (api == null || ticket == null) return;
    try {
      final r = await api.pairingStatus(ticket);
      // Cancel, a new connect, or leaving the screen makes this answer stale:
      // approving it would finish pairing and wipe the local copy (M7).
      if (!mounted || _step != _Step.pairing || !identical(_ticket, ticket)) return;
      if (r.approved) {
        _poll?.cancel();
        await _finish(api.base, r);
      } else if (r.status == 'expired' || r.status == 'unknown') {
        _poll?.cancel();
        if (mounted) setState(() => _error = 'That code expired. Start again.');
      }
    } on HubApiException {
      // Keep polling through blips.
    }
  }

  Future<void> _approveWithPassword() async {
    final api = _api, ticket = _ticket;
    if (api == null || ticket == null) return;
    // An empty field would reach the Hub as no credentials at all.
    if (_password.text.isEmpty) {
      setState(() => _error = 'Enter the Hub’s admin password first.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await api.approveWithPassword(_password.text, ticket.code, role: _role, name: _name.text.trim());
      await _check();
    } on HubApiException catch (e) {
      if (mounted) setState(() => _error = e.friendly);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _claim() async {
    final base = HubApi.parseBase(_hub.text);
    if (base == null || _code.text.trim().isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final api = ref.read(onboardingHubApiProvider)(base);
    try {
      final r = await api.claim(_code.text.trim(), platform: AppEnv.platformName, name: _name.text.trim());
      if (r.approved) await _finish(base, r);
    } on HubApiException catch (e) {
      if (mounted) setState(() => _error = e.friendly);
    } finally {
      api.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _finish(Uri base, PairResult r) async {
    await ref.read(sessionProvider.notifier).pairedWith(base, r, name: _name.text.trim());
    await _saveCalibration();
  }

  /// First-run calibration is kept until the device row arrives from the Hub,
  /// then applied once as direct device columns (FR-SET-01, UX-7).
  Future<void> _saveCalibration() async {
    if (_role != DeviceRole.kitchen) return;
    try {
      await ref.read(dbProvider).kvSet(
            'onboarding.calibration',
            jsonEncode({'diagonalIn': _diagonalIn, 'orientation': _orientation, 'viewingDistance': _viewingDistance}),
          );
    } on Object {
      // Best effort: Settings still has the same controls.
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final card = Container(
      constraints: BoxConstraints(maxWidth: 720 * t.scale),
      margin: EdgeInsets.all(t.space.lg),
      padding: EdgeInsets.all(t.isPhone ? t.space.lg : t.space.xxl),
      decoration: BoxDecoration(
        color: t.colors.surfaceRaised.withValues(alpha: 0.94),
        borderRadius: t.radius.sheet,
        boxShadow: t.elevation.e2,
      ),
      child: AnimatedSize(
        duration: t.motion(DMotion.standard),
        curve: DMotion.standardCurve,
        child: switch (_step) {
          _Step.welcome => _welcome(t),
          _Step.connect => _connectForm(t),
          _Step.pairing => _pairing(t),
          _Step.toybox => _toyboxForm(t),
          _Step.solo => _soloForm(t),
        },
      ),
    );
    return screenTid(
      'screen.onboarding',
      Scaffold(
        body: Stack(
          fit: StackFit.expand,
          children: [
            const ArtScene(0),
            SafeArea(child: Center(child: SingleChildScrollView(child: card))),
          ],
        ),
      ),
    );
  }

  Widget _welcome(DTheme t) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: 64 * t.scale,
                height: 64 * t.scale,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: t.colors.accent, borderRadius: t.radius.card),
                child: Text('D', style: t.text.h1.copyWith(color: t.colors.onAccent)),
              ),
              SizedBox(width: t.space.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Welcome to Dearth', style: t.text.h1),
                    Text('Your family’s calendar, meals, chores and photos — on your own hardware.', style: t.text.body.copyWith(color: t.colors.inkSecondary)),
                  ],
                ),
              ),
            ],
          ),
          SizedBox(height: t.space.xl),
          _OptionCard(
            id: 'onboarding.hub',
            emoji: '🏠',
            title: _originIsHub ? 'Connect to this Hub' : 'Connect to your Hub',
            subtitle: _originIsHub ? Uri.parse(_hub.text).authority : 'Sync with the Dearth Hub running at home',
            onTap: () => setState(() => _step = _Step.connect),
          ),
          if (BuiltInHub.supported) ...[
            SizedBox(height: t.space.md),
            _OptionCard(
              id: 'onboarding.solo',
              emoji: '📟',
              title: 'Run it on this device',
              subtitle: 'No Hub needed: this device keeps the family’s data. You can move to a Hub later.',
              onTap: _busy
                  ? null
                  : () => setState(() {
                        _step = _Step.solo;
                        _error = null;
                      }),
            ),
          ],
          SizedBox(height: t.space.md),
          _OptionCard(
            id: 'onboarding.demo',
            emoji: '🧪',
            title: 'Explore the demo',
            subtitle: 'A sample family, right on this device. Nothing leaves it.',
            busy: _busy,
            onTap: _busy ? null : _demo,
          ),
          SizedBox(height: t.space.md),
          _OptionCard(
            id: 'onboarding.toybox',
            emoji: '🧸',
            title: 'Just the Toybox',
            subtitle: 'Games for one child on this device. No Hub, no setup, works offline.',
            onTap: _busy
                ? null
                : () => setState(() {
                      _step = _Step.toybox;
                      _error = null;
                    }),
          ),
        ],
      );

  Widget _connectForm(DTheme t) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              DIconButton(icon: Icons.arrow_back_rounded, label: 'Back', tone: DButtonTone.ghost, onPressed: () => setState(() => _step = _Step.welcome)),
              SizedBox(width: t.space.sm),
              Expanded(child: Text(_again ? 'Pair again' : 'Connect to your Hub', style: t.text.h2)),
            ],
          ),
          if (_again) ...[
            SizedBox(height: t.space.xs),
            Text('The Hub no longer knew this device, so it pairs again. The family’s data comes back from the Hub.', style: t.text.body.copyWith(color: t.colors.inkSecondary)),
          ],
          SizedBox(height: t.space.lg),
          DTextField(id: 'onboarding.hub.url', controller: _hub, label: 'Hub address', hint: '10.0.1.20:8080 or https://dearth.example.com', keyboardType: TextInputType.url),
          SizedBox(height: t.space.md),
          DTextField(id: 'onboarding.name', controller: _name, label: 'Name this device'),
          SizedBox(height: t.space.md),
          Text('THIS SCREEN IS A…', style: t.text.overline),
          SizedBox(height: t.space.xs),
          Wrap(
            spacing: t.space.xs,
            runSpacing: t.space.xs,
            children: [
              DChip(id: 'onboarding.role.kitchen', label: 'Wall display', emoji: '🖼️', selected: _role == DeviceRole.kitchen, onTap: () => setState(() => _role = DeviceRole.kitchen)),
              DChip(id: 'onboarding.role.personal', label: 'Phone or laptop', emoji: '📱', selected: _role == DeviceRole.personal, onTap: () => setState(() => _role = DeviceRole.personal)),
            ],
          ),
          if (_role == DeviceRole.kitchen) ...[SizedBox(height: t.space.md), _calibration(t)],
          if (_error != null) ...[SizedBox(height: t.space.md), DBanner(title: _error!, tone: DBannerTone.danger, id: 'onboarding.error')],
          SizedBox(height: t.space.lg),
          DButton(label: 'Connect', id: 'onboarding.connect', size: DButtonSize.lg, expand: true, busy: _busy, onPressed: _connect),
          SizedBox(height: t.space.lg),
          Text('HAVE AN ENROLLMENT CODE?', style: t.text.overline),
          SizedBox(height: t.space.xs),
          Row(
            children: [
              Expanded(child: DTextField(id: 'onboarding.code', controller: _code, hint: 'ABCD2345')),
              SizedBox(width: t.space.sm),
              DButton(label: 'Use code', tone: DButtonTone.tonal, id: 'onboarding.code.use', onPressed: _busy ? null : _claim),
            ],
          ),
        ],
      );

  Widget _toyboxForm(DTheme t) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              DIconButton(
                icon: Icons.arrow_back_rounded,
                label: 'Back',
                tone: DButtonTone.ghost,
                onPressed: () => setState(() {
                  _step = _Step.welcome;
                  _error = null;
                }),
              ),
              SizedBox(width: t.space.sm),
              Expanded(child: Text('Just the Toybox', style: t.text.h2)),
            ],
          ),
          SizedBox(height: t.space.xs),
          Text('Everything stays on this device. You can connect a Hub later in the settings.', style: t.text.body.copyWith(color: t.colors.inkSecondary)),
          SizedBox(height: t.space.lg),
          DTextField(id: 'onboarding.toybox.kid', controller: _kid, label: 'Child’s name', hint: 'Mia'),
          SizedBox(height: t.space.md),
          Text('THEIR AGE', style: t.text.overline),
          SizedBox(height: t.space.xs),
          Wrap(
            spacing: t.space.xs,
            runSpacing: t.space.xs,
            children: [
              for (var age = 2; age <= 6; age++) DChip(id: 'onboarding.toybox.age.$age', label: '$age', selected: _age == age, onTap: () => setState(() => _age = age)),
            ],
          ),
          SizedBox(height: t.space.md),
          DTextField(id: 'onboarding.toybox.grownup', controller: _grownUp, label: 'What they call you (for the name games)', hint: 'Mom, Dad, Nana…'),
          SizedBox(height: t.space.md),
          DTextField(id: 'onboarding.toybox.pin', controller: _pin, label: 'Grown-up PIN', hint: '4–6 digits, for the settings', keyboardType: TextInputType.number, obscure: true),
          if (_error != null) ...[SizedBox(height: t.space.md), DBanner(title: _error!, tone: DBannerTone.danger, id: 'onboarding.error')],
          SizedBox(height: t.space.lg),
          DButton(label: 'Open the Toybox', id: 'onboarding.toybox.start', size: DButtonSize.lg, expand: true, busy: _busy, onPressed: _busy ? null : _startToybox),
        ],
      );

  Widget _soloForm(DTheme t) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              DIconButton(
                icon: Icons.arrow_back_rounded,
                label: 'Back',
                tone: DButtonTone.ghost,
                onPressed: _busy
                    ? null
                    : () => setState(() {
                          _step = _Step.welcome;
                          _error = null;
                        }),
              ),
              SizedBox(width: t.space.sm),
              Expanded(child: Text('Run it on this device', style: t.text.h2)),
            ],
          ),
          SizedBox(height: t.space.xs),
          Text(
            'Dearth runs its own Hub inside the app: calendars, weather, photos and recipes all work, and the family’s data lives on this device. '
            'Other screens can’t join it; when you set up a Hub, Settings moves everything there.',
            style: t.text.body.copyWith(color: t.colors.inkSecondary),
          ),
          SizedBox(height: t.space.lg),
          DTextField(id: 'onboarding.solo.family', controller: _family, label: 'Household name', hint: 'The Parkers'),
          SizedBox(height: t.space.md),
          DTextField(id: 'onboarding.solo.grownup', controller: _grownUp, label: 'Your name', hint: 'Sam'),
          SizedBox(height: t.space.md),
          DTextField(id: 'onboarding.solo.pin', controller: _pin, label: 'Grown-up PIN', hint: '4–6 digits, for settings and approvals', keyboardType: TextInputType.number, obscure: true),
          SizedBox(height: t.space.md),
          DTextField(id: 'onboarding.solo.name', controller: _name, label: 'Name this device'),
          SizedBox(height: t.space.md),
          Text('THIS SCREEN IS A…', style: t.text.overline),
          SizedBox(height: t.space.xs),
          Wrap(
            spacing: t.space.xs,
            runSpacing: t.space.xs,
            children: [
              DChip(id: 'onboarding.solo.role.kitchen', label: 'Wall display', emoji: '🖼️', selected: _role == DeviceRole.kitchen, onTap: () => setState(() => _role = DeviceRole.kitchen)),
              DChip(id: 'onboarding.solo.role.personal', label: 'Phone or laptop', emoji: '📱', selected: _role == DeviceRole.personal, onTap: () => setState(() => _role = DeviceRole.personal)),
            ],
          ),
          if (_role == DeviceRole.kitchen) ...[SizedBox(height: t.space.md), _calibration(t)],
          if (_error != null) ...[SizedBox(height: t.space.md), DBanner(title: _error!, tone: DBannerTone.danger, id: 'onboarding.error')],
          SizedBox(height: t.space.lg),
          DButton(label: 'Start', id: 'onboarding.solo.start', size: DButtonSize.lg, expand: true, busy: _busy, onPressed: _busy ? null : _startSolo),
        ],
      );

  /// First-run calibration (FR-SET-01, UX-7): screen diagonal, orientation,
  /// viewing distance and a live sample of the type scale they produce.
  Widget _calibration(DTheme t) {
    final size = MediaQuery.sizeOf(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final scale = computeUiScale(
      logicalSize: size,
      devicePixelRatio: dpr,
      displayClass: resolveDisplayClass(size),
      diagonalInches: _diagonalIn,
      distance: ViewingDistance.parse(_viewingDistance),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('SCREEN SIZE & ROOM', style: t.text.overline),
        SizedBox(height: t.space.xs),
        Wrap(
          spacing: t.space.xs,
          runSpacing: t.space.xs,
          children: [
            for (final (v, label) in const [('auto', 'Rotate'), ('landscape', 'Landscape'), ('portrait', 'Portrait')])
              DChip(id: 'onboarding.orientation.$v', label: label, selected: _orientation == v, onTap: () => setState(() => _orientation = v)),
          ],
        ),
        SizedBox(height: t.space.xs),
        Wrap(
          spacing: t.space.xs,
          runSpacing: t.space.xs,
          children: [
            for (final (v, label) in const [('near', 'Close up'), ('room', 'Across the room'), ('far', 'From far away')])
              DChip(id: 'onboarding.distance.$v', label: label, selected: _viewingDistance == v, onTap: () => setState(() => _viewingDistance = v)),
          ],
        ),
        SizedBox(height: t.space.sm),
        Row(
          children: [
            Expanded(child: Text('Screen diagonal', style: t.text.body.copyWith(fontWeight: FontWeight.w600))),
            tid('onboarding.diagonal.value', Text('${_diagonalIn.toStringAsFixed(1)}″', style: t.text.label)),
          ],
        ),
        Semantics(
          identifier: 'onboarding.diagonal',
          child: Slider(
            value: _diagonalIn.clamp(7, 85),
            min: 7,
            max: 85,
            divisions: 156,
            onChanged: (v) => setState(() => _diagonalIn = (v * 10).round() / 10),
          ),
        ),
        Container(
          padding: EdgeInsets.all(t.space.md),
          decoration: BoxDecoration(color: t.colors.surfaceSunken, borderRadius: t.radius.card),
          child: tid(
            'onboarding.calibration.preview',
            Text(
              'The quick brown fox jumps over the lazy dog. ${_viewingDistance == 'far' ? 'Readable from across the room.' : 'Comfortable nearby.'}',
              style: t.text.body.copyWith(fontSize: (22 * scale).roundToDouble()),
            ),
          ),
        ),
      ],
    );
  }

  /// The page itself comes from the Hub being paired with (the Hub's own web
  /// app): its admin password is the quickest way in, so it comes first.
  bool get _ownPage => _originIsHub && _api != null && _api!.base.origin == AppEnv.webOrigin;

  Widget _pairing(DTheme t) {
    final ticket = _ticket!;
    final own = _ownPage;
    final qr = Container(
      padding: EdgeInsets.all(t.space.sm),
      decoration: BoxDecoration(color: Colors.white, borderRadius: t.radius.card),
      child: QrImageView(data: ticket.approveUrl, size: (own ? 120 : 168) * t.scale, padding: EdgeInsets.zero),
    );
    final codeInfo = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: tid('onboarding.pair.code', Text(ticket.code, style: (own ? t.text.h1 : t.text.display).copyWith(letterSpacing: 8 * t.scale))),
        ),
        SizedBox(height: t.space.sm),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox.square(dimension: 18 * t.scale, child: CircularProgressIndicator(strokeWidth: 2.5 * t.scale)),
            SizedBox(width: t.space.sm),
            Flexible(child: Text('Waiting for approval…', style: t.text.caption)),
          ],
        ),
      ],
    );
    // Phones (320–430 dp) can't fit the QR beside a 6-character code (UX-17).
    final code = LayoutBuilder(builder: (context, box) {
      if (box.maxWidth < 520 * t.scale) {
        return Column(mainAxisAlignment: MainAxisAlignment.center, children: [qr, SizedBox(height: t.space.md), codeInfo]);
      }
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [qr, SizedBox(width: t.space.xl), Flexible(child: codeInfo)],
      );
    });
    final password = [
      Text(own ? 'THE HUB’S ADMIN PASSWORD' : 'FIRST DEVICE? USE THE HUB’S ADMIN PASSWORD', style: t.text.overline),
      SizedBox(height: t.space.xs),
      Row(
        children: [
          Expanded(child: DTextField(id: 'onboarding.password', controller: _password, hint: 'Admin password', obscure: true, onSubmitted: (_) => _approveWithPassword())),
          SizedBox(width: t.space.sm),
          DButton(label: 'Approve', id: 'onboarding.password.approve', tone: own ? DButtonTone.primary : DButtonTone.tonal, busy: _busy, onPressed: _approveWithPassword),
        ],
      ),
      if (_error != null) ...[SizedBox(height: t.space.md), DBanner(title: _error!, tone: DBannerTone.danger, id: 'onboarding.error')],
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(own ? 'Approve this browser' : 'Approve this device', style: t.text.h2),
        SizedBox(height: t.space.xs),
        Text(
          own
              ? 'This page comes from the Hub itself, but it still pairs like any screen: anyone on your network can open it. '
                  'Enter the admin password you gave the Hub at setup, or approve the code below on a grown-up’s phone.'
              : 'On a grown-up’s phone or the Hub admin, approve this code. You can also scan the QR code.',
          style: t.text.body.copyWith(color: t.colors.inkSecondary),
        ),
        SizedBox(height: t.space.lg),
        if (own) ...[
          ...password,
          SizedBox(height: t.space.xl),
          Text('OR APPROVE THIS CODE ON AN ADMIN DEVICE', style: t.text.overline),
          SizedBox(height: t.space.sm),
          code,
        ] else ...[
          code,
          SizedBox(height: t.space.xl),
          ...password,
        ],
        SizedBox(height: t.space.md),
        DButton(
          label: 'Cancel',
          tone: DButtonTone.ghost,
          onPressed: () {
            _poll?.cancel();
            setState(() {
              _step = _Step.connect;
              _ticket = null;
              _error = null;
            });
          },
        ),
      ],
    );
  }
}

class _OptionCard extends StatelessWidget {
  const _OptionCard({required this.id, required this.emoji, required this.title, required this.subtitle, required this.onTap, this.busy = false});
  final String id;
  final String emoji;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    return DPressable(
      id: id,
      onTap: onTap,
      semanticLabel: '$title. $subtitle',
      excludeSemantics: true,
      borderRadius: t.radius.card,
      child: Container(
        padding: EdgeInsets.all(t.space.lg),
        decoration: BoxDecoration(color: t.colors.surfaceSunken, borderRadius: t.radius.card),
        child: Row(
          children: [
            DEmoji(emoji, size: 52 * t.scale),
            SizedBox(width: t.space.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: t.text.title),
                  Text(subtitle, style: t.text.caption),
                ],
              ),
            ),
            if (busy)
              SizedBox.square(dimension: 28 * t.scale, child: const CircularProgressIndicator())
            else
              Icon(Icons.arrow_forward_rounded, color: t.colors.accent, size: t.iconMd),
          ],
        ),
      ),
    );
  }
}
