import '../core/chapter_identity.dart';
import '../core/models.dart';
import 'library_store.dart';
import 'reading_history.dart';

/// Read-only numbers for «Статистика», built only from data the app keeps:
/// read markers (no dates: all time), reading history (dated, last
/// [ReadingHistory.limit] chapters) and library statuses.
class ReadingStats {
  const ReadingStats({required this.totalRead, required this.week,
    required this.month, required this.byStatus, required this.streak,
    required this.top});
  final int totalRead, week, month, streak;
  final Map<String, int> byStatus;
  final List<({String title, int chapters})> top;

  // Source-scoped markers only; legacy unscoped keys are kept duplicates.
  static int _read(SavedBook book) =>
      book.readChapterKeys.where((key) => key.contains('|')).length;

  // Calendar arithmetic via the constructor: Duration math breaks across DST.
  static DateTime _day(DateTime at) => DateTime(at.year, at.month, at.day);

  static ReadingStats compute(List<SavedBook> books, List<HistoryEntry> history,
      DateTime now) {
    final byKey = {for (final book in books) book.key: book};
    final today = _day(now);
    final weekStart = DateTime(today.year, today.month, today.day - today.weekday + 1);
    final monthStart = DateTime(now.year, now.month);
    var week = 0, month = 0;
    final days = <DateTime>{};
    for (final entry in history) {
      final at = DateTime.fromMillisecondsSinceEpoch(entry.at);
      days.add(_day(at));
      final book = byKey[entry.book];
      // A visit counts as read only while its chapter still has a marker.
      if (book == null || !book.readChapterKeys.contains(sourceChapterKey(
          Chapter(id: entry.chapterId, name: entry.chapterName), entry.source))) {
        continue;
      }
      if (!at.isBefore(weekStart)) week++;
      if (!at.isBefore(monthStart)) month++;
    }
    // Today not read yet keeps yesterday's streak alive.
    var day = days.contains(today) ? today
        : DateTime(today.year, today.month, today.day - 1);
    var streak = 0;
    while (days.contains(day)) {
      streak++;
      day = DateTime(day.year, day.month, day.day - 1);
    }
    final top = [for (final book in books)
      if (_read(book) > 0) (title: book.title, chapters: _read(book))]
      ..sort((a, b) => b.chapters.compareTo(a.chapters));
    return ReadingStats(
      totalRead: books.fold(0, (sum, book) => sum + _read(book)),
      week: week, month: month, streak: streak, top: top.take(5).toList(),
      byStatus: {for (final status in const ['reading', 'planned', 'completed', 'dropped'])
        status: books.where((book) => book.status == status).length});
  }
}
