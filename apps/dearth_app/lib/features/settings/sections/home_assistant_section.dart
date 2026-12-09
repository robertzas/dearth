import 'dart:async';

import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/providers.dart';
import '../../../core/sync/hub_api.dart';
import '../settings_screen.dart';

/// Home Assistant (SPEC FR-HA-03, §13.8): where HA is, its token, and the
/// doorbell pop-up: which entities ring it and which camera it shows. The
/// token goes to the Hub and never comes back to a display.
class HomeAssistantSection extends ConsumerStatefulWidget {
  const HomeAssistantSection({super.key});

  @override
  ConsumerState<HomeAssistantSection> createState() => _HomeAssistantSectionState();
}

class _HomeAssistantSectionState extends ConsumerState<HomeAssistantSection> {
  /// The Hub's view: url, hasToken, doorbells, camera, status.
  Map<String, Object?>? _ha;
  String? _error;
  bool _ringing = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final api = ref.read(hubApiProvider);
    if (api == null || !ref.read(sessionProvider).admin) return;
    try {
      final r = await api.get('/api/admin/integrations');
      if (mounted) {
        setState(() {
          _ha = r['homeAssistant'] as Map<String, Object?>? ?? const {};
          _error = null;
        });
      }
    } on HubApiException catch (e) {
      if (mounted) setState(() => _error = e.friendly);
    }
  }

  Future<void> _save(HubApi api, Map<String, Object?> change) async {
    try {
      await api.put('/api/admin/integrations/homeAssistant', change);
      await _load();
      // The link connects in the background; look again in a moment.
      unawaited(Future<void>.delayed(const Duration(seconds: 3), () async {
        if (mounted) await _load();
      }));
    } on HubApiException catch (e) {
      ref.read(toastProvider).show(e.friendly, emoji: '⚠️', tone: DBannerTone.warning);
    }
  }

  Future<void> _askUrl(HubApi api, String current) async {
    final url = await showDSheet<String>(context, title: 'Home Assistant’s address', builder: (_) => _UrlSheet(current: current));
    if (url != null) await _save(api, {'url': url});
  }

  Future<void> _askToken(HubApi api, bool hasToken) async {
    final result = await showDSheet<(String, String)>(
      context,
      title: 'Home Assistant token',
      builder: (_) => KeySheet(
        idPrefix: 'ha.token',
        help: 'In Home Assistant, open your profile (bottom left) → Security → Long-lived access tokens → Create token, name it “Dearth” and copy it. '
            'Use an administrator’s profile: only an administrator may listen for dearth_doorbell events.',
        canRemove: hasToken,
      ),
    );
    switch (result) {
      case ('remove', _):
        await _save(api, {'token': ''});
      case ('save', final token) when token.isNotEmpty:
        await _save(api, {'token': token});
      case _:
        break;
    }
  }

  Future<void> _pickDoorbells(HubApi api, List<String> current) async {
    final picked = await showDSheet<List<String>>(context, title: 'Doorbells', builder: (_) => _DoorbellSheet(api: api, current: current));
    if (picked != null) await _save(api, {'doorbells': picked});
  }

  Future<void> _pickCamera(HubApi api, String? current) async {
    final picked = await showDSheet<String>(context, title: 'Camera', builder: (_) => _CameraSheet(api: api, current: current));
    if (picked != null) await _save(api, {'camera': picked});
  }

  Future<void> _ring(HubApi api) async {
    setState(() => _ringing = true);
    try {
      await api.post('/api/admin/ha/ring', const {});
    } on HubApiException catch (e) {
      ref.read(toastProvider).show(e.friendly, emoji: '⚠️', tone: DBannerTone.warning);
    } finally {
      if (mounted) setState(() => _ringing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final api = ref.watch(hubApiProvider);
    final admin = ref.watch(sessionProvider.select((s) => s.admin));
    if (api == null || !admin) {
      return SettingsGroup(
        title: 'Doorbell pop-up',
        footer: api == null ? 'Home Assistant connects through a Dearth Hub.' : 'Home Assistant is set up from the Hub’s admin display.',
        children: const [],
      );
    }
    final ha = _ha;
    final url = '${ha?['url'] ?? ''}';
    final hasToken = ha?['hasToken'] == true;
    final doorbells = [for (final d in ha?['doorbells'] as List? ?? const []) '$d'];
    final camera = ha?['camera'] as String?;
    final status = ha?['status'] as Map<String, Object?>? ?? const {};
    final phase = status['phase'] as String? ?? 'offline';
    final message = status['message'] as String?;
    final ready = url.isNotEmpty && hasToken;
    final (statusEmoji, statusText) = switch (phase) {
      _ when !ready => ('⚪', 'Add the address and a token to connect'),
      'connected' => (message == null ? '🟢' : '🟡', message ?? 'Connected'),
      'authFailed' => ('🔴', message ?? 'Home Assistant refused the token'),
      'connecting' => ('⏳', 'Connecting…'),
      _ => ('🔴', message ?? 'Not connected'),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsGroup(
          title: 'Home Assistant',
          footer: _error,
          children: [
            if (ha == null && _error == null) const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())),
            if (ha != null) ...[
              DListRow(
                id: 'ha.url',
                title: 'Address',
                subtitle: url.isEmpty ? 'Not set: like http://homeassistant.local:8123' : url,
                leading: DEmoji('🏠', size: 28 * t.scale),
                chevron: true,
                onTap: () => _askUrl(api, url),
              ),
              DListRow(
                id: 'ha.token',
                title: hasToken ? 'Change the token' : 'Add a long-lived token',
                leading: DEmoji('🔑', size: 28 * t.scale),
                chevron: true,
                onTap: () => _askToken(api, hasToken),
              ),
              tid(
                'ha.status',
                Semantics(
                  label: statusText,
                  excludeSemantics: true,
                  child: DListRow(title: 'Status', subtitle: statusText, leading: DEmoji(statusEmoji, size: 28 * t.scale)),
                ),
              ),
            ],
          ],
        ),
        if (ha != null && ready)
          SettingsGroup(
            title: 'Doorbell pop-up',
            footer: 'When a doorbell rings, every display but the kid rooms’ wakes, chimes and shows the camera for two minutes, or until someone taps Dismiss. '
                'An automation can ring it too: fire the event dearth_doorbell (with camera: camera.front_door to show another camera, and name: Back gate to name the door).',
            children: [
              DListRow(
                id: 'ha.doorbells',
                title: 'Doorbells',
                subtitle: doorbells.isEmpty ? 'None: only dearth_doorbell events ring' : doorbells.join(', '),
                leading: DEmoji('🔔', size: 28 * t.scale),
                chevron: true,
                onTap: () => _pickDoorbells(api, doorbells),
              ),
              DListRow(
                id: 'ha.camera',
                title: 'Camera',
                subtitle: camera ?? 'None: the pop-up shows no picture',
                leading: DEmoji('📷', size: 28 * t.scale),
                chevron: true,
                onTap: () => _pickCamera(api, camera),
              ),
              DListRow(
                id: 'ha.ring',
                title: _ringing ? 'Ringing…' : 'Ring it now',
                subtitle: 'Shows the pop-up on every display, to try it out',
                leading: DEmoji('🛎️', size: 28 * t.scale),
                onTap: _ringing ? null : () => _ring(api),
              ),
            ],
          ),
      ],
    );
  }
}

class _UrlSheet extends StatefulWidget {
  const _UrlSheet({required this.current});
  final String current;

  @override
  State<_UrlSheet> createState() => _UrlSheetState();
}

class _UrlSheetState extends State<_UrlSheet> {
  late final _input = TextEditingController(text: widget.current);

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('The address the Hub reaches Home Assistant at, as you’d type it in a browser on the same network.', style: t.text.body),
        SizedBox(height: t.space.md),
        DTextField(id: 'ha.url.input', controller: _input, hint: 'http://homeassistant.local:8123', autofocus: true),
        SizedBox(height: t.space.lg),
        DButton(label: 'Save', expand: true, id: 'ha.url.save', onPressed: () => Navigator.of(context).pop(_input.text.trim())),
      ],
    );
  }
}

/// Entities from HA for a picker, or the error.
class _EntityList extends StatefulWidget {
  const _EntityList({required this.api, required this.kind, required this.builder});
  final HubApi api;

  /// 'doorbells' or 'cameras'.
  final String kind;
  final Widget Function(List<Map<String, Object?>> entities) builder;

  @override
  State<_EntityList> createState() => _EntityListState();
}

class _EntityListState extends State<_EntityList> {
  List<Map<String, Object?>>? _entities;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.api.get('/api/admin/ha/entities').then((r) {
      if (mounted) setState(() => _entities = [for (final e in r[widget.kind] as List? ?? const []) if (e is Map<String, Object?>) e]);
    }, onError: (Object e) {
      if (mounted) setState(() => _error = e is HubApiException ? e.friendly : 'Couldn’t ask Home Assistant.');
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final list = _entities;
    if (_error != null) return Text(_error!, style: t.text.caption);
    if (list == null) return const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()));
    return widget.builder(list);
  }
}

/// Picks any number of doorbell entities: the likely ones HA lists, or any
/// entity typed in. Pops the chosen ids.
class _DoorbellSheet extends StatefulWidget {
  const _DoorbellSheet({required this.api, required this.current});
  final HubApi api;
  final List<String> current;

  @override
  State<_DoorbellSheet> createState() => _DoorbellSheetState();
}

class _DoorbellSheetState extends State<_DoorbellSheet> {
  late final Set<String> _picked = {...widget.current};
  final _input = TextEditingController();

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _add() {
    final id = _input.text.trim().toLowerCase();
    if (!RegExp(r'^[a-z_]+\.[a-z0-9_]+$').hasMatch(id)) return;
    setState(() {
      _picked.add(id);
      _input.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('A doorbell’s press event (event.…), or a sensor that turns on when it rings.', style: t.text.body),
        SizedBox(height: t.space.md),
        _EntityList(
          api: widget.api,
          kind: 'doorbells',
          builder: (list) {
            final listed = {for (final e in list) '${e['id']}'};
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (list.isEmpty) Text('Home Assistant lists nothing that looks like a doorbell: type its entity id below.', style: t.text.caption),
                for (final e in [...list, for (final id in _picked) if (!listed.contains(id)) <String, Object?>{'id': id, 'name': id}])
                  DListRow(
                    id: 'ha.doorbells.${e['id']}',
                    title: '${e['name']}',
                    subtitle: '${e['id']}',
                    trailing: Icon(_picked.contains(e['id']) ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded, color: t.colors.accent),
                    onTap: () => setState(() => _picked.contains(e['id']) ? _picked.remove(e['id']) : _picked.add('${e['id']}')),
                  ),
              ],
            );
          },
        ),
        SizedBox(height: t.space.md),
        Row(
          children: [
            Expanded(child: DTextField(id: 'ha.doorbells.input', controller: _input, hint: 'Or type an entity id', onSubmitted: (_) => _add())),
            SizedBox(width: t.space.sm),
            DButton(label: 'Add', tone: DButtonTone.outline, id: 'ha.doorbells.add', onPressed: _add),
          ],
        ),
        SizedBox(height: t.space.lg),
        DButton(label: 'Save', expand: true, id: 'ha.doorbells.save', onPressed: () => Navigator.of(context).pop(_picked.toList()..sort())),
      ],
    );
  }
}

/// Picks the camera the pop-up shows; pops its id, '' for none.
class _CameraSheet extends StatelessWidget {
  const _CameraSheet({required this.api, required this.current});
  final HubApi api;
  final String? current;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    Widget check(bool on) => on ? Icon(Icons.check_rounded, color: t.colors.accent) : const SizedBox.shrink();
    return _EntityList(
      api: api,
      kind: 'cameras',
      builder: (list) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (list.isEmpty) Text('Home Assistant has no cameras.', style: t.text.caption),
          for (final e in list)
            DListRow(
              id: 'ha.camera.${e['id']}',
              title: '${e['name']}',
              subtitle: '${e['id']}',
              trailing: check(e['id'] == current),
              onTap: () => Navigator.of(context).pop('${e['id']}'),
            ),
          DListRow(id: 'ha.camera.none', title: 'No camera', trailing: check(current == null), onTap: () => Navigator.of(context).pop('')),
        ],
      ),
    );
  }
}
