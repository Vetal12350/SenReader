import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:senreader/core/chapter_identity.dart';
import 'package:senreader/core/models.dart';
import 'package:senreader/core/source.dart';
import 'package:senreader/data/catalog_repository.dart';
import 'package:senreader/data/chapter_downloads.dart';
import 'package:senreader/data/library_store.dart';
import 'package:senreader/ui/detail_page.dart';
import 'package:senreader/ui/reader_page.dart';
import 'package:senreader/data/page_disk_cache.dart';
import 'package:senreader/data/reader_activity.dart';
import 'package:senreader/ui/cached_page_image.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Source implements MangaSource {
  _Source(this.pagesFor);
  final Future<List<PageImage>> Function(Chapter) pagesFor;
  bool online = true;
  final asked = <String>[];
  @override String get key => 'senkuro';
  @override String get name => 'Senkuro';
  @override Map<String, String> get imageHeaders => const {};
  @override Future<List<MangaEntry>> popular() async => const [];
  @override Future<List<MangaEntry>> search(String query) async => const [];
  @override Future<MangaDetail> detail(MangaEntry entry) async => online
      ? MangaDetail(entry: entry, chapters: const [Chapter(id: 'c2', name: 'Глава 2'),
          Chapter(id: 'c1', name: 'Глава 1')])
      : throw SourceException('Нет соединения с источником');
  @override Future<List<PageImage>> pages(Chapter chapter) {
    if (!online) throw SourceException('Нет соединения с источником');
    asked.add(chapter.id);
    return pagesFor(chapter);
  }
}

/// Offline chapters: downloaded pages stay on disk until the user deletes
/// them, open without network, and never count as cache.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==');
  late Directory root;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('senreader_downloads');
  });
  tearDown(() async {
    // Windows keeps a page open while the reader test's decoder holds it.
    try { await root.delete(recursive: true); } on FileSystemException catch (_) {}
  });

  const c1 = Chapter(id: 'c1', name: 'Глава 1');
  const c2 = Chapter(id: 'c2', name: 'Глава 2');
  List<PageImage> pagesOf(Chapter c, [int n = 3]) => [for (var i = 0; i < n; i++)
    PageImage('https://cdn.example/${c.id}/$i.jpg', headers: const {'Referer': 'https://src/'})];
  late _Source everything;
  setUp(() => everything = _Source((c) async => pagesOf(c)));

  /// Writes every page except URLs listed in [fail].
  PageDownloader writer({Set<String> fail = const {}}) => (dir, jobs, _) async {
    for (final job in jobs) {
      if (fail.contains(job['url'])) continue;
      await File('$dir${Platform.pathSeparator}${job['name']}').writeAsBytes(png);
    }
  };

  ChapterDownloads store([PageDownloader? downloader]) => ChapterDownloads(
    root: () async => root.path, downloader: downloader ?? writer(), useIsolate: false);

  test('a downloaded chapter has local pages that survive a restart', () async {
    final downloads = store();
    downloads.enqueue(everything, 'manga', [c1]);
    expect(downloads.status('senkuro', 'manga', 'c1'), isNotNull, reason: 'queued');
    await downloads.idle();
    expect(downloads.status('senkuro', 'manga', 'c1'), DownloadStatus.complete);
    expect(downloads.totalBytes, png.length * 3);

    final reopened = store();
    await reopened.ready();
    expect(reopened.status('senkuro', 'manga', 'c1'), DownloadStatus.complete);
    expect(reopened.chapters('senkuro', 'manga').single.name, 'Глава 1');
    final local = (await reopened.localPages('senkuro', 'manga', 'c1'))!;
    expect(local.map((p) => p.url), pagesOf(c1).map((p) => p.url),
      reason: 'same identity as the online pages');
    for (final page in local) { expect(await File(page.file!).exists(), isTrue); }
    expect(await reopened.localPages('senkuro', 'other', 'c1'), isNull);
  });

  test('a local page decodes from its file without the network', () async {
    final downloads = store();
    downloads.enqueue(everything, 'manga', [c1]);
    await downloads.idle();
    final page = (await downloads.localPages('senkuro', 'manga', 'c1'))!.first;
    final bytes = await CachedPageImage(page,
      cache: PageDiskCache(root: () async => root.path, useIsolate: false),
      fetch: (_) => throw StateError('network used')).loadBytes();
    expect(bytes, png);
  });

  test('a partly downloaded chapter is not offered offline and stops the queue', () async {
    final downloads = store(writer(fail: {'https://cdn.example/c1/2.jpg'}));
    downloads.enqueue(everything, 'manga', [c1, c2]);
    await downloads.idle();
    expect(downloads.status('senkuro', 'manga', 'c1'), DownloadStatus.partial);
    expect(await downloads.localPages('senkuro', 'manga', 'c1'), isNull);
    expect(downloads.status('senkuro', 'manga', 'c2'), isNull);
    expect(everything.asked, ['c1'], reason: 'no hammering after a failure');
    expect(downloads.errorFor('senkuro', 'manga'), contains('Глава 1'));
    expect(downloads.errorFor('senkuro', 'other'), isNull, reason: 'shown on its title only');

    // Resume after a restart: only the missing page is fetched again.
    final fetched = <String>[];
    final retry = store((dir, jobs, limit) async {
      for (final job in jobs) {
        final file = File('$dir${Platform.pathSeparator}${job['name']}');
        if (await file.exists()) continue;
        fetched.add(job['url']! as String);
        await file.writeAsBytes(png);
      }
    });
    await retry.ready();
    expect(retry.status('senkuro', 'manga', 'c1'), DownloadStatus.partial);
    retry.enqueue(everything, 'manga', [c1]);
    await retry.idle();
    expect(fetched, ['https://cdn.example/c1/2.jpg']);
    expect(retry.status('senkuro', 'manga', 'c1'), DownloadStatus.complete);
  });

  test('a non-image response (HTML error page) is not a downloaded page', () async {
    final downloads = store((dir, jobs, _) async {
      for (final job in jobs) {
        await File('$dir${Platform.pathSeparator}${job['name']}')
          .writeAsString('<html>Too many requests</html>');
      }
    });
    downloads.enqueue(everything, 'manga', [c1]);
    await downloads.idle();
    expect(downloads.status('senkuro', 'manga', 'c1'), DownloadStatus.partial);
    expect(downloads.lastError, contains('0 из 3'));
  });

  test('paid or unavailable chapters are skipped; network errors stop', () async {
    final paid = _Source((c) async => c.id == 'c1'
        ? throw SourceException('Глава недоступна без оплаты') : pagesOf(c));
    final downloads = store();
    downloads.enqueue(paid, 'manga', [c1, c2]);
    await downloads.idle();
    expect(downloads.status('senkuro', 'manga', 'c1'), isNull);
    expect(downloads.status('senkuro', 'manga', 'c2'), DownloadStatus.complete);

    final offline = _Source((c) async => throw const SocketException('offline'));
    final stopped = store();
    stopped.enqueue(offline, 'manga', [c1, c2]);
    await stopped.idle();
    expect(offline.asked.toSet(), {'c1'});
    expect(stopped.lastError, isNotNull);
  });

  test('the queue waits while a reader is open', () async {
    final downloads = store();
    ReaderActivity.open.value = 1;
    addTearDown(() => ReaderActivity.open.value = 0);
    downloads.enqueue(everything, 'manga', [c1]);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(everything.asked, isEmpty);
    ReaderActivity.open.value = 0;
    await downloads.idle();
    expect(downloads.status('senkuro', 'manga', 'c1'), DownloadStatus.complete);
  });

  test('delete removes files; cache pruning never touches downloads', () async {
    final downloads = store();
    downloads.enqueue(everything, 'manga', [c1, c2]);
    await downloads.idle();
    final files = (await downloads.localPages('senkuro', 'manga', 'c2'))!;

    await PageDiskCache(root: () async => root.path, useIsolate: false,
      maxBytes: 0, maxAge: Duration.zero).prune();
    expect(await File(files.first.file!).exists(), isTrue);

    await downloads.delete('senkuro', 'manga', 'c1');
    expect(downloads.status('senkuro', 'manga', 'c1'), isNull);
    expect(downloads.totalBytes, png.length * 3);
    await downloads.deleteAll();
    expect(downloads.totalBytes, 0);
    expect(await File(files.first.file!).exists(), isFalse);
    final reopened = store();
    await reopened.ready();
    expect(reopened.chapters('senkuro', 'manga'), isEmpty);
  });

  test('read chapters are deleted automatically only when enabled', () async {
    final downloads = store();
    downloads.enqueue(everything, 'manga', [c1, c2]);
    await downloads.idle();
    bool isRead(Chapter c) => c.id == 'c1';

    expect(downloads.autoDeleteRead, isFalse, reason: 'off by default');
    await downloads.deleteRead('senkuro', 'manga', isRead);
    expect(downloads.status('senkuro', 'manga', 'c1'), DownloadStatus.complete);

    await downloads.setAutoDeleteRead(true);
    await downloads.deleteRead('senkuro', 'manga', isRead);
    expect(downloads.status('senkuro', 'manga', 'c1'), isNull);
    expect(downloads.status('senkuro', 'manga', 'c2'), DownloadStatus.complete);
    final reopened = store();
    await reopened.ready();
    expect(reopened.autoDeleteRead, isTrue);
  });

  testWidgets('without network the title lists downloaded chapters and the reader opens one',
      (tester) async {
    final previous = ChapterDownloads.instance;
    addTearDown(() => ChapterDownloads.instance = previous);
    final downloads = ChapterDownloads.instance = store();
    await tester.runAsync(() async {
      downloads.enqueue(everything, 'manga', [c1]);
      await downloads.idle();
    });
    everything.online = false;
    const entry = MangaEntry(source: 'senkuro', id: 'manga', title: 'Тайтл');
    final book = UnifiedManga(title: entry.title, entries: {'senkuro': entry});
    await tester.pumpWidget(MaterialApp(home: DetailPage(book: book,
      repository: CatalogRepository(sources: {'senkuro': everything}),
      library: LibraryStore())));
    // Download futures belong to the real zone: let their callbacks run.
    Future<void> settleIo() async {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    await settleIo();
    await settleIo();
    final chapter = find.text(displayChapterName('Глава 1'));
    await tester.scrollUntilVisible(chapter, 200, scrollable: find.byType(Scrollable).first);
    expect(find.textContaining('показаны скачанные главы'), findsOneWidget);
    expect(find.text(displayChapterName('Глава 2')), findsNothing);
    await tester.ensureVisible(chapter);
    await tester.pump();
    await tester.tap(chapter);
    await tester.pump();
    await settleIo();
    await settleIo();
    expect(find.byType(ReaderPage), findsOneWidget);
    expect(find.textContaining('Не удалось'), findsNothing);
    expect(everything.asked, ['c1'], reason: 'only the download asked the source');
    await tester.pumpWidget(const SizedBox());
  });

  test('sizes read in Russian units', () {
    expect(ChapterDownloads.formatBytes(0), '0 МБ');
    expect(ChapterDownloads.formatBytes(2048), '0,1 МБ');
    expect(ChapterDownloads.formatBytes(5 * 1024 * 1024 + 300 * 1024), '5,3 МБ');
    expect(ChapterDownloads.formatBytes(3 * 1024 * 1024 * 1024 ~/ 2), '1,5 ГБ');
  });
}
