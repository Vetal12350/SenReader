import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:senreader/core/models.dart';
import 'package:senreader/core/title_matching.dart';
import 'package:senreader/data/library_store.dart';

/// One work saved twice under different source titles (device: «Охотник SSS-уровня»
/// on Senkuro and «Охотник-суицидник SSS-уровня» on ReadManga) is merged by the
/// user into one book without losing either source's read history.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  final senkuro = UnifiedManga(title: 'Охотник SSS-уровня', entries: {
    'senkuro': const MangaEntry(source: 'senkuro', id: 'hunter', title: 'Охотник SSS-уровня')});
  final readmanga = UnifiedManga(title: 'Охотник-суицидник SSS-уровня', entries: {
    'readmanga': const MangaEntry(source: 'readmanga', id: 'suicide_hunter',
      title: 'Охотник-суицидник SSS-уровня')});
  const c158 = Chapter(id: 's158', name: 'Глава 158');
  const c159 = Chapter(id: 'r159', name: 'Глава 159');

  test('merge keeps both sources, both read histories and the latest position', () async {
    final library = LibraryStore();
    await library.load();
    await library.setStatus(senkuro, 'reading', preferredSource: 'senkuro');
    await library.markRead(senkuro, c158, 'senkuro');
    await library.setFavorite(senkuro, true);
    await library.setStatus(readmanga, 'reading', preferredSource: 'readmanga');
    await library.savePosition(readmanga, c159, 'readmanga', pageIndex: 7, pageCount: 20);
    await library.markRead(readmanga, c159, 'readmanga');

    expect(await library.mergeBooks(keep: readmanga, absorb: senkuro), isTrue);

    final reloaded = LibraryStore();
    await reloaded.load();
    expect(reloaded.items, hasLength(1));
    final book = reloaded.items.single;
    final merged = book.toUnified();
    expect(book.title, 'Охотник-суицидник SSS-уровня');
    expect(book.entries.keys, containsAll(['senkuro', 'readmanga']));
    expect(reloaded.isChapterRead(merged, c158, 'senkuro'), isTrue);
    expect(reloaded.isChapterRead(merged, c159, 'readmanga'), isTrue);
    expect(reloaded.isChapterRead(merged, c158, 'readmanga'), isFalse, reason: 'never cross translations');
    expect(book.lastSource, 'readmanga');
    expect(book.lastChapterId, 'r159');
    expect(book.favorite, isTrue);
    expect(book.status, 'reading');
  });

  test('a stale cloud copy from another device does not undo a merge', () async {
    final library = LibraryStore();
    await library.load();
    await library.setStatus(senkuro, 'reading', preferredSource: 'senkuro');
    await library.markRead(senkuro, c158, 'senkuro');
    await library.setStatus(readmanga, 'reading', preferredSource: 'readmanga');
    // What another device still holds: the pre-merge ReadManga-only book and
    // the separate Senkuro book, edited there after this device merged.
    final staleTarget = library.get(readmanga)!.toJson();
    final staleAbsorbed = library.get(senkuro)!.toJson();
    expect(await library.mergeBooks(keep: readmanga, absorb: senkuro), isTrue);
    final later = DateTime.now().microsecondsSinceEpoch + 1000000;
    await library.mergeCloudRecords({
      normalizedTitle(readmanga.title): {'editedAt': later, 'deleted': false, 'book': staleTarget},
      normalizedTitle(senkuro.title): {'editedAt': later, 'deleted': false, 'book': staleAbsorbed},
    });
    expect(library.items, hasLength(1), reason: 'absorbed book must not come back');
    final book = library.items.single;
    expect(book.entries.keys, containsAll(['senkuro', 'readmanga']));
    expect(library.isChapterRead(book.toUnified(), c158, 'senkuro'), isTrue);
  });

  test('books sharing a source are not merged', () async {
    final library = LibraryStore();
    await library.load();
    final other = UnifiedManga(title: 'Другое', entries: {
      'senkuro': const MangaEntry(source: 'senkuro', id: 'other', title: 'Другое')});
    await library.setStatus(senkuro, 'reading');
    await library.setStatus(other, 'reading');
    expect(await library.mergeBooks(keep: other, absorb: senkuro), isFalse);
    expect(library.items, hasLength(2));
  });
}
