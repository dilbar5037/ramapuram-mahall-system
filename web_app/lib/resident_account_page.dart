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

  bool? _hasSecurityQuestions;
  bool _isStaffAccount = false;
  String? _staffRole;

  @override
  void initState() {
    super.initState();
    _fetchRecoveryStatus();
  }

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

  Future<void> _fetchRecoveryStatus() async {
    try {
      final res = await _invokeRecoveryApi('get_recovery_status', const {});
      if (!mounted) return;
      final isStaff = res['is_staff_account'] == true;
      final rawRole = res['staff_role']?.toString().trim().toLowerCase();
      setState(() {
        _isStaffAccount = isStaff;
        _staffRole = (rawRole == 'committee' || rawRole == 'admin')
            ? rawRole
            : null;
        if (res['has_security_questions'] is bool) {
          _hasSecurityQuestions = res['has_security_questions'] as bool;
        }
      });
    } catch (_) {
      // Fail silently on transient/offline errors so recovery checks never block Account.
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

  Future<void> _showSecurityQuestionsDialog() async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _AccountSecurityQuestionsDialog(
        hasExistingQuestions: _hasSecurityQuestions == true,
        onSave: (answer1, answer2) => _invokeRecoveryApi(
          'save_security_questions',
          {'answer_1': answer1, 'answer_2': answer2},
        ),
      ),
    );

    if (saved == true && mounted) {
      setState(() => _hasSecurityQuestions = true);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Password recovery questions saved.'),
          backgroundColor: _green,
          behavior: SnackBarBehavior.floating,
        ),
      );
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
    final hasQuestions = _hasSecurityQuestions;
    final badgeLabel = hasQuestions == null
        ? null
        : (hasQuestions ? 'Active' : 'Not Set');
    final badgeBg = hasQuestions == true
        ? const Color(0xFFE8F5E9)
        : const Color(0xFFFFFBEB);
    final badgeFg = hasQuestions == true ? _darkGreen : const Color(0xFF92400E);
    final sqSubtitle = hasQuestions == true
        ? 'Update your 2 security answers for instant password resets'
        : 'Set 2 security answers so you can reset your password anytime';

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
                        if (_staffRole != 'admin') ...[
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
                                        final openCommitteeView =
                                            _staffRole == 'committee' ||
                                            (_isStaffAccount &&
                                                _staffRole == null);
                                        Navigator.of(context).push(
                                          MaterialPageRoute(
                                            builder: (_) => ForgotPasswordPage(
                                              initialPhone: widget.initialPhone,
                                              initialHouseNumber:
                                                  widget.initialHouseNumber,
                                              openedFromSignedInAccount: true,
                                              startOnCommitteeTab:
                                                  openCommitteeView,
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
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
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
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 14),

                // 2. Password Recovery Questions Card (or Staff Recovery Notice for dual-role staff)
                if (_isStaffAccount)
                  Card(
                    key: const ValueKey('account_staff_recovery_notice'),
                    elevation: 0,
                    color: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                      side: const BorderSide(color: Color(0xFFE5E7EB)),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: const Color(0xFFF3F4F6),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(
                              Icons.admin_panel_settings_outlined,
                              color: Color(0xFF4B5563),
                              size: 20,
                            ),
                          ),
                          const SizedBox(width: 12),
                          const Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Staff Account Password Recovery',
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                    color: Color(0xFF111827),
                                  ),
                                ),
                                SizedBox(height: 3),
                                Text(
                                  'Security questions are disabled for Committee and Admin accounts. Active Committee Members can recover a forgotten password using a 6-digit Admin reset code.',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Color(0xFF6B7280),
                                    height: 1.35,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  Card(
                    key: const ValueKey('account_password_recovery_card'),
                  elevation: 0,
                  color: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                    side: const BorderSide(color: Color(0xFFE5E7EB)),
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: _showSecurityQuestionsDialog,
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Row(
                        children: [
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: const Color(0xFFE8F5E9),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(
                              Icons.security_rounded,
                              color: _green,
                              size: 20,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    const Flexible(
                                      child: Text(
                                        'Password Recovery Questions',
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w700,
                                          color: Color(0xFF111827),
                                        ),
                                      ),
                                    ),
                                    if (badgeLabel != null) ...[
                                      const SizedBox(width: 8),
                                      Container(
                                        key: const ValueKey(
                                          'account_recovery_status_badge',
                                        ),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: badgeBg,
                                          borderRadius: BorderRadius.circular(
                                            12,
                                          ),
                                        ),
                                        child: Text(
                                          badgeLabel,
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w700,
                                            color: badgeFg,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  sqSubtitle,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: Color(0xFF6B7280),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const Icon(
                            Icons.chevron_right_rounded,
                            color: Color(0xFF9CA3AF),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

                const SizedBox(height: 20),

                // 3. Log Out Button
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

class _AccountSecurityQuestionsDialog extends StatefulWidget {
  final bool hasExistingQuestions;
  final Future<void> Function(String answer1, String answer2) onSave;

  const _AccountSecurityQuestionsDialog({
    required this.hasExistingQuestions,
    required this.onSave,
  });

  @override
  State<_AccountSecurityQuestionsDialog> createState() =>
      _AccountSecurityQuestionsDialogState();
}

class _AccountSecurityQuestionsDialogState
    extends State<_AccountSecurityQuestionsDialog> {
  final _ans1Controller = TextEditingController();
  final _ans2Controller = TextEditingController();
  String? _inlineError;
  bool _saving = false;

  @override
  void dispose() {
    _ans1Controller.dispose();
    _ans2Controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final a1 = _ans1Controller.text.trim();
    final a2 = _ans2Controller.text.trim();
    if (a1.length < 2 || a1.length > 100 || a2.length < 2 || a2.length > 100) {
      setState(() {
        _inlineError =
            'Please answer both questions (2 to 100 characters each).';
      });
      return;
    }
    setState(() {
      _saving = true;
      _inlineError = null;
    });
    try {
      await widget.onSave(a1, a2);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _inlineError = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const ValueKey('account_security_questions_dialog'),
      title: const Text('Password Recovery Questions'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.hasExistingQuestions
                  ? 'Enter new answers for both questions to update your recovery settings. Existing answers are never displayed.'
                  : 'Set answers to both questions so you can reset your password anytime without waiting for committee approval.',
              style: const TextStyle(fontSize: 13, color: Color(0xFF4B5563)),
            ),
            const SizedBox(height: 14),
            TextField(
              key: const ValueKey('account_sq_answer_1_field'),
              controller: _ans1Controller,
              enabled: !_saving,
              maxLength: 100,
              decoration: const InputDecoration(
                labelText: 'What is your favourite car?',
                counterText: '',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('account_sq_answer_2_field'),
              controller: _ans2Controller,
              enabled: !_saving,
              maxLength: 100,
              decoration: const InputDecoration(
                labelText: 'What is your favourite food?',
                counterText: '',
                border: OutlineInputBorder(),
              ),
            ),
            if (_inlineError != null) ...[
              const SizedBox(height: 10),
              Text(
                _inlineError!,
                style: const TextStyle(
                  fontSize: 12.5,
                  color: Color(0xFFC62828),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          key: const ValueKey('account_sq_save_button'),
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF2E7D32),
            foregroundColor: Colors.white,
          ),
          onPressed: _saving ? null : _submit,
          child: _saving
              ? const SizedBox(
                  height: 16,
                  width: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Text('Save Answers'),
        ),
      ],
    );
  }
}
