import 'package:material_ui/material_ui.dart';

import '../backup_engine.dart';
import '../main.dart';
import '../sources.dart';

/// Runs one category end to end and shows live progress.
class RunScreen extends StatefulWidget {
  const RunScreen({super.key, required this.category, this.wifiOnly = true});

  final Category category;
  final bool wifiOnly;

  @override
  State<RunScreen> createState() => _RunScreenState();
}

class _RunScreenState extends State<RunScreen> {
  late final BackupEngine _engine =
      BackupEngine(tg: App.tg, db: App.db, wifiOnly: widget.wifiOnly);
  BackupProgress? _progress;
  BackupResult? _result;
  bool _running = true;
  String? _fatal;

  @override
  void initState() {
    super.initState();
    // The stop button on the notification cancels the same run.
    Sources.onStopTapped(() {
      _engine.cancel();
      if (mounted) setState(() {});
    });
    _run();
  }

  Future<void> _run() async {
    setState(() {
      _running = true;
      _result = null;
      _fatal = null;
    });
    try {
      final result = await _engine.run(
        widget.category,
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
      );
      if (!mounted) return;
      setState(() {
        _result = result;
        _running = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _fatal = '$e';
        _running = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = _progress;
    return Scaffold(
      appBar: AppBar(title: Text('نسخ ${widget.category.titleAr}')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LinearProgressIndicator(value: p?.fraction ?? 0),
                  const SizedBox(height: 14),
                  if (p != null) ...[
                    Text(
                      'خلص ${p.done + p.failed + p.skipped} من ${p.total}',
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 6),
                    Text('${humanBytes(p.bytesDone)} من ${humanBytes(p.bytesTotal)}',
                        style: const TextStyle(fontSize: 13, color: Colors.grey)),
                    const SizedBox(height: 6),
                    Text(
                      'السرعة ${humanBytes(p.bytesPerSecond.round())}/ث'
                      '${p.etaSeconds >= 0 ? " · فاضل ${_duration(p.etaSeconds)}" : ""}',
                      style: const TextStyle(fontSize: 13, color: Colors.grey),
                    ),
                    if (p.currentName.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(p.inFlight > 1 ? '${p.inFlight} ملفات بترفع مع بعض · آخرهم: ${p.currentName}' : 'الحالي: ${p.currentName}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12)),
                      if (p.currentTotal > 0)
                        Text(
                          'الشغالين دلوقتي ${(100 * p.currentBytes / p.currentTotal).toStringAsFixed(0)}% '
                          '(${humanBytes(p.currentBytes)} من ${humanBytes(p.currentTotal)})',
                          style: const TextStyle(fontSize: 12, color: Colors.grey),
                        ),
                    ],
                    if (p.waitingForWifi) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          const Icon(Icons.wifi_off, size: 16, color: Colors.orange),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'واقف لحد ما الواي فاي يرجع (الرفع على الواي فاي بس)',
                              style: TextStyle(fontSize: 12, color: Colors.orange.shade800),
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (p.failed > 0) ...[
                      const SizedBox(height: 8),
                      Text('فشل ${p.failed}',
                          style: TextStyle(fontSize: 13, color: cs.error, fontWeight: FontWeight.bold)),
                      if (p.lastError.isNotEmpty)
                        Text(p.lastError,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: cs.error)),
                    ],
                  ] else
                    const Text('بنجهّز القائمة...'),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      if (_running) ...[
                        OutlinedButton.icon(
                          onPressed: () {
                            if (_engine.paused) {
                              _engine.resume();
                            } else {
                              _engine.pause();
                            }
                            setState(() {});
                          },
                          icon: Icon(_engine.paused ? Icons.play_arrow : Icons.pause),
                          label: Text(_engine.paused ? 'كمّل' : 'إيقاف مؤقت'),
                        ),
                        const SizedBox(width: 10),
                        TextButton.icon(
                          onPressed: () => _engine.cancel(),
                          icon: const Icon(Icons.stop),
                          label: const Text('إلغاء'),
                        ),
                      ] else
                        FilledButton.icon(
                          onPressed: _run,
                          icon: const Icon(Icons.refresh),
                          label: const Text('لفّ تاني على الجديد'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (_fatal != null)
            Card(
              color: cs.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Text(_fatal!, style: TextStyle(color: cs.onErrorContainer)),
              ),
            ),
          if (_result != null) _resultCard(_result!),
          if (_result != null && _result!.errors.isNotEmpty) ...[
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('ملفات ما اترفعتش', style: TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 8),
                    for (final e in _result!.errors)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text('• $e', style: const TextStyle(fontSize: 12)),
                      ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          const Text(
            'الملفات بتترفع على Saved Messages في حسابك، مقسّمة بالهاشتاج (#photos و #videos و #audio و #apps). '
            'لو النت قطع، شغّل تاني وهو هيكمّل من اللي وقف عنده.',
            style: TextStyle(fontSize: 12, color: Colors.grey, height: 1.6),
          ),
        ],
      ),
    );
  }

  Widget _resultCard(BackupResult r) {
    return Card(
      color: r.failed == 0 ? const Color(0xFFE7F6EC) : const Color(0xFFFFF4E0),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              r.cancelled ? 'وقفت' : (r.failed == 0 ? 'خلصت' : 'خلصت مع شوية مشاكل'),
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text('اترفع ${r.done} ملف · ${humanBytes(r.bytes)}'),
            if (r.failed > 0) Text('فشل ${r.failed}'),
            if (r.skipped > 0) Text('اتخطى ${r.skipped}'),
          ],
        ),
      ),
    );
  }

  static String _duration(int seconds) {
    if (seconds < 60) return '$seconds ثانية';
    final m = seconds ~/ 60;
    if (m < 60) return '$m دقيقة';
    final h = m ~/ 60;
    return '$h ساعة ${m % 60} دقيقة';
  }
}
