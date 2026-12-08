import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:senreader/core/models.dart';
import 'package:senreader/data/auto_backup.dart';
import 'package:senreader/data/library_store.dart';

SavedBook _book(String title, {Set<String> read = const {}}) => SavedBook(
  title: title, status: 'reading', lastSource: 'senkuro', preferredSource: 'senkuro',
  lastChapter: 'Глава 3', lastChapterId: 'c3', lastPageIndex: 4, lastPageCount: 10,
  entries: {'senkuro': MangaEntry(source: 'senkuro', id: title, title: title)},
  readChapterKeys: {...read});

Future<LibraryStore> _library(List<SavedBook> books) async {
  SharedPreferences.setMockInitialValues({LibraryStore.storageKey:
    jsonEncode([for (final book in books) book.toJson()])});
  final library = LibraryStore();
  await library.load();
  return library;
}

void main() {
  late Directory dir;
  var now = DateTime(2026, 12, 8, 10);
  AutoBackup backup() => AutoBackup(root: () async => dir.path, clock: () => now);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('senreader-autobackup-test-');
    now = DateTime(2026, 12, 8, 10);
  });
  tearDown(() async { if (await dir.exists()) await dir.delete(recursive: true); });

  test('due-time: off never, first copy at once, then by period with an hour of slack', () {
    final at = DateTime(2026, 12, 8, 10);
    expect(AutoBackup.isDue('off', null, at), isFalse);
    expect(AutoBackup.isDue('weekly', null, at), isTrue);
    expect(AutoBackup.isDue('daily', null, at), isTrue);
    final last = at.subtract(const Duration(hours: 22));
    expect(AutoBackup.isDue('daily', last, at), isFalse);
    expect(AutoBackup.isDue('daily', at.subtract(const Duration(hours: 23)), at), isTrue);
    expect(AutoBackup.isDue('weekly', at.subtract(const Duration(days: 6)), at), isFalse);
    expect(AutoBackup.isDue('weekly', at.subtract(const Duration(days: 7)), at), isTrue);
    // A clock set back never blocks copies forever, and never writes every run.
    expect(AutoBackup.isDue('weekly', at.add(const Duration(days: 3)), at), isFalse);
  });

  test('mode defaults to weekly and ignores unknown values', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await AutoBackup.mode(), 'weekly');
    await AutoBackup.setMode('daily');
    expect(await AutoBackup.mode(), 'daily');
    await AutoBackup.setMode('hourly');
    expect(await AutoBackup.mode(), 'daily');
    SharedPreferences.setMockInitialValues({AutoBackup.modeKey: 'garbage'});
    expect(await AutoBackup.mode(), 'weekly');
  });

  test('keeps the 5 newest copies and rotates out older ones', () async {
    final library = await _library([_book('A')]);
    final stamps = <int>[];
    for (var i = 0; i < 7; i++) {
      now = DateTime(2026, 12, 1 + i, 10);
      stamps.add(now.millisecondsSinceEpoch);
      expect(await backup().write(library), isNotNull);
    }
    final files = await backup().files('');
    expect(files, hasLength(5));
    expect([for (final file in files) AutoBackup.dateOf(file)!.millisecondsSinceEpoch],
      stamps.reversed.take(5).toList(), reason: 'newest first, two oldest deleted');
    expect(dir.listSync().whereType<File>().where((f) => f.path.endsWith('.tmp')), isEmpty);
    // Foreign files in the folder are never touched by rotation.
    final foreign = File('${dir.path}${Platform.pathSeparator}notes.json')..writeAsStringSync('{}');
    now = DateTime(2026, 12, 20);
    await backup().write(library);
    expect(foreign.existsSync(), isTrue);
  });

  test('runIfDue writes only when due, never for an empty library or an open reader', () async {
    await _library([_book('A')]);
    await AutoBackup.setMode('daily');
    expect(await backup().runIfDue(shouldStop: () => true), isNull, reason: 'reader open');
    expect(await backup().files(''), isEmpty);
    expect(await backup().runIfDue(), isNotNull);
    now = now.add(const Duration(hours: 5));
    expect(await backup().runIfDue(), isNull, reason: 'not due yet');
    now = now.add(const Duration(days: 1));
    expect(await backup().runIfDue(), isNotNull);
    expect(await backup().files(''), hasLength(2));
    await AutoBackup.setMode('off');
    now = now.add(const Duration(days: 30));
    expect(await backup().runIfDue(), isNull);

    // A wiped or unreadable library must not rotate out good older copies.
    SharedPreferences.setMockInitialValues({AutoBackup.modeKey: 'daily'});
    expect(await backup().runIfDue(), isNull);
    expect(await backup().files(''), hasLength(2));
  });

  test('copies are per profile', () async {
    final library = await _library([_book('A')]);
    await library.switchProfile('user_1');
    await library.importBackup(jsonEncode({'format': 'senreader.library.backup.v1',
      'books': [_book('B').toJson()]}));
    final file = await backup().write(library);
    expect(file!.parent.path, endsWith('user_1'));
    expect(await backup().files(''), isEmpty);
    expect(await backup().files('user_1'), hasLength(1));
  });

  test('a copy restores through the existing verified import, without overwriting', () async {
    final library = await _library([
      _book('A', read: {'senkuro|v0:c1', 'senkuro|v0:c2'}), _book('B')]);
    final file = (await backup().write(library))!;
    final raw = await file.readAsString();
    expect(raw, await library.exportBackup(), reason: 'same format as manual export');
    expect(library.previewBackup(raw).books, 2);

    // Device lost one title and changed progress of another.
    SharedPreferences.setMockInitialValues({LibraryStore.storageKey:
      jsonEncode([(_book('A')..lastPageIndex = 9).toJson()])});
    final restored = LibraryStore();
    await restored.load();
    final report = await restored.importBackup(raw);
    expect(report, (added: 1, skipped: 1));
    final a = restored.items.firstWhere((book) => book.title == 'A');
    expect(a.lastPageIndex, 9, reason: 'existing on-device title wins');
    expect(restored.items.map((book) => book.title), containsAll(['A', 'B']));

    // A damaged copy is rejected by the same verification, nothing imported.
    await file.writeAsString(raw.substring(0, raw.length ~/ 2));
    expect(() => restored.previewBackup(file.readAsStringSync()), throwsFormatException);
  });
}
