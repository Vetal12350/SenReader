import 'package:flutter_test/flutter_test.dart';
import 'package:senreader/core/models.dart';
import 'package:senreader/data/library_store.dart';
import 'package:senreader/data/reading_history.dart';
import 'package:senreader/data/reading_stats.dart';

void main() {
  SavedBook book(String title, String status, Set<String> read) => SavedBook(
    title: title, status: status, preferredSource: 'senkuro',
    entries: {'senkuro': MangaEntry(source: 'senkuro', id: title, title: title)},
    readChapterKeys: read);
  HistoryEntry visit(SavedBook book, int chapter, DateTime at) => HistoryEntry(
    book: book.key, title: book.title, source: 'senkuro', titleId: book.title,
    chapterId: 'id$chapter', chapterName: 'Глава $chapter', pageIndex: 0,
    pageCount: 10, at: at.millisecondsSinceEpoch);

  // Tuesday 8 December 2026, 15:00 local time.
  final now = DateTime(2026, 12, 8, 15);

  test('statistics from fixed markers, history and statuses', () {
    final a = book('A', 'reading', {for (var i = 1; i <= 6; i++) 'senkuro|v0:c$i'});
    final b = book('B', 'completed', {'senkuro|v0:c1', 'senkuro|v0:c2',
      'v0:c1', 'senkuro:legacy'}); // legacy unscoped duplicates are not counted
    final c = book('C', 'planned', {});
    final d = book('D', 'viewed', {'readmanga|id:x'});
    final e = book('E', 'dropped', {});
    final history = [
      visit(a, 6, DateTime(2026, 12, 8, 9)),   // today, this week
      visit(a, 5, DateTime(2026, 12, 7, 22)),  // Monday, this week
      visit(a, 4, DateTime(2026, 12, 6, 12)),  // Sunday, last week, this month
      visit(a, 3, DateTime(2026, 12, 1, 12)),  // this month
      visit(a, 2, DateTime(2026, 11, 30, 12)), // last month
      visit(a, 9, DateTime(2026, 12, 8, 10)),  // opened, but not marked read
      visit(b, 2, DateTime(2026, 12, 5, 12)),
    ];
    final stats = ReadingStats.compute([a, b, c, d, e], history, now);
    expect(stats.totalRead, 9);
    expect(stats.week, 2);
    expect(stats.month, 5);
    expect(stats.byStatus, {'reading': 1, 'planned': 1, 'completed': 1, 'dropped': 1});
    expect(stats.streak, 4, reason: '5–8 December');
    expect(stats.top.map((t) => (t.title, t.chapters)).toList(),
      [('A', 6), ('B', 2), ('D', 1)]);
  });

  test('streak survives a day not yet read, breaks on a gap; empty data is zero', () {
    final a = book('A', 'reading', {'senkuro|v0:c1'});
    expect(ReadingStats.compute([a], [visit(a, 1, DateTime(2026, 12, 7, 23)),
      visit(a, 2, DateTime(2026, 12, 6, 1))], now).streak, 2);
    expect(ReadingStats.compute([a], [visit(a, 1, DateTime(2026, 12, 6))], now).streak, 0);
    final empty = ReadingStats.compute([], [], now);
    expect((empty.totalRead, empty.week, empty.month, empty.streak), (0, 0, 0, 0));
    expect(empty.top, isEmpty);
    expect(empty.byStatus, {'reading': 0, 'planned': 0, 'completed': 0, 'dropped': 0});
  });
}
