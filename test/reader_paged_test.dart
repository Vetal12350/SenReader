import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:senreader/core/models.dart';
import 'package:senreader/core/source.dart';
import 'package:senreader/data/catalog_repository.dart';
import 'package:senreader/data/library_store.dart';
import 'package:senreader/ui/reader_comfort.dart';
import 'package:senreader/ui/reader_page.dart';

class _Source implements MangaSource {
  @override String get key => 'senkuro';
  @override String get name => 'Senkuro';
  @override Map<String, String> get imageHeaders => const {};
  final entry = const MangaEntry(source: 'senkuro', id: 'paged', title: 'Постранично');
  final chapters = const [Chapter(id: '2', name: 'Глава 2'), Chapter(id: '1', name: 'Глава 1')];
  final requested = <String>[];
  @override Future<List<MangaEntry>> popular() async => [entry];
  @override Future<List<MangaEntry>> search(String q) => popular();
  @override Future<MangaDetail> detail(MangaEntry e) async =>
    MangaDetail(entry: e, chapters: chapters);
  @override Future<List<PageImage>> pages(Chapter chapter) async {
    requested.add(chapter.id);
    return List.generate(chapter.id == '1' ? 5 : 4,
      (i) => PageImage('https://invalid.example/${chapter.id}/$i.png'));
  }
  UnifiedManga get book => UnifiedManga(title: entry.title, entries: {key: entry});
}

/// Decodes at once, so pages count as loaded like a real image would.
class _ReadyImage extends ImageProvider<String> {
  const _ReadyImage(this.url, this.bitmap);
  final String url;
  final ui.Image bitmap;
  @override Future<String> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(url);
  @override ImageStreamCompleter loadImage(String key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(SynchronousFuture(ImageInfo(image: bitmap.clone())));
}

late ui.Image _bitmap;

class _Reader {
  _Reader(this.source, this.library);
  final _Source source;
  final LibraryStore library;
  bool read(String id) => library.isChapterRead(source.book,
    source.chapters.firstWhere((c) => c.id == id), source.key);
}

Future<_Reader> _open(WidgetTester tester, {String? mode, bool continuous = true,
    bool volumeKeys = false, int? savedPage, LibraryStore? library}) async {
  SharedPreferences.setMockInitialValues({
    if (mode != null) 'senreader.reader.mode': mode,
    'senreader.reader.continuous': continuous,
    'senreader.reader.volume_keys': volumeKeys,
  });
  tester.view.physicalSize = const Size(400, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final source = _Source();
  final store = library ?? LibraryStore();
  final first = source.chapters.last;
  if (savedPage != null) {
    await tester.runAsync(() => store.savePosition(source.book, first, source.key,
      pageIndex: savedPage, pageCount: 5));
  }
  await tester.pumpWidget(MaterialApp(home: ReaderPage(book: source.book,
    chapter: first, sourceKey: source.key,
    repository: CatalogRepository(sources: {source.key: source}),
    library: store, chapters: source.chapters,
    imageProviderFactory: (page, _) => _ReadyImage(page.url, _bitmap))));
  await tester.pumpAndSettle();
  return _Reader(source, store);
}

int _page(WidgetTester tester) =>
    tester.widget<PageView>(find.byType(PageView)).controller!.page!.round();

Future<void> _swipe(WidgetTester tester, double dx) async {
  await tester.fling(find.byType(PageView), Offset(dx, 0), 1000);
  await tester.pumpAndSettle();
}

Future<void> _tapAt(WidgetTester tester, Offset at) async {
  await tester.tapAt(at);
  await tester.pump(kDoubleTapTimeout);
  await tester.pumpAndSettle();
}

/// Lets the debounced position save land.
Future<void> _settleSave(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 1));
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
  await tester.pump();
}

Future<void> _chooseMode(WidgetTester tester, String label) async {
  await _tapAt(tester, const Offset(200, 400));
  await tester.tap(find.byTooltip('Настройки читалки'));
  await tester.pumpAndSettle();
  await tester.scrollUntilVisible(find.text(label), 100,
    scrollable: find.descendant(of: find.byType(BottomSheet),
      matching: find.byType(Scrollable)).first);
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
  await tester.tapAt(const Offset(200, 20)); // the barrier above the sheet
  await tester.pumpAndSettle();
  // Hide the controls again.
  await _tapAt(tester, const Offset(200, 400));
}

void main() {
  setUpAll(() async {
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawColor(const Color(0xff808080), BlendMode.src);
    final picture = recorder.endRecording();
    _bitmap = await picture.toImage(100, 150);
    picture.dispose();
  });
  tearDownAll(() => _bitmap.dispose());
  tearDown(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  test('stored mode names map back, unknown values fall back to the webtoon list', () {
    for (final mode in ReaderMode.values) {
      expect(ReaderMode.parse(mode.name), mode);
    }
    expect(ReaderMode.parse(null), ReaderMode.webtoon);
    expect(ReaderMode.parse('garbage'), ReaderMode.webtoon);
  });

  testWidgets('webtoon list stays the default', (tester) async {
    await _open(tester);
    expect(find.byType(ScrollablePositionedList), findsOneWidget);
    expect(find.byType(PageView), findsNothing);
  });

  testWidgets('left to right: swipe left reads forward, swipe right goes back', (tester) async {
    final reader = await _open(tester, mode: 'pagedLtr');
    expect(find.byType(ScrollablePositionedList), findsNothing);
    expect(_page(tester), 0);
    await _swipe(tester, -300);
    expect(_page(tester), 1);
    await _swipe(tester, -300);
    expect(_page(tester), 2);
    await _swipe(tester, 300);
    expect(_page(tester), 1);
    await _settleSave(tester);
    expect(reader.library.get(reader.source.book)?.lastPageIndex, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('right to left: swipe right reads forward, swipe left goes back', (tester) async {
    await _open(tester, mode: 'pagedRtl');
    expect(tester.widget<PageView>(find.byType(PageView)).reverse, true);
    await _swipe(tester, 300);
    expect(_page(tester), 1);
    await _swipe(tester, 300);
    expect(_page(tester), 2);
    await _swipe(tester, -300);
    expect(_page(tester), 1);
  });

  for (final (mode, forwardX, backX) in [('pagedLtr', 380.0, 20.0), ('pagedRtl', 20.0, 380.0)]) {
    testWidgets('$mode: edge taps turn pages, the centre toggles controls', (tester) async {
      await _open(tester, mode: mode);
      await _tapAt(tester, Offset(forwardX, 400));
      expect(_page(tester), 1);
      await _tapAt(tester, Offset(forwardX, 400));
      expect(_page(tester), 2);
      await _tapAt(tester, Offset(backX, 400));
      expect(_page(tester), 1);
      expect(find.byType(AppBar), findsNothing);
      await _tapAt(tester, const Offset(200, 400));
      expect(find.byType(AppBar), findsOneWidget);
      expect(_page(tester), 1);
    });
  }

  testWidgets('volume keys turn exactly one page', (tester) async {
    await _open(tester, mode: 'pagedRtl', volumeKeys: true);
    expect(await simulateKeyDownEvent(LogicalKeyboardKey.audioVolumeDown,
      platform: 'android'), true);
    await simulateKeyUpEvent(LogicalKeyboardKey.audioVolumeDown, platform: 'android');
    await tester.pumpAndSettle();
    expect(_page(tester), 1);
    await simulateKeyDownEvent(LogicalKeyboardKey.audioVolumeUp, platform: 'android');
    await simulateKeyUpEvent(LogicalKeyboardKey.audioVolumeUp, platform: 'android');
    await tester.pumpAndSettle();
    expect(_page(tester), 0);
  });

  testWidgets('zoomed page pans instead of turning; a swipe from the edge turns it', (tester) async {
    await _open(tester, mode: 'pagedLtr');
    final page = find.byKey(const ValueKey('reader-image-1|0-0'));
    await tester.tapAt(const Offset(200, 400));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(const Offset(200, 400));
    await tester.pumpAndSettle();
    expect(_page(tester), 0);
    final zoomedAt = tester.getTopLeft(page).dx;
    // Centre of a 2x page: a sideways drag pans the picture.
    await tester.dragFrom(const Offset(200, 400), const Offset(-150, 0));
    await tester.pumpAndSettle();
    expect(_page(tester), 0);
    expect(tester.getTopLeft(page).dx, lessThan(zoomedAt));
    // Pan to the right edge, then swipe on: now the page turns.
    await tester.dragFrom(const Offset(300, 400), const Offset(-390, 0));
    await tester.pumpAndSettle();
    expect(_page(tester), 0);
    await tester.dragFrom(const Offset(300, 400), const Offset(-200, 0));
    await tester.pumpAndSettle();
    expect(_page(tester), 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reopening in paged mode starts on the saved page', (tester) async {
    await _open(tester, mode: 'pagedLtr', savedPage: 3);
    expect(_page(tester), 3);
  });

  testWidgets('switching mode mid-chapter keeps the page, both ways', (tester) async {
    final reader = await _open(tester, savedPage: 2);
    Finder image(int page) => find.byKey(ValueKey('reader-image-1|$page-0'));
    expect(tester.getTopLeft(image(2)).dy, closeTo(0, 1));

    await _chooseMode(tester, 'По страницам → (слева направо)');
    expect(find.byType(PageView), findsOneWidget);
    expect(_page(tester), 2);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('senreader.reader.mode'), 'pagedLtr');

    await _swipe(tester, -300);
    expect(_page(tester), 3);
    await _chooseMode(tester, 'По страницам ← (справа налево, манга)');
    expect(_page(tester), 3);
    await _chooseMode(tester, 'Лента (вебтун)');
    expect(find.byType(PageView), findsNothing);
    expect(tester.getTopLeft(image(3)).dy, closeTo(0, 1));
    await _settleSave(tester);
    expect(reader.library.get(reader.source.book)?.lastPageIndex, 3);
    expect(tester.takeException(), isNull);
  });

  testWidgets('end of chapter: «Все главы подряд» goes on to the next chapter', (tester) async {
    final reader = await _open(tester, mode: 'pagedLtr');
    for (var i = 0; i < 5; i++) { await _swipe(tester, -300); }
    expect(find.text('СЛЕДУЮЩАЯ ГЛАВА'), findsOneWidget);
    expect(reader.source.requested, ['1', '2']);
    await _swipe(tester, -300);
    expect(find.byKey(const ValueKey('reader-image-2|0-0')), findsOneWidget);
    await _settleSave(tester);
    final saved = reader.library.get(reader.source.book)!;
    expect(saved.lastChapterId, '2');
    expect(saved.lastPageIndex, 0);
    expect(find.byType(ReaderPage), findsOneWidget);
  });

  testWidgets('end of chapter without «Все главы подряд» stops there', (tester) async {
    final reader = await _open(tester, mode: 'pagedRtl', continuous: false);
    for (var i = 0; i < 6; i++) { await _swipe(tester, 300); }
    expect(find.text('Конец доступных глав'), findsOneWidget);
    expect(reader.source.requested, ['1']);
  });

  group('read marking matches the webtoon list', () {
    Future<void> forward(WidgetTester tester, String mode) => mode == 'webtoon'
        ? tester.drag(find.byType(ScrollablePositionedList), const Offset(0, -500))
            .then((_) => tester.pumpAndSettle())
        : _swipe(tester, mode == 'pagedRtl' ? 300 : -300);

    for (final mode in ['webtoon', 'pagedLtr', 'pagedRtl']) {
      testWidgets('$mode: the next chapter is read only after passing its end', (tester) async {
        final reader = await _open(tester, mode: mode);
        // Opening a chapter opens its eye at once, as before.
        expect(reader.read('1'), true);
        var enteredUnread = false;
        for (var i = 0; i < 40 && !reader.read('2'); i++) {
          await forward(tester, mode);
          await _settleSave(tester);
          if (reader.library.get(reader.source.book)?.lastChapterId == '2' &&
              !reader.read('2')) {
            enteredUnread = true;
          }
        }
        expect(enteredUnread, true, reason: 'entering chapter 2 must not mark it');
        expect(reader.read('2'), true);
        expect(find.text('Конец доступных глав'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('paged: jumping over pages does not mark the chapter', (tester) async {
      final reader = await _open(tester, mode: 'pagedLtr');
      for (var i = 0; i < 6; i++) { await _swipe(tester, -300); }
      // Items: chapter 1 pages 0-4, boundary 5, chapter 2 pages 6-9, footer 10.
      expect(_page(tester), 6);
      // Straight to chapter 2's last page, skipping its pages 1 and 2.
      tester.widget<PageView>(find.byType(PageView)).controller!.jumpToPage(9);
      await tester.pumpAndSettle();
      await _swipe(tester, -300);
      await _settleSave(tester);
      expect(find.text('Конец доступных глав'), findsOneWidget);
      expect(reader.read('2'), false);
    });
  });
}
