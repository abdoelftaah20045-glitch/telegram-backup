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
    this.mediaId = 0,
  });

  final String key;
  final String name;
  final String path;
  final int size;
  final int mtime;
  final String? packageName;
  final String? versionName;
  final bool readable;
  final int mediaId;

  factory SourceItem.fromMap(Map<dynamic, dynamic> m) => SourceItem(
        key: (m['key'] as String?) ?? '',
        name: (m['name'] as String?) ?? '',
        path: (m['path'] as String?) ?? '',
        size: (m['size'] as num?)?.toInt() ?? 0,
        mtime: (m['mtime'] as num?)?.toInt() ?? 0,
        packageName: m['package'] as String?,
        versionName: m['versionName'] as String?,
        readable: (m['readable'] as bool?) ?? true,
        mediaId: (m['id'] as num?)?.toInt() ?? 0,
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

class ExportResult {
  ExportResult(this.path, this.error);
  final String? path;
  final String? error;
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

  /// The notification's stop button arrives here.
  static void onStopTapped(void Function() callback) {
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'stopTapped') callback();
      return null;
    });
  }

  static Future<void> startService(String title, String text) async {
    try {
      await _ch.invokeMethod('startService', {'title': title, 'text': text});
    } catch (_) {}
  }

  static Future<void> updateService(String title, String text) async {
    try {
      await _ch.invokeMethod('updateService', {'title': title, 'text': text});
    } catch (_) {}
  }

  static Future<void> stopService() async {
    try {
      await _ch.invokeMethod('stopService');
    } catch (_) {}
  }

  static Future<void> acquireWakeLock() async {
    try {
      await _ch.invokeMethod('acquireWakeLock');
    } catch (_) {}
  }

  static Future<void> releaseWakeLock() async {
    try {
      await _ch.invokeMethod('releaseWakeLock');
    } catch (_) {}
  }

  /// "wifi", "mobile", "other" or "none".
  static Future<String> networkType() async {
    try {
      final v = await _ch.invokeMethod<String>('networkType');
      return v ?? 'other';
    } catch (_) {
      return 'other';
    }
  }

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

  /// Copies one media item into the app's own cache and returns a real file
  /// path. TDLib cannot open a content:// URI, so this step is not optional.
  static Future<ExportResult> exportMedia(Category category, int id) async {
    final kind = switch (category) {
      Category.photos => 'images',
      Category.videos => 'videos',
      Category.audio => 'audio',
      Category.apps => 'images',
    };
    final r = await _ch.invokeMapMethod<String, dynamic>('exportMedia', {'kind': kind, 'id': id});
    if (r == null) return ExportResult(null, 'مفيش رد من أندرويد');
    final path = r['path'] as String?;
    if (path == null) {
      final msg = (r['message'] as String?) ?? (r['error'] as String?) ?? 'مش قادرين نقرا الملف';
      return ExportResult(null, msg);
    }
    return ExportResult(path, null);
  }

  /// Puts a restored file into MediaStore so the gallery and other apps see
  /// it (Android 10+ scoped storage), and returns the display path.
  static Future<String?> saveToMediaStore(
      Category category, String path, String name, int mtimeMs) async {
    final kind = switch (category) {
      Category.photos => 'images',
      Category.videos => 'videos',
      Category.audio => 'audio',
      Category.apps => 'images',
    };
    try {
      final r = await _ch.invokeMapMethod<String, dynamic>('saveToMediaStore', {
        'kind': kind,
        'path': path,
        'name': name,
        'mtime': mtimeMs,
      });
      return r?['path'] as String?;
    } catch (e) {
      return null;
    }
  }

  /// Installs an .apks (base + splits) through PackageInstaller. Android shows
  /// its own "allow installs from this app" prompt.
  static Future<String> installApks(String path) async {
    try {
      final r = await _ch.invokeMapMethod<String, dynamic>('installApks', {'path': path});
      if (r == null) return 'no_reply';
      if (r['error'] != null) return '${r['error']}: ${r['message'] ?? ''}';
      return 'ok';
    } catch (e) {
      return '$e';
    }
  }

  /// SHA-256 of a file's bytes. This is what proves two files are the same
  /// file; name and size alone do not.
  static Future<String?> fileSha256(String path) async {
    try {
      final r = await _ch.invokeMapMethod<String, dynamic>('sha256', {'path': path});
      return r?['sha256'] as String?;
    } catch (_) {
      return null;
    }
  }

  /// Writes the upload record as JSON into the phone's Downloads folder.
  static Future<String?> saveRecord(String json, String name) async {
    try {
      final r = await _ch.invokeMapMethod<String, dynamic>('saveRecord', {
        'json': json,
        'name': name,
      });
      return r?['path'] as String?;
    } catch (_) {
      return null;
    }
  }

  /// Reads that JSON back out of Downloads.
  static Future<String?> readRecord(String name) async {
    try {
      final r = await _ch.invokeMapMethod<String, dynamic>('readRecord', {'name': name});
      return r?['json'] as String?;
    } catch (_) {
      return null;
    }
  }

  static Future<void> deleteExport(String path) async {
    try {
      await _ch.invokeMethod('deleteExport', {'path': path});
    } catch (_) {}
  }
}
