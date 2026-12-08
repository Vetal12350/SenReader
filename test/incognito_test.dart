import 'dart:convert';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:senreader/core/models.dart';
import 'package:senreader/data/catalog_repository.dart';
import 'package:senreader/data/incognito.dart';
import 'package:senreader/data/library_store.dart';
import 'package:senreader/data/reading_history.dart';
import 'package:senreader/ui/reader_page.dart';
import 'reader_geometry_regression_test.dart' show GeometrySource, tick;

/// Pages decode at once, so scrolling to the end really completes a chapter.
class _ReadyImage extends ImageProvider<String> {
  const _ReadyImage(this.image, this.id);
  final ui.Image image;
  final String id;
  @override Future<String> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(id);
  @override ImageStreamCompleter loadImage(String key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(SynchronousFuture(ImageInfo(image: image.clone())));
}

void main() {
  late ui.Image bitmap;
  setUpAll(() async {
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawColor(const Color(0xff336699), BlendMode.src);
    final picture = recorder.endRecording();
    bitmap = await picture.toImage(400, 600);
    picture.dispose();
  });
  tearDownAll(() => bitmap.dispose());
  const second = Chapter(id: '2', name: 'Глава 2');
  final book = UnifiedManga(title: 'Книга', entries: {
    'senkuro': const MangaEntry(source: 'senkuro', id: 's1', title: 'Книга')});

  setUp(() => Incognito.enabled.value = false);
  tearDown(() => Incognito.enabled.value = false);

  Future<LibraryStore> saved() async {
    SharedPreferences.setMockInitialValues({LibraryStore.storageKey: jsonEncode([
      SavedBook(title: 'Книга', entries: book.entries, status: 'reading',
        preferredSource: 'senkuro', lastSource: 'senkuro', lastChapter: 'Глава 1',
        lastChapterId: '1', lastPageIndex: 3, lastPageCount: 10,
        readChapterKeys: {'senkuro|v0:c1'}).toJson()])});
    final library = LibraryStore();
    await library.load();
    return library;
  }

  Future<String?> stored() async =>
      (await SharedPreferences.getInstance()).getString(LibraryStore.storageKey);

  test('incognito: position, «Читаемое сейчас» and history are not written', () async {
    final library = await saved();
    final before = await stored();
    Incognito.enabled.value = true;
    await library.savePosition(book, second, 'senkuro', pageIndex: 7, pageCount: 12);
    expect(await stored(), before);
    expect(await ReadingHistory().load(), isEmpty);
    await library.load();
    expect(library.items.single.lastChapterId, '1');
    expect(library.items.single.lastPageIndex, 3);
    expect(library.items.single.lastReading, isNull);

    // Off again: the same call saves normally.
    Incognito.enabled.value = false;
    await library.savePosition(book, second, 'senkuro', pageIndex: 7, pageCount: 12);
    await library.load();
    expect(library.items.single.lastChapterId, '2');
    expect(library.items.single.lastPageIndex, 7);
    expect(library.items.single.lastReading?.chapterId, '2');
    expect((await ReadingHistory().load()).single.chapterId, '2');
  });

  test('incognito: an explicit eye toggle on the title page still works', () async {
    final library = await saved();
    Incognito.enabled.value = true;
    await library.markRead(book, second, 'senkuro', userInitiated: true);
    expect(library.isChapterRead(book, second, 'senkuro'), isTrue);
    await library.unmarkRead(book, second, 'senkuro');
    expect(library.isChapterRead(book, second, 'senkuro'), isFalse);
  });

  Future<(LibraryStore, GeometrySource)> openReader(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final source = GeometrySource();
    final library = LibraryStore();
    await tester.runAsync(library.load);
    await tester.pumpWidget(MaterialApp(home: ReaderPage(book: source.book,
      chapter: source.chapter, chapters: [source.chapter], sourceKey: source.key,
      library: library, repository: CatalogRepository(sources: {source.key: source}),
      imageProviderFactory: (page, _) => _ReadyImage(bitmap, page.url))));
    await tick(tester);
    return (library, source);
  }

  Future<void> scrollToEnd(WidgetTester tester) async {
    for (var i = 0; i < 25; i++) {
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -700));
      await tick(tester);
    }
    await tester.pump(const Duration(seconds: 6));
    await tick(tester);
  }

  testWidgets('incognito reader: opening and reading to the end writes nothing', (tester) async {
    Incognito.enabled.value = true;
    final (library, source) = await openReader(tester);
    expect(find.byKey(const Key('reader-incognito')), findsOneWidget);
    await scrollToEnd(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tick(tester);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await library.load();
      expect(library.items, isEmpty, reason: 'no position, no read marker, no title added');
      expect(await ReadingHistory().load(), isEmpty);
      expect(library.isChapterRead(source.book, source.chapter, source.key), isFalse);
    });
  });

  testWidgets('after incognito is turned off the reader saves progress and marks again', (tester) async {
    Incognito.enabled.value = true;
    await openReader(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    Incognito.enabled.value = false;
    final (library, source) = await openReader(tester);
    expect(find.byKey(const Key('reader-incognito')), findsNothing);
    await scrollToEnd(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tick(tester);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await library.load();
      expect(library.items, hasLength(1));
      expect(library.items.single.lastReading, isNotNull);
      expect(library.isChapterRead(source.book, source.chapter, source.key), isTrue);
      expect(await ReadingHistory().load(), isNotEmpty);
    });
  });
}
