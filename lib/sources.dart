import 'package:flutter/services.dart';

/// Everything the app can back up.
enum Category { apps, photos, videos, audio }

extension CategoryX on Category {
  String get id => switch (this) {
        Category.apps => 'apps',
        Category.photos => 'photos',
        Category.videos => 'videos',
        Category.audio => 'audio',
      };

  String get titleAr => switch (this) {
        Category.apps => 'التطبيقات',
        Category.photos => 'الصور',
        Category.videos => 'الفيديوهات',
        Category.audio => 'الصوتيات',
      };

  String get tag => switch (this) {
        Category.apps => '#apps',
        Category.photos => '#photos',
        Category.videos => '#videos',
        Category.audio => '#audio',
      };

  static Category fromId(String id) => switch (id) {
        'apps' => Category.apps,
        'videos' => Category.videos,
        'audio' => Category.audio,
        _ => Category.photos,
      };
}

/// One file to back up, as Android reports it.
class SourceItem {
  SourceItem({
    required this.key,
    required this.name,
    required this.path,
    required this.size,
    required this.mtime,
    this.packageName,
    this.versionName,
    this.readable = true,
  });

  final String key;
  final String name;
  final String path;
  final int size;
  final int mtime;
  final String? packageName;
  final String? versionName;
  final bool readable;

  factory SourceItem.fromMap(Map<dynamic, dynamic> m) => SourceItem(
        key: (m['key'] as String?) ?? '',
        name: (m['name'] as String?) ?? '',
        path: (m['path'] as String?) ?? '',
        size: (m['size'] as num?)?.toInt() ?? 0,
        mtime: (m['mtime'] as num?)?.toInt() ?? 0,
        packageName: m['package'] as String?,
        versionName: m['versionName'] as String?,
        readable: (m['readable'] as bool?) ?? true,
      );
}

class CategoryCount {
  CategoryCount(this.count, this.bytes);
  final int count;
  final int bytes;
}

class DeviceInfo {
  DeviceInfo(this.sdk, this.model, this.abis);
  final int sdk;
  final String model;
  final List<String> abis;
}

class ApkProbe {
  ApkProbe(this.tested, this.readable, this.works, this.firstError);
  final int tested;
  final int readable;
  final bool works;
  final String firstError;
}

/// Bridge to the Kotlin side (MediaStore + PackageManager).
class Sources {
  static const MethodChannel _ch = MethodChannel('tb/sources');

  static Future<DeviceInfo> deviceInfo() async {
    final r = await _ch.invokeMapMethod<String, dynamic>('deviceInfo');
    final abis = (r?['abis'] as List?)?.map((e) => '$e').toList() ?? <String>[];
    return DeviceInfo(
      (r?['sdk'] as num?)?.toInt() ?? 0,
      (r?['model'] as String?) ?? '',
      abis,
    );
  }

  static Future<Map<String, CategoryCount>> counts() async {
    final r = await _ch.invokeMapMethod<String, dynamic>('counts');
    final out = <String, CategoryCount>{};
    r?.forEach((k, v) {
      if (v is Map) {
        out[k] = CategoryCount(
          (v['count'] as num?)?.toInt() ?? 0,
          (v['bytes'] as num?)?.toInt() ?? 0,
        );
      }
    });
    return out;
  }

  static Future<ApkProbe> probeApkRead() async {
    final r = await _ch.invokeMapMethod<String, dynamic>('probeApkRead');
    return ApkProbe(
      (r?['tested'] as num?)?.toInt() ?? 0,
      (r?['readable'] as num?)?.toInt() ?? 0,
      (r?['works'] as bool?) ?? false,
      (r?['firstError'] as String?) ?? '',
    );
  }

  static Future<List<SourceItem>> listMedia(Category category) async {
    final kind = switch (category) {
      Category.photos => 'images',
      Category.videos => 'videos',
      Category.audio => 'audio',
      Category.apps => 'images',
    };
    final rows = await _ch.invokeListMethod<dynamic>('listMedia', {'kind': kind});
    final out = <SourceItem>[];
    for (final row in rows ?? const []) {
      if (row is Map) {
        final m = Map<String, dynamic>.from(row);
        m['key'] = '${m['id']}:${m['size']}:${m['mtime']}';
        out.add(SourceItem.fromMap(m));
      }
    }
    return out;
  }

  static Future<List<SourceItem>> listApps() async {
    final rows = await _ch.invokeListMethod<dynamic>('listApps');
    final out = <SourceItem>[];
    for (final row in rows ?? const []) {
      if (row is Map) {
        final m = Map<String, dynamic>.from(row);
        m['key'] = '${m['package']}:${m['versionCode']}';
        m['name'] = '${m['label']} ${m['versionName']}';
        out.add(SourceItem.fromMap(m));
      }
    }
    return out;
  }

  /// Packs base + split APKs into one .apks file and returns its path.
  static Future<String?> exportApk(String packageName) async {
    final r = await _ch.invokeMapMethod<String, dynamic>('exportApk', {'package': packageName});
    if (r == null || r['path'] == null) return null;
    return r['path'] as String;
  }

  static Future<void> deleteExport(String path) async {
    try {
      await _ch.invokeMethod('deleteExport', {'path': path});
    } catch (_) {}
  }
}
