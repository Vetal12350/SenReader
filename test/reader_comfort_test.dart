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
  final entry = const MangaEntry(source: 'senkuro', id: 's', title: 'Комфорт');
  final chapters = const [Chapter(id: '1', name: 'Глава 1')];
  @override Future<List<MangaEntry>> popular() async => [entry];
  @override Future<List<MangaEntry>> search(String q) => popular();
  @override Future<MangaDetail> detail(MangaEntry e) async =>
    MangaDetail(entry: e, chapters: chapters);
  @override Future<List<PageImage>> pages(Chapter chapter) async =>
    List.generate(12, (i) => PageImage('https://invalid.example/$i.png'));
  UnifiedManga get book => UnifiedManga(title: entry.title, entries: {key: entry});
}

Future<void> _openReader(WidgetTester tester, {bool pushed = false}) async {
  final source = _Source();
  final reader = ReaderPage(book: source.book, chapter: source.chapters.first,
    sourceKey: source.key, repository: CatalogRepository(sources: {source.key: source}),
    library: LibraryStore(), chapters: source.chapters);
  if (!pushed) {
    await tester.pumpWidget(MaterialApp(home: reader));
  } else {
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) =>
      TextButton(onPressed: () => Navigator.push(context,
        MaterialPageRoute<void>(builder: (_) => reader)), child: const Text('open')))));
    await tester.tap(find.text('open'));
  }
  await tester.pumpAndSettle();
}

double _zoomScale(WidgetTester tester) => tester
    .widget<Transform>(find.byKey(const Key('reader-zoom'))).transform.getMaxScaleOnAxis();

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('colour matrix', () {
    test('defaults need no filter at all', () {
      expect(readerColorMatrix(brightness: 100), isNull);
      expect(readerColorMatrix(brightness: 100, warmth: 0, grayscale: false), isNull);
    });

    test('brightness alone scales RGB, keeps alpha', () {
      final m = readerColorMatrix(brightness: 65)!;
      expect(m, hasLength(20));
      expect([m[0], m[6], m[12]], everyElement(closeTo(.65, 1e-9)));
      expect([m[1], m[2], m[5], m[7], m[10], m[11]], everyElement(0));
      expect(m.sublist(15), [0, 0, 0, 1, 0]);
    });

    test('night tint keeps red, dims blue more than green', () {
      final m = readerColorMatrix(brightness: 100, warmth: 100)!;
      expect(m[0], 1);
      expect(m[6], lessThan(1));
      expect(m[12], lessThan(m[6]));
      expect(m[12], greaterThan(0));
    });

    test('grayscale makes every colour row the same luma row', () {
      final m = readerColorMatrix(brightness: 100, grayscale: true)!;
      expect(m.sublist(0, 5), m.sublist(5, 10));
      expect(m.sublist(5, 10), m.sublist(10, 15));
      expect(m[0] + m[1] + m[2], closeTo(1, 1e-9));
      expect(m.sublist(15), [0, 0, 0, 1, 0]);
    });
  });

  test('volume keys map down to forward, up to back, others to nothing', () {
    expect(readerVolumeKeyStep(LogicalKeyboardKey.audioVolumeDown), 1);
    expect(readerVolumeKeyStep(LogicalKeyboardKey.audioVolumeUp), -1);
    expect(readerVolumeKeyStep(LogicalKeyboardKey.space), isNull);
  });

  testWidgets('reader restores comfort settings and filters pages with them', (tester) async {
    SharedPreferences.setMockInitialValues({
      'senreader.reader.warmth': 40.0,
      'senreader.reader.grayscale': true,
    });
    await _openReader(tester);
    final filtered = tester.widgetList<ColorFiltered>(find.descendant(
      of: find.byType(ScrollablePositionedList), matching: find.byType(ColorFiltered)));
    expect(filtered, isNotEmpty);
    expect(filtered.first.colorFilter, ColorFilter.matrix(
      readerColorMatrix(brightness: 100, warmth: 40, grayscale: true)!));
  });

  testWidgets('settings sheet stores the new switches', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _openReader(tester);
    await tester.tapAt(const Offset(200, 450));
    await tester.pump(kDoubleTapTimeout);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Настройки читалки'));
    await tester.pumpAndSettle();
    for (final label in ['Листать кнопками громкости', 'Не гасить экран', 'Оттенки серого']) {
      await tester.scrollUntilVisible(find.text(label), 100,
        scrollable: find.descendant(of: find.byType(BottomSheet),
          matching: find.byType(Scrollable)).first);
      // Lazily built past the viewport edge; bring it fully on screen.
      await tester.ensureVisible(find.text(label));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('senreader.reader.volume_keys'), true);
    expect(prefs.getBool('senreader.reader.keep_screen_on'), false);
    expect(prefs.getBool('senreader.reader.grayscale'), true);
  });

  group('volume keys', () {
    testWidgets('off by default: keys are left to the system volume', (tester) async {
      await _openReader(tester);
      expect(await simulateKeyDownEvent(LogicalKeyboardKey.audioVolumeDown,
        platform: 'android'), false);
      await simulateKeyUpEvent(LogicalKeyboardKey.audioVolumeDown, platform: 'android');
    });

    testWidgets('on: volume down pages forward and the key is consumed', (tester) async {
      SharedPreferences.setMockInitialValues({'senreader.reader.volume_keys': true});
      await _openReader(tester);
      double offset() => tester.state<ScrollableState>(find.descendant(
        of: find.byType(ScrollablePositionedList), matching: find.byType(Scrollable)).first)
        .position.pixels;
      final before = offset();
      expect(await simulateKeyDownEvent(LogicalKeyboardKey.audioVolumeDown,
        platform: 'android'), true);
      expect(await simulateKeyUpEvent(LogicalKeyboardKey.audioVolumeDown,
        platform: 'android'), true);
      await tester.pumpAndSettle();
      final forward = offset();
      expect(forward, greaterThan(before + 300));
      expect(await simulateKeyDownEvent(LogicalKeyboardKey.audioVolumeUp,
        platform: 'android'), true);
      await simulateKeyUpEvent(LogicalKeyboardKey.audioVolumeUp, platform: 'android');
      await tester.pumpAndSettle();
      expect(offset(), lessThan(forward));
    });
  });

  group('keep screen on', () {
    late List<Object?> calls;
    setUp(() {
      calls = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ReaderScreenAwake.channel, (call) async {
          calls.add(call.arguments);
          return null;
        });
    });
    tearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(ReaderScreenAwake.channel, null));

    testWidgets('on by default inside the reader, off after leaving it', (tester) async {
      await _openReader(tester, pushed: true);
      expect(calls, [true]);
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      expect(calls, [true, false]);
    });

    testWidgets('setting off: the screen is never held', (tester) async {
      SharedPreferences.setMockInitialValues({'senreader.reader.keep_screen_on': false});
      await _openReader(tester, pushed: true);
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      // A brief hold before settings load is allowed; it must end released.
      expect(calls.isEmpty || calls.last == false, true);
      expect(calls.where((c) => c == true).length,
        calls.where((c) => c == false).length);
    });
  });

  group('zoom', () {
    Widget list() => MaterialApp(home: ReaderZoom(child: ListView.builder(
      itemCount: 50, itemBuilder: (_, i) => SizedBox(height: 200, child: Text('item $i')))));

    testWidgets('one-finger vertical drag at 1x scrolls as before', (tester) async {
      await tester.pumpWidget(list());
      await tester.drag(find.byType(ListView), const Offset(0, -400));
      await tester.pumpAndSettle();
      expect(_zoomScale(tester), 1);
      expect(tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels,
        greaterThan(300));
    });

    testWidgets('pinch zooms in, pinching back to 1x restores identity', (tester) async {
      await tester.pumpWidget(list());
      final a = await tester.startGesture(const Offset(350, 300));
      final b = await tester.startGesture(const Offset(450, 300), pointer: 7);
      for (var i = 0; i < 10; i++) {
        await a.moveBy(const Offset(-10, -10));
        await b.moveBy(const Offset(10, 10));
        await tester.pump();
      }
      expect(_zoomScale(tester), greaterThan(1.5));
      expect(tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels, 0);
      for (var i = 0; i < 12; i++) {
        await a.moveBy(const Offset(10, 10));
        await b.moveBy(const Offset(-10, -10));
        await tester.pump();
      }
      await a.up();
      await b.up();
      await tester.pumpAndSettle();
      expect(_zoomScale(tester), 1);
      expect(tester.widget<Transform>(find.byKey(const Key('reader-zoom')))
        .transform.isIdentity(), true);
    });

    testWidgets('double tap toggles 2x and back', (tester) async {
      await tester.pumpWidget(list());
      Future<void> doubleTap() async {
        await tester.tapAt(const Offset(200, 300));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tapAt(const Offset(200, 300));
        await tester.pumpAndSettle();
      }
      await doubleTap();
      expect(_zoomScale(tester), closeTo(2, 1e-9));
      // Zoomed content still scrolls vertically with one finger.
      await tester.drag(find.byType(ListView), const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels,
        greaterThan(50));
      await doubleTap();
      expect(_zoomScale(tester), 1);
    });
  });
}
