import 'package:material_ui/material_ui.dart';

import '../backup_engine.dart';
import '../db.dart';
import '../main.dart';
import '../record.dart';
import '../sources.dart';

/// Everything the app knows about his files: what is uploaded, what is left,
/// search, and delete that removes the file from Telegram and from the record.
class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  final Map<Category, CategoryStats> _stats = {};
  Map<String, CategoryCount> _phone = {};
  List<ItemRecord> _results = [];
  final _searchCtrl = TextEditingController();
  bool _loading = true;
  String? _note;
  String? _recordNote;
  bool _recordBusy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final stats = <Category, CategoryStats>{};
    for (final c in Category.values) {
      stats[c] = await App.db.stats(c.id);
    }
    Map<String, CategoryCount> phone = {};
    try {
      phone = await Sources.counts();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _stats
        ..clear()
        ..addAll(stats);
      _phone = phone;
      _loading = false;
    });
  }

  Future<void> _search(String q) async {
    if (q.trim().isEmpty) {
      setState(() => _results = []);
      return;
    }
    final rows = await App.db.searchItems(q);
    if (!mounted) return;
    setState(() => _results = rows);
  }

  Future<void> _delete(ItemRecord r) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('حذف الملف'),
        content: Text('هيتحذف من تيليجرام ومن السجل مع بعض:\n${r.name}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('احذف')),
        ],
      ),
    );
    if (confirmed != true) return;
    final id = r.messageId;
    try {
      if (id != null) {
        await App.tg.deleteMessages([id]);
      }
      await App.db.markDeleted(r.category, r.key);
      if (!mounted) return;
      setState(() => _note = 'اتحذف من تيليجرام ومن السجل');
      await _search(_searchCtrl.text);
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() => _note = 'الحذف فشل: $e');
    }
  }

  Future<void> _exportRecord() async {
    setState(() {
      _recordBusy = true;
      _recordNote = 'بنكتب السجل في Downloads...';
    });
    try {
      final tools = RecordTools(tg: App.tg, db: App.db);
      final path = await tools.exportToDownloads();
      if (!mounted) return;
      setState(() => _recordNote = path == null
          ? 'مش قادرين نكتب الملف في Downloads'
          : 'السجل اتحفظ: $path');
    } catch (e) {
      if (!mounted) return;
      setState(() => _recordNote = 'التصدير فشل: $e');
    } finally {
      if (mounted) setState(() => _recordBusy = false);
    }
  }

  Future<void> _importRecord() async {
    setState(() {
      _recordBusy = true;
      _recordNote = 'بنقرا السجل من Downloads...';
    });
    try {
      final tools = RecordTools(tg: App.tg, db: App.db);
      final n = await tools.importFromDownloads();
      if (!mounted) return;
      setState(() => _recordNote = 'اتقري السجل: $n ملف');
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() => _recordNote = 'الاستيراد فشل: $e');
    } finally {
      if (mounted) setState(() => _recordBusy = false);
    }
  }

  /// After a reinstall the local record is gone but Telegram still has every
  /// file: read Saved Messages and mark those files as uploaded.
  Future<void> _rebuildRecord() async {
    setState(() {
      _recordBusy = true;
      _recordNote = 'بنقرا الرسائل المحفوظة...';
    });
    try {
      final tools = RecordTools(tg: App.tg, db: App.db);
      final n = await tools.rebuildFromTelegram(
        onProgress: (pages, found) {
          if (!mounted) return;
          setState(() => _recordNote = 'بنقرا: $pages صفحة · $found ملف');
        },
      );
      if (!mounted) return;
      setState(() => _recordNote = 'السجل اتبنى من تيليجرام: $n ملف');
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() => _recordNote = 'إعادة البناء فشلت: $e');
    } finally {
      if (mounted) setState(() => _recordBusy = false);
    }
  }

  Widget _recordCard() {
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('سجل الرفع',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            const Text(
              'لو حذفت التطبيق، السجل بيتبني تاني من تيليجرام نفسه. المطابقة هنا '
              'بالاسم والحجم بس، فبتتسجل «مفترض مرفوع» مش «متحقق». '
              'وملف JSON في مجلد Downloads للاحتياط.',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: _recordBusy ? null : _rebuildRecord,
                  icon: const Icon(Icons.cloud_download_outlined, size: 18),
                  label: const Text('ابنِ السجل من تيليجرام (اسم وحجم)'),
                ),
                OutlinedButton.icon(
                  onPressed: _recordBusy ? null : _exportRecord,
                  icon: const Icon(Icons.save_alt, size: 18),
                  label: const Text('تصدير'),
                ),
                OutlinedButton.icon(
                  onPressed: _recordBusy ? null : _importRecord,
                  icon: const Icon(Icons.restore_page_outlined, size: 18),
                  label: const Text('استيراد'),
                ),
              ],
            ),
            if (_recordNote != null) ...[
              const SizedBox(height: 8),
              Text(_recordNote!, style: const TextStyle(fontSize: 12)),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('لوحة التحكم'),
        actions: [
          IconButton(onPressed: _loading ? null : _load, icon: const Icon(Icons.refresh)),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (_note != null)
                  Card(
                    color: cs.secondaryContainer,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(_note!),
                    ),
                  ),
                _recordCard(),
                for (final c in Category.values) _categoryCard(c),
                const SizedBox(height: 12),
                TextField(
                  controller: _searchCtrl,
                  onChanged: _search,
                  decoration: const InputDecoration(
                    labelText: 'دوّر على ملف',
                    prefixIcon: Icon(Icons.search),
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                if (_results.isNotEmpty)
                  Text('${_results.length} نتيجة',
                      style: const TextStyle(fontSize: 12, color: Colors.grey)),
                for (final r in _results) _resultTile(r),
              ],
            ),
    );
  }

  Widget _categoryCard(Category c) {
    final st = _stats[c] ?? CategoryStats(0, 0, 0, 0, 0, 0, 0);
    final key = switch (c) {
      Category.apps => 'apps',
      Category.photos => 'images',
      Category.videos => 'videos',
      Category.audio => 'audio',
    };
    final phone = _phone[key];
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(c.titleAr,
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                ),
                Text('${phone?.count ?? 0} على التليفون',
                    style: const TextStyle(fontSize: 12, color: Colors.grey)),
              ],
            ),
            const SizedBox(height: 8),
            Text('مرفوع ${st.doneCount} · ${humanBytes(st.doneBytes)}',
                style: const TextStyle(fontSize: 13, color: Color(0xFF1B7F3B))),
            if (st.assumedCount > 0)
              Text('مفترض مرفوع ${st.assumedCount} · مطابقة بالاسم والحجم، مش متحقق منها',
                  style: const TextStyle(fontSize: 13, color: Color(0xFF8A6D00))),
            if (st.pendingCount > 0)
              Text('فاضل ${st.pendingCount}', style: const TextStyle(fontSize: 13)),
            if (st.failedCount > 0)
              Text('فشل ${st.failedCount}', style: const TextStyle(fontSize: 13, color: Color(0xFFA52121))),
            if (st.missingCount > 0)
              Text('مش موجود على التليفون ${st.missingCount}',
                  style: const TextStyle(fontSize: 13, color: Colors.grey)),
            if (st.unsupportedCount > 0)
              Text('أندرويد مانع قراءته ${st.unsupportedCount}',
                  style: const TextStyle(fontSize: 13, color: Colors.grey)),
            if (st.tooBigCount > 0)
              Text('أكبر من 2 جيجا ${st.tooBigCount}',
                  style: const TextStyle(fontSize: 13, color: Colors.grey)),
          ],
        ),
      ),
    );
  }

  Widget _resultTile(ItemRecord r) {
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      child: ListTile(
        dense: true,
        title: Text(r.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          '${CategoryX.fromId(r.category).titleAr} · ${humanBytes(r.size)} · ${r.status.labelAr}'
          '${r.messageId != null ? " · رسالة ${r.messageId}" : ""}',
          style: const TextStyle(fontSize: 11),
        ),
        trailing: IconButton(
          tooltip: 'حذف',
          onPressed: () => _delete(r),
          icon: const Icon(Icons.delete_outline, color: Color(0xFFA52121)),
        ),
      ),
    );
  }
}
