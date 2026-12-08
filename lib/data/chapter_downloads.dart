import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import '../core/chapter_identity.dart';
import '../core/models.dart';
import '../core/source.dart';
import 'page_disk_cache.dart';
import 'page_load_retry.dart';
import 'reader_activity.dart';

enum DownloadStatus { queued, downloading, partial, complete }

class _Saved {
  _Saved(this.dir, this.source, this.manga, this.chapter, this.urls,
      this.complete, this.bytes);
  final String dir, source, manga;
  final Chapter chapter;
  final List<String> urls;
  final bool complete;
  final int bytes;

  Map<String, Object?> toJson() => {
    'v': 1, 'source': source, 'manga': manga, 'complete': complete, 'bytes': bytes,
    'chapter': {'id': chapter.id, 'name': chapter.name,
      'publishedAt': chapter.publishedAt?.toIso8601String()},
    'pages': urls,
  };

  static _Saved? fromJson(String dir, Object? json) {
    if (json is! Map || json['chapter'] is! Map || json['pages'] is! List) return null;
    final chapter = json['chapter'] as Map;
    final id = chapter['id'], name = chapter['name'];
    final source = json['source'], manga = json['manga'];
    if (id is! String || name is! String || source is! String || manga is! String) {
      return null;
    }
    final date = chapter['publishedAt'];
    return _Saved(dir, source, manga,
      Chapter(id: id, name: name,
        publishedAt: date is String ? DateTime.tryParse(date) : null),
      (json['pages'] as List).whereType<String>().toList(),
      json['complete'] == true, json['bytes'] is int ? json['bytes'] as int : 0);
  }
}

/// Chapters the user downloaded to read offline.
///
/// Unlike [PageDiskCache] (app cache directory, pruned by age and size, may be
/// cleared by Android), downloads live in the app files directory and are
/// removed only by the user or, if enabled, after the chapter is read. Only
/// pages the source returns to the reader are fetched, with the reader's own
/// headers: paid or protected chapters stay unavailable.
class ChapterDownloads extends ChangeNotifier {
  ChapterDownloads({Future<String> Function()? root, PageDownloader? downloader,
    this.useIsolate = true, this.concurrency = 2})
      : _root = root ?? _defaultRoot,
        _downloader = downloader ?? downloadPages;

  static ChapterDownloads instance = ChapterDownloads();
  static const autoDeleteKey = 'senreader.downloads.delete_read';

  final Future<String> Function() _root;
  final PageDownloader _downloader;
  final bool useIsolate;
  final int concurrency;
  final Map<String, _Saved> _saved = {};
  final Map<String, DownloadStatus> _active = {};
  final List<(MangaSource, String, Chapter)> _pending = [];
  final Set<String> _cancelled = {};
  Future<void>? _loading, _worker;
  String? _dir;
  bool _autoDeleteRead = false;
  /// Why the last download run stopped early, shown on that title's page.
  String? lastError;
  (String, String)? _errorTitle;
  String? errorFor(String source, String manga) =>
      _errorTitle == (source, manga) ? lastError : null;

  /// `<app data>/files`: not the cache directory Android may clear.
  static Future<String> _defaultRoot() async =>
      '${Directory(await getDatabasesPath()).parent.path}${Platform.pathSeparator}files';

  static final bool _underFlutterTest =
      Platform.environment.containsKey('FLUTTER_TEST');
  // Same reason as PageDiskCache: widget tests run on fake time and URLs.
  bool get _disabled => useIsolate && _underFlutterTest;

  static String _key(String source, String manga, String chapter) =>
      sha1.convert(utf8.encode(jsonEncode([source, manga, chapter]))).toString();

  static String formatBytes(int bytes) {
    final mb = bytes / (1024 * 1024);
    final text = mb >= 1024 ? '${(mb / 1024).toStringAsFixed(1)} ГБ'
        : bytes == 0 ? '0 МБ' : '${(mb < 0.1 ? 0.1 : mb).toStringAsFixed(1)} МБ';
    return text.replaceAll('.', ',');
  }

  bool get autoDeleteRead => _autoDeleteRead;
  int get totalBytes => _saved.values.fold(0, (sum, e) => sum + e.bytes);
  Iterable<_Saved> _title(String source, String manga) =>
      _saved.values.where((e) => e.source == source && e.manga == manga);
  int bytesFor(String source, String manga) =>
      _title(source, manga).fold(0, (sum, e) => sum + e.bytes);

  DownloadStatus? status(String source, String manga, String chapterId) {
    final key = _key(source, manga, chapterId);
    final saved = _saved[key];
    return _active[key] ?? (saved == null ? null
        : saved.complete ? DownloadStatus.complete : DownloadStatus.partial);
  }

  /// Fully downloaded chapters of a title, newest first (offline chapter list).
  List<Chapter> chapters(String source, String manga) {
    final list = [for (final e in _title(source, manga)) if (e.complete) e.chapter];
    list.sort((a, b) => compareChapterChronology(b, a) ?? b.name.compareTo(a.name));
    return list;
  }

  /// Load saved chapters and the auto-delete setting once.
  /// (Disabled: a fresh future each time, never one tied to an old test zone.)
  Future<void> ready() => _disabled ? Future<void>.value() : _loading ??= _load();

  Future<void> _load() async {
    try {
      _autoDeleteRead = (await SharedPreferences.getInstance()).getBool(autoDeleteKey) ?? false;
    } catch (_) {}
    try {
      final root = Directory(await _directory());
      await for (final entity in root.list()) {
        if (entity is! Directory) continue;
        try {
          final manifest = File('${entity.path}${Platform.pathSeparator}manifest.json');
          final saved = _Saved.fromJson(entity.path, jsonDecode(await manifest.readAsString()));
          if (saved != null) _saved[_basename(entity.path)] = saved;
        } catch (_) {/* No manifest yet: an interrupted first write. */}
      }
    } catch (_) {}
    notifyListeners();
  }

  static String _basename(String path) => path.split(Platform.pathSeparator).last;

  Future<String> _directory() async {
    final existing = _dir;
    if (existing != null) return existing;
    final dir = '${await _root()}${Platform.pathSeparator}senreader_downloads';
    await Directory(dir).create(recursive: true);
    return _dir = dir;
  }

  /// Pages of a complete download, pointing at the files; null otherwise.
  Future<List<PageImage>?> localPages(String source, String manga, String chapterId) async {
    if (_disabled) return null;
    await ready();
    final saved = _saved[_key(source, manga, chapterId)];
    if (saved == null || !saved.complete) return null;
    return [for (var i = 0; i < saved.urls.length; i++)
      PageImage(saved.urls[i], file: '${saved.dir}${Platform.pathSeparator}${_pageName(i)}')];
  }

  static String _pageName(int index) => index.toString().padLeft(4, '0');

  /// Queue chapters (in order). One chapter at a time; the queue stops at
  /// the first chapter that does not download completely.
  void enqueue(MangaSource source, String manga, List<Chapter> chapters) {
    if (_disabled) return;
    for (final chapter in chapters) {
      final key = _key(source.key, manga, chapter.id);
      if (_active.containsKey(key) || _saved[key]?.complete == true) continue;
      _cancelled.remove(key);
      _active[key] = DownloadStatus.queued;
      _pending.add((source, manga, chapter));
    }
    if (_errorTitle == (source.key, manga)) lastError = null;
    notifyListeners();
    _worker ??= _run();
  }

  /// Completes when the queue is empty.
  Future<void> idle() => _worker ?? Future<void>.value();

  Future<void> _run() async {
    try {
      await ready();
      while (_pending.isNotEmpty) {
        // Page lists are fetched and parsed on the UI isolate: wait while
        // someone reads (shared main thread, see ReaderActivity).
        while (ReaderActivity.isOpen && _pending.isNotEmpty) {
          await Future<void>.delayed(const Duration(seconds: 5));
        }
        if (_pending.isEmpty) break;
        final (source, manga, chapter) = _pending.removeAt(0);
        final key = _key(source.key, manga, chapter.id);
        _active[key] = DownloadStatus.downloading;
        notifyListeners();
        String? failure;
        try {
          failure = await _download(source, manga, chapter, key);
        } catch (_) {
          failure = 'Не удалось сохранить ${chapter.name}';
        }
        _active.remove(key);
        if (_cancelled.remove(key)) {
          await _remove(key); // deleted by the user while downloading
          failure = null;
        }
        if (failure != null) {
          lastError = 'Скачивание остановлено: $failure';
          _errorTitle = (source.key, manga);
          for (final (s, m, c) in _pending) { _active.remove(_key(s.key, m, c.id)); }
          _pending.clear();
        }
        notifyListeners();
      }
    } finally {
      // No await between the empty check and this: enqueue sees a free worker.
      _worker = null;
    }
  }

  /// Null on success or when the source does not offer the chapter.
  Future<String?> _download(MangaSource source, String manga, Chapter chapter,
      String key) async {
    final List<PageImage> pages;
    try {
      pages = await loadChapterPagesWithRetry(source, chapter);
    } catch (error) {
      // Paid/closed/removed chapters stay unavailable; skip, do not retry.
      if (!shouldRetryPageLoad(error)) return null;
      return 'нет связи с источником (${chapter.name})';
    }
    if (pages.isEmpty) return null;
    final dir = '${await _directory()}${Platform.pathSeparator}$key';
    final previous = _saved[key];
    // Resume keeps pages by index only if the source still lists the same
    // files (query strings may carry expiring tokens).
    List<String> paths(Iterable<String> urls) => [for (final u in urls) Uri.parse(u).path];
    if (previous != null &&
        !listEquals(paths(previous.urls), paths(pages.map((p) => p.url)))) {
      await Directory(dir).delete(recursive: true);
    }
    await Directory(dir).create(recursive: true);
    final urls = [for (final page in pages) page.url];
    // Written first, so a chapter interrupted by closing the app shows as partial.
    await _write(_Saved(dir, source.key, manga, chapter, urls, false, previous?.bytes ?? 0));
    final jobs = [for (var i = 0; i < pages.length; i++)
      <String, Object>{'url': pages[i].url, 'name': _pageName(i),
        'headers': Map<String, String>.from(pages[i].headers)}];
    // Pages download off the UI isolate; gentler if a reader opened meanwhile.
    final limit = ReaderActivity.isOpen ? 1 : concurrency;
    final download = _downloader;
    if (useIsolate) {
      await Isolate.run(() => download(dir, jobs, limit));
    } else {
      await download(dir, jobs, limit);
    }
    var present = 0, bytes = 0;
    for (var i = 0; i < pages.length; i++) {
      final file = File('$dir${Platform.pathSeparator}${_pageName(i)}');
      if (!await file.exists()) continue;
      if (!await _isImage(file)) {
        await file.delete(); // e.g. an HTML error page served with 200
        continue;
      }
      present++;
      bytes += await file.length();
    }
    final complete = present == pages.length;
    await _write(_Saved(dir, source.key, manga, chapter, urls, complete, bytes));
    return complete ? null
        : '${chapter.name} скачана не полностью ($present из ${pages.length} стр.)';
  }

  /// JPEG, PNG, GIF, WebP, BMP or AVIF/HEIF signature.
  static Future<bool> _isImage(File file) async {
    final handle = await file.open();
    try {
      final b = await handle.read(12);
      if (b.length < 12) return false;
      return (b[0] == 0xFF && b[1] == 0xD8) ||
          (b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) ||
          (b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) ||
          (b[0] == 0x42 && b[1] == 0x4D) ||
          (b[4] == 0x66 && b[5] == 0x74 && b[6] == 0x79 && b[7] == 0x70) ||
          (b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46 &&
            b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50);
    } finally {
      await handle.close();
    }
  }

  Future<void> _write(_Saved saved) async {
    final path = '${saved.dir}${Platform.pathSeparator}manifest.json';
    final tmp = File('$path.part');
    await tmp.writeAsString(jsonEncode(saved.toJson()), flush: true);
    await tmp.rename(path);
    _saved[_basename(saved.dir)] = saved;
  }

  Future<void> _remove(String key) async {
    if (_active[key] == DownloadStatus.downloading) {
      _cancelled.add(key); // the worker deletes it when the download ends
      return;
    }
    if (_active.remove(key) != null) {
      _pending.removeWhere((job) => _key(job.$1.key, job.$2, job.$3.id) == key);
    }
    final saved = _saved.remove(key);
    try {
      final dir = saved?.dir ?? '${await _directory()}${Platform.pathSeparator}$key';
      if (await Directory(dir).exists()) await Directory(dir).delete(recursive: true);
    } catch (_) {}
  }

  Future<void> delete(String source, String manga, String chapterId) async {
    await ready();
    await _remove(_key(source, manga, chapterId));
    notifyListeners();
  }

  Future<void> deleteTitle(String source, String manga) async {
    await ready();
    final keys = {
      for (final e in _title(source, manga)) _basename(e.dir),
      for (final (s, m, c) in _pending) if (s.key == source && m == manga) _key(source, manga, c.id),
    };
    for (final key in keys) { await _remove(key); }
    notifyListeners();
  }

  Future<void> deleteAll() async {
    await ready();
    final keys = {..._saved.keys, ..._active.keys};
    for (final key in keys) { await _remove(key); }
    notifyListeners();
  }

  Future<void> setAutoDeleteRead(bool value) async {
    await ready();
    _autoDeleteRead = value;
    notifyListeners();
    await (await SharedPreferences.getInstance()).setBool(autoDeleteKey, value);
  }

  /// With auto-delete on, drop this title's downloaded chapters that are read.
  Future<void> deleteRead(String source, String manga, bool Function(Chapter) isRead) async {
    await ready();
    if (!_autoDeleteRead) return;
    final read = [for (final e in _title(source, manga)) if (isRead(e.chapter)) e];
    for (final e in read) { await _remove(_basename(e.dir)); }
    if (read.isNotEmpty) notifyListeners();
  }
}
