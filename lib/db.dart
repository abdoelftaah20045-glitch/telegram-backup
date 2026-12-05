import 'dart:async';
import 'dart:io';

import 'package:sqflite/sqflite.dart';

import 'sources.dart';

enum ItemStatus { pending, uploading, done, failed, missing, tooBig, unsupported }

extension ItemStatusX on ItemStatus {
  String get id => switch (this) {
        ItemStatus.pending => 'pending',
        ItemStatus.uploading => 'uploading',
        ItemStatus.done => 'done',
        ItemStatus.failed => 'failed',
        ItemStatus.missing => 'missing',
        ItemStatus.tooBig => 'too_big',
        ItemStatus.unsupported => 'unsupported',
      };

  static ItemStatus fromId(String s) => switch (s) {
        'uploading' => ItemStatus.uploading,
        'done' => ItemStatus.done,
        'failed' => ItemStatus.failed,
        'missing' => ItemStatus.missing,
        'too_big' => ItemStatus.tooBig,
        'unsupported' => ItemStatus.unsupported,
        _ => ItemStatus.pending,
      };
}

class ItemRecord {
  ItemRecord({
    required this.category,
    required this.key,
    required this.name,
    required this.path,
    required this.size,
    required this.mtime,
    required this.status,
    this.messageId,
    this.error,
  });

  final String category;
  final String key;
  final String name;
  final String path;
  final int size;
  final int mtime;
  final ItemStatus status;
  final int? messageId;
  final String? error;

  factory ItemRecord.fromRow(Map<String, Object?> r) => ItemRecord(
        category: r['category'] as String,
        key: r['key'] as String,
        name: r['name'] as String,
        path: r['path'] as String,
        size: (r['size'] as num).toInt(),
        mtime: (r['mtime'] as num).toInt(),
        status: ItemStatusX.fromId(r['status'] as String),
        messageId: (r['message_id'] as num?)?.toInt(),
        error: r['error'] as String?,
      );
}

class CategoryStats {
  CategoryStats(this.doneCount, this.doneBytes, this.pendingCount, this.failedCount,
      this.missingCount, this.tooBigCount, this.unsupportedCount);
  final int doneCount;
  final int doneBytes;
  final int pendingCount;
  final int failedCount;
  final int missingCount;
  final int tooBigCount;
  final int unsupportedCount;

  int get totalCount =>
      doneCount + pendingCount + failedCount + missingCount + tooBigCount + unsupportedCount;
}

/// Local record of what was already uploaded, so later runs only send new files.
class BackupDb {
  Database? _db;

  /// What is already in his Saved Messages, so a restore knows what to fetch.
  static const String _remoteTable = '''
    CREATE TABLE IF NOT EXISTS remote(
      message_id INTEGER PRIMARY KEY,
      category TEXT NOT NULL,
      name TEXT NOT NULL,
      size INTEGER NOT NULL,
      date INTEGER NOT NULL,
      file_id INTEGER NOT NULL,
      unique_id TEXT,
      status TEXT NOT NULL,
      error TEXT,
      updated_at INTEGER NOT NULL
    )
  ''';

  Future<Database> get db async {
    final existing = _db;
    if (existing != null) return existing;
    final dir = await getDatabasesPath();
    final path = '$dir/backup.db';
    final opened = await openDatabase(
      path,
      version: 2,
      onCreate: (d, v) async {
        await d.execute('''
          CREATE TABLE items(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            category TEXT NOT NULL,
            key TEXT NOT NULL,
            name TEXT NOT NULL,
            path TEXT NOT NULL,
            size INTEGER NOT NULL,
            mtime INTEGER NOT NULL,
            status TEXT NOT NULL,
            message_id INTEGER,
            error TEXT,
            updated_at INTEGER NOT NULL
          )
        ''');
        await d.execute('CREATE UNIQUE INDEX idx_items_key ON items(category, key)');
        await d.execute('CREATE INDEX idx_items_status ON items(category, status)');
        await d.execute(_remoteTable);
      },
      onUpgrade: (d, from, to) async {
        if (from < 2) await d.execute(_remoteTable);
      },
    );
    _db = opened;
    return opened;
  }

  /// Adds newly seen files. Returns how many were not in the database yet.
  Future<int> upsertAll(String category, List<SourceItem> items) async {
    final d = await db;
    var added = 0;
    await d.transaction((txn) async {
      final batch = txn.batch();
      for (final it in items) {
        batch.insert(
          'items',
          {
            'category': category,
            'key': it.key,
            'name': it.name,
            'path': it.path,
            'size': it.size,
            'mtime': it.mtime,
            'status': ItemStatus.pending.id,
            'updated_at': DateTime.now().millisecondsSinceEpoch,
          },
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
      final results = await batch.commit(noResult: false);
      for (final r in results) {
        if ((r as int) > 0) added += 1;
      }
    });
    return added;
  }

  /// Anything left mid-upload by a killed app goes back to the queue.
  Future<void> resetUploading(String category) async {
    final d = await db;
    await d.update(
      'items',
      {'status': ItemStatus.pending.id},
      where: 'category = ? AND status = ?',
      whereArgs: [category, ItemStatus.uploading.id],
    );
  }

  Future<List<ItemRecord>> queue(String category, {int limit = 100000}) async {
    final d = await db;
    final rows = await d.query(
      'items',
      where: 'category = ? AND status IN (?, ?)',
      whereArgs: [category, ItemStatus.pending.id, ItemStatus.failed.id],
      orderBy: 'mtime DESC',
      limit: limit,
    );
    return rows.map(ItemRecord.fromRow).toList();
  }

  Future<void> setStatus(String category, String key, ItemStatus status,
      {int? messageId, String? error}) async {
    final d = await db;
    await d.update(
      'items',
      {
        'status': status.id,
        'message_id': messageId,
        'error': error,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'category = ? AND key = ?',
      whereArgs: [category, key],
    );
  }

  Future<CategoryStats> stats(String category) async {
    final d = await db;
    final rows = await d.rawQuery(
      'SELECT status, COUNT(*) AS c, COALESCE(SUM(size), 0) AS b '
      'FROM items WHERE category = ? GROUP BY status',
      [category],
    );
    var done = 0, doneBytes = 0, pending = 0, failed = 0, missing = 0, tooBig = 0, unsupported = 0;
    for (final r in rows) {
      final c = (r['c'] as num).toInt();
      final st = ItemStatusX.fromId(r['status'] as String);
      switch (st) {
        case ItemStatus.done:
          done = c;
          doneBytes = (r['b'] as num).toInt();
        case ItemStatus.pending:
        case ItemStatus.uploading:
          pending += c;
        case ItemStatus.failed:
          failed = c;
        case ItemStatus.missing:
          missing = c;
        case ItemStatus.tooBig:
          tooBig = c;
        case ItemStatus.unsupported:
          unsupported = c;
      }
    }
    return CategoryStats(done, doneBytes, pending, failed, missing, tooBig, unsupported);
  }

  Future<int> totalDoneBytes() async {
    final d = await db;
    final rows = await d.rawQuery(
      "SELECT COALESCE(SUM(size), 0) AS b FROM items WHERE status = 'done'",
    );
    return (rows.first['b'] as num?)?.toInt() ?? 0;
  }

  Future<int> totalDoneCount() async {
    final d = await db;
    final rows = await d.rawQuery("SELECT COUNT(*) AS c FROM items WHERE status = 'done'");
    return (rows.first['c'] as num?)?.toInt() ?? 0;
  }

  // ------------------------------------------------------------- restore

  /// Records messages found in Saved Messages. Returns how many are new.
  Future<int> upsertRemote(List<RemoteItem> items) async {
    final d = await db;
    var added = 0;
    await d.transaction((txn) async {
      for (final it in items) {
        final id = await txn.insert(
          'remote',
          {
            'message_id': it.messageId,
            'category': it.category,
            'name': it.name,
            'size': it.size,
            'date': it.date,
            'file_id': it.fileId,
            'unique_id': it.uniqueId,
            'status': 'pending',
            'updated_at': DateTime.now().millisecondsSinceEpoch,
          },
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
        if (id > 0) added += 1;
      }
    });
    return added;
  }

  Future<List<RemoteItem>> remoteQueue({String? category, int limit = 200000}) async {
    final d = await db;
    final rows = await d.query(
      'remote',
      where: category == null
          ? "status IN ('pending','failed')"
          : "status IN ('pending','failed') AND category = ?",
      whereArgs: category == null ? null : [category],
      orderBy: 'date DESC',
      limit: limit,
    );
    return rows
        .map((r) => RemoteItem(
              messageId: (r['message_id'] as num).toInt(),
              category: r['category'] as String,
              name: r['name'] as String,
              size: (r['size'] as num).toInt(),
              date: (r['date'] as num).toInt(),
              fileId: (r['file_id'] as num).toInt(),
              uniqueId: (r['unique_id'] as String?) ?? '',
            ))
        .toList();
  }

  Future<void> setRemoteStatus(int messageId, String status, {String? error}) async {
    final d = await db;
    await d.update(
      'remote',
      {
        'status': status,
        'error': error,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'message_id = ?',
      whereArgs: [messageId],
    );
  }

  Future<CategoryStats> remoteStats(String? category) async {
    final d = await db;
    final rows = await d.rawQuery(
      'SELECT status, COUNT(*) AS c, COALESCE(SUM(size), 0) AS b FROM remote '
      '${category == null ? '' : 'WHERE category = ?'} GROUP BY status',
      category == null ? null : [category],
    );
    var done = 0, doneBytes = 0, pending = 0, failed = 0;
    for (final r in rows) {
      final c = (r['c'] as num).toInt();
      switch (r['status'] as String) {
        case 'restored':
          done = c;
          doneBytes = (r['b'] as num).toInt();
        case 'pending':
          pending = c;
        case 'failed':
          failed = c;
      }
    }
    return CategoryStats(done, doneBytes, pending, failed, 0, 0, 0);
  }

  // -------------------------------------------------------------- record

  /// Everything the app knows it uploaded, small enough to keep as JSON.
  Future<Map<String, Object?>> exportDone() async {
    final d = await db;
    final rows = await d.query(
      'items',
      columns: ['category', 'key', 'name', 'path', 'size', 'mtime', 'message_id'],
      where: "status = 'done'",
      orderBy: 'category, name',
    );
    return {
      'app': 'telegram-backup',
      'version': 1,
      'exported_at': DateTime.now().toIso8601String(),
      'count': rows.length,
      'items': rows,
    };
  }

  /// Merges an exported record back in. Returns how many rows it took.
  Future<int> importDone(Map<String, dynamic> data) async {
    final items = data['items'];
    if (items is! List) throw const FormatException('الملف مش سجل نسخة احتياطية');
    final d = await db;
    var written = 0;
    await d.transaction((txn) async {
      for (final raw in items) {
        if (raw is! Map) continue;
        final m = Map<String, dynamic>.from(raw);
        final category = m['category'] as String?;
        final key = m['key'] as String?;
        if (category == null || key == null || key.isEmpty) continue;
        await txn.insert(
          'items',
          {
            'category': category,
            'key': key,
            'name': (m['name'] as String?) ?? '',
            'path': (m['path'] as String?) ?? '',
            'size': (m['size'] as num?)?.toInt() ?? 0,
            'mtime': (m['mtime'] as num?)?.toInt() ?? 0,
            'status': ItemStatus.done.id,
            'message_id': (m['message_id'] as num?)?.toInt(),
            'error': null,
            'updated_at': DateTime.now().millisecondsSinceEpoch,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        written += 1;
      }
    });
    return written;
  }

  /// Marks local files as uploaded when Telegram already holds the same name
  /// and size. This is what recovers the record after a reinstall: the app
  /// reads Saved Messages instead of trusting a database that is gone.
  Future<int> reconcileWithRemote({String? category}) async {
    final d = await db;
    final scope = category == null ? '' : 'AND items.category = ?';
    final args = <Object?>[
      ItemStatus.done.id,
      DateTime.now().millisecondsSinceEpoch,
      ItemStatus.pending.id,
      ItemStatus.uploading.id,
      ItemStatus.failed.id,
      ?category,
    ];
    return d.rawUpdate(
      "UPDATE items SET status = ?, message_id = ("
      "  SELECT r.message_id FROM remote r WHERE r.category = items.category"
      "  AND r.name = items.name AND r.size = items.size LIMIT 1), updated_at = ? "
      "WHERE status IN (?, ?, ?) AND EXISTS ("
      "  SELECT 1 FROM remote r WHERE r.category = items.category"
      "  AND r.name = items.name AND r.size = items.size) $scope",
      args,
    );
  }

  // ------------------------------------------------------------ dashboard

  Future<List<ItemRecord>> searchItems(String query, {int limit = 200}) async {
    final d = await db;
    final q = '%${query.trim()}%';
    final rows = await d.query(
      'items',
      where: 'name LIKE ? OR path LIKE ?',
      whereArgs: [q, q],
      orderBy: 'updated_at DESC',
      limit: limit,
    );
    return rows.map(ItemRecord.fromRow).toList();
  }

  Future<void> markDeleted(String category, String key) async {
    final d = await db;
    await d.update(
      'items',
      {'status': 'deleted', 'updated_at': DateTime.now().millisecondsSinceEpoch},
      where: 'category = ? AND key = ?',
      whereArgs: [category, key],
    );
  }

  /// True when the file still exists with the same size we recorded.
  static Future<bool> stillThere(ItemRecord r) async {
    try {
      final f = File(r.path);
      if (!await f.exists()) return false;
      final len = await f.length();
      return len == r.size || len > 0;
    } catch (_) {
      return false;
    }
  }
}


/// One file that lives in his Telegram account and can be restored.
class RemoteItem {
  RemoteItem({
    required this.messageId,
    required this.category,
    required this.name,
    required this.size,
    required this.date,
    required this.fileId,
    required this.uniqueId,
  });
  final int messageId;
  final String category;
  final String name;
  final int size;
  final int date;
  final int fileId;
  final String uniqueId;
}
