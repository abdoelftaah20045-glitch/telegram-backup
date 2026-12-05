import 'dart:async';
import 'dart:io';

import 'db.dart';
import 'sources.dart';
import 'telegram.dart';

/// Telegram refuses files above 2 GB on a normal account.
const int maxFileBytes = 2000 * 1024 * 1024;

/// How many files travel at once. One at a time wastes the line on small
/// files: with thousands of screenshots the per-file round trip dominates.
const int uploadConcurrency = 3;

/// Files bigger than this go one at a time, so three 1 GB videos never fill
/// the phone's cache at once.
const int bigFileBytes = 200 * 1024 * 1024;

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
    required this.waitingForWifi,
    required this.inFlight,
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
  final bool waitingForWifi;
  final int inFlight;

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

class _InFlight {
  String name = '';
  int uploaded = 0;
  int total = 0;
}

class BackupEngine {
  BackupEngine({required this.tg, required this.db, this.wifiOnly = true});

  final TelegramService tg;
  final BackupDb db;
  final bool wifiOnly;

  bool _paused = false;
  bool _cancelled = false;
  bool _waitingForWifi = false;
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
    _waitingForWifi = false;

    final items = await _enumerate(category);
    await db.upsertAll(category.id, items);
    await db.resetUploading(category.id);
    // Safety net after a reinstall: anything Telegram already holds with the
    // same name and size is marked uploaded instead of being sent twice.
    await db.reconcileWithRemote(category: category.id);
    final queue = await db.queue(category.id);

    var total = queue.length;
    var bytesTotal = 0;
    for (final r in queue) {
      bytesTotal += r.size;
    }

    var done = 0, failed = 0, skipped = 0, bytesDone = 0;
    var nextIndex = 0;
    final errors = <String>[];
    final inFlight = <int, _InFlight>{};
    var latestName = '';
    var bigFileBusy = false;
    var cooldownUntil = DateTime.fromMillisecondsSinceEpoch(0);
    var penaltyUntil = DateTime.fromMillisecondsSinceEpoch(0);

    int inFlightBytes() {
      var s = 0;
      for (final f in inFlight.values) {
        s += f.uploaded;
      }
      return s;
    }

    // Speed and time-left come from the last 15 seconds, so the numbers settle
    // instead of swinging on every poll.
    final samples = <List<int>>[];
    void addSample(int bytes) {
      final now = DateTime.now().millisecondsSinceEpoch;
      samples.add([now, bytes]);
      samples.removeWhere((s) => now - s[0] > 15000);
    }

    double currentRate() {
      if (samples.length < 2) return 0;
      final first = samples.first;
      final last = samples.last;
      final secs = (last[0] - first[0]) / 1000.0;
      if (secs <= 0) return 0;
      final delta = last[1] - first[1];
      if (delta <= 0) return 0;
      return delta / secs;
    }

    var lastEmit = 0;
    var lastNotify = 0;
    void emit({bool force = false}) {
      final now = DateTime.now().millisecondsSinceEpoch;
      if (!force && now - lastEmit < 300) return;
      lastEmit = now;
      final p = BackupProgress(
        category: category,
        total: total,
        done: done,
        failed: failed,
        skipped: skipped,
        bytesTotal: bytesTotal,
        bytesDone: bytesDone + inFlightBytes(),
        currentName: latestName,
        bytesPerSecond: currentRate(),
        paused: _paused,
        currentBytes: inFlight.values.fold(0, (a, b) => a + b.uploaded),
        currentTotal: inFlight.values.fold(0, (a, b) => a + b.total),
        lastError: errors.isEmpty ? '' : errors.last,
        waitingForWifi: _waitingForWifi,
        inFlight: inFlight.length,
      );
      onProgress(p);
      if (now - lastNotify > 2500) {
        lastNotify = now;
        final left = p.etaSeconds;
        Sources.updateService(
          'نسخ ${category.titleAr} · ${p.done + p.failed + p.skipped}/$p.total',
          left >= 0
              ? '${humanBytes(p.bytesDone)} من ${humanBytes(p.bytesTotal)} · فاضل ${_duration(left)}'
              : '${humanBytes(p.bytesDone)} من ${humanBytes(p.bytesTotal)}',
        );
      }
    }

    /// Every worker passes through here before starting a file.
    Future<bool> gate() async {
      while (!_cancelled) {
        if (wifiOnly) {
          final net = await Sources.networkType();
          if (net != 'wifi' && net != 'none') {
            _waitingForWifi = true;
            emit(force: true);
            await Future<void>.delayed(const Duration(seconds: 5));
            continue;
          }
        }
        _waitingForWifi = false;
        if (_paused) {
          emit(force: true);
          await Future<void>.delayed(const Duration(milliseconds: 400));
          continue;
        }
        final now = DateTime.now();
        if (now.isBefore(cooldownUntil)) {
          emit();
          await Future<void>.delayed(const Duration(seconds: 1));
          continue;
        }
        // After a FLOOD_WAIT, space the files out for two minutes.
        if (now.isBefore(penaltyUntil)) {
          await Future<void>.delayed(const Duration(seconds: 2));
        }
        return true;
      }
      return false;
    }

    Future<void> worker(int id) async {
      final state = _InFlight();
      while (true) {
        if (!await gate()) return;
        if (nextIndex >= queue.length) return;
        final r = queue[nextIndex++];

        if (r.size > maxFileBytes) {
          await db.setStatus(category.id, r.key, ItemStatus.tooBig);
          skipped += 1;
          emit(force: true);
          continue;
        }

        // Big files take a turn of their own so the cache never holds three of
        // them at once.
        if (r.size > bigFileBytes) {
          while (bigFileBusy && !_cancelled) {
            await Future<void>.delayed(const Duration(milliseconds: 300));
          }
          bigFileBusy = true;
        }

        String? exported;
        var uploadPath = r.path;
        var ok = false;
        String lastError = '';
        try {
          if (category != Category.apps) {
            // TDLib opens plain files only. Copy out of MediaStore into the
            // app's cache first, so it always gets a readable path.
            final mediaId = int.tryParse(r.key.split(':').first) ?? 0;
            state.name = r.name;
            state.total = r.size;
            state.uploaded = 0;
            inFlight[id] = state;
            latestName = r.name;
            emit(force: true);

            final ex = await Sources.exportMedia(category, mediaId);
            if (ex.path == null) {
              await db.setStatus(category.id, r.key, ItemStatus.failed, error: ex.error);
              failed += 1;
              if (errors.length < 20) errors.add('${r.name}: ${ex.error}');
              emit(force: true);
              continue;
            }
            exported = ex.path;
            uploadPath = ex.path!;
          } else {
            final pkg = r.key.contains(':') ? r.key.substring(0, r.key.lastIndexOf(':')) : r.path;
            state.name = r.name;
            state.total = r.size;
            state.uploaded = 0;
            inFlight[id] = state;
            latestName = r.name;
            emit(force: true);

            exported = await Sources.exportApk(pkg);
            if (exported == null) {
              await db.setStatus(category.id, r.key, ItemStatus.unsupported,
                  error: 'أندرويد منع قراءة ملف التطبيق');
              skipped += 1;
              emit(force: true);
              continue;
            }
            uploadPath = exported;
          }

          // Same bytes already in Telegram? Hash once and match on the hash:
          // a name and a size can be shared by two different files.
          String? sha;
          try {
            sha = await Sources.fileSha256(uploadPath);
          } catch (_) {
            sha = null;
          }
          if (sha != null) {
            final known = await db.findUploadedByHash(category.id, sha);
            if (known != null) {
              await db.setStatus(category.id, r.key, ItemStatus.done,
                  messageId: known.messageId, sha256: sha);
              skipped += 1;
              emit(force: true);
              continue;
            }
          }

          await db.setStatus(category.id, r.key, ItemStatus.uploading);

          var attempt = 0;
          while (attempt < 4 && !_cancelled) {
            attempt += 1;
            try {
              final size = await File(uploadPath).length();
              state.total = size;
              final msgId = await tg.sendDocument(
                path: uploadPath,
                caption: _caption(category, r),
                onProgress: (up, tot) {
                  state.uploaded = up;
                  if (tot > 0) state.total = tot;
                  addSample(bytesDone + inFlightBytes());
                  emit();
                },
                cancelled: () => _cancelled,
              );
              await db.setStatus(category.id, r.key, ItemStatus.done,
                  messageId: msgId, sha256: sha);
              done += 1;
              bytesDone += state.total;
              addSample(bytesDone);
              ok = true;
              break;
            } on TgCancelled {
              await db.setStatus(category.id, r.key, ItemStatus.pending);
              break;
            } catch (e) {
              lastError = '$e';
              state.uploaded = 0;
              // A stall or an unreadable file will not fix itself in 3
              // seconds: fail it visibly and keep the run moving.
              if (lastError.contains('واقف') ||
                  lastError.contains('مش قادرين') ||
                  lastError.contains('read_failed') ||
                  lastError.contains('الملف أكبر')) {
                break;
              }
              final wait = TelegramService.floodWait(e);
              if (wait != null) {
                // Telegram is pushing back: everyone waits, and files are
                // spaced out for a while afterwards.
                cooldownUntil = DateTime.now().add(Duration(seconds: wait));
                penaltyUntil = DateTime.now().add(const Duration(minutes: 2));
                emit(force: true);
                await Future<void>.delayed(Duration(seconds: wait.clamp(1, 300)));
              } else {
                await Future<void>.delayed(Duration(seconds: 3 * attempt));
              }
            }
          }
        } finally {
          inFlight.remove(id);
          if (r.size > bigFileBytes) bigFileBusy = false;
          if (exported != null) await Sources.deleteExport(exported);
        }

        if (!ok && !_cancelled) {
          await db.setStatus(category.id, r.key, ItemStatus.failed, error: lastError);
          failed += 1;
          if (errors.length < 20) errors.add('${r.name}: $lastError');
        }
        emit(force: true);
      }
    }

    await Sources.startService('نسخ ${category.titleAr}', 'بنجهّز القائمة...');
    await Sources.acquireWakeLock();
    addSample(0);
    emit(force: true);

    try {
      await Future.wait([
        for (var i = 0; i < uploadConcurrency; i++) worker(i),
      ]);
    } finally {
      await Sources.releaseWakeLock();
      await Sources.stopService();
    }

    if (_cancelled) {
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
    _waitingForWifi = false;
    return result;
  }

  static String _caption(Category category, ItemRecord r) {
    final d = DateTime.fromMillisecondsSinceEpoch(r.mtime);
    final stamp = '${d.year}-${_two(d.month)}-${_two(d.day)} ${_two(d.hour)}:${_two(d.minute)}';
    final size = _human(r.size);
    return '${category.tag} · ${r.name}\n$stamp · $size';
  }

  static String _two(int v) => v < 10 ? '0$v' : '$v';

  static String _duration(int seconds) {
    if (seconds < 60) return '$seconds ثانية';
    final m = seconds ~/ 60;
    if (m < 60) return '$m دقيقة';
    final h = m ~/ 60;
    return '$h ساعة ${m % 60} دقيقة';
  }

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
