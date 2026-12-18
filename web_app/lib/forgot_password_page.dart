import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'login_page.dart';
import 'main.dart';
import 'session.dart' as app_session;

class ForgotPasswordPage extends StatefulWidget {
  final String? initialPhone;
  final String? initialHouseNumber;
  final bool openedFromSignedInAccount;
  final bool startOnCommitteeTab;

  /// Visible for testing: mock handler for `password-recovery` Edge Function actions.
  @visibleForTesting
  static Future<Map<String, dynamic>> Function(
    String action,
    Map<String, dynamic> body,
  )? testApiHandler;

  /// Visible for testing: overrides local sign-out when `openedFromSignedInAccount == true`.
  @visibleForTesting
  static Future<void> Function()? testSignedInSignOutHandler;

  const ForgotPasswordPage({
    super.key,
    this.initialPhone,
    this.initialHouseNumber,
    this.openedFromSignedInAccount = false,
    this.startOnCommitteeTab = false,
  });

  @override
  State<ForgotPasswordPage> createState() => _ForgotPasswordPageState();
}

enum _RecoveryStage {
  phoneLookup,
  residentHouse,
  residentOptions,
  committeeReset,
}

class _ForgotPasswordPageState extends State<ForgotPasswordPage> {
  static const _green = Color(0xFF2E7D32);
  static const _darkGreen = Color(0xFF1B5E20);

  // Step 1 / Step 2 lookup controllers
  late final TextEditingController _phoneController;
  late final TextEditingController _houseNumberController;

  // Resident recovery - Option 1 (Security Questions)
  final _answer1Controller = TextEditingController();
  final _answer2Controller = TextEditingController();
  final _sqNewPasswordController = TextEditingController();
  final _sqConfirmPasswordController = TextEditingController();
  bool _obscureSqPassword = true;
  bool _obscureSqConfirmPassword = true;

  // Resident recovery - Option 2 (Committee Reset Code)
  final _codeController = TextEditingController();
  final _codeNewPasswordController = TextEditingController();
  final _codeConfirmPasswordController = TextEditingController();
  bool _obscureCodePassword = true;
  bool _obscureCodeConfirmPassword = true;

  // Committee Member recovery controllers & state
  late final TextEditingController _staffPhoneController;
  final _staffCodeController = TextEditingController();
  final _staffNewPasswordController = TextEditingController();
  final _staffConfirmPasswordController = TextEditingController();
  bool _obscureStaffPassword = true;
  bool _obscureStaffConfirmPassword = true;
  bool _submittingStaffRequest = false;
  bool _submittingStaffReset = false;
  bool _staffRequestSubmitted = false;
  bool _showStaffCodeEntry = false;
  String? _staffConfirmationMessage;

  late _RecoveryStage _stage;
  bool _loading = false;
  bool _submittingSecurityReset = false;
  bool _submittingCommitteeAction = false;
  String? _inlineError;

  String _resolvedRoutePhone = '';
  String _verifiedPhone = '';
  String _verifiedHouseNumber = '';
  bool _canUseSecurityQuestions = false;
  bool _hasActiveRequest = false;
  String? _activeRequestStatus;
  String? _codeExpiresAt;
  bool _showManualCodeEntry = false;

  @override
  void initState() {
    super.initState();
    final rawPhone = widget.initialPhone?.trim() ?? '';
    _phoneController = TextEditingController(text: rawPhone);
    final normalizedInitial = _normalizePhone(rawPhone);
    final validInitial =
        normalizedInitial != null &&
            RegExp(r'^[6-9]\d{9}$').hasMatch(normalizedInitial)
        ? normalizedInitial
        : '';
    _resolvedRoutePhone = validInitial;
    _staffPhoneController = TextEditingController(text: validInitial);
    _houseNumberController = TextEditingController(
      text: widget.initialHouseNumber?.trim().toUpperCase() ?? '',
    );
    _stage = widget.startOnCommitteeTab
        ? _RecoveryStage.committeeReset
        : _RecoveryStage.phoneLookup;
  }

  @override
  void dispose() {
    _phoneController.dispose();
    _houseNumberController.dispose();
    _answer1Controller.dispose();
    _answer2Controller.dispose();
    _sqNewPasswordController.dispose();
    _sqConfirmPasswordController.dispose();
    _codeController.dispose();
    _codeNewPasswordController.dispose();
    _codeConfirmPasswordController.dispose();
    _staffPhoneController.dispose();
    _staffCodeController.dispose();
    _staffNewPasswordController.dispose();
    _staffConfirmPasswordController.dispose();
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

  Future<Map<String, dynamic>> _invokeRecoveryApi(
    String action,
    Map<String, dynamic> payload,
  ) async {
    final body = <String, dynamic>{'action': action, ...payload};
    if (ForgotPasswordPage.testApiHandler != null) {
      return await ForgotPasswordPage.testApiHandler!(action, body);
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
      if (data is Map) {
        return Map<String, dynamic>.from(data);
      }
      return <String, dynamic>{};
    } on FunctionException catch (e) {
      final details = e.details;
      if (details is Map && details['error'] is String) {
        throw Exception(details['error'] as String);
      }
      throw Exception(
        'Request failed. Please check your details and try again.',
      );
    }
  }

  String _formatExpiry(String? rawIso) {
    if (rawIso == null || rawIso.trim().isEmpty) return '';
    final parsed = DateTime.tryParse(rawIso.trim());
    if (parsed == null) return rawIso.trim();
    final local = parsed.toLocal();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  void _showSnack(String message, {bool isError = false}) {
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
        backgroundColor: isError ? const Color(0xFFE53935) : _green,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        margin: const EdgeInsets.all(16),
      ),
    );
  }

  Future<void> _handleResolveRecoveryRoute() async {
    final normalizedPhone = _normalizePhone(_phoneController.text.trim());
    if (normalizedPhone == null ||
        !RegExp(r'^[6-9]\d{9}$').hasMatch(normalizedPhone)) {
      setState(() {
        _inlineError = 'Please enter a valid 10-digit Indian mobile number.';
      });
      return;
    }

    setState(() {
      _loading = true;
      _inlineError = null;
    });

    try {
      final result = await _invokeRecoveryApi('resolve_recovery_route', {
        'phone_number': normalizedPhone,
      });
      if (!mounted) return;
      final route = result['route']?.toString().trim().toLowerCase();
      setState(() {
        _resolvedRoutePhone = normalizedPhone;
        _phoneController.text = normalizedPhone;
        if (route == 'committee') {
          _staffPhoneController.text = normalizedPhone;
          _staffRequestSubmitted = false;
          _showStaffCodeEntry = false;
          _staffConfirmationMessage = null;
          _stage = _RecoveryStage.committeeReset;
        } else {
          _stage = _RecoveryStage.residentHouse;
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _inlineError = e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _handleCheckAccount({bool isRefresh = false}) async {
    final phoneInput = isRefresh
        ? _verifiedPhone
        : (_resolvedRoutePhone.isNotEmpty
              ? _resolvedRoutePhone
              : _phoneController.text.trim());
    final houseInput = isRefresh
        ? _verifiedHouseNumber
        : _houseNumberController.text.trim().toUpperCase();

    final normalizedPhone = _normalizePhone(phoneInput);
    if (normalizedPhone == null || !RegExp(r'^[6-9]\d{9}$').hasMatch(normalizedPhone)) {
      setState(() {
        _inlineError = 'Please enter a valid 10-digit Indian mobile number.';
      });
      return;
    }

    if (houseInput.isEmpty || houseInput.length > 20) {
      setState(() {
        _inlineError = 'Please enter a valid official Mahall House Number.';
      });
      return;
    }

    setState(() {
      _loading = true;
      _inlineError = null;
    });

    try {
      final result = await _invokeRecoveryApi('check_account_recovery', {
        'phone_number': normalizedPhone,
        'house_number': houseInput,
      });
      if (!mounted) return;
      final status = result['active_request_status'] as String?;
      setState(() {
        _verifiedPhone = normalizedPhone;
        _verifiedHouseNumber = houseInput;
        _canUseSecurityQuestions = result['can_use_security_questions'] == true;
        _hasActiveRequest = result['has_active_request'] == true;
        _activeRequestStatus = status;
        _codeExpiresAt = result['code_expires_at'] as String?;
        if (status == 'code_issued') {
          _showManualCodeEntry = true;
        } else if (isRefresh && !_hasActiveRequest) {
          _showManualCodeEntry = false;
        }
        _stage = _RecoveryStage.residentOptions;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _inlineError = e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _handleResetWithSecurityQuestions() async {
    final ans1 = _answer1Controller.text.trim();
    final ans2 = _answer2Controller.text.trim();
    final newPassword = _sqNewPasswordController.text;
    final confirmPassword = _sqConfirmPasswordController.text;

    if (ans1.length < 2 || ans1.length > 100 || ans2.length < 2 || ans2.length > 100) {
      setState(() {
        _inlineError =
            'Please answer both security questions (between 2 and 100 characters each).';
      });
      return;
    }
    if (newPassword.length < 6 || newPassword.length > 72) {
      setState(() {
        _inlineError = 'New password must be between 6 and 72 characters long.';
      });
      return;
    }
    if (newPassword != confirmPassword) {
      setState(() {
        _inlineError = 'Passwords do not match.';
      });
      return;
    }

    setState(() {
      _submittingSecurityReset = true;
      _inlineError = null;
    });

    try {
      await _invokeRecoveryApi('reset_with_security_questions', {
        'phone_number': _verifiedPhone,
        'house_number': _verifiedHouseNumber,
        'answer_1': ans1,
        'answer_2': ans2,
        'new_password': newPassword,
      });
      await _completePasswordResetNavigation();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _inlineError = e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) setState(() => _submittingSecurityReset = false);
    }
  }

  Future<void> _handleRequestCommitteeReset() async {
    setState(() {
      _submittingCommitteeAction = true;
      _inlineError = null;
    });

    try {
      final result = await _invokeRecoveryApi('request_committee_reset', {
        'phone_number': _verifiedPhone,
        'house_number': _verifiedHouseNumber,
      });
      if (!mounted) return;
      final status = result['status'] as String? ?? 'pending';
      setState(() {
        _hasActiveRequest = true;
        _activeRequestStatus = status;
        _codeExpiresAt = result['code_expires_at'] as String?;
        if (status == 'code_issued') {
          _showManualCodeEntry = true;
        }
      });
      _showSnack('Password reset request sent to the Mahall Committee.');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _inlineError = e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) setState(() => _submittingCommitteeAction = false);
    }
  }

  Future<void> _handleResetWithCommitteeCode() async {
    final code = _codeController.text.trim();
    final newPassword = _codeNewPasswordController.text;
    final confirmPassword = _codeConfirmPasswordController.text;

    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      setState(() {
        _inlineError = 'Please enter the exact 6-digit reset code from the committee.';
      });
      return;
    }
    if (newPassword.length < 6 || newPassword.length > 72) {
      setState(() {
        _inlineError = 'New password must be between 6 and 72 characters long.';
      });
      return;
    }
    if (newPassword != confirmPassword) {
      setState(() {
        _inlineError = 'Passwords do not match.';
      });
      return;
    }

    setState(() {
      _submittingCommitteeAction = true;
      _inlineError = null;
    });

    try {
      await _invokeRecoveryApi('reset_with_committee_code', {
        'phone_number': _verifiedPhone,
        'house_number': _verifiedHouseNumber,
        'code': code,
        'new_password': newPassword,
      });
      await _completePasswordResetNavigation();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _inlineError = e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) setState(() => _submittingCommitteeAction = false);
    }
  }

  Future<void> _handleRequestStaffReset() async {
    final rawPhone = _staffPhoneController.text.trim().isNotEmpty
        ? _staffPhoneController.text.trim()
        : _resolvedRoutePhone;
    final normalizedPhone = _normalizePhone(rawPhone);
    if (normalizedPhone == null ||
        !RegExp(r'^[6-9]\d{9}$').hasMatch(normalizedPhone)) {
      setState(() {
        _inlineError = 'Please enter a valid 10-digit Indian mobile number.';
      });
      return;
    }

    setState(() {
      _submittingStaffRequest = true;
      _inlineError = null;
    });

    try {
      final result = await _invokeRecoveryApi('request_staff_reset', {
        'phone_number': normalizedPhone,
      });
      if (!mounted) return;
      final msg =
          result['message'] as String? ??
          'If an active committee member account matches that mobile number, a reset request has been submitted for Admin approval.';
      setState(() {
        _staffRequestSubmitted = true;
        _showStaffCodeEntry = true;
        _staffConfirmationMessage = msg;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _inlineError = e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) setState(() => _submittingStaffRequest = false);
    }
  }

  Future<void> _handleSubmitStaffReset() async {
    final rawPhone = _staffPhoneController.text.trim().isNotEmpty
        ? _staffPhoneController.text.trim()
        : _resolvedRoutePhone;
    final normalizedPhone = _normalizePhone(rawPhone);
    final code = _staffCodeController.text.trim();
    final newPassword = _staffNewPasswordController.text;
    final confirmPassword = _staffConfirmPasswordController.text;

    if (normalizedPhone == null ||
        !RegExp(r'^[6-9]\d{9}$').hasMatch(normalizedPhone)) {
      setState(() {
        _inlineError = 'Please enter a valid 10-digit Indian mobile number.';
      });
      return;
    }
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      setState(() {
        _inlineError = 'Please enter the exact 6-digit reset code from an Admin.';
      });
      return;
    }
    if (newPassword.length < 6 || newPassword.length > 72) {
      setState(() {
        _inlineError = 'New password must be between 6 and 72 characters long.';
      });
      return;
    }
    if (newPassword != confirmPassword) {
      setState(() {
        _inlineError = 'Passwords do not match.';
      });
      return;
    }

    setState(() {
      _submittingStaffReset = true;
      _inlineError = null;
    });

    try {
      await _invokeRecoveryApi('reset_staff_with_admin_code', {
        'phone_number': normalizedPhone,
        'code': code,
        'new_password': newPassword,
      });
      await _completePasswordResetNavigation(
        popMessage: 'Password reset successful. Please sign in with your new password.',
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _inlineError = e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) setState(() => _submittingStaffReset = false);
    }
  }

  Future<void> _completePasswordResetNavigation({String? popMessage}) async {
    if (widget.openedFromSignedInAccount) {
      if (ForgotPasswordPage.testSignedInSignOutHandler != null) {
        await ForgotPasswordPage.testSignedInSignOutHandler!();
      } else {
        await app_session.Session.instance.clearSession();
      }
      if (!mounted) return;
      _showSnack('Password reset successful. Please sign in with your new password.');
      if (AppSessionGate.isActive) {
        Navigator.of(context).popUntil((route) => route.isFirst);
      } else {
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const LoginPage()),
          (_) => false,
        );
      }
      return;
    }

    if (!mounted) return;
    _showSnack(
      popMessage ??
          'Password reset successfully! Please sign in with your new password.',
    );
    Navigator.of(context).pop(true);
  }

  InputDecoration _inputDecoration({
    required String label,
    required IconData icon,
    String? hint,
    Widget? suffixIcon,
  }) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      prefixIcon: Icon(icon, color: _green, size: 20),
      suffixIcon: suffixIcon,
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
    final busy =
        _loading ||
        _submittingSecurityReset ||
        _submittingCommitteeAction ||
        _submittingStaffRequest ||
        _submittingStaffReset;
    final appBarTitle = switch (_stage) {
      _RecoveryStage.phoneLookup => 'Reset Password',
      _RecoveryStage.residentHouse ||
      _RecoveryStage.residentOptions => 'Reset Resident Password',
      _RecoveryStage.committeeReset => 'Committee Password Reset',
    };

    return Scaffold(
      backgroundColor: const Color(0xFFF9FAFB),
      appBar: AppBar(
        toolbarHeight: 64,
        backgroundColor: _green,
        foregroundColor: Colors.white,
        title: Text(appBarTitle),
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_inlineError != null)
                  Container(
                    key: const ValueKey('forgot_pw_error_banner'),
                    margin: const EdgeInsets.only(bottom: 16),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFEBEE),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: const Color(0xFFE53935).withValues(alpha: 0.4),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(
                          Icons.error_outline_rounded,
                          color: Color(0xFFC62828),
                          size: 20,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            _inlineError!,
                            style: const TextStyle(
                              fontSize: 13,
                              color: Color(0xFFC62828),
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                switch (_stage) {
                  _RecoveryStage.phoneLookup => _buildPhoneLookupCard(busy),
                  _RecoveryStage.residentHouse => _buildHouseNumberCard(busy),
                  _RecoveryStage.residentOptions => _buildStep2Section(busy),
                  _RecoveryStage.committeeReset => _buildCommitteeRecoveryCard(busy),
                },
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPhoneLookupCard(bool busy) {
    return Card(
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: Padding(
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Row(
              children: [
                CircleAvatar(
                  backgroundColor: Color(0xFFE8F5E9),
                  child: Icon(Icons.lock_reset_rounded, color: _green),
                ),
                SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Find Your Account',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: _darkGreen,
                        ),
                      ),
                      Text(
                        'Enter your registered 10-digit mobile number to continue.',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Color(0xFF6B7280),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            TextFormField(
              key: const ValueKey('forgot_pw_phone_field'),
              controller: _phoneController,
              keyboardType: TextInputType.phone,
              enabled: !busy,
              decoration: _inputDecoration(
                label: 'Registered Mobile Number',
                hint: '10-digit mobile number',
                icon: Icons.phone_rounded,
              ),
              onFieldSubmitted: (_) =>
                  busy ? null : _handleResolveRecoveryRoute(),
            ),
            const SizedBox(height: 20),
            SizedBox(
              height: 48,
              child: ElevatedButton(
                key: const ValueKey('forgot_phone_continue_button'),
                onPressed: busy ? null : _handleResolveRecoveryRoute,
                style: ElevatedButton.styleFrom(
                  backgroundColor: _green,
                  foregroundColor: Colors.white,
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
                        'Continue',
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
    );
  }

  Widget _buildHouseNumberCard(bool busy) {
    final phoneDisplay = _resolvedRoutePhone.isNotEmpty
        ? _resolvedRoutePhone
        : _phoneController.text.trim();
    return Card(
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: Padding(
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Row(
              children: [
                CircleAvatar(
                  backgroundColor: Color(0xFFE8F5E9),
                  child: Icon(Icons.home_outlined, color: _green),
                ),
                SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Verify House Number',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: _darkGreen,
                        ),
                      ),
                      Text(
                        'Enter your official Mahall house number to check recovery options.',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Color(0xFF6B7280),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: const Color(0xFFE8F5E9),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: _green.withValues(alpha: 0.25)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.phone_rounded, color: _green, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      phoneDisplay,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: _darkGreen,
                      ),
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('forgot_change_phone_button'),
                    onPressed: busy
                        ? null
                        : () => setState(() {
                            _stage = _RecoveryStage.phoneLookup;
                            _inlineError = null;
                          }),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text('Change'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            TextFormField(
              key: const ValueKey('forgot_pw_house_number_field'),
              controller: _houseNumberController,
              textCapitalization: TextCapitalization.characters,
              enabled: !busy,
              decoration: _inputDecoration(
                label: 'House Number',
                hint: 'e.g. M-104',
                icon: Icons.home_outlined,
              ),
              onFieldSubmitted: (_) => busy ? null : _handleCheckAccount(),
            ),
            const SizedBox(height: 20),
            SizedBox(
              height: 48,
              child: ElevatedButton(
                key: const ValueKey('forgot_pw_continue_button'),
                onPressed: busy ? null : _handleCheckAccount,
                style: ElevatedButton.styleFrom(
                  backgroundColor: _green,
                  foregroundColor: Colors.white,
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
                        'Continue',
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
    );
  }

  Widget _buildCommitteeRecoveryCard(bool busy) {
    final showCodeFields = _staffRequestSubmitted || _showStaffCodeEntry;
    final staffPhoneDisplay = _staffPhoneController.text.trim().isNotEmpty
        ? _staffPhoneController.text.trim()
        : _resolvedRoutePhone;

    return Card(
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: Padding(
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Row(
              children: [
                CircleAvatar(
                  backgroundColor: Color(0xFFE8F5E9),
                  child: Icon(Icons.admin_panel_settings_outlined, color: _green),
                ),
                SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Committee Member Recovery',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: _darkGreen,
                        ),
                      ),
                      Text(
                        'Request or enter a 6-digit Admin reset code.',
                        style: TextStyle(fontSize: 12.5, color: Color(0xFF6B7280)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                color: const Color(0xFFF0FDF4),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFFBBF7D0)),
              ),
              child: const Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.info_outline_rounded, size: 18, color: _green),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'For active Committee Members only. Admin accounts cannot be reset here.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: _darkGreen,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            if (staffPhoneDisplay.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFE8F5E9),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: _green.withValues(alpha: 0.25)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.phone_rounded, color: _green, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        staffPhoneDisplay,
                        key: const ValueKey('staff_forgot_phone_display'),
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: _darkGreen,
                        ),
                      ),
                    ),
                    if (!widget.openedFromSignedInAccount)
                      TextButton(
                        key: const ValueKey('staff_change_phone_button'),
                        onPressed: busy
                            ? null
                            : () => setState(() {
                                _stage = _RecoveryStage.phoneLookup;
                                _inlineError = null;
                              }),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: const Text('Change'),
                      ),
                  ],
                ),
              )
            else
              TextFormField(
                key: const ValueKey('staff_forgot_phone_field'),
                controller: _staffPhoneController,
                keyboardType: TextInputType.phone,
                enabled: !busy,
                decoration: _inputDecoration(
                  label: 'Registered Mobile Number',
                  hint: '10-digit mobile number',
                  icon: Icons.phone_rounded,
                ),
              ),
            const SizedBox(height: 14),
            SizedBox(
              height: 48,
              child: ElevatedButton.icon(
                key: const ValueKey('staff_request_reset_button'),
                onPressed: busy ? null : _handleRequestStaffReset,
                icon: _submittingStaffRequest
                    ? const SizedBox(
                        height: 18,
                        width: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.support_agent_rounded, size: 19),
                label: Text(
                  _submittingStaffRequest
                      ? 'Submitting Request...'
                      : 'Request Reset Code from Admin',
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: _green,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),
            if (_staffConfirmationMessage != null) ...[
              const SizedBox(height: 14),
              Container(
                key: const ValueKey('staff_request_confirmation_banner'),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFE8F5E9),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: _green.withValues(alpha: 0.3)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.check_circle_outline_rounded,
                      color: _green,
                      size: 19,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _staffConfirmationMessage!,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: _darkGreen,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 18),
            const Divider(height: 1, color: Color(0xFFE5E7EB)),
            const SizedBox(height: 14),
            if (!showCodeFields)
              TextButton(
                key: const ValueKey('staff_have_code_button'),
                onPressed: busy
                    ? null
                    : () => setState(() => _showStaffCodeEntry = true),
                child: const Text('I Have a 6-Digit Code'),
              )
            else ...[
              const Text(
                'Enter 6-Digit Admin Reset Code',
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  color: _darkGreen,
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                key: const ValueKey('staff_reset_code_field'),
                controller: _staffCodeController,
                keyboardType: TextInputType.number,
                enabled: !busy,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(6),
                ],
                decoration: _inputDecoration(
                  label: '6-Digit Reset Code',
                  hint: 'Enter 6-digit code',
                  icon: Icons.pin_outlined,
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                key: const ValueKey('staff_new_password_field'),
                controller: _staffNewPasswordController,
                obscureText: _obscureStaffPassword,
                enabled: !busy,
                decoration: _inputDecoration(
                  label: 'New Password',
                  hint: '6 to 72 characters',
                  icon: Icons.lock_outline_rounded,
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscureStaffPassword
                          ? Icons.visibility_off
                          : Icons.visibility,
                    ),
                    onPressed: () => setState(
                      () => _obscureStaffPassword = !_obscureStaffPassword,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                key: const ValueKey('staff_confirm_password_field'),
                controller: _staffConfirmPasswordController,
                obscureText: _obscureStaffConfirmPassword,
                enabled: !busy,
                decoration: _inputDecoration(
                  label: 'Confirm New Password',
                  icon: Icons.lock_reset_rounded,
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscureStaffConfirmPassword
                          ? Icons.visibility_off
                          : Icons.visibility,
                    ),
                    onPressed: () => setState(
                      () => _obscureStaffConfirmPassword =
                          !_obscureStaffConfirmPassword,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              SizedBox(
                height: 48,
                child: ElevatedButton(
                  key: const ValueKey('staff_submit_reset_button'),
                  onPressed: busy ? null : _handleSubmitStaffReset,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _green,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: _submittingStaffReset
                      ? const SizedBox(
                          height: 18,
                          width: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text(
                          'Reset Password',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildStep2Section(bool busy) {
    final codeEntryVisible =
        _activeRequestStatus == 'code_issued' || _showManualCodeEntry;
    final formattedExpiry = _formatExpiry(_codeExpiresAt);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Verified account summary chip + back to step 1
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xFFE8F5E9),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: _green.withValues(alpha: 0.25)),
          ),
          child: Row(
            children: [
              const Icon(Icons.verified_user_outlined, color: _green, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'House $_verifiedHouseNumber · $_verifiedPhone',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: _darkGreen,
                  ),
                ),
              ),
              TextButton(
                onPressed: busy
                    ? null
                    : () => setState(() {
                        _stage = _RecoveryStage.residentHouse;
                        _inlineError = null;
                      }),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('Change'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // Option 1: Security Questions
        Card(
          elevation: 1,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Option 1 — Answer Security Questions (Instant Reset)',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: _darkGreen,
                  ),
                ),
                const SizedBox(height: 8),
                if (_canUseSecurityQuestions) ...[
                  const Text(
                    'Answer both questions you configured for your household.',
                    style: TextStyle(fontSize: 12.5, color: Color(0xFF6B7280)),
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    key: const ValueKey('forgot_pw_answer_1_field'),
                    controller: _answer1Controller,
                    enabled: !busy,
                    decoration: _inputDecoration(
                      label: 'What is your favourite car?',
                      icon: Icons.directions_car_outlined,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    key: const ValueKey('forgot_pw_answer_2_field'),
                    controller: _answer2Controller,
                    enabled: !busy,
                    decoration: _inputDecoration(
                      label: 'What is your favourite food?',
                      icon: Icons.restaurant_outlined,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    key: const ValueKey('forgot_pw_sq_new_password_field'),
                    controller: _sqNewPasswordController,
                    obscureText: _obscureSqPassword,
                    enabled: !busy,
                    decoration: _inputDecoration(
                      label: 'New Password',
                      hint: '6 to 72 characters',
                      icon: Icons.lock_outline_rounded,
                      suffixIcon: IconButton(
                        icon: Icon(
                          _obscureSqPassword
                              ? Icons.visibility_off
                              : Icons.visibility,
                        ),
                        onPressed: () => setState(
                          () => _obscureSqPassword = !_obscureSqPassword,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    key: const ValueKey('forgot_pw_sq_confirm_password_field'),
                    controller: _sqConfirmPasswordController,
                    obscureText: _obscureSqConfirmPassword,
                    enabled: !busy,
                    decoration: _inputDecoration(
                      label: 'Confirm New Password',
                      icon: Icons.lock_reset_rounded,
                      suffixIcon: IconButton(
                        icon: Icon(
                          _obscureSqConfirmPassword
                              ? Icons.visibility_off
                              : Icons.visibility,
                        ),
                        onPressed: () => setState(
                          () => _obscureSqConfirmPassword =
                              !_obscureSqConfirmPassword,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  ElevatedButton(
                    key: const ValueKey('forgot_pw_sq_submit_button'),
                    onPressed: busy ? null : _handleResetWithSecurityQuestions,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _green,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 13),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: _submittingSecurityReset
                        ? const SizedBox(
                            height: 18,
                            width: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Text('Reset Password Now'),
                  ),
                ] else
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF3F4F6),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Text(
                      'Security questions are not set up for this account yet. Use Option 2 below to request a 6-digit reset code from the Mahall Committee.',
                      style: TextStyle(fontSize: 13, color: Color(0xFF4B5563)),
                    ),
                  ),
              ],
            ),
          ),
        ),

        const SizedBox(height: 14),

        // Option 2: Committee Reset Code (Always Available)
        Card(
          elevation: 1,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Option 2 — Get a 6-Digit Reset Code from Committee',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: _darkGreen,
                  ),
                ),
                const SizedBox(height: 8),

                if (!_hasActiveRequest && !codeEntryVisible) ...[
                  const Text(
                    'Send a reset request to the Mahall Committee. A committee member will share a 6-digit code with you.',
                    style: TextStyle(fontSize: 12.5, color: Color(0xFF6B7280)),
                  ),
                  const SizedBox(height: 14),
                  OutlinedButton.icon(
                    key: const ValueKey('forgot_pw_request_committee_button'),
                    onPressed: busy ? null : _handleRequestCommitteeReset,
                    icon: const Icon(Icons.support_agent_rounded),
                    label: _submittingCommitteeAction
                        ? const Text('Sending Request...')
                        : const Text('Request Reset Code from Committee'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: _green,
                      side: const BorderSide(color: _green),
                      padding: const EdgeInsets.symmetric(vertical: 13),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextButton(
                    key: const ValueKey('forgot_pw_have_code_button'),
                    onPressed: busy
                        ? null
                        : () => setState(() => _showManualCodeEntry = true),
                    child: const Text('I Have a 6-Digit Code'),
                  ),
                ] else ...[
                  if (_activeRequestStatus == 'pending') ...[
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFFFBEB),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: const Color(0xFFF59E0B).withValues(alpha: 0.4),
                        ),
                      ),
                      child: const Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Request Sent to Mahall Committee',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF92400E),
                            ),
                          ),
                          SizedBox(height: 4),
                          Text(
                            'A committee member will issue your 6-digit reset code. Tap Refresh Status once you receive it or enter the code below.',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: Color(0xFF92400E),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          key: const ValueKey('forgot_pw_refresh_status_button'),
                          onPressed: busy
                              ? null
                              : () => _handleCheckAccount(isRefresh: true),
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Refresh Status'),
                        ),
                        if (!codeEntryVisible)
                          TextButton(
                            key: const ValueKey('forgot_pw_have_code_button'),
                            onPressed: busy
                                ? null
                                : () => setState(() => _showManualCodeEntry = true),
                            child: const Text('I Have a 6-Digit Code'),
                          ),
                      ],
                    ),
                  ],

                  if (codeEntryVisible) ...[
                    if (_activeRequestStatus == 'code_issued')
                      Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFFE8F5E9),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          formattedExpiry.isNotEmpty
                              ? 'Your committee reset code has been issued (expires around $formattedExpiry).'
                              : 'Your committee reset code has been issued. Enter the 6-digit code below.',
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: _darkGreen,
                          ),
                        ),
                      )
                    else
                      const SizedBox(height: 10),
                    TextFormField(
                      key: const ValueKey('forgot_pw_code_field'),
                      controller: _codeController,
                      keyboardType: TextInputType.number,
                      enabled: !busy,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(6),
                      ],
                      decoration: _inputDecoration(
                        label: '6-Digit Reset Code',
                        hint: 'Enter 6-digit code',
                        icon: Icons.pin_outlined,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      key: const ValueKey('forgot_pw_code_new_password_field'),
                      controller: _codeNewPasswordController,
                      obscureText: _obscureCodePassword,
                      enabled: !busy,
                      decoration: _inputDecoration(
                        label: 'New Password',
                        hint: '6 to 72 characters',
                        icon: Icons.lock_outline_rounded,
                        suffixIcon: IconButton(
                          icon: Icon(
                            _obscureCodePassword
                                ? Icons.visibility_off
                                : Icons.visibility,
                          ),
                          onPressed: () => setState(
                            () => _obscureCodePassword = !_obscureCodePassword,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      key: const ValueKey('forgot_pw_code_confirm_password_field'),
                      controller: _codeConfirmPasswordController,
                      obscureText: _obscureCodeConfirmPassword,
                      enabled: !busy,
                      decoration: _inputDecoration(
                        label: 'Confirm New Password',
                        icon: Icons.lock_reset_rounded,
                        suffixIcon: IconButton(
                          icon: Icon(
                            _obscureCodeConfirmPassword
                                ? Icons.visibility_off
                                : Icons.visibility,
                          ),
                          onPressed: () => setState(
                            () => _obscureCodeConfirmPassword =
                                !_obscureCodeConfirmPassword,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    ElevatedButton(
                      key: const ValueKey('forgot_pw_code_submit_button'),
                      onPressed: busy ? null : _handleResetWithCommitteeCode,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _green,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: _submittingCommitteeAction
                          ? const SizedBox(
                              height: 18,
                              width: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Text('Verify Code & Reset Password'),
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}
