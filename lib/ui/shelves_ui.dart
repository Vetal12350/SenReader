import 'package:flutter/material.dart';
import '../core/models.dart';
import '../data/library_store.dart';

Future<String?> askShelfName(BuildContext context,
    {String title = 'Новая полка', String initial = ''}) {
  final controller = TextEditingController(text: initial);
  return showDialog<String>(context: context, builder: (context) => AlertDialog(
    title: Text(title),
    content: TextField(controller: controller, autofocus: true, maxLength: 40,
      decoration: const InputDecoration(hintText: 'Название полки'),
      onSubmitted: (value) => Navigator.pop(context, value)),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Отмена')),
      FilledButton(onPressed: () => Navigator.pop(context, controller.text),
        child: const Text('Сохранить')),
    ],
  ));
}

Future<void> _create(BuildContext context, LibraryStore library) async {
  final name = await askShelfName(context);
  if (name == null || await library.createShelf(name) || !context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
    content: Text('Такая полка уже есть или название пустое')));
}

/// «Моё» → «Полки»: create, rename and delete. Deleting never removes books.
Future<void> manageShelves(BuildContext context, LibraryStore library) =>
  showDialog<void>(context: context, builder: (context) => AnimatedBuilder(
    animation: library,
    builder: (context, _) => AlertDialog(
      title: const Text('Свои полки'),
      content: SizedBox(width: double.maxFinite, child: ListView(shrinkWrap: true, children: [
        if (library.shelves.isEmpty)
          const Padding(padding: EdgeInsets.all(8), child: Text('Полок пока нет')),
        for (final shelf in library.shelves)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(shelf),
            subtitle: Text('${library.items.where((b) => b.shelves.contains(shelf)).length} произв.'),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(tooltip: 'Переименовать', icon: const Icon(Icons.edit_outlined),
                onPressed: () async {
                  final name = await askShelfName(context, title: 'Переименовать полку',
                    initial: shelf);
                  if (name != null && !await library.renameShelf(shelf, name) &&
                      context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                      content: Text('Такая полка уже есть или название пустое')));
                  }
                }),
              IconButton(tooltip: 'Удалить полку', icon: const Icon(Icons.delete_outline),
                onPressed: () async {
                  final confirmed = await showDialog<bool>(context: context,
                    builder: (context) => AlertDialog(
                      title: Text('Удалить полку «$shelf»?'),
                      content: const Text('Произведения останутся в библиотеке.'),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(context, false),
                          child: const Text('Отмена')),
                        FilledButton(onPressed: () => Navigator.pop(context, true),
                          child: const Text('Удалить')),
                      ]));
                  if (confirmed == true) await library.deleteShelf(shelf);
                }),
            ]),
          ),
      ])),
      actions: [
        TextButton(onPressed: () => _create(context, library),
          child: const Text('Новая полка')),
        FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Готово')),
      ],
    )));

/// Title page: put the title on or take it off the user's shelves.
Future<void> pickShelves(BuildContext context, LibraryStore library,
    UnifiedManga book, {String preferredSource = ''}) =>
  showDialog<void>(context: context, builder: (context) => AnimatedBuilder(
    animation: library,
    builder: (context, _) {
      final current = library.get(book)?.shelves ?? const <String>{};
      return AlertDialog(
        title: const Text('Полки'),
        content: SizedBox(width: double.maxFinite, child: ListView(shrinkWrap: true, children: [
          if (library.shelves.isEmpty)
            const Padding(padding: EdgeInsets.all(8),
              child: Text('Создайте полку, чтобы собрать свои подборки')),
          for (final shelf in library.shelves)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(shelf),
              value: current.contains(shelf),
              onChanged: (value) => library.setShelf(book, shelf, value == true,
                preferredSource: preferredSource)),
        ])),
        actions: [
          TextButton(onPressed: () => _create(context, library),
            child: const Text('Новая полка')),
          FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Готово')),
        ],
      );
    }));
