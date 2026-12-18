import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'forgot_password_page.dart';
import 'login_page.dart';
import 'main.dart';
import 'session.dart' as app_session;

class ResidentAccountPage extends StatefulWidget {
  final String? initialPhone;
  final String? initialHouseNumber;

  /// Visible for testing: mock handler for `password-recovery` Edge Function actions.
  @visibleForTesting
  static Future<Map<String, dynamic>> Function(
    String action,
    Map<String, dynamic> body,
  )? testApiHandler;

  /// Visible for testing: mock handler for sign-out cleanup on Log Out.
  @visibleForTesting
  static Future<void> Function()? testLogoutHandler;

  const ResidentAccountPage({
    super.key,
    this.initialPhone,
    this.initialHouseNumber,
  });

  @override
  State<ResidentAccountPage> createState() => _ResidentAccountPageState();
}

class _ResidentAccountPageState extends State<ResidentAccountPage> {
  static const _green = Color(0xFF2E7D32);
  static const _darkGreen = Color(0xFF1B5E20);

  final _currentPasswordController = TextEditingController();
  final _newPasswordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  bool _obscureCurrent = true;
  bool _obscureNew = true;
  bool _obscureConfirm = true;
  bool _changingPassword = false;
  String? _changePasswordError;

  @override
  void dispose() {
    _currentPasswordController.dispose();
    _newPasswordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  Future<Map<String, dynamic>> _invokeRecoveryApi(
    String action,
    Map<String, dynamic> payload,
  ) async {
    final body = <String, dynamic>{'action': action, ...payload};
    if (ResidentAccountPage.testApiHandler != null) {
      return await ResidentAccountPage.testApiHandler!(action, body);
    }
    try {
      final response = await Supabase.instance.client.functions.invoke(
        'password-recovery',
        body: body,
      );
      final data = response.data;
      if (response.status < 200 || response.status >= 300) {
        final msg = data is Map && data['error'] is String
            ? data['error'] as String
            : 'Request could not be completed. Please try again.';
        throw Exception(msg);
      }
      return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
    } on FunctionException catch (e) {
      final details = e.details;
      if (details is Map && details['error'] is String) {
        throw Exception(details['error'] as String);
      }
      throw Exception('Request failed. Please check your details and try again.');
    }
  }

  Future<void> _handleChangePassword() async {
    final current = _currentPasswordController.text;
    final newPw = _newPasswordController.text;
    final confirmPw = _confirmPasswordController.text;

    if (current.isEmpty) {
      setState(() => _changePasswordError = 'Please enter your current password.');
      return;
    }
    if (newPw.length < 6 || newPw.length > 72) {
      setState(
        () => _changePasswordError =
            'New password must be between 6 and 72 characters long.',
      );
      return;
    }
    if (newPw == current) {
      setState(
        () => _changePasswordError =
            'New password must be different from your current password.',
      );
      return;
    }
    if (newPw != confirmPw) {
      setState(() => _changePasswordError = 'Passwords do not match.');
      return;
    }

    setState(() {
      _changingPassword = true;
      _changePasswordError = null;
    });

    try {
      await _invokeRecoveryApi('change_password', {
        'current_password': current,
        'new_password': newPw,
      });

      // Refresh active session seamlessly with the new password when running against Supabase.
      if (ResidentAccountPage.testApiHandler == null) {
        try {
          final client = Supabase.instance.client;
          final email = client.auth.currentUser?.email;
          if (email != null && email.trim().isNotEmpty) {
            await client.auth.signInWithPassword(
              email: email.trim(),
              password: newPw,
            );
          }
        } catch (_) {
          // Ignore transient refresh errors gracefully; password has already been updated.
        }
      }

      if (!mounted) return;
      _currentPasswordController.clear();
      _newPasswordController.clear();
      _confirmPasswordController.clear();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Password updated successfully.'),
          backgroundColor: _green,
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _changePasswordError = e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) setState(() => _changingPassword = false);
    }
  }

  Future<void> _handleLogout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Log Out?'),
        content: const Text(
          'Are you sure you want to log out of your household account?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            key: const ValueKey('confirm_account_logout_button'),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFDC2626),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Log Out'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    if (ResidentAccountPage.testLogoutHandler != null) {
      await ResidentAccountPage.testLogoutHandler!();
    } else {
      await app_session.Session.instance.clearSession();
    }
    if (!mounted) return;
    if (AppSessionGate.isActive) {
      Navigator.of(context).popUntil((route) => route.isFirst);
    } else {
      Navigator.of(context).pushAndRemoveUntil(
        PageRouteBuilder(
          pageBuilder: (_, __, ___) => const LoginPage(),
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
        ),
        (route) => false,
      );
    }
  }

  InputDecoration _passwordDecoration({
    required String label,
    required bool obscure,
    required VoidCallback onToggleObscure,
    String? hint,
  }) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      prefixIcon: const Icon(Icons.lock_outline_rounded, color: _green, size: 20),
      suffixIcon: IconButton(
        icon: Icon(
          obscure ? Icons.visibility_off_rounded : Icons.visibility_rounded,
          color: const Color(0xFF9CA3AF),
          size: 20,
        ),
        onPressed: onToggleObscure,
      ),
      filled: true,
      fillColor: const Color(0xFFF9FAFB),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: _green, width: 1.8),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF9FAFB),
      appBar: AppBar(
        toolbarHeight: 68,
        backgroundColor: _green,
        foregroundColor: Colors.white,
        elevation: 0,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.only(
            bottomLeft: Radius.circular(18),
            bottomRight: Radius.circular(18),
          ),
        ),
        title: const Text(
          'Account',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 32),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 1. Change Password Card
                Card(
                  elevation: 0,
                  color: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                    side: const BorderSide(color: Color(0xFFE5E7EB)),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          'Change Password',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: _darkGreen,
                          ),
                        ),
                        const SizedBox(height: 14),
                        if (_changePasswordError != null)
                          Container(
                            key: const ValueKey(
                              'account_change_password_error_banner',
                            ),
                            margin: const EdgeInsets.only(bottom: 14),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFFEBEE),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: const Color(
                                  0xFFE53935,
                                ).withValues(alpha: 0.4),
                              ),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Icon(
                                  Icons.error_outline_rounded,
                                  color: Color(0xFFC62828),
                                  size: 18,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    _changePasswordError!,
                                    style: const TextStyle(
                                      fontSize: 12.5,
                                      color: Color(0xFFC62828),
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        TextFormField(
                          key: const ValueKey('account_current_password_field'),
                          controller: _currentPasswordController,
                          obscureText: _obscureCurrent,
                          enabled: !_changingPassword,
                          decoration: _passwordDecoration(
                            label: 'Current Password',
                            obscure: _obscureCurrent,
                            onToggleObscure: () => setState(
                              () => _obscureCurrent = !_obscureCurrent,
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          key: const ValueKey('account_new_password_field'),
                          controller: _newPasswordController,
                          obscureText: _obscureNew,
                          enabled: !_changingPassword,
                          decoration: _passwordDecoration(
                            label: 'New Password',
                            hint: '6 to 72 characters',
                            obscure: _obscureNew,
                            onToggleObscure: () =>
                                setState(() => _obscureNew = !_obscureNew),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          key: const ValueKey('account_confirm_password_field'),
                          controller: _confirmPasswordController,
                          obscureText: _obscureConfirm,
                          enabled: !_changingPassword,
                          decoration: _passwordDecoration(
                            label: 'Re-enter New Password',
                            obscure: _obscureConfirm,
                            onToggleObscure: () => setState(
                              () => _obscureConfirm = !_obscureConfirm,
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        SizedBox(
                          height: 48,
                          child: ElevatedButton(
                            key: const ValueKey('account_change_password_button'),
                            onPressed: _changingPassword
                                ? null
                                : _handleChangePassword,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: _green,
                              foregroundColor: Colors.white,
                              elevation: 0,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            child: _changingPassword
                                ? const SizedBox(
                                    height: 20,
                                    width: 20,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Text(
                                    'Update Password',
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          alignment: WrapAlignment.center,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 4,
                          children: [
                            const Text(
                              "Don't remember your current password?",
                              style: TextStyle(
                                fontSize: 12.5,
                                color: Color(0xFF6B7280),
                              ),
                            ),
                            TextButton(
                              key: const ValueKey(
                                'account_forgot_password_button',
                              ),
                              onPressed: _changingPassword
                                  ? null
                                  : () {
                                      Navigator.of(context).push(
                                        MaterialPageRoute(
                                          builder: (_) => ForgotPasswordPage(
                                            initialPhone: widget.initialPhone,
                                            initialHouseNumber:
                                                widget.initialHouseNumber,
                                            openedFromSignedInAccount: true,
                                          ),
                                        ),
                                      );
                                    },
                              style: TextButton.styleFrom(
                                foregroundColor: _green,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              child: const Text(
                                'Forgot Password?',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 20),

                // 2. Log Out Button
                SizedBox(
                  height: 50,
                  child: OutlinedButton.icon(
                    key: const ValueKey('account_logout_button'),
                    onPressed: _changingPassword ? null : _handleLogout,
                    icon: const Icon(Icons.logout_rounded, size: 18),
                    label: const Text(
                      'Log Out',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFFDC2626),
                      backgroundColor: Colors.white,
                      side: const BorderSide(
                        color: Color(0xFFFCA5A5),
                        width: 1.5,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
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
