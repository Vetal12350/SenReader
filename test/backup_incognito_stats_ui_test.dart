import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:senreader/core/models.dart';
import 'package:senreader/data/auto_backup.dart';
import 'package:senreader/data/catalog_repository.dart';
import 'package:senreader/data/chapter_alert_controller.dart';
import 'package:senreader/data/incognito.dart';
import 'package:senreader/data/library_store.dart';
import 'package:senreader/data/reading_history.dart';
import 'package:senreader/ui/settings_page.dart';
import 'package:senreader/ui/statistics_page.dart';
import 'chapter_alert_opt_in_test.dart' show MemoryAlertPreferences;

SavedBook _book(String title, {Set<String> read = const {}, String status = 'reading'}) =>
  SavedBook(title: title, status: status, preferredSource: 'senkuro',
    entries: {'senkuro': MangaEntry(source: 'senkuro', id: title, title: title)},
    readChapterKeys: {...read});

/// Real file IO started from the fake-async zone needs a few real turns.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

void main() {
  tearDown(() => Incognito.enabled.value = false);

  testWidgets('restore from an automatic copy uses the verified, confirmed import', (tester) async {
    late Directory dir;
    late LibraryStore library;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('senreader-autobackup-ui-');
      SharedPreferences.setMockInitialValues({LibraryStore.storageKey:
        jsonEncode([_book('A').toJson(), _book('B').toJson()])});
      library = LibraryStore();
      await library.load();
      await AutoBackup(root: () async => dir.path,
        clock: () => DateTime(2026, 12, 1, 9, 30)).write(library);
      // Later the device lost «B».
      SharedPreferences.setMockInitialValues({LibraryStore.storageKey:
        jsonEncode([_book('A').toJson()])});
      await library.load();
    });
    addTearDown(() => dir.delete(recursive: true));
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: SettingsPage(library: library,
      repository: CatalogRepository(sources: {}),
      alerts: ChapterAlertController(preferences: MemoryAlertPreferences()),
      autoBackup: AutoBackup(root: () async => dir.path))));
    await _settle(tester);
    expect(find.text('Последняя автокопия: 01.12.2026 09:30 (всего 1).'), findsOneWidget);
    expect(find.textContaining(dir.path), findsOneWidget);
    expect(find.textContaining('удаляются вместе с приложением'), findsOneWidget);
    expect(find.text('Сохранить копию в…'), findsOneWidget);
    expect(tester.widget<ChoiceChip>(find.byKey(const ValueKey('autobackup-weekly'))).selected, isTrue);

    await tester.tap(find.byKey(const Key('autobackup-restore')));
    await _settle(tester);
    expect(find.text('Восстановить библиотеку?'), findsOneWidget);
    expect(find.textContaining('Найдено произведений: 2'), findsOneWidget);
    await tester.tap(find.text('Импортировать'));
    await _settle(tester);
    expect(find.text('Добавлено: 1; уже существовали: 1.'), findsOneWidget);
    expect(library.items.map((book) => book.title), containsAll(['A', 'B']));

    await tester.tap(find.byKey(const Key('settings-incognito')));
    await tester.pump();
    expect(Incognito.on, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('statistics page shows read-only numbers', (tester) async {
    late LibraryStore library;
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({LibraryStore.storageKey: jsonEncode([
        _book('Первая', read: {'senkuro|v0:c1', 'senkuro|v0:c2', 'senkuro|v0:c3'}).toJson(),
        _book('Вторая', status: 'planned').toJson()])});
      library = LibraryStore();
      await library.load();
      await ReadingHistory().record(HistoryEntry(book: library.items.first.key,
        title: 'Первая', source: 'senkuro', titleId: 'Первая', chapterId: 'x',
        chapterName: 'Глава 3', pageIndex: 0, pageCount: 1,
        at: DateTime.now().millisecondsSinceEpoch));
    });
    final before = await tester.runAsync(() async =>
      (await SharedPreferences.getInstance()).getString(LibraryStore.storageKey));
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: StatisticsPage(library: library)));
    await _settle(tester);
    expect(find.text('Статистика'), findsOneWidget);
    expect(find.text('За всё время'), findsOneWidget);
    expect(find.text('3'), findsNWidgets(2), reason: 'total and the top title');
    expect(find.text('Дней чтения подряд'), findsOneWidget);
    expect(find.text('Первая'), findsOneWidget);
    expect(await tester.runAsync(() async =>
      (await SharedPreferences.getInstance()).getString(LibraryStore.storageKey)), before);
  });
}
