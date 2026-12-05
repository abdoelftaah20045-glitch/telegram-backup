import 'dart:async';
import 'dart:io';

import 'db.dart';
import 'sources.dart';
import 'telegram.dart';

/// Telegram refuses files above 2 GB on a normal account.
const int maxFileBytes = 2000 * 1024 * 1024;

class BackupProgress {
  BackupProgress({
    required this.category,
    required this.total,
    required this.done,
    required this.failed,
    required this.skipped,
    required this.bytesTotal,
    required this.bytesDone,
    required this.currentName,
    required this.bytesPerSecond,
    required this.paused,
    required this.currentBytes,
    required this.currentTotal,
    required this.lastError,
  });

  final Category category;
  final int total;
  final int done;
  final int failed;
  final int skipped;
  final int bytesTotal;
  final int bytesDone;
  final String currentName;
  final double bytesPerSecond;
  final bool paused;
  final int currentBytes;
  final int currentTotal;
  final String lastError;

  double get fraction => total == 0 ? 0 : (done + failed + skipped) / total;
  int get etaSeconds {
    if (bytesPerSecond <= 0) return -1;
    final left = bytesTotal - bytesDone;
    if (left <= 0) return 0;
    return (left / bytesPerSecond).round();
  }
}

class BackupResult {
  BackupResult({
    required this.done,
    required this.failed,
    required this.skipped,
    required this.bytes,
    required this.errors,
    required this.cancelled,
  });
  final int done;
  final int failed;
  final int skipped;
  final int bytes;
  final List<String> errors;
  final bool cancelled;
}

class BackupEngine {
  BackupEngine({required this.tg, required this.db});

  final TelegramService tg;
  final BackupDb db;

  bool _paused = false;
  bool _cancelled = false;
  bool get paused => _paused;

  void pause() => _paused = true;
  void resume() => _paused = false;
  void cancel() => _cancelled = true;

  /// Lists what is on the phone for this category and records new files.
  Future<int> refresh(Category category) async {
    final items = await _enumerate(category);
    return db.upsertAll(category.id, items);
  }

  Future<List<SourceItem>> _enumerate(Category category) async {
    if (category == Category.apps) return Sources.listApps();
    return Sources.listMedia(category);
  }

  Future<BackupResult> run(
    Category category, {
    required void Function(BackupProgress) onProgress,
  }) async {
    _paused = false;
    _cancelled = false;

    final items = await _enumerate(category);
    await db.upsertAll(category.id, items);
    await db.resetUploading(category.id);
    final queue = await db.queue(category.id);

    var total = queue.length;
    var bytesTotal = 0;
    for (final r in queue) {
      bytesTotal += r.size;
    }

    var done = 0, failed = 0, skipped = 0, bytesDone = 0;
    final errors = <String>[];
    final clock = Stopwatch()..start();
    var currentName = '';
    var currentUploaded = 0;
    var currentSize = 0;

    void emit() {
      final secs = clock.elapsedMilliseconds / 1000.0;
      final rate = secs <= 0 ? 0.0 : (bytesDone + currentUploaded) / secs;
      onProgress(BackupProgress(
        category: category,
        total: total,
        done: done,
        failed: failed,
        skipped: skipped,
        bytesTotal: bytesTotal,
        bytesDone: bytesDone + currentUploaded,
        currentName: currentName,
        bytesPerSecond: rate,
        paused: _paused,
        currentBytes: currentUploaded,
        currentTotal: currentSize,
        lastError: errors.isEmpty ? '' : errors.last,
      ));
    }

    emit();

    for (final r in queue) {
      while (_paused && !_cancelled) {
        emit();
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
      if (_cancelled) break;

      currentName = r.name;
      currentUploaded = 0;
      currentSize = r.size;
      emit();

      if (r.size > maxFileBytes) {
        await db.setStatus(category.id, r.key, ItemStatus.tooBig);
        skipped += 1;
        emit();
        continue;
      }

      String? exported;
      var uploadPath = r.path;
      if (category != Category.apps) {
        // TDLib opens plain files only. Copy out of MediaStore into the app's
        // cache first, so it always gets a path it can actually read.
        final mediaId = int.tryParse(r.key.split(':').first) ?? 0;
        final ex = await Sources.exportMedia(category, mediaId);
        if (ex.path == null) {
          await db.setStatus(category.id, r.key, ItemStatus.failed, error: ex.error);
          failed += 1;
          if (errors.length < 20) errors.add('${r.name}: ${ex.error}');
          emit();
          continue;
        }
        exported = ex.path;
        uploadPath = ex.path!;
      }
      if (category == Category.apps) {
        final pkg = r.key.contains(':') ? r.key.substring(0, r.key.lastIndexOf(':')) : r.path;
        exported = await Sources.exportApk(pkg);
        if (exported == null) {
          await db.setStatus(category.id, r.key, ItemStatus.unsupported,
              error: 'أندرويد منع قراءة ملف التطبيق');
          skipped += 1;
          emit();
          continue;
        }
        uploadPath = exported;
      }

      await db.setStatus(category.id, r.key, ItemStatus.uploading);

      var attempt = 0;
      var uploadedOk = false;
      String lastError = '';
      while (attempt < 4 && !_cancelled) {
        attempt += 1;
        try {
          final size = await File(uploadPath).length();
          currentSize = size;
          final msgId = await tg.sendDocument(
            path: uploadPath,
            caption: _caption(category, r),
            onProgress: (up, tot) {
              currentUploaded = up;
              if (tot > 0) currentSize = tot;
              emit();
            },
            cancelled: () => _cancelled,
          );
          await db.setStatus(category.id, r.key, ItemStatus.done, messageId: msgId);
          done += 1;
          bytesDone += currentSize;
          currentUploaded = 0;
          uploadedOk = true;
          break;
        } on TgCancelled {
          await db.setStatus(category.id, r.key, ItemStatus.pending);
          break;
        } catch (e) {
          lastError = '$e';
          // A stalled upload will not fix itself by retrying in 3 seconds; fail
          // it visibly and move on so the run keeps going.
          if (lastError.contains('واقف') || lastError.contains('مش قادرين') || lastError.contains('read_failed')) {
            break;
          }
          final wait = TelegramService.floodWait(e);
          currentUploaded = 0;
          if (wait != null) {
            emit();
            await Future<void>.delayed(Duration(seconds: wait.clamp(1, 300)));
          } else {
            await Future<void>.delayed(Duration(seconds: 3 * attempt));
          }
        }
      }

      if (exported != null) {
        await Sources.deleteExport(exported);
      }

      if (!uploadedOk && !_cancelled) {
        await db.setStatus(category.id, r.key, ItemStatus.failed, error: lastError);
        failed += 1;
        if (errors.length < 20) errors.add('${r.name}: $lastError');
      }
      emit();
    }

    if (_cancelled) {
      // Whatever is left stays pending for the next run.
      final left = await db.queue(category.id);
      total = done + failed + skipped + left.length;
    }

    final result = BackupResult(
      done: done,
      failed: failed,
      skipped: skipped,
      bytes: bytesDone,
      errors: errors,
      cancelled: _cancelled,
    );
    _cancelled = false;
    _paused = false;
    return result;
  }

  static String _caption(Category category, ItemRecord r) {
    final d = DateTime.fromMillisecondsSinceEpoch(r.mtime);
    final stamp = '${d.year}-${_two(d.month)}-${_two(d.day)} ${_two(d.hour)}:${_two(d.minute)}';
    final size = _human(r.size);
    return '${category.tag} · ${r.name}\n$stamp · $size';
  }

  static String _two(int v) => v < 10 ? '0$v' : '$v';

  static String _human(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
    }
    if (bytes >= 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '$bytes B';
  }
}

String humanBytes(int bytes) => BackupEngine._human(bytes);
