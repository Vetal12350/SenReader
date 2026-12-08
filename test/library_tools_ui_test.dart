import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:senreader/core/models.dart';
import 'package:senreader/data/catalog_repository.dart';
import 'package:senreader/data/library_store.dart';
import 'package:senreader/data/reading_history.dart';
import 'package:senreader/ui/history_page.dart';
import 'package:senreader/ui/widgets.dart';

void main() {
  HistoryEntry entry(String id, int at) => HistoryEntry(book: 'b', title: 'Книга $id',
    source: 'senkuro', titleId: 't', chapterId: id, chapterName: 'Глава $id',
    pageIndex: 2, pageCount: 9, at: at);

  testWidgets('history lists visits, deletes one and clears all', (tester) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await tester.runAsync(() async {
      await ReadingHistory().record(entry('1', now - 1000));
      await ReadingHistory().record(entry('2', now));
    });
    final library = LibraryStore();
    await tester.runAsync(library.load);
    await tester.pumpWidget(MaterialApp(home: HistoryPage(
      library: library, repository: CatalogRepository(sources: {}))));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(find.text('Сегодня'), findsOneWidget);
    expect(find.text('Книга 2'), findsOneWidget);
    expect(find.textContaining('стр. 3/9'), findsNWidgets(2));

    await tester.tap(find.byTooltip('Убрать из истории').first);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(find.text('Книга 2'), findsNothing);
    expect(find.text('Книга 1'), findsOneWidget);

    await tester.tap(find.byTooltip('Очистить историю'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Отметки о прочтении'), findsOneWidget);
    await tester.tap(find.text('Очистить'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(find.text('Здесь появятся открытые главы'), findsOneWidget);
  });

  testWidgets('cover shows the unread badge only for a known positive count', (tester) async {
    final book = UnifiedManga(title: 'Книга', entries: {
      'senkuro': const MangaEntry(source: 'senkuro', id: 's', title: 'Книга')});
    Future<void> show(int? unread) => tester.pumpWidget(MaterialApp(home: Scaffold(
      body: SizedBox(width: 120, child: MangaTile(book: book, onTap: () {}, unread: unread)))));
    await show(5);
    expect(find.text('5'), findsOneWidget);
    await show(0);
    expect(find.text('0'), findsNothing);
    await show(null);
    expect(find.byWidgetPredicate((w) => w is Semantics &&
      (w.properties.label ?? '').startsWith('Непрочитано')), findsNothing);
    await show(7);
    expect(find.byWidgetPredicate((w) => w is Semantics &&
      w.properties.label == 'Непрочитано глав: 7'), findsOneWidget);
  });
}
