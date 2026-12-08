import 'package:flutter/material.dart';
import '../data/library_store.dart';
import '../data/reading_history.dart';
import '../data/reading_stats.dart';

/// «Статистика»: read-only numbers from markers, history and statuses.
class StatisticsPage extends StatefulWidget {
  const StatisticsPage({super.key, required this.library});
  final LibraryStore library;
  @override State<StatisticsPage> createState() => _StatisticsPageState();
}

class _StatisticsPageState extends State<StatisticsPage> {
  ReadingStats? _stats;

  @override void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final history = await ReadingHistory(profileId: widget.library.profileId).load();
    if (!mounted) return;
    setState(() => _stats = ReadingStats.compute(
      widget.library.items, history, DateTime.now()));
  }

  static Widget _row(String title, String value, {String? subtitle}) => ListTile(
    contentPadding: EdgeInsets.zero, title: Text(title),
    subtitle: subtitle == null ? null : Text(subtitle),
    trailing: Text(value, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)));

  static Widget _section(String text) => Padding(
    padding: const EdgeInsets.only(top: 20, bottom: 4),
    child: Text(text, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)));

  @override Widget build(BuildContext context) {
    final stats = _stats;
    return Scaffold(
      appBar: AppBar(title: const Text('Статистика')),
      body: stats == null ? const Center(child: CircularProgressIndicator())
        : ListView(padding: const EdgeInsets.symmetric(horizontal: 16), children: [
          _section('Прочитано глав'),
          _row('За всё время', '${stats.totalRead}',
            subtitle: 'Отметки «прочитано» во всех переводах'),
          _row('На этой неделе', '${stats.week}'),
          _row('В этом месяце', '${stats.month}'),
          _row('Дней чтения подряд', '${stats.streak}'),
          Text('Неделя, месяц и дни подряд считаются по «Истории»: последние '
              '${ReadingHistory.limit} открытых глав. Отметки без даты (вручную, '
              'из копии или до появления истории) входят только в «за всё время».',
            style: Theme.of(context).textTheme.bodySmall),
          _section('Произведения по статусам'),
          for (final (status, label) in const [('reading', 'Читаю'),
              ('planned', 'В планах'), ('completed', 'Прочитано'), ('dropped', 'Заброшено')])
            _row(label, '${stats.byStatus[status] ?? 0}'),
          _section('Больше всего глав · за всё время'),
          if (stats.top.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 8),
            child: Text('Пока нет отметок о прочтении.')),
          for (final item in stats.top) _row(item.title, '${item.chapters}'),
          const SizedBox(height: 24),
        ]),
    );
  }
}
