import 'dart:async';

import 'package:tdlib/td_lifecycle.dart';
import 'package:tdlib/td_runtime.dart' as td;

enum TgStatus { idle, starting, waitPhone, waitCode, waitPassword, ready, error, closed }

class TgError implements Exception {
  TgError(this.message, {this.retryAfter});
  final String message;
  final int? retryAfter;
  @override
  String toString() => message;
}

class TgCancelled implements Exception {}

/// The user's own Telegram account, through TDLib (a user account, not a bot:
/// the Bot API stops at 50 MB, a user account takes files up to 2 GB).
class TelegramService {
  td.TdRuntime? _runtime;
  td.TdClient? _client;
  final StreamController<TgStatus> _statusCtrl = StreamController<TgStatus>.broadcast();
  TgStatus _status = TgStatus.idle;
  String? _lastError;
  String _meName = '';
  int? _myId;
  int _apiId = 0;
  String _apiHash = '';
  String _dir = '';

  Stream<TgStatus> get statusStream => _statusCtrl.stream;
  TgStatus get status => _status;
  String? get lastError => _lastError;
  String get meName => _meName;
  bool get isReady => _status == TgStatus.ready;

  void _set(TgStatus s, {String? error}) {
    _status = s;
    if (error != null) _lastError = error;
    if (!_statusCtrl.isClosed) _statusCtrl.add(s);
  }

  Future<void> start({required int apiId, required String apiHash, required String dir}) async {
    _apiId = apiId;
    _apiHash = apiHash;
    _dir = dir;
    if (_client != null) return;
    _set(TgStatus.starting);
    try {
      final runtime = await td.TdRuntime.start(logVerbosityLevel: 1);
      _runtime = runtime;
      TdLifecycle(runtime);
      final client = runtime.createClient();
      _client = client;
      client.authorizationStates.listen(_onAuth, onError: (Object e) {
        _set(TgStatus.error, error: '$e');
      });
    } catch (e) {
      _set(TgStatus.error, error: 'TDLib مش راضي يشتغل: $e');
    }
  }

  Future<void> _onAuth(td.AuthorizationState state) async {
    final client = _client;
    if (client == null) return;
    if (state is td.AuthorizationStateWaitTdlibParameters) {
      try {
        await client.invoke(
          td.SetTdlibParameters(
            useTestDc: false,
            databaseDirectory: '$_dir/tdlib',
            filesDirectory: '$_dir/tdlib_files',
            databaseEncryptionKey: '',
            useFileDatabase: true,
            useChatInfoDatabase: true,
            useMessageDatabase: true,
            useSecretChats: false,
            apiId: _apiId,
            apiHash: _apiHash,
            systemLanguageCode: 'ar',
            deviceModel: 'Android',
            systemVersion: '',
            applicationVersion: '1.0',
          ),
        );
      } catch (e) {
        _set(TgStatus.error, error: 'بيانات الـ API مرفوضة: $e');
      }
    } else if (state is td.AuthorizationStateWaitPhoneNumber) {
      _set(TgStatus.waitPhone);
    } else if (state is td.AuthorizationStateWaitCode) {
      _set(TgStatus.waitCode);
    } else if (state is td.AuthorizationStateWaitPassword) {
      _set(TgStatus.waitPassword);
    } else if (state is td.AuthorizationStateReady) {
      try {
        final me = await client.invoke(const td.GetMe());
        _myId = me.id;
        _meName = '${me.firstName} ${me.lastName}'.trim();
      } catch (_) {}
      _set(TgStatus.ready);
    } else if (state is td.AuthorizationStateClosing || state is td.AuthorizationStateClosed) {
      _set(TgStatus.closed);
    }
  }

  Future<void> submitPhone(String phone) async {
    final client = _client;
    if (client == null) throw TgError('TDLib لسه بيبدأ، استنى ثانية');
    try {
      await client.invoke(td.SetAuthenticationPhoneNumber(phoneNumber: phone));
    } on td.TdException catch (e) {
      throw TgError(_readable(e.message), retryAfter: _flood(e.message));
    }
  }

  Future<void> submitCode(String code) async {
    final client = _client;
    if (client == null) throw TgError('TDLib لسه بيبدأ');
    try {
      await client.invoke(td.CheckAuthenticationCode(code: code));
    } on td.TdException catch (e) {
      throw TgError(_readable(e.message), retryAfter: _flood(e.message));
    }
  }

  Future<void> submitPassword(String password) async {
    final client = _client;
    if (client == null) throw TgError('TDLib لسه بيبدأ');
    try {
      await client.invoke(td.CheckAuthenticationPassword(password: password));
    } on td.TdException catch (e) {
      throw TgError(_readable(e.message), retryAfter: _flood(e.message));
    }
  }

  Future<void> logout() async {
    final client = _client;
    if (client == null) return;
    try {
      await client.invoke(const td.LogOut());
    } catch (_) {}
    _myId = null;
    _meName = '';
  }

  /// On Android the receive isolate can be frozen while the app is in the
  /// background; call this when the app comes back to the foreground.
  Future<void> ensureAlive() async {
    try {
      await _runtime?.ensureReceiving();
    } catch (_) {}
  }

  Future<int> savedChatId() async {
    final id = _myId;
    if (id != null) return id;
    final client = _client;
    if (client == null) throw TgError('مش متصل');
    final me = await client.invoke(const td.GetMe());
    _myId = me.id;
    _meName = '${me.firstName} ${me.lastName}'.trim();
    return me.id;
  }

  /// Sends one file to Saved Messages as a document (original quality, no
  /// compression) and reports upload progress in bytes.
  Future<int> sendDocument({
    required String path,
    required String caption,
    required void Function(int uploaded, int total) onProgress,
    required bool Function() cancelled,
  }) async {
    final client = _client;
    if (client == null) throw TgError('مش متصل');
    final chatId = await savedChatId();

    final td.Message sent;
    try {
      sent = await client.invoke(
        td.SendMessage(
          chatId: chatId,
          inputMessageContent: td.InputMessageDocument(
            document: td.InputDocument(
              document: td.InputFileLocal(path: path),
              disableContentTypeDetection: true,
            ),
            caption: td.FormattedText(text: caption, entities: const <td.TextEntity>[]),
          ),
        ),
        timeout: const Duration(seconds: 90),
      );
    } on td.TdException catch (e) {
      throw TgError(_readable(e.message), retryAfter: _flood(e.message));
    }

    var lastUploaded = 0;
    var lastChange = DateTime.now();
    final deadline = DateTime.now().add(const Duration(hours: 6));
    while (true) {
      if (cancelled()) {
        throw TgCancelled();
      }
      td.Message m;
      try {
        m = await client.invoke(
          td.GetMessage(chatId: chatId, messageId: sent.id),
          timeout: const Duration(seconds: 45),
        );
      } on td.TdException catch (e) {
        throw TgError(_readable(e.message), retryAfter: _flood(e.message));
      }
      final st = m.sendingState;
      if (st is td.MessageSendingStateFailed) {
        throw TgError(
          _readable(st.error.message),
          retryAfter: st.retryAfter > 0 ? st.retryAfter.round() : _flood(st.error.message),
        );
      }
      final f = _fileOf(m);
      if (f != null) {
        final total = f.size > 0 ? f.size : f.expectedSize;
        final up = f.remote.uploadedSize;
        if (up != lastUploaded) {
          lastUploaded = up;
          lastChange = DateTime.now();
          onProgress(up, total);
        }
        if (f.remote.isUploadingCompleted) {
          onProgress(total, total);
          return m.id;
        }
      }
      if (DateTime.now().isAfter(deadline)) {
        throw TgError('الملف خد وقت أطول من المسموح');
      }
      // A dead progress bar is worse than an error: if Telegram takes no bytes
      // for a minute and a half, stop and report it instead of sitting there.
      if (DateTime.now().difference(lastChange) > const Duration(seconds: 90)) {
        throw TgError('الرفع واقف: مفيش أي بيانات اتحركت لمدة 90 ثانية');
      }
      await Future<void>.delayed(const Duration(milliseconds: 1200));
    }
  }

  /// One page of Saved Messages, newest first when [fromMessageId] is 0.
  Future<List<td.Message>> pageSavedMessages({int fromMessageId = 0, int limit = 100}) async {
    final client = _client;
    if (client == null) throw TgError('مش متصل');
    final chatId = await savedChatId();
    final res = await client.invoke(
      td.GetChatHistory(
        chatId: chatId,
        fromMessageId: fromMessageId,
        offset: 0,
        limit: limit,
        onlyLocal: false,
      ),
      timeout: const Duration(seconds: 60),
    );
    return res.messages;
  }

  /// Brings one message's file back to this phone and returns its local path.
  Future<String?> downloadFile({
    required int chatId,
    required int messageId,
    required void Function(int downloaded, int total) onProgress,
    required bool Function() cancelled,
  }) async {
    final client = _client;
    if (client == null) throw TgError('مش متصل');
    td.File? f;
    try {
      final m = await client.invoke(
        td.GetMessage(chatId: chatId, messageId: messageId),
        timeout: const Duration(seconds: 45),
      );
      f = _fileOf(m);
    } on td.TdException catch (e) {
      throw TgError(_readable(e.message), retryAfter: _flood(e.message));
    }
    if (f == null) throw TgError('الرسالة دي مفيهاش ملف');
    if (f.local.isDownloadingCompleted && f.local.path.isNotEmpty) {
      onProgress(f.size, f.size);
      return f.local.path;
    }
    try {
      await client.invoke(
        td.DownloadFile(
          fileId: f.id,
          priority: 32,
          offset: 0,
          limit: 0,
          synchronous: false,
        ),
        timeout: const Duration(seconds: 60),
      );
    } on td.TdException catch (e) {
      throw TgError(_readable(e.message), retryAfter: _flood(e.message));
    }

    var last = -1;
    var lastChange = DateTime.now();
    final deadline = DateTime.now().add(const Duration(hours: 6));
    while (true) {
      if (cancelled()) throw TgCancelled();
      td.Message m;
      try {
        m = await client.invoke(
          td.GetMessage(chatId: chatId, messageId: messageId),
          timeout: const Duration(seconds: 45),
        );
      } on td.TdException catch (e) {
        throw TgError(_readable(e.message), retryAfter: _flood(e.message));
      }
      final file = _fileOf(m);
      if (file != null) {
        final done = file.local.downloadedSize;
        final total = file.size > 0 ? file.size : file.expectedSize;
        if (done != last) {
          last = done;
          lastChange = DateTime.now();
          onProgress(done, total);
        }
        if (file.local.isDownloadingCompleted && file.local.path.isNotEmpty) {
          onProgress(total, total);
          return file.local.path;
        }
      }
      if (DateTime.now().difference(lastChange) > const Duration(seconds: 90)) {
        throw TgError('التحميل واقف: مفيش بيانات بتنزل');
      }
      if (DateTime.now().isAfter(deadline)) {
        throw TgError('التحميل خد وقت أطول من المسموح');
      }
      await Future<void>.delayed(const Duration(milliseconds: 1200));
    }
  }

  /// Removes messages from his account for good (revoke = delete everywhere).
  Future<void> deleteMessages(List<int> messageIds) async {
    final client = _client;
    if (client == null) throw TgError('مش متصل');
    if (messageIds.isEmpty) return;
    final chatId = await savedChatId();
    try {
      await client.invoke(
        td.DeleteMessages(chatId: chatId, messageIds: messageIds, revoke: true),
        timeout: const Duration(seconds: 60),
      );
    } on td.TdException catch (e) {
      throw TgError(_readable(e.message), retryAfter: _flood(e.message));
    }
  }

  static td.File? _fileOf(td.Message m) {
    final c = m.content;
    if (c is td.MessageDocument) return c.document.document;
    return null;
  }

  static int? _flood(String message) {
    final m = RegExp(r'FLOOD_WAIT_(\d+)').firstMatch(message);
    if (m == null) return null;
    return int.tryParse(m.group(1) ?? '');
  }

  static int? floodWait(Object e) {
    if (e is TgError) return e.retryAfter;
    if (e is td.TdException) return _flood(e.message);
    return null;
  }

  static String _readable(String raw) {
    if (raw.contains('PHONE_NUMBER_INVALID')) return 'رقم التليفون مش صحيح';
    if (raw.contains('PHONE_CODE_INVALID')) return 'الكود غلط';
    if (raw.contains('PHONE_CODE_EXPIRED')) return 'الكود انتهى، اطلب واحد جديد';
    if (raw.contains('PASSWORD_HASH_INVALID')) return 'الباسورد غلط';
    if (raw.contains('API_ID_INVALID') || raw.contains('API_ID_PUBLISHED_FLOOD')) {
      return 'الـ api_id أو الـ api_hash غلط';
    }
    if (raw.contains('FILE_PART_TOO_BIG') || raw.contains('FILE_TOO_BIG')) {
      return 'الملف أكبر من المسموح في تيليجرام';
    }
    if (raw.contains('FLOOD_WAIT')) return 'تيليجرام طالب استنى شوية (حماية من الضغط)';
    if (raw.contains('CHAT_WRITE_FORBIDDEN')) return 'تيليجرام رافض الكتابة في المحادثة';
    if (raw.contains('AUTH_KEY_UNREGISTERED')) return 'الجلسة اتلغت، سجّل الدخول تاني';
    return raw;
  }
}
