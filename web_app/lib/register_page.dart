import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class RegisterPage extends StatefulWidget {
  const RegisterPage({super.key});

  @override
  State<RegisterPage> createState() => _RegisterPageState();
}

class _RegisterPageState extends State<RegisterPage> {
  final _mahallNumberController = TextEditingController();
  final _phoneController = TextEditingController();
  final _rePhoneController = TextEditingController();
  final _pinController = TextEditingController();
  bool _loading = false;

  bool get _fieldsEmpty =>
      _mahallNumberController.text.trim().isEmpty ||
      _phoneController.text.trim().isEmpty ||
      _rePhoneController.text.trim().isEmpty ||
      _pinController.text.trim().isEmpty;

  Future<void> _handleRegister() async {
    final mahallNumber = _mahallNumberController.text.trim();
    final phone = _phoneController.text.trim();
    final rePhone = _rePhoneController.text.trim();
    final pin = _pinController.text.trim();

    if (phone != rePhone) {
      _showSnackBar('Phone numbers do not match');
      return;
    }

    if (pin.length != 4 || int.tryParse(pin) == null) {
      _showSnackBar('PIN must be exactly 4 digits');
      return;
    }

    setState(() => _loading = true);

    try {
      // ── Insert — DB unique constraints handle duplicates ──────
      await Supabase.instance.client.from('houses').insert({
        'mahall_house_number': mahallNumber,
        'phone_number': phone,
        'pin': pin,
        'is_approved': false,
      });

      if (!mounted) return;
      _showSnackBar('Registered successfully');
      Navigator.of(context).pop();
    } on PostgrestException catch (e) {
      if (!mounted) return;
      debugPrint(
        'Register PostgrestException: code=${e.code} msg=${e.message}',
      );
      if (e.code == '23505') {
        final detail = '${e.message}${e.details}';
        if (detail.contains('mahall_house_number')) {
          _showSnackBar('House already registered');
        } else if (detail.contains('phone_number')) {
          _showSnackBar('Phone number already registered');
        } else {
          _showSnackBar('Registration failed: duplicate entry detected');
        }
      } else {
        _showSnackBar('Registration failed');
      }
    } on Exception catch (e) {
      if (!mounted) return;
      debugPrint('Register error: $e');
      _showSnackBar('Registration failed');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _showSnackBar(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  void dispose() {
    _mahallNumberController.dispose();
    _phoneController.dispose();
    _rePhoneController.dispose();
    _pinController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        title: const Text('Create Account'),
      ),
      body: Center(
        child: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: _mahallNumberController,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    labelText: 'Mahall House Number',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _phoneController,
                  keyboardType: TextInputType.phone,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    labelText: 'Phone Number',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _rePhoneController,
                  keyboardType: TextInputType.phone,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    labelText: 'Re-enter Phone Number',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _pinController,
                  obscureText: true,
                  keyboardType: TextInputType.number,
                  maxLength: 4,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    labelText: 'PIN (4 digits)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 24),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: (_loading || _fieldsEmpty)
                        ? null
                        : _handleRegister,
                    child: _loading
                        ? const SizedBox(
                            height: 20,
                            width: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('Register'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
