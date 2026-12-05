import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'db.dart';
import 'screens/home.dart';
import 'screens/login.dart';
import 'screens/setup.dart';
import 'telegram.dart';

/// App-wide singletons. Small app, no state package needed.
class App {
  static late SharedPreferences prefs;
  static final TelegramService tg = TelegramService();
  static final BackupDb db = BackupDb();
  static int apiId = 0;
  static String apiHash = '';
  static String dataDir = '';

  static Future<void> load() async {
    prefs = await SharedPreferences.getInstance();
    apiId = prefs.getInt('api_id') ?? 0;
    apiHash = prefs.getString('api_hash') ?? '';
    final dir = await getApplicationSupportDirectory();
    dataDir = dir.path;
  }

  static bool get hasApi => apiId > 0 && apiHash.isNotEmpty;

  static Future<void> saveApi(int id, String hash) async {
    apiId = id;
    apiHash = hash;
    await prefs.setInt('api_id', id);
    await prefs.setString('api_hash', hash);
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await App.load();
  runApp(const BackupApp());
}

class BackupApp extends StatefulWidget {
  const BackupApp({super.key});

  @override
  State<BackupApp> createState() => _BackupAppState();
}

class _BackupAppState extends State<BackupApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Android can freeze the TDLib receive isolate while the app is away.
    if (state == AppLifecycleState.resumed) {
      App.tg.ensureAlive();
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'نسخة تيليجرام',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2AABEE)),
        scaffoldBackgroundColor: const Color(0xFFF6F8FA),
      ),
      builder: (context, child) =>
          Directionality(textDirection: TextDirection.rtl, child: child ?? const SizedBox()),
      home: const RootScreen(),
    );
  }
}

/// Decides which screen the app opens on.
class RootScreen extends StatefulWidget {
  const RootScreen({super.key});

  @override
  State<RootScreen> createState() => _RootScreenState();
}

class _RootScreenState extends State<RootScreen> {
  bool _started = false;

  @override
  void initState() {
    super.initState();
    if (App.hasApi) _startTdlib();
  }

  Future<void> _startTdlib() async {
    if (_started) return;
    _started = true;
    await App.tg.start(apiId: App.apiId, apiHash: App.apiHash, dir: App.dataDir);
  }

  @override
  Widget build(BuildContext context) {
    if (!App.hasApi) {
      return SetupScreen(onSaved: () {
        setState(() {});
        _startTdlib();
      });
    }
    return StreamBuilder<TgStatus>(
      stream: App.tg.statusStream,
      initialData: App.tg.status,
      builder: (context, snap) {
        final status = snap.data ?? TgStatus.idle;
        if (status == TgStatus.ready) return const HomeScreen();
        return LoginScreen(status: status);
      },
    );
  }
}
