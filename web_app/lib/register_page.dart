import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'main.dart';

class RegisterPage extends StatefulWidget {
  /// Visible for testing: mock handler for `register-household` invocation.
  @visibleForTesting
  static Future<Map<String, dynamic>> Function(Map<String, dynamic> body)?
  testRegisterHandler;

  const RegisterPage({super.key});

  @override
  State<RegisterPage> createState() => _RegisterPageState();
}

class _RegisterPageState extends State<RegisterPage> {
  final _mahallNumberController = TextEditingController();
  final _phoneController = TextEditingController();
  final _rePhoneController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  final _securityAnswer1Controller = TextEditingController();
  final _securityAnswer2Controller = TextEditingController();
  bool _loading = false;
  bool _obscurePassword = true;
  bool _obscureConfirmPassword = true;

  @override
  void dispose() {
    _mahallNumberController.dispose();
    _phoneController.dispose();
    _rePhoneController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    _securityAnswer1Controller.dispose();
    _securityAnswer2Controller.dispose();
    super.dispose();
  }

  String? _normalizePhone(String raw) {
    final digits = raw.replaceAll(RegExp(r'\D'), '');
    if (digits.length == 10) {
      return digits;
    }
    if (digits.length == 11 && digits.startsWith('0')) {
      return digits.substring(1);
    }
    if (digits.length == 12 && digits.startsWith('91')) {
      return digits.substring(2);
    }
    if (digits.length == 13 && digits.startsWith('091')) {
      return digits.substring(3);
    }
    return null;
  }

  Future<void> _handleRegister() async {
    final mahallNumber = _mahallNumberController.text.trim();
    final rawPhone = _phoneController.text.trim();
    final rawRePhone = _rePhoneController.text.trim();
    final password = _passwordController.text;
    final confirmPassword = _confirmPasswordController.text;

    if (mahallNumber.isEmpty) {
      _showSnack(
        'Please enter your official Mahall House Number',
        isError: true,
      );
      return;
    }
    if (rawPhone.isEmpty || rawRePhone.isEmpty) {
      _showSnack(
        'Please enter your 10-digit login mobile number',
        isError: true,
      );
      return;
    }
    if (rawPhone != rawRePhone) {
      _showSnack('Login mobile numbers do not match', isError: true);
      return;
    }

    final phone = _normalizePhone(rawPhone);
    if (phone == null || !RegExp(r'^[6-9]\d{9}$').hasMatch(phone)) {
      _showSnack(
        'Please enter a valid 10-digit Indian login mobile number',
        isError: true,
      );
      return;
    }

    if (password.length < 6) {
      _showSnack('Password must be at least 6 characters long', isError: true);
      return;
    }
    if (password != confirmPassword) {
      _showSnack('Passwords do not match', isError: true);
      return;
    }

    final ans1 = _securityAnswer1Controller.text.trim();
    final ans2 = _securityAnswer2Controller.text.trim();
    if (ans1.isNotEmpty || ans2.isNotEmpty) {
      if (ans1.isEmpty || ans2.isEmpty) {
        _showSnack(
          'Please answer both password recovery questions or leave both blank',
          isError: true,
        );
        return;
      }
      if (ans1.length < 2 ||
          ans1.length > 100 ||
          ans2.length < 2 ||
          ans2.length > 100) {
        _showSnack(
          'Security answers must be between 2 and 100 characters long',
          isError: true,
        );
        return;
      }
    }

    setState(() => _loading = true);

    try {
      final payload = <String, dynamic>{
        'mahall_house_number': mahallNumber,
        'phone_number': phone,
        'password': password,
        'confirm_password': confirmPassword,
        if (ans1.isNotEmpty && ans2.isNotEmpty) ...{
          'security_answer_1': ans1,
          'security_answer_2': ans2,
        },
      };

      if (RegisterPage.testRegisterHandler != null) {
        await RegisterPage.testRegisterHandler!(payload);
        if (!mounted) return;
        _showSnack(
          'Registration successful! Your details save automatically, and your household moves to Pending review automatically once all required details and family members are entered.',
          isError: false,
        );
        return;
      }

      final client = Supabase.instance.client;

      final response = await client.functions.invoke(
        'register-household',
        body: payload,
      );

      final data = response.data;
      if (response.status < 200 || response.status >= 300) {
        final message = data is Map && data['error'] is String
            ? data['error'] as String
            : 'Registration could not be completed.';
        throw Exception(message);
      }

      if (!mounted) return;

      // Automatically sign in the user
      final canonicalEmail = '$phone@accounts.ramapuram-mahall.local';
      await client.auth.signInWithPassword(
        email: canonicalEmail,
        password: password,
      );

      if (!mounted) return;

      _showSnack(
        'Registration successful! Your details save automatically, and your household moves to Pending review automatically once all required details and family members are entered.',
        isError: false,
      );

      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const AppSessionGate()),
        (_) => false,
      );
    } catch (e) {
      debugPrint('Registration error: $e');
      if (!mounted) return;
      _showSnack(e.toString().replaceFirst('Exception: ', ''), isError: true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _showSnack(String message, {required bool isError}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            Icon(
              isError ? Icons.error_outline : Icons.check_circle_outline,
              color: Colors.white,
              size: 20,
            ),
            const SizedBox(width: 8),
            Expanded(child: Text(message)),
          ],
        ),
        backgroundColor: isError
            ? const Color(0xFFE53935)
            : const Color(0xFF2E7D32),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        margin: const EdgeInsets.all(16),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF0F4F8),
      appBar: AppBar(
        toolbarHeight: 68,
        title: const Text('Register Household'),
        backgroundColor: const Color(0xFF2E7D32),
        foregroundColor: Colors.white,
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Card(
              elevation: 4,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Row(
                      children: [
                        Icon(
                          Icons.home_work_rounded,
                          color: Color(0xFF2E7D32),
                          size: 32,
                        ),
                        SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Household Self-Registration',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFF1B5E20),
                                ),
                              ),
                              Text(
                                'Claim your official Mahall House record',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.grey,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),

                    // Mahall House Number
                    TextFormField(
                      controller: _mahallNumberController,
                      textCapitalization: TextCapitalization.characters,
                      decoration: InputDecoration(
                        labelText: 'Official Mahall House Number *',
                        hintText: 'e.g. M-104',
                        prefixIcon: const Icon(
                          Icons.pin_rounded,
                          color: Color(0xFF2E7D32),
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),

                    // Mobile Number
                    TextFormField(
                      controller: _phoneController,
                      keyboardType: TextInputType.phone,
                      decoration: InputDecoration(
                        labelText: 'Login Mobile Number *',
                        hintText: '10-digit mobile number',
                        prefixIcon: const Icon(
                          Icons.phone_rounded,
                          color: Color(0xFF2E7D32),
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),

                    // Re-enter Mobile Number
                    TextFormField(
                      controller: _rePhoneController,
                      keyboardType: TextInputType.phone,
                      decoration: InputDecoration(
                        labelText: 'Confirm Mobile Number *',
                        hintText: 'Re-enter mobile number',
                        prefixIcon: const Icon(
                          Icons.phone_iphone_rounded,
                          color: Color(0xFF2E7D32),
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),

                    // Password
                    TextFormField(
                      controller: _passwordController,
                      obscureText: _obscurePassword,
                      decoration: InputDecoration(
                        labelText: 'Password *',
                        hintText: 'Minimum 6 characters',
                        prefixIcon: const Icon(
                          Icons.lock_rounded,
                          color: Color(0xFF2E7D32),
                        ),
                        suffixIcon: IconButton(
                          icon: Icon(
                            _obscurePassword
                                ? Icons.visibility_off
                                : Icons.visibility,
                            color: Colors.grey,
                          ),
                          onPressed: () => setState(
                            () => _obscurePassword = !_obscurePassword,
                          ),
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),

                    // Confirm Password
                    TextFormField(
                      controller: _confirmPasswordController,
                      obscureText: _obscureConfirmPassword,
                      decoration: InputDecoration(
                        labelText: 'Confirm Password *',
                        prefixIcon: const Icon(
                          Icons.lock_outline_rounded,
                          color: Color(0xFF2E7D32),
                        ),
                        suffixIcon: IconButton(
                          icon: Icon(
                            _obscureConfirmPassword
                                ? Icons.visibility_off
                                : Icons.visibility,
                            color: Colors.grey,
                          ),
                          onPressed: () => setState(
                            () => _obscureConfirmPassword =
                                !_obscureConfirmPassword,
                          ),
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),

                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF9FAFB),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: const Color(0xFFE5E7EB)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Text(
                            'Password Recovery Questions (Optional)',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF1B5E20),
                            ),
                          ),
                          const SizedBox(height: 4),
                          const Text(
                            'Used to reset your password anytime without waiting for committee approval.',
                            style: TextStyle(
                              fontSize: 12,
                              color: Color(0xFF6B7280),
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextFormField(
                            key: const ValueKey('register_security_answer_1'),
                            controller: _securityAnswer1Controller,
                            maxLength: 100,
                            decoration: InputDecoration(
                              labelText: 'What is your favourite car?',
                              counterText: '',
                              prefixIcon: const Icon(
                                Icons.directions_car_outlined,
                                color: Color(0xFF2E7D32),
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextFormField(
                            key: const ValueKey('register_security_answer_2'),
                            controller: _securityAnswer2Controller,
                            maxLength: 100,
                            decoration: InputDecoration(
                              labelText: 'What is your favourite food?',
                              counterText: '',
                              prefixIcon: const Icon(
                                Icons.restaurant_outlined,
                                color: Color(0xFF2E7D32),
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),

                    const Text(
                      'After claiming your house, your household details save automatically and move to Pending review automatically once all required details and family members are entered.',
                      style: TextStyle(fontSize: 12, color: Color(0xFF4B5563)),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),

                    // Submit Button
                    ElevatedButton(
                      onPressed: _loading ? null : _handleRegister,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF2E7D32),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: _loading
                          ? const SizedBox(
                              height: 20,
                              width: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Text(
                              'Register & Claim House',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
