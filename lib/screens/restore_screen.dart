import 'package:material_ui/material_ui.dart';

import '../backup_engine.dart';
import '../db.dart';
import '../main.dart';
import '../restore.dart';
import '../sources.dart';

/// One button per category, plus everything: brings his files back from his
/// own Telegram account onto this phone.
class RestoreScreen extends StatefulWidget {
  const RestoreScreen({super.key});

  @override
  State<RestoreScreen> createState() => _RestoreScreenState();
}

class _RestoreScreenState extends State<RestoreScreen> {
  late final RestoreEngine _engine = RestoreEngine(tg: App.tg, db: App.db);
  final Map<String, CategoryStats> _stats = {};
  RestoreProgress? _progress;
  RestoreResult? _result;
  bool _scanning = true;
  bool _running = false;
  int _pages = 0;
  int _found = 0;
  String? _error;

  @override
  void initState() {
    super.initState();
    Sources.onStopTapped(() {
      _engine.cancel();
      if (mounted) setState(() {});
    });
    _scan();
  }

  Future<void> _scan() async {
    setState(() {
      _scanning = true;
      _error = null;
    });
    try {
      await _engine.scan(onProgress: (pages, found) {
        if (!mounted) return;
        setState(() {
          _pages = pages;
          _found = found;
        });
      });
      await _loadStats();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _loadStats() async {
    final stats = <String, CategoryStats>{};
    for (final c in Category.values) {
      stats[c.id] = await App.db.remoteStats(c.id);
    }
    stats['all'] = await App.db.remoteStats(null);
    if (!mounted) return;
    setState(() {
      _stats.clear();
      _stats.addAll(stats);
    });
  }

  Future<void> _run(String? category) async {
    setState(() {
      _running = true;
      _result = null;
    });
    try {
      final res = await _engine.run(
        category: category,
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
      );
      if (!mounted) return;
      setState(() {
        _result = res;
        _running = false;
      });
      await _loadStats();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _running = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = _progress;
    return Scaffold(
      appBar: AppBar(
        title: const Text('استعادة من تيليجرام'),
        actions: [
          IconButton(
            tooltip: 'تحديث',
            onPressed: _scanning || _running ? null : _scan,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (_scanning)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const LinearProgressIndicator(),
                    const SizedBox(height: 12),
                    Text('بنقرا Saved Messages... صفحة $_pages · لقينا $_found ملف'),
                    const SizedBox(height: 4),
                    const Text('دي أول مرة بس، بعد كده بنفتكر اللي موجود.',
                        style: TextStyle(fontSize: 12, color: Colors.grey)),
                  ],
                ),
              ),
            ),
          if (_error != null)
            Card(
              color: cs.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Text(_error!, style: TextStyle(color: cs.onErrorContainer)),
              ),
            ),
          if (!_scanning) ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('في حسابك: ${_stats['all']?.totalCount ?? 0} ملف · ${humanBytes(_stats['all']?.doneBytes ?? 0)}',
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 6),
                    Text('اتنزّل قبل كده: ${_stats['all']?.doneCount ?? 0}',
                        style: const TextStyle(fontSize: 12, color: Colors.grey)),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: _running ? null : () => _run(null),
                      icon: const Icon(Icons.download),
                      label: const Text('استعادة الكل'),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            for (final c in Category.values) _categoryRow(c),
          ],
          if (p != null && _running) ...[
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    LinearProgressIndicator(value: p.fraction),
                    const SizedBox(height: 12),
                    Text('خلص ${p.done} من ${p.total}',
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 4),
                    Text('${humanBytes(p.bytesDone)} من ${humanBytes(p.bytesTotal)}',
                        style: const TextStyle(fontSize: 12, color: Colors.grey)),
                    Text('السرعة ${humanBytes(p.bytesPerSecond.round())}/ث',
                        style: const TextStyle(fontSize: 12, color: Colors.grey)),
                    if (p.currentName.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text('الحالي: ${p.currentName}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12)),
                    ],
                    if (p.failed > 0) ...[
                      const SizedBox(height: 8),
                      Text('فشل ${p.failed}',
                          style: TextStyle(fontSize: 12, color: cs.error)),
                      if (p.lastError.isNotEmpty)
                        Text(p.lastError,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: cs.error)),
                    ],
                    const SizedBox(height: 12),
                    TextButton.icon(
                      onPressed: () => _engine.cancel(),
                      icon: const Icon(Icons.stop),
                      label: const Text('إلغاء'),
                    ),
                  ],
                ),
              ),
            ),
          ],
          if (_result != null)
            Card(
              color: const Color(0xFFE7F6EC),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('خلصت الاستعادة',
                        style: TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 6),
                    Text('اتنزّل ${_result!.done} ملف · ${humanBytes(_result!.bytes)}'),
                    if (_result!.failed > 0) Text('فشل ${_result!.failed}'),
                    for (final e in _result!.errors)
                      Text('• $e', style: const TextStyle(fontSize: 11)),
                  ],
                ),
              ),
            ),
          const SizedBox(height: 12),
          const Text(
            'الصور والفيديوهات والصوتيات بتنزل في المعرض نفسه (مجلد TelegramBackup) عشان أي تطبيق يشوفها. '
            'التطبيقات بتتفتح بشاشة التركيب بتاعة أندرويد، وممكن يطلب منك تسمح بالتركيب من التطبيق ده أول مرة.',
            style: TextStyle(fontSize: 12, color: Colors.grey, height: 1.6),
          ),
        ],
      ),
    );
  }

  Widget _categoryRow(Category c) {
    final st = _stats[c.id] ?? CategoryStats(0, 0, 0, 0, 0, 0, 0);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: Icon(switch (c) {
          Category.apps => Icons.android,
          Category.photos => Icons.photo_library_outlined,
          Category.videos => Icons.video_library_outlined,
          Category.audio => Icons.library_music_outlined,
        }),
        title: Text(c.titleAr),
        subtitle: Text(
          '${st.totalCount} ملف · اتنزّل ${st.doneCount}'
          '${st.pendingCount > 0 ? " · فاضل ${st.pendingCount}" : ""}'
          '${st.failedCount > 0 ? " · فشل ${st.failedCount}" : ""}',
        ),
        trailing: FilledButton.tonal(
          onPressed: _running || st.totalCount == 0 ? null : () => _run(c.id),
          child: const Text('استعادة'),
        ),
      ),
    );
  }
}
