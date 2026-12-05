import 'dart:convert';

import 'db.dart';
import 'restore.dart';
import 'sources.dart';
import 'telegram.dart';

/// The local record of what was already uploaded, made portable: a small JSON
/// in the phone's Downloads folder, plus a rebuild straight from Telegram for
/// the case where the app was uninstalled and its database went with it.
class RecordTools {
  RecordTools({required this.tg, required this.db});

  final TelegramService tg;
  final BackupDb db;

  static const String fileName = 'telegram-backup-record.json';

  /// Writes the uploaded-file record to Downloads. Returns the visible path.
  Future<String?> exportToDownloads() async {
    final data = await db.exportDone();
    final text = const JsonEncoder.withIndent(' ').convert(data);
    return Sources.saveRecord(text, fileName);
  }

  /// Reads that JSON back from Downloads and merges it into the database.
  Future<int> importFromDownloads() async {
    final raw = await Sources.readRecord(fileName);
    if (raw == null || raw.trim().isEmpty) {
      throw Exception('ملف السجل مش موجود في مجلد Downloads');
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map) throw Exception('الملف مش سجل نسخة احتياطية');
    return db.importDone(Map<String, dynamic>.from(decoded));
  }

  /// Scans Saved Messages and marks local files that are already there as
  /// uploaded. Nothing is downloaded and nothing is uploaded twice, so a fresh
  /// install does not start from zero.
  Future<int> rebuildFromTelegram({void Function(int pages, int found)? onProgress}) async {
    // The phone has to be in the database first, or there is nothing for the
    // Telegram messages to match against.
    for (final c in Category.values) {
      try {
        final items = c == Category.apps ? await Sources.listApps() : await Sources.listMedia(c);
        await db.upsertAll(c.id, items);
      } catch (_) {
        // A permission the user has not granted yet: the other categories
        // still get rebuilt.
      }
    }
    final engine = RestoreEngine(tg: tg, db: db);
    await engine.scan(onProgress: onProgress);
    return db.reconcileWithRemote();
  }
}
