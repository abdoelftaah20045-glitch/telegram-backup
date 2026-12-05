import 'package:tdlib/td_runtime.dart' as td;

import 'db.dart';
import 'sources.dart';
import 'telegram.dart';

class RestoreProgress {
  RestoreProgress({
    required this.label,
    required this.total,
    required this.done,
    required this.failed,
    required this.bytesTotal,
    required this.bytesDone,
    required this.currentName,
    required this.bytesPerSecond,
    required this.currentBytes,
    required this.currentTotal,
    required this.lastError,
    required this.scanning,
    required this.paused,
  });

  final String label;
  final int total;
  final int done;
  final int failed;
  final int bytesTotal;
  final int bytesDone;
  final String currentName;
  final double bytesPerSecond;
  final int currentBytes;
  final int currentTotal;
  final String lastError;
  final bool scanning;
  final bool paused;

  double get fraction => total == 0 ? 0 : (done + failed) / total;
  int get etaSeconds {
    if (bytesPerSecond <= 0) return -1;
    final left = bytesTotal - bytesDone;
    if (left <= 0) return 0;
    return (left / bytesPerSecond).round();
  }
}

class RestoreResult {
  RestoreResult({
    required this.done,
    required this.failed,
    required this.bytes,
    required this.errors,
    required this.cancelled,
  });
  final int done;
  final int failed;
  final int bytes;
  final List<String> errors;
  final bool cancelled;
}

/// Reads back what the app uploaded, and puts it on this phone again.
class RestoreEngine {
  RestoreEngine({required this.tg, required this.db});

  final TelegramService tg;
  final BackupDb db;

  bool _cancelled = false;
  bool _paused = false;
  void cancel() => _cancelled = true;
  void pause() => _paused = true;
  void resume() => _paused = false;

  static const _tags = {
    '#photos': 'photos',
    '#videos': 'videos',
    '#audio': 'audio',
    '#apps': 'apps',
  };

  /// Walks Saved Messages and records every message this app uploaded.
  Future<int> scan({void Function(int pages, int found)? onProgress}) async {
    var fromMessageId = 0;
    var found = 0;
    var pages = 0;
    while (true) {
      final page = await tg.pageSavedMessages(fromMessageId: fromMessageId, limit: 100);
      if (page.isEmpty) break;
      pages += 1;
      final batch = <RemoteItem>[];
      for (final m in page) {
        final item = _remoteFrom(m);
        if (item != null) batch.add(item);
      }
      if (batch.isNotEmpty) {
        found += await db.upsertRemote(batch);
      }
      onProgress?.call(pages, found);
      if (page.length < 100) break;
      fromMessageId = page.last.id;
      if (pages >= 400) break;
    }
    return found;
  }

  static RemoteItem? _remoteFrom(td.Message m) {
    final content = m.content;
    if (content is! td.MessageDocument) return null;
    final caption = content.caption.text;
    String? category;
    for (final entry in _tags.entries) {
      if (caption.contains(entry.key)) {
        category = entry.value;
        break;
      }
    }
    if (category == null) return null;
    final doc = content.document;
    final file = doc.document;
    final name = doc.fileName.isNotEmpty ? doc.fileName : 'ملف-${m.id}';
    return RemoteItem(
      messageId: m.id,
      category: category,
      name: name,
      size: file.size,
      date: m.date * 1000,
      fileId: file.id,
      uniqueId: file.remote.uniqueId,
    );
  }

  Future<RestoreResult> run({
    String? category,
    required void Function(RestoreProgress) onProgress,
  }) async {
    _cancelled = false;
    _paused = false;
    final queue = await db.remoteQueue(category: category);
    var bytesTotal = 0;
    for (final r in queue) {
      bytesTotal += r.size;
    }
    var done = 0, failed = 0, bytesDone = 0;
    final errors = <String>[];
    var currentName = '';
    var currentBytes = 0;
    var currentTotal = 0;
    final samples = <List<int>>[];
    void addSample(int bytes) {
      final now = DateTime.now().millisecondsSinceEpoch;
      samples.add([now, bytes]);
      samples.removeWhere((s) => now - s[0] > 15000);
    }

    double rate() {
      if (samples.length < 2) return 0;
      final first = samples.first;
      final last = samples.last;
      final secs = (last[0] - first[0]) / 1000.0;
      if (secs <= 0) return 0;
      final delta = last[1] - first[1];
      return delta <= 0 ? 0 : delta / secs;
    }

    var lastEmit = 0;
    void emit({bool force = false}) {
      final now = DateTime.now().millisecondsSinceEpoch;
      if (!force && now - lastEmit < 300) return;
      lastEmit = now;
      onProgress(RestoreProgress(
        label: category ?? 'الكل',
        total: queue.length,
        done: done,
        failed: failed,
        bytesTotal: bytesTotal,
        bytesDone: bytesDone + currentBytes,
        currentName: currentName,
        bytesPerSecond: rate(),
        currentBytes: currentBytes,
        currentTotal: currentTotal,
        lastError: errors.isEmpty ? '' : errors.last,
        scanning: false,
        paused: _paused,
      ));
    }

    final chatId = await tg.savedChatId();
    addSample(0);
    emit(force: true);
    await Sources.startService('استعادة من تيليجرام', 'بننزّل الملفات...');

    try {
      for (final r in queue) {
        while (_paused && !_cancelled) {
          emit(force: true);
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
        if (_cancelled) break;
        currentName = r.name;
        currentBytes = 0;
        currentTotal = r.size;
        emit(force: true);

        var attempt = 0;
        var ok = false;
        var lastError = '';
        while (attempt < 3 && !_cancelled) {
          attempt += 1;
          try {
            final path = await tg.downloadFile(
              chatId: chatId,
              messageId: r.messageId,
              onProgress: (down, total) {
                currentBytes = down;
                if (total > 0) currentTotal = total;
                addSample(bytesDone + down);
                emit();
              },
              cancelled: () => _cancelled,
            );
            if (path == null) throw TgError('الملف مش موجود');
            if (r.category == 'apps') {
              final res = await Sources.installApks(path);
              if (res != 'ok') throw TgError('تركيب التطبيق: $res');
            } else {
              final saved = await Sources.saveToMediaStore(
                CategoryX.fromId(r.category),
                path,
                r.name,
                r.date,
              );
              if (saved == null) throw TgError('مش قادرين نحفظ الملف في المعرض');
            }
            await db.setRemoteStatus(r.messageId, 'restored');
            done += 1;
            bytesDone += currentTotal;
            addSample(bytesDone);
            ok = true;
            break;
          } on TgCancelled {
            break;
          } catch (e) {
            lastError = '$e';
            currentBytes = 0;
            final wait = TelegramService.floodWait(e);
            if (wait != null) {
              emit(force: true);
              await Future<void>.delayed(Duration(seconds: wait.clamp(1, 300)));
            } else {
              await Future<void>.delayed(Duration(seconds: 3 * attempt));
            }
          }
        }
        if (!ok && !_cancelled) {
          await db.setRemoteStatus(r.messageId, 'failed', error: lastError);
          failed += 1;
          if (errors.length < 20) errors.add('${r.name}: $lastError');
        }
        emit(force: true);
      }
    } finally {
      await Sources.stopService();
    }

    final result = RestoreResult(
      done: done,
      failed: failed,
      bytes: bytesDone,
      errors: errors,
      cancelled: _cancelled,
    );
    _cancelled = false;
    _paused = false;
    return result;
  }
}
