import 'package:material_ui/material_ui.dart';

import '../main.dart';
import '../telegram.dart';

/// Phone number, then the code Telegram sends, then the 2FA password if the
/// account has one.
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key, required this.status});

  final TgStatus status;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _phoneCtrl = TextEditingController(text: '+20');
  final _codeCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _phoneCtrl.dispose();
    _codeCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } on TgError catch (e) {
      setState(() => _error = e.message);
    } catch (e) {
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = widget.status;
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('الدخول على تيليجرام')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          if (status == TgStatus.starting || status == TgStatus.idle)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 40),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (status == TgStatus.error)
            Card(
              color: cs.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(App.tg.lastError ?? 'حصل خطأ',
                    style: TextStyle(color: cs.onErrorContainer)),
              ),
            )
          else if (status == TgStatus.waitPhone) ...[
            const Text('رقمك بالكود الدولي، مثال: +201234567890', style: TextStyle(height: 1.6)),
            const SizedBox(height: 12),
            TextField(
              controller: _phoneCtrl,
              keyboardType: TextInputType.phone,
              textDirection: TextDirection.ltr,
              decoration: const InputDecoration(labelText: 'رقم التليفون', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _busy ? null : () => _submit(() => App.tg.submitPhone(_phoneCtrl.text.trim())),
              child: const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Text('ابعت الكود')),
            ),
          ] else if (status == TgStatus.waitCode) ...[
            const Text('تيليجرام بعت كود على التطبيق أو رسالة. اكتبه هنا.',
                style: TextStyle(height: 1.6)),
            const SizedBox(height: 12),
            TextField(
              controller: _codeCtrl,
              keyboardType: TextInputType.number,
              textDirection: TextDirection.ltr,
              decoration: const InputDecoration(labelText: 'الكود', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _busy ? null : () => _submit(() => App.tg.submitCode(_codeCtrl.text.trim())),
              child: const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Text('تأكيد')),
            ),
          ] else if (status == TgStatus.waitPassword) ...[
            const Text('الحساب عليه باسورد خطوتين. اكتبه.', style: TextStyle(height: 1.6)),
            const SizedBox(height: 12),
            TextField(
              controller: _passCtrl,
              obscureText: true,
              textDirection: TextDirection.ltr,
              decoration: const InputDecoration(labelText: 'باسورد التحقق بخطوتين', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _busy ? null : () => _submit(() => App.tg.submitPassword(_passCtrl.text)),
              child: const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Text('دخول')),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 14),
            Text(_error!, style: TextStyle(color: cs.error)),
          ],
          const SizedBox(height: 24),
          const Text(
            'إحنا بنسجّل دخول كجهاز جديد على حسابك، فتيليجرام هيبعتلك كود. الجلسة دي بتفضل على التليفون.',
            style: TextStyle(fontSize: 12, color: Colors.grey, height: 1.6),
          ),
        ],
      ),
    );
  }
}
