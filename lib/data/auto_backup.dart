import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'library_store.dart';

/// «Автоматическая копия»: the manual backup format, written to the app's own
/// files directory (`<app data>/files/senreader_autobackup`). Never uploaded.
/// Android deletes this directory together with the app or its data.
class AutoBackup {
  AutoBackup({Future<String> Function()? root, DateTime Function()? clock})
      : _root = root ?? _defaultRoot, _clock = clock ?? DateTime.now;
  final Future<String> Function() _root;
  final DateTime Function() _clock;
  static const keep = 5;
  static const modeKey = 'senreader.autobackup.mode.v1';
  static const modes = ['off', 'daily', 'weekly'];
  static final _name = RegExp(r'^senreader-autobackup-(\d{1,15})\.json$');

  static Future<String> _defaultRoot() async {
    final sep = Platform.pathSeparator;
    return '${Directory(await getDatabasesPath()).parent.path}${sep}files${sep}senreader_autobackup';
  }

  static Future<String> mode() async {
    final value = (await SharedPreferences.getInstance()).getString(modeKey);
    return modes.contains(value) ? value! : 'weekly';
  }

  static Future<void> setMode(String mode) async {
    if (modes.contains(mode)) {
      await (await SharedPreferences.getInstance()).setString(modeKey, mode);
    }
  }

  static bool isDue(String mode, DateTime? last, DateTime now) {
    final period = switch (mode) {
      'daily' => const Duration(days: 1),
      'weekly' => const Duration(days: 7),
      _ => null,
    };
    if (period == null) return false;
    if (last == null) return true;
    // An hour of slack so an hourly worker or a daily app start does not
    // slip a whole period; a clock set back waits for the newer copy's age.
    return now.difference(last) >= period - const Duration(hours: 1);
  }

  Future<Directory> directory(String profileId) async {
    final base = await _root();
    return Directory(profileId.isEmpty ? base : '$base${Platform.pathSeparator}$profileId');
  }

  /// Copy time from the file name; null for files that are not copies.
  static DateTime? dateOf(File file) {
    final match = _name.firstMatch(file.uri.pathSegments.last);
    return match == null ? null
        : DateTime.fromMillisecondsSinceEpoch(int.parse(match.group(1)!));
  }

  /// Copies of [profileId], newest first. Other files are ignored.
  Future<List<File>> files(String profileId) async {
    final dir = await directory(profileId);
    if (!await dir.exists()) return [];
    final found = [await for (final entity in dir.list())
      if (entity is File && dateOf(entity) != null) entity];
    found.sort((a, b) => dateOf(b)!.compareTo(dateOf(a)!));
    return found;
  }

  /// Writes a copy of the active profile when one is due. Never throws: a
  /// failed copy must not fail the chapter check or app start.
  Future<File?> runIfDue({bool Function()? shouldStop}) async {
    try {
      final mode = await AutoBackup.mode();
      if (mode == 'off' || (shouldStop?.call() ?? false)) return null;
      final library = LibraryStore();
      await library.load();
      final existing = await files(library.profileId);
      if (!isDue(mode, existing.isEmpty ? null : dateOf(existing.first), _clock()) ||
          (shouldStop?.call() ?? false)) {
        return null;
      }
      return await write(library);
    } catch (error) {
      debugPrint('SenReaderAutoBackup status=error kind=${error.runtimeType}');
      return null;
    }
  }

  /// Exports [library], verifies the written file with the restore checks,
  /// and only then removes copies beyond the newest [keep].
  Future<File?> write(LibraryStore library) async {
    final raw = await library.exportBackup();
    // An empty (wiped or unreadable) library never rotates out good copies.
    final books = library.items.length;
    if (books == 0) return null;
    final dir = await directory(library.profileId);
    await dir.create(recursive: true);
    final file = File('${dir.path}${Platform.pathSeparator}'
        'senreader-autobackup-${_clock().millisecondsSinceEpoch}.json');
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(raw, flush: true);
    final written = await temp.readAsString();
    if (written != raw || library.previewBackup(written).books != books) {
      await temp.delete();
      throw const FormatException('Auto backup read-back mismatch');
    }
    await temp.rename(file.path);
    for (final old in (await files(library.profileId)).skip(keep)) {
      await old.delete();
    }
    return file;
  }
}
