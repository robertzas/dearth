import 'dart:async';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/providers.dart';
import '../../../core/sync/hub_api.dart';
import '../../photos/photos_data.dart';
import '../google_connect.dart';
import '../settings_screen.dart';

/// Where the photo frame's pictures come from (SPEC FR-PHO-01, FR-PHO-02,
/// FR-PHO-04): shared albums, folders and Google Photos picks the Hub reads.
class PhotosSection extends ConsumerWidget {
  const PhotosSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final w = ref.read(writerProvider);
    final sources = ref.watch(photoSourcesProvider).value ?? const <PhotoSource>[];
    final api = ref.watch(hubApiProvider);
    final admin = ref.watch(sessionProvider.select((s) => s.admin));
    final solo = ref.watch(sessionProvider.select((s) => s.isSolo));
    final canEdit = api != null && admin;
    final google = sources.where((s) => s.kind == 'google').firstOrNull;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsGroup(
          title: 'Photo sources',
          footer: api == null
              ? 'Photo sources run on your Hub. Demo mode shows the built-in art pack.'
              : (!admin ? 'Only an admin device can change photo sources.' : null),
          children: [
            for (final s in sources)
              DListRow(
                id: 'photos.source.${s.id}',
                title: s.name,
                subtitle: '${s.itemCount} photos${s.status == null ? '' : ' · ${s.status}'}',
                leading: DEmoji(_emoji(s.kind), size: 30 * t.scale),
                trailing: Switch(value: s.enabled, onChanged: canEdit ? (v) => w.upsert('photo_sources', s.id, {'enabled': v}) : null),
                onTap: canEdit ? () => _sourceSheet(context, ref, api, s) : null,
              ),
            DListRow(
              id: 'photos.add.amazon',
              title: 'Add an Amazon Photos shared album',
              subtitle: 'Paste a share link — no Amazon password needed',
              leading: const DEmoji('📦', size: 30),
              chevron: canEdit,
              onTap: canEdit ? () => _addSource(context, ref, api, 'amazon') : null,
            ),
            if (!solo)
              DListRow(
                id: 'photos.add.folder',
                title: 'Add a folder on the Hub',
                subtitle: 'A NAS or local folder mounted into the Hub',
                leading: const DEmoji('🗂️', size: 30),
                chevron: canEdit,
                onTap: canEdit ? () => _addSource(context, ref, api, 'folder') : null,
              ),
            DListRow(
              id: 'photos.add.google',
              title: google == null ? 'Add photos from Google Photos' : 'Pick more from Google Photos',
              subtitle: 'Choose them on your phone; Google shares only the ones you pick',
              leading: const DEmoji('📷', size: 30),
              chevron: canEdit,
              onTap: canEdit ? () => _pickGoogle(context, ref, api, google?.id) : null,
            ),
          ],
        ),
      ],
    );
  }

  static String _emoji(String kind) => switch (kind) { 'amazon' => '📦', 'folder' => '🗂️', 'google' => '📷', _ => '🖼️' };

  /// A source's details: where its photos come from, a sync now, and
  /// removing it (with its photos) for good.
  Future<void> _sourceSheet(BuildContext context, WidgetRef ref, HubApi api, PhotoSource s) async {
    final cfg = decodeJsonMap(s.config);
    final where = (cfg['shareUrl'] ?? cfg['path'] ?? cfg['url']) as String?;
    final action = await showDSheet<String>(
      context,
      title: s.name,
      id: 'photos.source.sheet',
      builder: (sheet) {
        final t = DTheme.of(sheet);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('${s.itemCount} photos${s.status == null ? '' : ' · ${s.status}'}', style: t.text.body),
            if (where != null) ...[SizedBox(height: t.space.xs), Text(where, style: t.text.caption.copyWith(color: t.colors.inkSecondary))],
            if (s.kind == 'google') ...[
              SizedBox(height: t.space.xs),
              Text('Google lets Dearth see only the photos you pick, so pick again to add more.', style: t.text.caption.copyWith(color: t.colors.inkSecondary)),
              SizedBox(height: t.space.lg),
              DButton(label: 'Pick more photos', expand: true, id: 'photos.source.pick', onPressed: () => Navigator.of(sheet).pop('pick')),
            ],
            SizedBox(height: t.space.lg),
            DButton(label: 'Check for new photos now', tone: DButtonTone.tonal, expand: true, id: 'photos.source.refresh', onPressed: () => Navigator.of(sheet).pop('refresh')),
            SizedBox(height: t.space.sm),
            DButton(label: 'Remove this source', tone: DButtonTone.danger, expand: true, id: 'photos.source.remove', onPressed: () => Navigator.of(sheet).pop('remove')),
          ],
        );
      },
    );
    if (!context.mounted || action == null) return;
    if (action == 'pick') return _pickGoogle(context, ref, api, s.id);
    try {
      if (action == 'refresh') {
        await api.post('/api/admin/photos/refresh', const {});
        ref.read(toastProvider).show('Checking for new photos', emoji: '🖼️');
        return;
      }
      final ok = await confirmDialog(
        context,
        title: 'Remove ${s.name}?',
        message: 'Its ${s.itemCount} photos leave the photo frame on every display. The album itself isn’t touched.',
        confirmLabel: 'Remove',
        danger: true,
      );
      if (!ok) return;
      await api.delete('/api/admin/photos/sources/${s.id}');
      ref.read(toastProvider).show('Removed ${s.name}', emoji: '🗑️');
    } on HubApiException catch (e) {
      ref.read(toastProvider).show(e.friendly, emoji: '⚠️', tone: DBannerTone.warning);
    }
  }

  Future<void> _addSource(BuildContext context, WidgetRef ref, HubApi api, String kind) async {
    final input = TextEditingController();
    final ok = await showDSheet<bool>(
      context,
      disposeAfter: [input],
      title: kind == 'amazon' ? 'Amazon Photos album' : 'Photo folder',
      builder: (sheet) {
        final t = DTheme.of(sheet);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (kind == 'amazon')
              Text(
                'In Amazon Photos, create an album (for example “Dearth Frame”), choose Share → Get link, and paste it below. '
                'Anyone with the link can view that album, so keep it to photos you’re happy to share.',
                style: t.text.body,
              ),
            SizedBox(height: t.space.md),
            DTextField(id: 'photos.source.input', controller: input, hint: kind == 'amazon' ? 'https://www.amazon.com/photos/share/…' : '/photos/family', autofocus: true),
            SizedBox(height: t.space.lg),
            DButton(label: 'Add', expand: true, id: 'photos.source.save', onPressed: () => Navigator.of(sheet).pop(true)),
          ],
        );
      },
    );
    final value = input.text.trim();
    if (ok != true || value.isEmpty) return;
    try {
      await api.post('/api/admin/photos/sources', {
        'kind': kind,
        'config': kind == 'amazon' ? {'shareUrl': value} : {'path': value},
      });
      ref.read(toastProvider).show('Added — photos arrive over the next few minutes', emoji: '🖼️');
    } on HubApiException catch (e) {
      ref.read(toastProvider).show(e.friendly, emoji: '⚠️', tone: DBannerTone.warning);
    }
  }

  /// Google Photos (SPEC §13.5.2): apps see only the photos the family picks,
  /// so the Hub opens a Picker session and this shows its link as a QR code
  /// for a phone; the Hub imports the picks when they're done. The Hub answers
  /// 424 while it holds no Google account, or one that hasn't allowed Google
  /// Photos yet: sign in with that permission, then open the picker.
  Future<void> _pickGoogle(BuildContext context, WidgetRef ref, HubApi api, String? sourceId, {bool signedIn = false}) async {
    // A source whose first picker never opened (no permission yet) is picked
    // into again rather than added twice.
    final id = sourceId ?? (ref.read(photoSourcesProvider).value ?? const <PhotoSource>[]).where((s) => s.kind == 'google').firstOrNull?.id;
    final Map<String, Object?> r;
    try {
      r = id == null
          ? await api.post('/api/admin/photos/sources', {'kind': 'google', 'config': const <String, Object?>{}})
          : await api.post('/api/admin/photos/sources/$id/pick', const {});
    } on HubApiException catch (e) {
      if (e.status == 424 && !signedIn && context.mounted) {
        ref.read(toastProvider).show('Sign in to Google and allow Google Photos', emoji: '🔑');
        await connectGoogle(context, ref, api, purpose: 'photos', onDone: (_) {
          if (context.mounted) unawaited(_pickGoogle(context, ref, api, id, signedIn: true));
        });
        return;
      }
      ref.read(toastProvider).show(e.friendly, emoji: '⚠️', tone: DBannerTone.warning);
      return;
    }
    final uri = Uri.tryParse(r['pickerUri'] as String? ?? '');
    if (uri == null || !context.mounted) return;
    await showDSheet<void>(context, title: 'Pick photos on your phone', id: 'photos.google.sheet', builder: (_) => _GooglePickerSheet(pickerUri: uri));
  }
}

/// The Google Photos Picker link as a QR code: the family picks on a phone
/// (the frame has no Google sign-in), or on this device when it has a browser.
class _GooglePickerSheet extends StatelessWidget {
  const _GooglePickerSheet({required this.pickerUri});
  final Uri pickerUri;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Scan this with your phone’s camera, choose up to 2,000 photos in Google Photos, then tap Done there. They reach the photo frame over the next few minutes.',
            style: t.text.body),
        SizedBox(height: t.space.lg),
        Center(
          child: Container(
            padding: EdgeInsets.all(t.space.sm),
            decoration: BoxDecoration(color: Colors.white, borderRadius: t.radius.card),
            child: QrImageView(data: '$pickerUri', size: 200 * t.scale, padding: EdgeInsets.zero, semanticsLabel: 'QR code for Google Photos'),
          ),
        ),
        SizedBox(height: t.space.lg),
        Text('New photos in your albums don’t come over by themselves: Google only shares what you pick, so pick again whenever you want more.',
            style: t.text.caption.copyWith(color: t.colors.inkSecondary)),
        SizedBox(height: t.space.lg),
        DButton(
          label: 'Open on this device instead',
          icon: Icons.open_in_new_rounded,
          tone: DButtonTone.tonal,
          expand: true,
          id: 'photos.google.open',
          onPressed: () => launchUrl(pickerUri, mode: LaunchMode.externalApplication),
        ),
        SizedBox(height: t.space.sm),
        DButton(label: 'Done', expand: true, id: 'photos.google.done', onPressed: () => Navigator.of(context).pop()),
      ],
    );
  }
}
