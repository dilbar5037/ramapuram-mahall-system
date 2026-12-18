import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'forgot_password_page.dart';
import 'main.dart';
import 'register_page.dart';
import 'session.dart' as app_session;

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @visibleForTesting
  static Future<bool> Function(String email, String password)?
  testSignInWithPasswordHandler;

  @visibleForTesting
  static Future<void> Function()? testClearActiveModuleHandler;

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage>
    with SingleTickerProviderStateMixin {
  final _phoneController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _loading = false;
  bool _obscurePassword = true;
  late AnimationController _animController;
  late Animation<double> _fadeAnim;

  @override
  void initState() {
    super.initState();
    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    );
    _fadeAnim = CurvedAnimation(parent: _animController, curve: Curves.easeOut);
    _animController.forward();
  }

  @override
  void dispose() {
    _phoneController.dispose();
    _passwordController.dispose();
    _animController.dispose();
    super.dispose();
  }

  String? _normalizePhone(String raw) {
    final digits = raw.replaceAll(RegExp(r'\D'), '');
    if (digits.length == 10) return digits;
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

  Future<void> _handleLogin() async {
    if (_loading) return;

    final rawPhone = _phoneController.text.trim();
    final password = _passwordController.text;

    if (rawPhone.isEmpty || password.isEmpty) {
      _showSnack('Please enter your mobile number and password', isError: true);
      return;
    }

    final phone = _normalizePhone(rawPhone);
    if (phone == null || !RegExp(r'^[6-9]\d{9}$').hasMatch(phone)) {
      _showSnack(
        'Please enter a valid 10-digit Indian mobile number',
        isError: true,
      );
      return;
    }

    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _loading = true);

    try {
      // Clear previous active-module selection BEFORE signInWithPassword so
      // AppSessionGate's onAuthStateChange listener routes freshly without stale state.
      if (LoginPage.testClearActiveModuleHandler != null) {
        await LoginPage.testClearActiveModuleHandler!();
      } else {
        await app_session.Session.instance.clearActiveModule();
      }
      if (!mounted) return;

      final client = Supabase.instance.client;
      final canonicalEmail = '$phone@accounts.ramapuram-mahall.local';
      final legacyStaffEmail = '$phone@staff.ramapuram-mahall.local';

      Future<bool> signInEmail(String email) async {
        if (LoginPage.testSignInWithPasswordHandler != null) {
          return await LoginPage.testSignInWithPasswordHandler!(email, password);
        }
        final authRes = await client.auth.signInWithPassword(
          email: email,
          password: password,
        );
        return authRes.session != null;
      }

      var hasSession = false;
      try {
        // Attempt login with canonical account alias
        hasSession = await signInEmail(canonicalEmail);
      } on AuthException catch (e) {
        // Fallback for unmigrated staff accounts
        if (e.message.toLowerCase().contains('invalid login credentials')) {
          try {
            hasSession = await signInEmail(legacyStaffEmail);
          } catch (_) {
            rethrow; // Throw original invalid credentials error
          }
        } else {
          rethrow;
        }
      }

      if (!mounted) return;

      if (!hasSession) {
        _showSnack(
          'Invalid mobile number or password. Please try again.',
          isError: true,
        );
        return;
      }

      TextInput.finishAutofillContext();
      if (!AppSessionGate.isActive) {
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const AppSessionGate()),
          (_) => false,
        );
      }
    } on AuthException catch (e) {
      debugPrint('Auth error: ${e.message}');
      if (!mounted) return;
      _showSnack(
        e.message.toLowerCase().contains('invalid')
            ? 'Incorrect mobile number or password.'
            : e.message,
        isError: true,
      );
    } catch (e) {
      debugPrint('Login error: $e');
      if (!mounted) return;
      _showSnack('Connection error. Please try again.', isError: true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _showSnack(String message, {bool isError = false}) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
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
    final size = MediaQuery.of(context).size;
    final isWide = size.width > 700;
    const green = Color(0xFF2E7D32);
    const darkGreen = Color(0xFF1B5E20);

    return Scaffold(
      backgroundColor: const Color(0xFFF9FAFB),
      body: Stack(
        children: [
          // ── Gradient header background ──
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: size.height * 0.40,
            child: Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  colors: [darkGreen, green, Color(0xFF388E3C)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.only(
                  bottomLeft: Radius.circular(40),
                  bottomRight: Radius.circular(40),
                ),
              ),
            ),
          ),

          // ── Main content ──
          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: EdgeInsets.symmetric(
                  horizontal: isWide ? 0 : 20,
                  vertical: 24,
                ),
                child: FadeTransition(
                  opacity: _fadeAnim,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const SizedBox(height: 12),

                          // ── Logo / Icon ──
                          Container(
                            width: 78,
                            height: 78,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(24),
                              color: Colors.white,
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.14),
                                  blurRadius: 20,
                                  offset: const Offset(0, 8),
                                ),
                              ],
                            ),
                            child: const Icon(
                              Icons.mosque_rounded,
                              size: 40,
                              color: green,
                            ),
                          ),

                          const SizedBox(height: 16),

                          // ── Title ──
                          const Text(
                            'Ramapuram Mahall',
                            style: TextStyle(
                              fontSize: 24,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                              letterSpacing: 0.3,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              'Household & Staff Portal',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: Colors.white.withValues(alpha: 0.95),
                              ),
                            ),
                          ),

                          const SizedBox(height: 26),

                          // ── Login Card ──
                          Container(
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(24),
                              border: Border.all(
                                color: const Color(0xFFE5E7EB),
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.08),
                                  blurRadius: 24,
                                  offset: const Offset(0, 10),
                                ),
                              ],
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 26,
                                vertical: 30,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  const Text(
                                    'Sign In',
                                    style: TextStyle(
                                      fontSize: 21,
                                      fontWeight: FontWeight.w800,
                                      color: Color(0xFF111827),
                                    ),
                                    textAlign: TextAlign.center,
                                  ),
                                  const SizedBox(height: 24),

                                  AutofillGroup(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        // Mobile label + input
                                        const Padding(
                                          padding: EdgeInsets.only(bottom: 6),
                                          child: Text(
                                            'Mobile Number',
                                            style: TextStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.w600,
                                              color: Color(0xFF374151),
                                            ),
                                          ),
                                        ),
                                        TextFormField(
                                          controller: _phoneController,
                                          keyboardType: TextInputType.phone,
                                          textInputAction: TextInputAction.next,
                                          autofillHints: const [
                                            AutofillHints.username,
                                            AutofillHints.telephoneNumber,
                                          ],
                                          style: const TextStyle(
                                            fontSize: 14,
                                            color: Color(0xFF111827),
                                          ),
                                          decoration: InputDecoration(
                                            hintText: '10-digit mobile number',
                                            hintStyle: const TextStyle(
                                              color: Color(0xFFBBBBBB),
                                              fontSize: 13,
                                            ),
                                            prefixIcon: const Icon(
                                              Icons.phone_rounded,
                                              color: green,
                                              size: 19,
                                            ),
                                            filled: true,
                                            fillColor: const Color(0xFFF9FAFB),
                                            contentPadding:
                                                const EdgeInsets.symmetric(
                                              horizontal: 16,
                                              vertical: 16,
                                            ),
                                            border: OutlineInputBorder(
                                              borderRadius:
                                                  BorderRadius.circular(14),
                                              borderSide: const BorderSide(
                                                color: Color(0xFFE5E7EB),
                                              ),
                                            ),
                                            enabledBorder: OutlineInputBorder(
                                              borderRadius:
                                                  BorderRadius.circular(14),
                                              borderSide: const BorderSide(
                                                color: Color(0xFFE5E7EB),
                                              ),
                                            ),
                                            focusedBorder: OutlineInputBorder(
                                              borderRadius:
                                                  BorderRadius.circular(14),
                                              borderSide: const BorderSide(
                                                color: green,
                                                width: 1.8,
                                              ),
                                            ),
                                          ),
                                        ),

                                        const SizedBox(height: 18),

                                        // Password label + input
                                        const Padding(
                                          padding: EdgeInsets.only(bottom: 6),
                                          child: Text(
                                            'Password',
                                            style: TextStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.w600,
                                              color: Color(0xFF374151),
                                            ),
                                          ),
                                        ),
                                        TextFormField(
                                          controller: _passwordController,
                                          obscureText: _obscurePassword,
                                          textInputAction: TextInputAction.done,
                                          autofillHints: const [
                                            AutofillHints.password,
                                          ],
                                          style: const TextStyle(
                                            fontSize: 14,
                                            color: Color(0xFF111827),
                                          ),
                                          decoration: InputDecoration(
                                            hintText: 'Enter your password',
                                            hintStyle: const TextStyle(
                                              color: Color(0xFFBBBBBB),
                                              fontSize: 13,
                                            ),
                                            prefixIcon: const Icon(
                                              Icons.lock_rounded,
                                              color: green,
                                              size: 19,
                                            ),
                                            suffixIcon: IconButton(
                                              icon: Icon(
                                                _obscurePassword
                                                    ? Icons.visibility_off_rounded
                                                    : Icons.visibility_rounded,
                                                color: const Color(0xFF9CA3AF),
                                                size: 20,
                                              ),
                                              onPressed: () {
                                                setState(() {
                                                  _obscurePassword =
                                                      !_obscurePassword;
                                                });
                                              },
                                            ),
                                            filled: true,
                                            fillColor: const Color(0xFFF9FAFB),
                                            contentPadding:
                                                const EdgeInsets.symmetric(
                                              horizontal: 16,
                                              vertical: 16,
                                            ),
                                            border: OutlineInputBorder(
                                              borderRadius:
                                                  BorderRadius.circular(14),
                                              borderSide: const BorderSide(
                                                color: Color(0xFFE5E7EB),
                                              ),
                                            ),
                                            enabledBorder: OutlineInputBorder(
                                              borderRadius:
                                                  BorderRadius.circular(14),
                                              borderSide: const BorderSide(
                                                color: Color(0xFFE5E7EB),
                                              ),
                                            ),
                                            focusedBorder: OutlineInputBorder(
                                              borderRadius:
                                                  BorderRadius.circular(14),
                                              borderSide: const BorderSide(
                                                color: green,
                                                width: 1.8,
                                              ),
                                            ),
                                          ),
                                          onFieldSubmitted: (_) {
                                            if (!_loading) _handleLogin();
                                          },
                                        ),
                                      ],
                                    ),
                                  ),

                                  Align(
                                    alignment: Alignment.centerRight,
                                    child: TextButton(
                                      key: const ValueKey(
                                        'resident_forgot_password_button',
                                      ),
                                      onPressed: _loading
                                          ? null
                                          : () {
                                              Navigator.of(context).push(
                                                MaterialPageRoute(
                                                  builder: (_) =>
                                                      ForgotPasswordPage(
                                                        initialPhone:
                                                            _phoneController
                                                                .text
                                                                .trim(),
                                                      ),
                                                ),
                                              );
                                            },
                                      style: TextButton.styleFrom(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 4,
                                          vertical: 6,
                                        ),
                                        foregroundColor: green,
                                      ),
                                      child: const Text(
                                        'Forgot Password?',
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ),

                                  const SizedBox(height: 16),

                                  // Submit button
                                  SizedBox(
                                    height: 52,
                                    child: ElevatedButton(
                                      onPressed: _loading ? null : _handleLogin,
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: green,
                                        foregroundColor: Colors.white,
                                        shape: RoundedRectangleBorder(
                                          borderRadius:
                                              BorderRadius.circular(30),
                                        ),
                                        elevation: 0,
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
                                              'Sign In',
                                              style: TextStyle(
                                                fontSize: 15,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),

                          const SizedBox(height: 22),

                          // ── Register Household Link ──
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(30),
                              border: Border.all(
                                color: const Color(0xFFE5E7EB),
                              ),
                            ),
                            child: Wrap(
                              alignment: WrapAlignment.center,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  "New household resident? ",
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    color: Colors.grey.shade700,
                                  ),
                                ),
                                TextButton(
                                  style: TextButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 4,
                                    ),
                                    minimumSize: Size.zero,
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  onPressed: () {
                                    Navigator.of(context).push(
                                      MaterialPageRoute(
                                        builder: (_) => const RegisterPage(),
                                      ),
                                    );
                                  },
                                  child: const Text(
                                    'Register Household',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                      color: green,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
