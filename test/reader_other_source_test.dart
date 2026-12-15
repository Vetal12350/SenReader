import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:senreader/core/models.dart';
import 'package:senreader/core/source.dart';
import 'package:senreader/data/catalog_repository.dart';
import 'package:senreader/data/library_store.dart';
import 'package:senreader/ui/reader_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Source implements MangaSource {
  _Source(this.key, this.name, this.chapters, {this.closed = false});
  @override final String key;
  @override final String name;
  final List<Chapter> chapters;
  final bool closed;
  final List<String> requested = [];
  @override Map<String, String> get imageHeaders => const {};
  MangaEntry get entry => MangaEntry(source: key, id: '$key-title', title: 'Гений');
  @override Future<List<MangaEntry>> popular() async => [entry];
  @override Future<List<MangaEntry>> search(String q) => popular();
  @override Future<MangaDetail> detail(MangaEntry e) async =>
      MangaDetail(entry: e, chapters: chapters);
  @override Future<List<PageImage>> pages(Chapter chapter) async {
    requested.add(chapter.id);
    if (closed) {
      throw SourceException('Senkuro: главы нет в публичном доступе (закрыта или удалена).');
    }
    return [PageImage('https://invalid.example/${chapter.id}/0.png')];
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('a chapter closed on one source opens from another source of the book',
      (tester) async {
    final senkuro = _Source('senkuro', 'Senkuro', const [
      Chapter(id: 's101', name: 'Глава 101 (т. 3)'),
    ], closed: true);
    final readmanga = _Source('readmanga', 'ReadManga', const [
      Chapter(id: 'r102', name: 'Глава 102 (т. 3)'),
      Chapter(id: 'r101', name: 'Глава 101 (т. 3)'),
    ]);
    final book = UnifiedManga(title: 'Гений',
        entries: {'senkuro': senkuro.entry, 'readmanga': readmanga.entry});
    final library = LibraryStore();
    await library.add(book, preferredSource: 'senkuro');
    await tester.pumpWidget(MaterialApp(home: ReaderPage(
      book: book, chapter: senkuro.chapters.first, sourceKey: 'senkuro',
      repository: CatalogRepository(sources: {'senkuro': senkuro, 'readmanga': readmanga}),
      library: library, chapters: senkuro.chapters)));
    await tester.pumpAndSettle();
    expect(find.textContaining('публичном доступе'), findsOneWidget);
    // A closed chapter is not hammered with retries.
    expect(senkuro.requested, ['s101']);

    await tester.tap(find.text('Открыть в ReadManga'));
    await tester.pumpAndSettle();
    expect(readmanga.requested.first, 'r101');
    expect(library.get(book)?.preferredSource, 'readmanga');
    expect(tester.takeException(), isNull);
  });

  testWidgets('no other-source button when the book has only one source', (tester) async {
    final senkuro = _Source('senkuro', 'Senkuro', const [
      Chapter(id: 's101', name: 'Глава 101 (т. 3)'),
    ], closed: true);
    final book = UnifiedManga(title: 'Гений', entries: {'senkuro': senkuro.entry});
    await tester.pumpWidget(MaterialApp(home: ReaderPage(
      book: book, chapter: senkuro.chapters.first, sourceKey: 'senkuro',
      repository: CatalogRepository(sources: {'senkuro': senkuro}),
      library: LibraryStore(), chapters: senkuro.chapters)));
    await tester.pumpAndSettle();
    expect(find.textContaining('Открыть в'), findsNothing);
  });
}
