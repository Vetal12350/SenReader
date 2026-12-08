import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// One opened chapter in «История». Display data only: read markers and
/// reading progress live in the library and are never derived from here.
class HistoryEntry {
  const HistoryEntry({required this.book, required this.title,
    required this.source, required this.titleId, required this.chapterId,
    required this.chapterName, required this.pageIndex, required this.pageCount,
    required this.at});
  final String book, title, source, titleId, chapterId, chapterName;
  final int pageIndex, pageCount, at;

  /// One entry per chapter of a given source translation.
  String get id => '$book|$source|${chapterId.isEmpty ? 'name:$chapterName' : 'id:$chapterId'}';

  Map<String, dynamic> toJson() => {'book': book, 'title': title,
    'source': source, 'titleId': titleId, 'chapterId': chapterId,
    'chapterName': chapterName, 'pageIndex': pageIndex,
    'pageCount': pageCount, 'at': at};

  static HistoryEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final strings = [for (final key in const ['book', 'title', 'source',
        'titleId', 'chapterId', 'chapterName']) raw[key]];
    if (strings.any((value) => value is! String || value.length > 512) ||
        raw['pageIndex'] is! num || raw['pageCount'] is! num || raw['at'] is! num) {
      return null;
    }
    return HistoryEntry(book: raw['book'] as String, title: raw['title'] as String,
      source: raw['source'] as String, titleId: raw['titleId'] as String,
      chapterId: raw['chapterId'] as String, chapterName: raw['chapterName'] as String,
      pageIndex: (raw['pageIndex'] as num).toInt().clamp(0, 100000),
      pageCount: (raw['pageCount'] as num).toInt().clamp(0, 100000),
      at: (raw['at'] as num).toInt().clamp(0, 9999999999999));
  }
}

/// Small device-local list of recent reader visits, newest first. Not synced
/// and stored apart from the library, so clearing it cannot touch progress.
class ReadingHistory {
  ReadingHistory({this.profileId = ''});
  final String profileId;
  static const limit = 200;
  static const _baseKey = 'senreader.history.v1';
  String get _key => profileId.isEmpty ? _baseKey : '$_baseKey.user.$profileId';

  Future<List<HistoryEntry>> load() async {
    final raw = (await SharedPreferences.getInstance()).getString(_key);
    if (raw == null) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded.map(HistoryEntry.fromJson).whereType<HistoryEntry>()
          .take(limit).toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> _write(List<HistoryEntry> entries) async =>
      (await SharedPreferences.getInstance()).setString(_key,
        jsonEncode([for (final entry in entries.take(limit)) entry.toJson()]));

  Future<void> record(HistoryEntry entry) async {
    final entries = await load();
    entries.removeWhere((old) => old.id == entry.id);
    await _write([entry, ...entries]);
  }

  Future<void> remove(HistoryEntry entry) async {
    final entries = await load();
    entries.removeWhere((old) => old.id == entry.id);
    await _write(entries);
  }

  Future<void> clear() async => (await SharedPreferences.getInstance()).remove(_key);
}
