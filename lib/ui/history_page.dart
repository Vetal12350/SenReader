import 'package:flutter/material.dart';
import '../core/chapter_identity.dart';
import '../data/catalog_repository.dart';
import '../data/chapter_alert_controller.dart';
import '../data/library_store.dart';
import '../data/reading_history.dart';
import 'detail_page.dart';
import 'reader_page.dart';
import 'widgets.dart';

/// «История»: recently opened chapters, newest first.
class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key, required this.library, required this.repository,
    this.alerts});
  final LibraryStore library;
  final CatalogRepository repository;
  final ChapterAlertController? alerts;
  @override State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  late final ReadingHistory _history = ReadingHistory(profileId: widget.library.profileId);
  List<HistoryEntry>? _entries;
  bool _opening = false;

  @override void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final entries = await _history.load();
    if (mounted) setState(() => _entries = entries);
  }

  static String _two(int value) => value.toString().padLeft(2, '0');

  static String _day(DateTime at) {
    final now = DateTime.now();
    final days = DateTime(now.year, now.month, now.day)
        .difference(DateTime(at.year, at.month, at.day)).inDays;
    return days == 0 ? 'Сегодня' : days == 1 ? 'Вчера'
        : '${_two(at.day)}.${_two(at.month)}.${at.year}';
  }

  void _error(String message) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _open(HistoryEntry entry) async {
    if (_opening) return;
    _opening = true;
    try {
      await widget.library.load();
      final saved = widget.library.items.where((book) => book.key == entry.book &&
          book.entries[entry.source]?.id == entry.titleId).firstOrNull;
      final source = widget.repository.sources[entry.source];
      if (!mounted) return;
      if (saved == null) { _error('Произведения больше нет в библиотеке'); return; }
      // Progress is saved only for the active translation: never switch it here.
      if (source == null || saved.preferredSource != entry.source) {
        await Navigator.push(context, MaterialPageRoute(builder: (_) => DetailPage(
          book: saved.toUnified(), repository: widget.repository,
          library: widget.library, alerts: widget.alerts)));
        return;
      }
      final detail = await source.detail(saved.entries[entry.source]!);
      if (!mounted) return;
      final chapter = detail.chapters.where((c) => entry.chapterId.isNotEmpty
          ? c.id == entry.chapterId : c.name == entry.chapterName).firstOrNull;
      if (chapter == null) { _error('Глава больше недоступна'); return; }
      final page = saved.pageIndexFor(chapter, entry.source);
      await Navigator.push(context, MaterialPageRoute(builder: (_) => ReaderPage(
        book: saved.toUnified(), chapter: chapter, sourceKey: entry.source,
        repository: widget.repository, library: widget.library,
        chapters: detail.chapters,
        // The library keeps pages of recent chapters only; older come from here.
        initialPage: page > 0 ? page : entry.pageIndex)));
      await _reload();
    } catch (_) {
      _error('Не удалось открыть главу');
    } finally {
      _opening = false;
    }
  }

  Future<void> _clear() async {
    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Очистить историю?'),
      content: const Text('Отметки о прочтении и сохранённые страницы останутся.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Отмена')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Очистить')),
      ]));
    if (confirmed != true) return;
    await _history.clear();
    await _reload();
  }

  @override Widget build(BuildContext context) {
    final entries = _entries;
    final muted = TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 12);
    return Scaffold(
      appBar: AppBar(title: const Text('История'), actions: [
        if (entries?.isNotEmpty ?? false)
          IconButton(tooltip: 'Очистить историю', icon: const Icon(Icons.delete_sweep_outlined),
            onPressed: _clear),
      ]),
      body: entries == null ? const Center(child: CircularProgressIndicator())
        : entries.isEmpty ? const EmptyView(icon: Icons.history,
            text: 'Здесь появятся открытые главы')
        : ListView.builder(
            itemCount: entries.length,
            itemBuilder: (context, index) {
              final entry = entries[index];
              final at = DateTime.fromMillisecondsSinceEpoch(entry.at);
              final day = _day(at);
              final newDay = index == 0 ||
                  day != _day(DateTime.fromMillisecondsSinceEpoch(entries[index - 1].at));
              return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (newDay) Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                  child: Text(day, style: const TextStyle(fontWeight: FontWeight.w700))),
                ListTile(
                  title: Text(entry.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text([
                    displayChapterName(entry.chapterName),
                    if (entry.pageCount > 0) 'стр. ${entry.pageIndex + 1}/${entry.pageCount}',
                    '${_two(at.hour)}:${_two(at.minute)}',
                  ].join(' · '), style: muted),
                  onTap: () => _open(entry),
                  trailing: IconButton(tooltip: 'Убрать из истории',
                    icon: const Icon(Icons.close),
                    onPressed: () async {
                      await _history.remove(entry);
                      await _reload();
                    }),
                ),
              ]);
            }),
    );
  }
}
