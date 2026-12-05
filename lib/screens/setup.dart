import 'package:material_ui/material_ui.dart';

import '../main.dart';

/// First run: the user pastes the api_id / api_hash he made at my.telegram.org.
/// Nothing secret is baked into the app or the repo.
class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key, required this.onSaved});

  final VoidCallback onSaved;

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  final _idCtrl = TextEditingController();
  final _hashCtrl = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _idCtrl.dispose();
    _hashCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final id = int.tryParse(_idCtrl.text.trim());
    final hash = _hashCtrl.text.trim();
    if (id == null || id <= 0) {
      setState(() => _error = 'الـ api_id أرقام بس');
      return;
    }
    if (hash.length < 20) {
      setState(() => _error = 'الـ api_hash شكله ناقص');
      return;
    }
    await App.saveApi(id, hash);
    widget.onSaved();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('خطوة واحدة قبل ما نبدأ')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('اعمل مفتاح تطبيق باسمك', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  const Text(
                    '1. افتح my.telegram.org من المتصفح وسجّل دخول برقمك.\n'
                    '2. اختار API development tools.\n'
                    '3. املا اسم التطبيق (أي اسم) والمنصة Android، واضغط Create.\n'
                    '4. هتلاقي api_id (أرقام) و api_hash (حروف وأرقام). انسخهم هنا.',
                    style: TextStyle(height: 1.7),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _idCtrl,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'api_id',
              border: OutlineInputBorder(),
              hintText: '12345678',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _hashCtrl,
            decoration: const InputDecoration(
              labelText: 'api_hash',
              border: OutlineInputBorder(),
              hintText: '0123456789abcdef0123456789abcdef',
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: TextStyle(color: cs.error)),
          ],
          const SizedBox(height: 20),
          FilledButton(
            onPressed: _save,
            child: const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text('حفظ ومتابعة'),
            ),
          ),
          const SizedBox(height: 12),
          const Text(
            'المفتاح ده بيتحفظ على تليفونك بس، ومش بيتبعت لأي مكان غير تيليجرام نفسه.',
            style: TextStyle(fontSize: 12, color: Colors.grey),
          ),
        ],
      ),
    );
  }
}
