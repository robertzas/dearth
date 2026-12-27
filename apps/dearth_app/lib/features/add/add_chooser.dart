import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:drift/drift.dart' hide Column;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/grown_up.dart';
import '../../core/providers.dart';
import '../calendar/quick_add.dart';

/// Phone Add (SPEC FR-CMP-02): a chooser for a calendar event, a list item
/// or a sticky note. Each path uses the real writer.
Future<void> showAddChooser(BuildContext context) async {
  final choice = await showDSheet<String>(
    context,
    title: 'Add',
    id: 'add.sheet',
    builder: (sheet) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        DListRow(
          id: 'add.event',
          title: 'Calendar event',
          subtitle: 'Quick add in plain words',
          leading: const DEmoji('📅', size: 32),
          chevron: true,
          onTap: () => Navigator.of(sheet).pop('event'),
        ),
        DListRow(
          id: 'add.listitem',
          title: 'List item',
          subtitle: 'Add to a shopping or to-do list',
          leading: const DEmoji('🧾', size: 32),
          chevron: true,
          onTap: () => Navigator.of(sheet).pop('listitem'),
        ),
        DListRow(
          id: 'add.note',
          title: 'Note',
          subtitle: 'A sticky note for the family',
          leading: const DEmoji('📝', size: 32),
          chevron: true,
          onTap: () => Navigator.of(sheet).pop('note'),
        ),
      ],
    ),
  );
  if (!context.mounted || choice == null) return;
  switch (choice) {
    case 'event':
      await showQuickAdd(context);
    case 'listitem':
      await _addListItem(context);
    case 'note':
      await _addNote(context);
  }
}

Future<void> _addListItem(BuildContext context) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final db = container.read(dbProvider);
  final lists = await (db.select(db.lists)
        ..where((l) => l.deleted.equals(false) & l.isTemplate.equals(false))
        ..orderBy([(l) => OrderingTerm.asc(l.sortKey), (l) => OrderingTerm.asc(l.title)]))
      .get();
  if (!context.mounted) return;
  if (lists.isEmpty) {
    container.read(toastProvider).show('Make a list first in Lists', emoji: '📋');
    return;
  }
  final input = TextEditingController();
  final picked = await showDSheet<(String, String)?>(
    context,
    title: 'Add a list item',
    id: 'add.listitem.sheet',
    disposeAfter: [input],
    builder: (sheet) {
      final t = DTheme.of(sheet);
      String? listId = lists.first.id;
      return StatefulBuilder(builder: (context, setState) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            DTextField(id: 'add.listitem.input', controller: input, hint: 'Milk, library books…', autofocus: true, big: true),
            SizedBox(height: t.space.md),
            Text('Choose a list', style: t.text.overline),
            SizedBox(height: t.space.xs),
            Wrap(
              spacing: t.space.xs,
              runSpacing: t.space.xs,
              children: [
                for (final l in lists)
                  DChip(
                    id: 'add.listitem.list.${l.id}',
                    label: '${l.icon ?? '📋'} ${l.title}',
                    selected: listId == l.id,
                    onTap: () => setState(() => listId = l.id),
                  ),
              ],
            ),
            SizedBox(height: t.space.lg),
            DButton(
              label: 'Add item',
              id: 'add.listitem.add',
              expand: true,
              onPressed: () {
                final text = input.text.trim();
                if (text.isEmpty) return;
                Navigator.of(sheet).pop((listId!, text));
              },
            ),
          ],
        );
      });
    },
  );
  if (picked == null || !context.mounted) return;
  final (listId, text) = picked;
  final items = await (db.select(db.listItems)
        ..where((i) => i.listId.equals(listId) & i.deleted.equals(false) & i.checked.equals(false)))
      .get();
  if (!context.mounted) return;
  final last = items.map((i) => i.sortKey).fold<String?>(null, (a, b) => a == null || b.compareTo(a) > 0 ? b : a);
  final writer = container.read(writerProvider);
  await writer.create('list_items', {
    'list_id': listId,
    'text': text,
    'sort_key': sortKeyAfter(last),
  });
  if (context.mounted) container.read(toastProvider).show('Added “$text”', emoji: '🧾');
}

Future<void> _addNote(BuildContext context) async {
  final input = TextEditingController();
  final text = await showDSheet<String>(
    context,
    title: 'New note',
    id: 'add.note.sheet',
    disposeAfter: [input],
    builder: (sheet) {
      final t = DTheme.of(sheet);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          DTextField(id: 'add.note.input', controller: input, hint: 'Leave a note for everyone', autofocus: true, maxLines: 3, big: true),
          SizedBox(height: t.space.lg),
          DButton(
            label: 'Post note',
            id: 'add.note.add',
            expand: true,
            onPressed: () {
              final v = input.text.trim();
              if (v.isNotEmpty) Navigator.of(sheet).pop(v);
            },
          ),
        ],
      );
    },
  );
  if (text == null || !context.mounted) return;
  final container = ProviderScope.containerOf(context, listen: false);
  final w = container.read(writerProvider);
  final actorRaw = container.read(grownUpActorProvider);
  final actor = actorRaw != null && actorRaw.startsWith('profile:') ? actorRaw.substring(8) : null;
  await w.create('notes', {
    'kind': 'sticky',
    'body': text,
    'color': 1,
    'author_profile_id': ?actor,
  });
  if (context.mounted) container.read(toastProvider).show('Note posted', emoji: '📝');
}
