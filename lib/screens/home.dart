import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';

import '../backup_engine.dart';
import '../db.dart';
import '../main.dart';
import '../sources.dart';
import 'run.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  Map<String, CategoryCount> _counts = {};
  Map<Category, CategoryStats> _stats = {};
  ApkProbe? _probe;
  DeviceInfo? _device;
  int _doneCount = 0;
  int _doneBytes = 0;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final device = await Sources.deviceInfo();
      final counts = await Sources.counts();
      final probe = await Sources.probeApkRead();
      final stats = <Category, CategoryStats>{};
      for (final c in Category.values) {
        stats[c] = await App.db.stats(c.id);
      }
      final doneCount = await App.db.totalDoneCount();
      final doneBytes = await App.db.totalDoneBytes();
      if (!mounted) return;
      setState(() {
        _device = device;
        _counts = counts;
        _probe = probe;
        _stats = stats;
        _doneCount = doneCount;
        _doneBytes = doneBytes;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  CategoryCount? _countFor(Category c) {
    final key = switch (c) {
      Category.apps => 'apps',
      Category.photos => 'images',
      Category.videos => 'videos',
      Category.audio => 'audio',
    };
    return _counts[key];
  }

  Future<bool> _ensurePermission(Category c) async {
    if (c == Category.apps) return true;
    try {
      final sdk = _device?.sdk ?? 33;
      final Permission p;
      if (sdk >= 33) {
        p = switch (c) {
          Category.photos => Permission.photos,
          Category.videos => Permission.videos,
          Category.audio => Permission.audio,
          _ => Permission.storage,
        };
      } else {
        p = Permission.storage;
      }
      var status = await p.status;
      if (status.isGranted || status.isLimited) return true;
      status = await p.request();
      return status.isGranted || status.isLimited;
    } catch (_) {
      return false;
    }
  }

  Future<void> _start(Category c) async {
    final ok = await _ensurePermission(c);
    if (!ok) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('محتاجين إذن الوصول للملفات عشان نقدر نقراها')),
      );
      return;
    }
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => RunScreen(category: c)),
    );
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('نسخة تيليجرام'),
            if (App.tg.meName.isNotEmpty)
              Text(App.tg.meName, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.normal)),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'تحديث',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: 'خروج',
            onPressed: () async {
              await App.tg.logout();
            },
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                children: [
                  if (_error != null)
                    Card(
                      color: cs.errorContainer,
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Text('مشكلة في قراءة الملفات: $_error',
                            style: TextStyle(color: cs.onErrorContainer)),
                      ),
                    ),
                  _probeCard(cs),
                  const SizedBox(height: 8),
                  if (_device != null)
                    Text(
                      '${_device!.model} · أندرويد ${_device!.sdk} · ${_device!.abis.join(", ")}',
                      style: const TextStyle(fontSize: 11, color: Colors.grey),
                    ),
                  const SizedBox(height: 12),
                  for (final c in Category.values) _categoryCard(c, cs),
                  const SizedBox(height: 16),
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.cloud_done_outlined),
                      title: Text('مرفوع على تيليجرام: $_doneCount ملف'),
                      subtitle: Text(humanBytes(_doneBytes)),
                    ),
                  ),
                ],
              ),
            ),
    );
  }

  Widget _probeCard(ColorScheme cs) {
    final probe = _probe;
    if (probe == null) return const SizedBox();
    final works = probe.works;
    return Card(
      color: works ? const Color(0xFFE7F6EC) : cs.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Icon(works ? Icons.verified_outlined : Icons.block,
                color: works ? const Color(0xFF1B7F3B) : cs.error),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    works ? 'قراءة التطبيقات شغالة (${probe.readable} من ${probe.tested})' : 'أندرويد مانع قراءة التطبيقات هنا',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: works ? const Color(0xFF1B7F3B) : cs.onErrorContainer,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    works
                        ? '${probe.readable} من ${probe.tested} تطبيق مثبّت اتقروا كلهم.'
                        : '${probe.readable} من ${probe.tested} تطبيق بس اتقرأ. ${probe.firstError}',
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _categoryCard(Category c, ColorScheme cs) {
    final count = _countFor(c);
    final stat = _stats[c] ?? CategoryStats(0, 0, 0, 0, 0, 0, 0);
    final icon = switch (c) {
      Category.apps => Icons.android,
      Category.photos => Icons.photo_library_outlined,
      Category.videos => Icons.video_library_outlined,
      Category.audio => Icons.library_music_outlined,
    };
    final blocked = c == Category.apps && _probe != null && !_probe!.works;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  backgroundColor: cs.primaryContainer,
                  child: Icon(icon, color: cs.onPrimaryContainer),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(c.titleAr, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                      Text(
                        '${count?.count ?? 0} ملف · ${humanBytes(count?.bytes ?? 0)}',
                        style: const TextStyle(fontSize: 12, color: Colors.grey),
                      ),
                    ],
                  ),
                ),
                FilledButton.tonal(
                  onPressed: () => _start(c),
                  child: const Text('ابدأ'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                _chip('اترفع ${stat.doneCount}', const Color(0xFFE7F6EC), const Color(0xFF1B7F3B)),
                if (stat.pendingCount > 0)
                  _chip('فاضل ${stat.pendingCount}', const Color(0xFFFFF4E0), const Color(0xFF8A5B00)),
                if (stat.failedCount > 0)
                  _chip('فشل ${stat.failedCount}', const Color(0xFFFDE7E7), const Color(0xFFA52121)),
                if (stat.missingCount > 0) _chip('مش موجود ${stat.missingCount}', Colors.grey.shade200, Colors.black54),
                if (stat.tooBigCount > 0)
                  _chip('أكبر من 2 جيجا ${stat.tooBigCount}', Colors.grey.shade200, Colors.black54),
                if (stat.unsupportedCount > 0)
                  _chip('ممنوع ${stat.unsupportedCount}', Colors.grey.shade200, Colors.black54),
                if (blocked) _chip('أندرويد مانع القراءة', const Color(0xFFFDE7E7), const Color(0xFFA52121)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _chip(String text, Color bg, Color fg) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20)),
        child: Text(text, style: TextStyle(fontSize: 11, color: fg)),
      );
}
