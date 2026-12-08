import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:senreader/core/models.dart';
import 'package:senreader/core/title_matching.dart';
import 'package:senreader/data/library_store.dart';
import 'package:senreader/data/reading_history.dart';

/// История чтения, свои полки и число непрочитанных глав.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  final solo = UnifiedManga(title: 'Поднятие уровня в одиночку', entries: {
    'senkuro': const MangaEntry(source: 'senkuro', id: 'solo', title: 'Поднятие уровня в одиночку')});
  final tower = UnifiedManga(title: 'Башня бога', entries: {
    'readmanga': const MangaEntry(source: 'readmanga', id: 'tower', title: 'Башня бога')});
  const c1 = Chapter(id: 's1', name: 'Глава 1');
  const c2 = Chapter(id: 's2', name: 'Глава 2');

  HistoryEntry visit(int i, {String chapterId = ''}) => HistoryEntry(
    book: 'book', title: 'Книга', source: 'senkuro', titleId: 'b',
    chapterId: chapterId.isEmpty ? 'c$i' : chapterId, chapterName: 'Глава $i',
    pageIndex: i % 7, pageCount: 20, at: 1000 + i);

  group('история чтения', () {
    test('bounded to the newest ${ReadingHistory.limit} visits, one per chapter', () async {
      final history = ReadingHistory();
      for (var i = 0; i < ReadingHistory.limit + 5; i++) {
        await history.record(visit(i));
      }
      await history.record(visit(300, chapterId: 'c10')); // re-read chapter 10
      final entries = await history.load();
      expect(entries, hasLength(ReadingHistory.limit));
      expect(entries.first.chapterId, 'c10');
      expect(entries.first.at, 1300);
      expect(entries.where((e) => e.chapterId == 'c10'), hasLength(1));
      expect(entries.any((e) => e.chapterId == 'c204'), isTrue);
      expect(entries.any((e) => e.chapterId == 'c0'), isFalse, reason: 'oldest dropped');
    });

    test('reader saves record history; delete and clear keep marks and progress', () async {
      final library = LibraryStore();
      await library.load();
      await library.setStatus(solo, 'reading', preferredSource: 'senkuro');
      await library.savePosition(solo, c1, 'senkuro', pageIndex: 4, pageCount: 10);
      await library.markRead(solo, c1, 'senkuro');
      await library.savePosition(solo, c2, 'senkuro', pageIndex: 7, pageCount: 12);
      final history = ReadingHistory(profileId: library.profileId);
      var entries = await history.load();
      expect(entries.map((e) => e.chapterId), ['s2', 's1']);
      expect(entries.first.pageIndex, 7);
      expect(entries.first.book, normalizedTitle(solo.title));
      expect(entries.first.title, solo.title);

      await history.remove(entries.last);
      entries = await history.load();
      expect(entries.map((e) => e.chapterId), ['s2']);
      await history.clear();
      expect(await history.load(), isEmpty);

      final reloaded = LibraryStore();
      await reloaded.load();
      final saved = reloaded.get(solo)!;
      expect(reloaded.isChapterRead(solo, c1, 'senkuro'), isTrue);
      expect(saved.lastChapterId, 's2');
      expect(saved.lastPageIndex, 7);
      expect(saved.pageIndexFor(c1, 'senkuro'), 4);
    });

    test('malformed or foreign history never breaks loading', () async {
      SharedPreferences.setMockInitialValues({
        'senreader.history.v1': jsonEncode([{'book': 1}, visit(1).toJson(), 'x']),
      });
      expect((await ReadingHistory().load()).single.chapterId, 'c1');
      SharedPreferences.setMockInitialValues({'senreader.history.v1': '{broken'});
      expect(await ReadingHistory().load(), isEmpty);
      expect(await ReadingHistory(profileId: 'other').load(), isEmpty);
    });
  });

  group('свои полки', () {
    test('create, rename, delete; deleting a shelf keeps its books', () async {
      final library = LibraryStore();
      await library.load();
      expect(await library.createShelf('  Перечитать  '), isTrue);
      expect(await library.createShelf('Перечитать'), isFalse, reason: 'duplicate');
      expect(await library.createShelf('   '), isFalse);
      expect(await library.createShelf('x' * 41), isFalse);
      expect(library.shelves, ['Перечитать']);

      await library.setStatus(solo, 'reading', preferredSource: 'senkuro');
      await library.markRead(solo, c1, 'senkuro');
      await library.setShelf(solo, 'Перечитать', true);
      // A title only opened before is kept (and shown in «Моё») once shelved.
      await library.setShelf(tower, 'Перечитать', true, preferredSource: 'readmanga');
      expect(library.get(tower)!.shelves, {'Перечитать'});

      expect(await library.renameShelf('Перечитать', 'Любимые экшены'), isTrue);
      var reloaded = LibraryStore();
      await reloaded.load();
      expect(reloaded.shelves, ['Любимые экшены']);
      expect(reloaded.get(solo)!.shelves, {'Любимые экшены'});

      await reloaded.setShelf(solo, 'Любимые экшены', false);
      expect(reloaded.get(solo)!.shelves, isEmpty);
      expect(reloaded.shelves, ['Любимые экшены'], reason: 'empty shelf stays');

      await reloaded.deleteShelf('Любимые экшены');
      reloaded = LibraryStore();
      await reloaded.load();
      expect(reloaded.shelves, isEmpty);
      expect(reloaded.items.map((b) => b.title), containsAll([solo.title, tower.title]));
      expect(reloaded.get(tower)!.shelves, isEmpty);
      expect(reloaded.get(solo)!.status, 'reading');
      expect(reloaded.isChapterRead(solo, c1, 'senkuro'), isTrue);
    });

    test('rename to an existing shelf is refused', () async {
      final library = LibraryStore();
      await library.load();
      await library.createShelf('А');
      await library.createShelf('Б');
      expect(await library.renameShelf('А', 'Б'), isFalse);
      expect(library.shelves, ['А', 'Б']);
    });

    test('merging duplicates keeps shelves of both', () async {
      final library = LibraryStore();
      await library.load();
      await library.createShelf('А');
      await library.createShelf('Б');
      await library.setShelf(solo, 'А', true, preferredSource: 'senkuro');
      await library.setShelf(tower, 'Б', true, preferredSource: 'readmanga');
      expect(await library.mergeBooks(keep: solo, absorb: tower), isTrue);
      expect(library.get(solo)!.shelves, {'А', 'Б'});
    });
  });

  group('формат данных', () {
    test('old JSON without shelves loads; new JSON round-trips', () {
      final old = SavedBook.fromJson({
        'title': 'Старая', 'status': 'reading', 'lastChapter': 'Глава 3',
        'lastSource': 'senkuro', 'readHistoryVersion': 2,
        'entries': {'senkuro': {'source': 'senkuro', 'id': 'old', 'title': 'Старая'}},
        'readChapterKeys': ['senkuro|v0:c3'],
      });
      expect(old.shelves, isEmpty);
      expect(old.readChapterKeys, {'senkuro|v0:c3'});
      old.shelves.addAll({'Б', 'А'});
      final json = jsonDecode(jsonEncode(old.toJson())) as Map<String, dynamic>;
      expect(json['shelves'], ['А', 'Б']);
      final again = SavedBook.fromJson(json);
      expect(again.shelves, {'А', 'Б'});
      expect(again.readChapterKeys, {'senkuro|v0:c3'});
      expect(again.lastChapter, 'Глава 3');
      // Junk in the new field is dropped, never fatal.
      expect(SavedBook.fromJson({...json, 'shelves': [1, '', 'x' * 99, ' В ']}).shelves, {'В'});
      expect(SavedBook.fromJson({...json, 'shelves': 'oops'}).shelves, isEmpty);
    });

    test('backup export/import carries shelves', () async {
      final library = LibraryStore();
      await library.load();
      await library.createShelf('А');
      await library.setShelf(solo, 'А', true, preferredSource: 'senkuro');
      final backup = await library.exportBackup();
      SharedPreferences.setMockInitialValues({});
      final fresh = LibraryStore();
      await fresh.load();
      expect((await fresh.importBackup(backup)).added, 1);
      expect(fresh.get(solo)!.shelves, {'А'});
      expect(fresh.shelves, ['А']);
    });
  });

  group('облачная синхронизация', () {
    test('a newer remote copy brings its shelf membership', () async {
      final library = LibraryStore();
      await library.load();
      await library.setStatus(solo, 'reading', preferredSource: 'senkuro');
      final remote = library.get(solo)!.toJson()..['shelves'] = ['Сёнэн'];
      final revision = library.get(solo)!.syncEditedAt + 10;
      await library.mergeCloudRecords({normalizedTitle(solo.title):
        {'editedAt': revision, 'deleted': false, 'book': remote}});
      expect(library.get(solo)!.shelves, {'Сёнэн'});
      expect(library.shelves, ['Сёнэн']);
      final exported = await library.exportCloudRecords();
      expect((exported[normalizedTitle(solo.title)]!['book'] as Map)['shelves'], ['Сёнэн']);
    });

    test('a newer remote copy that removed shelves wins', () async {
      final library = LibraryStore();
      await library.load();
      await library.createShelf('А');
      await library.setShelf(solo, 'А', true, preferredSource: 'senkuro');
      final remote = library.get(solo)!.toJson()..['shelves'] = <String>[];
      await library.mergeCloudRecords({normalizedTitle(solo.title):
        {'editedAt': library.get(solo)!.syncEditedAt + 10, 'deleted': false, 'book': remote}});
      expect(library.get(solo)!.shelves, isEmpty);
    });

    test('a record from an older app (no shelves field) keeps local shelves', () async {
      final library = LibraryStore();
      await library.load();
      await library.createShelf('А');
      await library.setShelf(solo, 'А', true, preferredSource: 'senkuro');
      await library.setStatus(solo, 'reading', preferredSource: 'senkuro');
      final remote = library.get(solo)!.toJson()
        ..remove('shelves')
        ..['status'] = 'completed';
      final revision = library.get(solo)!.syncEditedAt + 10;
      await library.mergeCloudRecords({normalizedTitle(solo.title):
        {'editedAt': revision, 'deleted': false, 'book': remote}});
      final merged = library.get(solo)!;
      expect(merged.status, 'completed');
      expect(merged.shelves, {'А'});
      expect(merged.syncEditedAt, greaterThan(revision), reason: 'upload the kept shelves');
    });
  });

  group('непрочитанные главы', () {
    SavedBook scanned({List<String> seen = const [], List<String> read = const [],
        String source = 'senkuro', Map<String, int> dates = const {}}) =>
      SavedBook.fromJson({
        'title': 'Книга', 'status': 'reading', 'readHistoryVersion': 2,
        'preferredSource': source,
        'entries': {
          'senkuro': {'source': 'senkuro', 'id': 's', 'title': 'Книга'},
          'readmanga': {'source': 'readmanga', 'id': 'r', 'title': 'Книга'},
        },
        'sourceSeenChapterKeys': {source: seen},
        'initializedSources': [source],
        'readChapterKeys': read,
        'sourceChapterDates': dates,
      });

    test('counts known chapters of the active source without its read markers', () {
      final book = scanned(
        seen: ['v0:c1', 'id:a', 'v0:c2', 'id:b', 'v0:c3', 'v0:c3.5'],
        read: ['senkuro|v0:c1', 'senkuro|v0:c2', 'readmanga|v0:c3']);
      expect(book.unreadChapters, 2, reason: 'readmanga marks never count for senkuro');
      book.readChapterKeys.add('senkuro|v0:c3');
      expect(book.unreadChapters, 1);
    });

    test('no scan data means no count, never zero or invented', () {
      expect(scanned().unreadChapters, isNull);
      expect(scanned(seen: ['id:a']).unreadChapters, isNull);
      final other = scanned(seen: ['v0:c1'], source: 'readmanga');
      other.preferredSource = 'senkuro';
      expect(other.unreadChapters, isNull, reason: 'scan of a different source');
    });

    test('a chapter seen before and after its volume was assigned counts once', () {
      final book = scanned(seen: ['v0:c10', 'v2:c10', 'v2:c11'],
        read: ['senkuro|v0:c10']);
      expect(book.unreadChapters, 1);
      expect(scanned(seen: ['v0:c10', 'v2:c10']).unreadChapters, 1);
    });

    test('sorting by unread and by latest update; unknown values go last', () {
      final a = scanned(seen: ['v0:c1', 'v0:c2'], dates: {'senkuro|v0:c2': 500});
      final b = scanned(seen: ['v0:c1', 'v0:c2', 'v0:c3'],
        dates: {'senkuro|v0:c3': 100, 'readmanga|v0:c9': 9999});
      final c = SavedBook(title: 'Без данных', entries: {
        'senkuro': const MangaEntry(source: 'senkuro', id: 'c', title: 'Без данных')});
      final d = scanned(seen: ['v0:c1'], read: ['senkuro|v0:c1']);
      expect(sortLibrary([c, a, d, b], 'unread'), [b, a, d, c]);
      expect(sortLibrary([c, a, d, b], 'updated'), [a, b, c, d],
        reason: 'other-source dates ignored; equal keeps order');
      expect(sortLibrary([c, a, d, b], 'default'), [c, a, d, b]);
    });
  });
}
