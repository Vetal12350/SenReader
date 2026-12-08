import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../data/auto_backup.dart';
import '../data/catalog_repository.dart';
import '../data/chapter_alert_controller.dart';
import '../data/chapter_checker.dart';
import '../data/chapter_downloads.dart';
import '../data/chapter_scan_runner.dart';
import '../data/incognito.dart';
import '../data/library_store.dart';
import '../data/reader_activity.dart';
import 'chapter_notifications_panel.dart';
import 'reader_page.dart';
import '../data/theme_controller.dart';
import '../data/firebase_account_service.dart';
import 'cloud_account_panel.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.repository, required this.library,
    required this.alerts, this.themes, this.accounts, this.autoBackup});
  /// Tests point automatic copies at a temporary folder.
  final AutoBackup? autoBackup;
  final CatalogRepository repository;
  final LibraryStore library;
  final ChapterAlertController alerts;
  final ThemeController? themes;
  final FirebaseAccountService? accounts;
  @override State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  bool _backupBusy = false;
  String? _backupResult;
  String? _lastBackupDigest;

  Future<void> _saveBackup() async {
    if (_backupBusy) return;
    setState(() => _backupBusy = true);
    try {
      final raw = await widget.library.exportBackup();
      final preview = widget.library.previewBackup(raw);
      final bytes = Uint8List.fromList(utf8.encode(raw));
      final digest = sha256.convert(bytes).toString();
      final result = await FilePicker.saveFile(
        dialogTitle: 'Сохранить резервную копию SenReader',
        fileName: 'senreader-backup-${DateTime.now().millisecondsSinceEpoch}.json',
        type: FileType.custom, allowedExtensions: ['json'], bytes: bytes);
      if (result == null || !mounted) return;
      setState(() {
        _lastBackupDigest = digest;
        _backupResult = 'Сохранение завершено: ${preview.books} произведений. '
            'Открой файл кнопкой «Проверить файл копии», чтобы проверить запись.\nSHA-256: $digest';
      });
    } catch (error) {
      debugPrint('SenReaderBackup stage=save status=error kind='
          '${error is PlatformException ? 'platform' : error is FormatException ? 'format' : 'other'}');
      if (mounted) setState(() => _backupResult =
        'Не удалось сохранить файл резервной копии. Выбери доступную папку и повтори.');
    } finally {
      if (mounted) setState(() => _backupBusy = false);
    }
  }

  Future<void> _verifyBackupFile() async {
    if (_backupBusy) return;
    setState(() => _backupBusy = true);
    try {
      final result = await FilePicker.pickFiles(type: FileType.custom,
        allowedExtensions: ['json'], withData: false);
      if (result == null) return;
      final selected = result.files.single;
      const maxBytes = 8 * 1024 * 1024;
      if (selected.path == null || selected.size > maxBytes) {
        throw const FormatException('Backup file unavailable or too large');
      }
      final file = File(selected.path!);
      if (await file.length() > maxBytes) throw const FormatException('Backup too large');
      final bytes = await file.readAsBytes();
      final preview = widget.library.previewBackup(utf8.decode(bytes));
      final digest = sha256.convert(bytes).toString();
      if (_lastBackupDigest != null && digest != _lastBackupDigest) {
        throw const FormatException('Backup differs from saved snapshot');
      }
      if (mounted) setState(() => _backupResult =
        'Файл проверен: ${preview.books} произведений. '
        'Совместимый формат, импорт не выполнялся.\nSHA-256: $digest');
    } catch (error) {
      debugPrint('SenReaderBackup stage=verify status=error kind='
          '${error is PlatformException ? 'platform' : error is FormatException ? 'format' : 'other'}');
      if (mounted) setState(() => _backupResult =
        'Файл не прошёл проверку. Выбери сохранённую копию SenReader.');
    } finally {
      if (mounted) setState(() => _backupBusy = false);
    }
  }

  late final AutoBackup _auto = widget.autoBackup ?? AutoBackup();
  String _autoMode = 'weekly';
  List<File> _autoFiles = const [];
  String? _autoDir;

  @override void initState() {
    super.initState();
    unawaited(_loadAutoBackup());
  }

  Future<void> _loadAutoBackup() async {
    try {
      final mode = await AutoBackup.mode();
      final profile = widget.library.profileId;
      final dir = (await _auto.directory(profile)).path;
      final files = await _auto.files(profile);
      if (mounted) setState(() { _autoMode = mode; _autoDir = dir; _autoFiles = files; });
    } catch (_) { /* The section then shows no copies; manual export still works. */ }
  }

  Future<void> _setAutoMode(String mode) async {
    setState(() => _autoMode = mode);
    await AutoBackup.setMode(mode);
    // The first copy is due at once; the reader is not open on this screen.
    await _auto.runIfDue(shouldStop: () => ReaderActivity.isOpen);
    await _loadAutoBackup();
  }

  static String _date(DateTime at) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(at.day)}.${two(at.month)}.${at.year} ${two(at.hour)}:${two(at.minute)}';
  }

  Future<void> _restoreAutoBackup() async {
    final files = _autoFiles;
    final file = files.length == 1 ? files.single : await showDialog<File>(
      context: context, builder: (context) => SimpleDialog(
        title: const Text('Выбери автокопию'),
        children: [for (final file in files) SimpleDialogOption(
          onPressed: () => Navigator.pop(context, file),
          child: Text(_date(AutoBackup.dateOf(file)!)))]));
    if (file == null || !mounted) return;
    try {
      if (await file.length() > 8 * 1024 * 1024) throw const FormatException('Backup too large');
      await _restoreBackup(await file.readAsString());
    } catch (_) {
      _badBackup();
    }
  }

  Future<void> _pasteBackup() async {
    try {
      final raw = (await Clipboard.getData('text/plain'))?.text;
      if (raw == null || raw.isEmpty) throw const FormatException('Пустой буфер');
      await _restoreBackup(raw);
    } catch (_) {
      _badBackup();
    }
  }

  void _badBackup() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('Резервная копия повреждена или не относится к SenReader.')));
  }

  /// Verified, confirmed, non-destructive restore; throws on a bad copy.
  Future<void> _restoreBackup(String raw) async {
    final preview = widget.library.previewBackup(raw);
    if (!mounted) return;
    final approved = await showDialog<bool>(context: context,
      builder: (context) => AlertDialog(
        title: const Text('Восстановить библиотеку?'),
        content: Text('Найдено произведений: ${preview.books}. '
            'Существующие записи не заменяются и не удаляются. '
            'Импортируй только собственную сохранённую копию.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(context, true),
            child: const Text('Импортировать')),
        ],
      ));
    if (approved != true || !mounted) return;
    final report = await widget.library.importBackup(raw);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('Добавлено: ${report.added}; уже существовали: ${report.skipped}.')));
  }

  bool checking = false;
  ChapterScanReport? report;
  String? error;

  Future<void> _check() async {
    if (checking) return;
    setState(() { checking = true; error = null; });
    try {
      final next = await ChapterScanRunner(repository: widget.repository,
          library: widget.library, preferences: widget.alerts.preferences).checkManual();
      if (mounted) setState(() { report = next; checking = false; });
    } catch (_) {
      if (mounted) setState(() {
        checking = false;
        error = 'Не удалось завершить проверку глав. Попробуй позже.';
      });
    }
  }

  Future<void> _open(ChapterDiscovery discovery) async {
    final saved = widget.library.get(discovery.book);
    if (saved == null || !saved.entries.containsKey(discovery.sourceKey)) return;
    final source = widget.repository.sources[discovery.sourceKey];
    final entry = saved.entries[discovery.sourceKey];
    if (source == null || entry == null) return;
    try {
      final detail = await source.detail(entry);
      if (!mounted || !(widget.library.get(discovery.book)?.entries.containsKey(discovery.sourceKey) ?? false)) return;
      if (!detail.chapters.any((chapter) => chapter.id == discovery.chapter.id)) return;
      await Navigator.push(context, MaterialPageRoute(builder: (_) => ReaderPage(
        book: saved.toUnified(), chapter: discovery.chapter,
        sourceKey: discovery.sourceKey, repository: widget.repository,
        library: widget.library, chapters: detail.chapters,
      )));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Не удалось открыть главу.')));
    }
  }

  @override Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Настройки')),
    body: ListView(padding: const EdgeInsets.all(16), children: [
      if (widget.accounts != null) ...[
        CloudAccountPanel(accounts: widget.accounts!),
        const SizedBox(height: 24),
      ],
      const Text('Оформление', style: TextStyle(
        fontSize: 20, fontWeight: FontWeight.w700)),
      const SizedBox(height: 10),
      Builder(builder: (context) {
        final controller = widget.themes;
        if (controller == null) return const SizedBox.shrink();
        return AnimatedBuilder(animation: controller, builder: (context, _) =>
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final option in const [
              (ThemeMode.dark, 'Тёмная'),
              (ThemeMode.light, 'Светлая'),
              (ThemeMode.system, 'Системная'),
            ])
              ChoiceChip(
                key: ValueKey('theme-${option.$1.name}'),
                label: Text(option.$2),
                selected: controller.mode == option.$1,
                onSelected: (_) => controller.setMode(option.$1),
              ),
          ]),
        );
      }),
      const SizedBox(height: 16),
      ValueListenableBuilder<bool>(valueListenable: Incognito.enabled,
        builder: (context, on, _) => SwitchListTile(contentPadding: EdgeInsets.zero,
          key: const Key('settings-incognito'),
          title: const Text('Режим инкогнито'),
          subtitle: const Text('Чтение не попадает в историю и не меняет позицию, '
            '«Читаемое сейчас» и отметки о прочтении. Отметки вручную работают. '
            'Выключается при перезапуске приложения.'),
          value: on, onChanged: (value) => Incognito.enabled.value = value)),
      const SizedBox(height: 24),
      const Text('Уведомления', style: TextStyle(
        fontSize: 20, fontWeight: FontWeight.w700)),
      const SizedBox(height: 10),
      ChapterNotificationsPanel(alerts: widget.alerts),
      const SizedBox(height: 12),
      FilledButton.icon(onPressed: checking ? null : _check,
        icon: const Icon(Icons.refresh),
        label: Text(checking ? 'Проверяем источник…' : 'Проверить новые главы')),
      if (error != null) Text(error!),
      if (report != null) ...[
        const SizedBox(height: 12),
        Text('Проверено произведений: ${report!.checkedTitles}. '
            'Обновлено произведений: ${report!.updatedTitles}. '
            'Новых доступных глав: ${report!.discoveries.length}. '
            'Первая проверка источника сохраняет исходное состояние.'),
        for (final discovery in report!.discoveries)
          ListTile(title: Text(discovery.book.title),
            subtitle: Text('${discovery.chapter.name} · ${discovery.sourceKey}'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _open(discovery)),
        for (final warning in report!.warnings.take(8))
          Padding(padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(warning, style: const TextStyle(color: Color(0xFFFFBE80)))),
      ],
      const Text('Резервная копия библиотеки', style: TextStyle(
        fontSize: 20, fontWeight: FontWeight.w700)),
      const SizedBox(height: 8),
      const Text('Сохрани JSON-файл в отдельном надёжном месте и проверь его. '
          'Копия содержит книги, источники, избранное, историю и прогресс чтения. '
          'Уведомления, тема и авторизация в эту копию не входят.'),
      const SizedBox(height: 10),
      Wrap(spacing: 8, runSpacing: 8, children: [
        OutlinedButton.icon(
          key: const Key('backup-save'),
          onPressed: _backupBusy ? null : _saveBackup,
          icon: const Icon(Icons.save_alt),
          label: const Text('Сохранить копию в…')),
        OutlinedButton.icon(
          key: const Key('backup-verify'),
          onPressed: _backupBusy ? null : _verifyBackupFile,
          icon: const Icon(Icons.fact_check_outlined),
          label: const Text('Проверить файл копии')),
        OutlinedButton.icon(
          key: const Key('backup-restore'),
          onPressed: _backupBusy ? null : _pasteBackup,
          icon: const Icon(Icons.restore),
          label: const Text('Импорт из буфера')),
      ]),
      if (_backupResult != null) Padding(
        padding: const EdgeInsets.only(top: 12),
        child: SelectableText(_backupResult!)),
      const SizedBox(height: 16),
      const Text('Автоматическая копия', style: TextStyle(
        fontSize: 16, fontWeight: FontWeight.w700)),
      const SizedBox(height: 6),
      const Text('Та же копия, что и вручную, создаётся сама при запуске приложения '
          'или фоновой проверке глав (не во время чтения). Хранятся последние 5 копий '
          'во внутренней памяти приложения: другие приложения её не видят, никуда '
          'не отправляется. Копии удаляются вместе с приложением или при очистке '
          'его данных, поэтому иногда сохраняй копию на телефон кнопкой '
          '«Сохранить копию в…».'),
      const SizedBox(height: 8),
      Wrap(spacing: 8, children: [
        for (final option in const [('off', 'Выкл.'), ('daily', 'Ежедневно'),
            ('weekly', 'Еженедельно')])
          ChoiceChip(key: ValueKey('autobackup-${option.$1}'),
            label: Text(option.$2), selected: _autoMode == option.$1,
            onSelected: _backupBusy ? null : (_) => _setAutoMode(option.$1)),
      ]),
      const SizedBox(height: 8),
      Text(_autoFiles.isEmpty ? 'Автокопий пока нет.'
          : 'Последняя автокопия: ${_date(AutoBackup.dateOf(_autoFiles.first)!)} '
            '(всего ${_autoFiles.length}).', key: const Key('autobackup-last')),
      if (_autoDir != null) SelectableText('Папка: $_autoDir',
        style: Theme.of(context).textTheme.bodySmall),
      if (_autoFiles.isNotEmpty) Padding(
        padding: const EdgeInsets.only(top: 8),
        child: OutlinedButton.icon(
          key: const Key('autobackup-restore'),
          onPressed: _backupBusy ? null : _restoreAutoBackup,
          icon: const Icon(Icons.settings_backup_restore),
          label: const Text('Восстановить из автокопии'))),
      const SizedBox(height: 24),
      const Text('Скачанные главы', style: TextStyle(
        fontSize: 20, fontWeight: FontWeight.w700)),
      FutureBuilder<void>(future: ChapterDownloads.instance.ready(),
        builder: (context, _) => AnimatedBuilder(animation: ChapterDownloads.instance,
          builder: (context, _) {
            final downloads = ChapterDownloads.instance;
            return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Занято на устройстве: ${ChapterDownloads.formatBytes(downloads.totalBytes)}'),
              SwitchListTile(contentPadding: EdgeInsets.zero,
                key: const Key('downloads-delete-read'),
                title: const Text('Удалять главу после прочтения'),
                subtitle: const Text('Скачанная глава удаляется при выходе из ридера, '
                  'если она отмечена прочитанной. Выключено по умолчанию.'),
                value: downloads.autoDeleteRead,
                onChanged: downloads.setAutoDeleteRead),
              if (downloads.totalBytes > 0) OutlinedButton.icon(
                onPressed: () async {
                  final ok = await showDialog<bool>(context: context, builder: (context) =>
                    AlertDialog(title: const Text('Удалить все скачанные главы?'),
                      content: const Text('Отметки и позиция чтения не изменятся.'),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(context, false),
                          child: const Text('Отмена')),
                        FilledButton(onPressed: () => Navigator.pop(context, true),
                          child: const Text('Удалить')),
                      ]));
                  if (ok == true) await downloads.deleteAll();
                },
                icon: const Icon(Icons.delete_outline),
                label: const Text('Удалить все скачанные')),
            ]);
          })),
    ]),
  );
}
