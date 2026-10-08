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
  final _confirmPinController = TextEditingController();
  bool _loading = false;
  bool _obscurePin = true;
  bool _obscureConfirmPin = true;

  bool get _fieldsEmpty =>
      _mahallNumberController.text.trim().isEmpty ||
      _phoneController.text.trim().isEmpty ||
      _rePhoneController.text.trim().isEmpty ||
      _pinController.text.trim().isEmpty ||
      _confirmPinController.text.trim().isEmpty;

  Future<void> _handleRegister() async {
    final mahallNumber = _mahallNumberController.text.trim();
    final phone = _phoneController.text.trim();
    final rePhone = _rePhoneController.text.trim();
    final pin = _pinController.text.trim();

    if (phone != rePhone) {
      _showSnack('Phone numbers do not match', isError: true);
      return;
    }

    if (pin.length != 4 || int.tryParse(pin) == null) {
      _showSnack('PIN must be exactly 4 digits', isError: true);
      return;
    }

    if (pin != _confirmPinController.text.trim()) {
      _showSnack('PINs do not match.', isError: true);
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
      _showSnack('Your account was created successfully!', isError: false);
      Navigator.of(context).pop();
    } on PostgrestException catch (e) {
      if (!mounted) return;
      debugPrint(
        'Register PostgrestException: code=${e.code} msg=${e.message}',
      );
      if (e.code == '23505') {
        final detail = '${e.message}${e.details}';
        if (detail.contains('mahall_house_number')) {
          _showSnack('House already registered', isError: true);
        } else if (detail.contains('phone_number')) {
          _showSnack('Phone number already registered', isError: true);
        } else {
          _showSnack('Duplicate entry detected', isError: true);
        }
      } else {
        _showSnack('Registration failed', isError: true);
      }
    } on Exception catch (e) {
      if (!mounted) return;
      debugPrint('Register error: $e');
      _showSnack('Registration failed', isError: true);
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
        backgroundColor:
            isError ? const Color(0xFFE53935) : const Color(0xFF2E7D32),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        margin: const EdgeInsets.all(16),
      ),
    );
  }

  @override
  void dispose() {
    _mahallNumberController.dispose();
    _phoneController.dispose();
    _rePhoneController.dispose();
    _pinController.dispose();
    _confirmPinController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final isWide = size.width > 700;

    return Scaffold(
      backgroundColor: const Color(0xFFF0F4F8),
      body: Stack(
        children: [
          // ── Gradient header background ──
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: size.height * 0.32,
            child: Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  colors: [Color(0xFF1B5E20), Color(0xFF388E3C)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.only(
                  bottomLeft: Radius.circular(48),
                  bottomRight: Radius.circular(48),
                ),
              ),
            ),
          ),

          // ── Main content ──
          SafeArea(
            child: Column(
              children: [
                // ── Back button ──
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  child: Row(
                    children: [
                      IconButton(
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(
                          Icons.arrow_back_ios_new_rounded,
                          color: Colors.white,
                          size: 20,
                        ),
                      ),
                    ],
                  ),
                ),

                // ── Icon + Title ──
                const SizedBox(height: 4),
                Container(
                  width: 68,
                  height: 68,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white,
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withOpacity(0.15),
                        blurRadius: 16,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: const Icon(
                    Icons.mosque_rounded,
                    size: 36,
                    color: Color(0xFF2E7D32),
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Create Account',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                    letterSpacing: 0.5,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Register your household',
                  style: TextStyle(
                    fontSize: 13,
                    color: Colors.white.withOpacity(0.8),
                    letterSpacing: 0.8,
                  ),
                ),

                const SizedBox(height: 28),

                // ── Scrollable form card ──
                Expanded(
                  child: Center(
                    child: SingleChildScrollView(
                      padding: EdgeInsets.symmetric(
                        horizontal: isWide ? 0 : 20,
                        vertical: 4,
                      ),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 420),
                        child: Container(
                          padding: const EdgeInsets.all(28),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(24),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withOpacity(0.08),
                                blurRadius: 30,
                                offset: const Offset(0, 12),
                              ),
                            ],
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              // ── Mahall House Number ──
                              _buildLabel('Mahall House Number'),
                              const SizedBox(height: 8),
                              _buildTextField(
                                controller: _mahallNumberController,
                                hint: 'e.g. MH-042',
                                icon: Icons.home_outlined,
                              ),

                              const SizedBox(height: 20),

                              // ── Phone ──
                              _buildLabel('Phone Number'),
                              const SizedBox(height: 8),
                              _buildTextField(
                                controller: _phoneController,
                                hint: 'Enter your phone number',
                                icon: Icons.phone_outlined,
                                keyboardType: TextInputType.phone,
                              ),

                              const SizedBox(height: 20),

                              // ── Re-enter Phone ──
                              _buildLabel('Confirm Phone Number'),
                              const SizedBox(height: 8),
                              _buildTextField(
                                controller: _rePhoneController,
                                hint: 'Re-enter your phone number',
                                icon: Icons.phone_callback_outlined,
                                keyboardType: TextInputType.phone,
                              ),

                              const SizedBox(height: 20),

                              // ── PIN ──
                              _buildLabel('Set PIN'),
                              const SizedBox(height: 8),
                              _buildTextField(
                                controller: _pinController,
                                hint: '4-digit PIN',
                                icon: Icons.lock_outline_rounded,
                                keyboardType: TextInputType.number,
                                obscure: _obscurePin,
                                maxLength: 4,
                                suffixIcon: IconButton(
                                  icon: Icon(
                                    _obscurePin
                                        ? Icons.visibility_off_outlined
                                        : Icons.visibility_outlined,
                                    color: Colors.grey[400],
                                    size: 20,
                                  ),
                                  onPressed: () => setState(
                                      () => _obscurePin = !_obscurePin),
                                ),
                              ),

                              const SizedBox(height: 20),

                              _buildLabel('Confirm PIN'),
                              const SizedBox(height: 8),
                              _buildTextField(
                                controller: _confirmPinController,
                                hint: 'Re-enter your PIN',
                                icon: Icons.lock_outline_rounded,
                                keyboardType: TextInputType.number,
                                obscure: _obscureConfirmPin,
                                maxLength: 4,
                                suffixIcon: IconButton(
                                  icon: Icon(
                                    _obscureConfirmPin
                                        ? Icons.visibility_off_outlined
                                        : Icons.visibility_outlined,
                                    color: Colors.grey[400],
                                    size: 20,
                                  ),
                                  onPressed: () => setState(
                                      () => _obscureConfirmPin =
                                          !_obscureConfirmPin),
                                ),
                              ),

                              const SizedBox(height: 8),

                              // ── Info note ──
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 10),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFE8F5E9),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: const Row(
                                  children: [
                                    Icon(Icons.info_outline,
                                        color: Color(0xFF2E7D32), size: 16),
                                    SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        'Your account will be reviewed and approved by the admin.',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: Color(0xFF2E7D32),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),

                              const SizedBox(height: 28),

                              // ── Register Button ──
                              SizedBox(
                                width: double.infinity,
                                height: 52,
                                child: ElevatedButton(
                                  onPressed: (_loading || _fieldsEmpty)
                                      ? null
                                      : _handleRegister,
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: const Color(0xFF2E7D32),
                                    foregroundColor: Colors.white,
                                    disabledBackgroundColor:
                                        const Color(0xFF2E7D32)
                                            .withOpacity(0.45),
                                    elevation: 0,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                  ),
                                  child: _loading
                                      ? const SizedBox(
                                          height: 22,
                                          width: 22,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2.5,
                                            color: Colors.white,
                                          ),
                                        )
                                      : const Text(
                                          'Create Account',
                                          style: TextStyle(
                                            fontSize: 16,
                                            fontWeight: FontWeight.w600,
                                            letterSpacing: 0.5,
                                          ),
                                        ),
                                ),
                              ),

                              const SizedBox(height: 16),

                              // ── Back to login ──
                              Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Text(
                                    'Already have an account? ',
                                    style: TextStyle(
                                      color: Colors.grey[600],
                                      fontSize: 13,
                                    ),
                                  ),
                                  GestureDetector(
                                    onTap: () => Navigator.of(context).pop(),
                                    child: const Text(
                                      'Sign in',
                                      style: TextStyle(
                                        color: Color(0xFF2E7D32),
                                        fontSize: 13,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),

                const SizedBox(height: 16),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLabel(String text) {
    return Text(
      text,
      style: const TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: Color(0xFF374151),
        letterSpacing: 0.3,
      ),
    );
  }

  Widget _buildTextField({
    required TextEditingController controller,
    required String hint,
    required IconData icon,
    TextInputType keyboardType = TextInputType.text,
    bool obscure = false,
    int? maxLength,
    Widget? suffixIcon,
  }) {
    return TextField(
      controller: controller,
      keyboardType: keyboardType,
      obscureText: obscure,
      maxLength: maxLength,
      onChanged: (_) => setState(() {}),
      style: const TextStyle(fontSize: 15, color: Color(0xFF1A1A2E)),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(color: Colors.grey[400], fontSize: 14),
        prefixIcon: Icon(icon, color: const Color(0xFF2E7D32), size: 20),
        suffixIcon: suffixIcon,
        counterText: '',
        filled: true,
        fillColor: const Color(0xFFF8FAF8),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.grey[200]!, width: 1.5),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.grey[200]!, width: 1.5),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Color(0xFF2E7D32), width: 2),
        ),
      ),
    );
  }
}
