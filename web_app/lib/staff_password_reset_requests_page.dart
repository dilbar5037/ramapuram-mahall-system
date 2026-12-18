import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'whatsapp_launcher.dart';

String? normalizeIndianWhatsAppPhone(String? rawPhone) {
  if (rawPhone == null) return null;
  final digits = rawPhone.replaceAll(RegExp(r'\D'), '');
  String? tenDigits;
  if (digits.length == 10) {
    tenDigits = digits;
  } else if (digits.length == 11 && digits.startsWith('0')) {
    tenDigits = digits.substring(1);
  } else if (digits.length == 12 && digits.startsWith('91')) {
    tenDigits = digits.substring(2);
  } else if (digits.length == 13 && digits.startsWith('091')) {
    tenDigits = digits.substring(3);
  }
  if (tenDigits == null || !RegExp(r'^[6-9]\d{9}$').hasMatch(tenDigits)) {
    return null;
  }
  return '91$tenDigits';
}

String buildWhatsAppResetMessage({
  required String? houseNumber,
  required String resetCode,
  String? expiresAtLabel,
  bool isStaffReset = false,
  String? recipientName,
}) {
  final expirySuffix = (expiresAtLabel != null && expiresAtLabel.trim().isNotEmpty)
      ? ' (until ${expiresAtLabel.trim()})'
      : '';
  if (isStaffReset) {
    final cleanName = recipientName?.trim() ?? '';
    final greeting = cleanName.isNotEmpty
        ? 'Assalamu Alaikum $cleanName,'
        : 'Assalamu Alaikum,';
    return '$greeting your Ramapuram Mahall Committee password reset code is $resetCode. It is valid for 30 minutes$expirySuffix. Please enter this 6-digit code in the Committee Member Forgot Password tab to set a new password.';
  }
  final cleanHouse = houseNumber?.trim() ?? '';
  final houseTarget = cleanHouse.isNotEmpty
      ? 'House $cleanHouse'
      : 'your household';
  return 'Assalamu Alaikum. Your Ramapuram Mahall password reset code for $houseTarget is $resetCode. It is valid for 30 minutes$expirySuffix. Please enter this 6-digit code in the Forgot Password screen to set a new password.';
}

Uri? buildWhatsAppResetShareUri({
  required String? phone,
  required String? houseNumber,
  required String resetCode,
  String? expiresAtLabel,
  bool isStaffReset = false,
  String? recipientName,
}) {
  final intlPhone = normalizeIndianWhatsAppPhone(phone);
  if (intlPhone == null) return null;
  final message = buildWhatsAppResetMessage(
    houseNumber: houseNumber,
    resetCode: resetCode,
    expiresAtLabel: expiresAtLabel,
    isStaffReset: isStaffReset,
    recipientName: recipientName,
  );
  return Uri.https('wa.me', '/$intlPhone', {'text': message});
}

String _formatLocalTime(String? rawIso) {
  if (rawIso == null || rawIso.trim().isEmpty) return '';
  final parsed = DateTime.tryParse(rawIso.trim());
  if (parsed == null) return rawIso.trim();
  final local = parsed.toLocal();
  final hh = local.hour.toString().padLeft(2, '0');
  final mm = local.minute.toString().padLeft(2, '0');
  return '$hh:$mm';
}

String _formatLocalDateTime(String? rawIso) {
  if (rawIso == null || rawIso.trim().isEmpty) return 'Just now';
  final parsed = DateTime.tryParse(rawIso.trim());
  if (parsed == null) return rawIso.trim();
  final local = parsed.toLocal();
  final y = local.year.toString();
  final m = local.month.toString().padLeft(2, '0');
  final d = local.day.toString().padLeft(2, '0');
  final hh = local.hour.toString().padLeft(2, '0');
  final mm = local.minute.toString().padLeft(2, '0');
  return '$d-$m-$y $hh:$mm';
}

Future<void> showResetCodeGeneratedDialog(
  BuildContext context, {
  String houseNumber = '',
  required String resetCode,
  String? residentName,
  String? phone,
  String? codeExpiresAt,
  bool isStaffReset = false,
  bool Function(Uri uri)? onOpenWhatsApp,
}) async {
  const green = Color(0xFF2E7D32);
  const darkGreen = Color(0xFF1B5E20);
  final expiryTimeLabel = _formatLocalTime(codeExpiresAt);
  final cleanName = residentName?.trim() ?? '';
  final cleanPhone = phone?.trim() ?? '';
  final headerParts = isStaffReset
      ? [
          if (cleanName.isNotEmpty) cleanName,
          if (cleanPhone.isNotEmpty) cleanPhone,
          'Committee Member',
        ]
      : [
          'House $houseNumber',
          if (cleanName.isNotEmpty) cleanName,
          if (cleanPhone.isNotEmpty) cleanPhone,
        ];

  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) {
      return AlertDialog(
        key: const ValueKey('reset_code_generated_dialog'),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Row(
          children: [
            const Icon(Icons.key_rounded, color: green),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                isStaffReset
                    ? 'Committee Reset Code Generated'
                    : 'Reset Code Generated',
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                headerParts.join(' · '),
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF374151),
                ),
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 16,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFE8F5E9),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: green.withValues(alpha: 0.35)),
                ),
                child: Center(
                  child: SelectableText(
                    resetCode,
                    key: const ValueKey('reset_code_generated_value'),
                    style: const TextStyle(
                      fontSize: 32,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 6,
                      color: darkGreen,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                expiryTimeLabel.isNotEmpty
                    ? 'Valid for 30 minutes (until $expiryTimeLabel)'
                    : 'Valid for 30 minutes',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF374151),
                ),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFFBEB),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: const Color(0xFFF59E0B).withValues(alpha: 0.4),
                  ),
                ),
                child: Text(
                  isStaffReset
                      ? 'This code is shown once. Share it directly with the verified committee member.'
                      : 'This code is shown once. Share it directly with the verified resident.',
                  style: const TextStyle(fontSize: 12.5, color: Color(0xFF92400E)),
                ),
              ),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                key: const ValueKey('reset_code_copy_button'),
                onPressed: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  await Clipboard.setData(ClipboardData(text: resetCode));
                  if (!messenger.mounted) return;
                  messenger
                    ..clearSnackBars()
                    ..showSnackBar(
                      const SnackBar(
                        content: Text('Reset code copied to clipboard.'),
                        backgroundColor: green,
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                },
                icon: const Icon(Icons.copy_rounded, size: 18),
                label: const Text('Copy Code'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: green,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                key: const ValueKey('reset_code_whatsapp_button'),
                onPressed: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  final shareUri = buildWhatsAppResetShareUri(
                    phone: cleanPhone,
                    houseNumber: houseNumber,
                    resetCode: resetCode,
                    expiresAtLabel: expiryTimeLabel,
                    isStaffReset: isStaffReset,
                    recipientName: cleanName,
                  );
                  final launcher =
                      onOpenWhatsApp ??
                      StaffPasswordResetRequestsPage.debugWhatsAppLauncher ??
                      openWhatsAppUri;
                  // Invoke synchronously before any await so browser popup blockers preserve the user gesture.
                  final launched = shareUri != null && launcher(shareUri);
                  if (!launched) {
                    final message = buildWhatsAppResetMessage(
                      houseNumber: houseNumber,
                      resetCode: resetCode,
                      expiresAtLabel: expiryTimeLabel,
                      isStaffReset: isStaffReset,
                      recipientName: cleanName,
                    );
                    await Clipboard.setData(ClipboardData(text: message));
                  }
                  if (!messenger.mounted) return;
                  messenger
                    ..clearSnackBars()
                    ..showSnackBar(
                      SnackBar(
                        content: Text(
                          launched
                              ? 'Opening WhatsApp...'
                              : 'WhatsApp could not open automatically. Share message copied to clipboard.',
                        ),
                        backgroundColor: green,
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                },
                icon: const Icon(Icons.chat_outlined, size: 18),
                label: const Text('Share on WhatsApp'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: green,
                  side: const BorderSide(color: green),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey('reset_code_dialog_close_button'),
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Done'),
          ),
        ],
      );
    },
  );
}

class StaffPasswordResetRequestsPage extends StatefulWidget {
  const StaffPasswordResetRequestsPage({
    super.key,
    this.isAdmin = false,
    this.onBack,
  });

  final bool isAdmin;
  final VoidCallback? onBack;

  /// Visible for testing: mock handler for `manage-committee-members` actions.
  @visibleForTesting
  static Future<Map<String, dynamic>> Function(
    String action,
    Map<String, dynamic> values,
  )? testApiHandler;

  /// Visible for testing: intercepts WhatsApp URI launches synchronously in tests.
  @visibleForTesting
  static bool Function(Uri uri)? debugWhatsAppLauncher;

  @override
  State<StaffPasswordResetRequestsPage> createState() =>
      _StaffPasswordResetRequestsPageState();
}

class _StaffPasswordResetRequestsPageState
    extends State<StaffPasswordResetRequestsPage> {
  static const _green = Color(0xFF2E7D32);
  static const _darkGreen = Color(0xFF1B5E20);

  List<Map<String, dynamic>> _requests = const [];
  List<Map<String, dynamic>> _staffRequests = const [];
  bool _loading = true;
  bool _mutating = false;
  String? _error;
  String? _staffError;
  String _filter = 'all';

  @override
  void initState() {
    super.initState();
    _loadRequests();
  }

  Future<Map<String, dynamic>> _callStaffApi(
    String action, {
    Map<String, dynamic> values = const {},
  }) async {
    if (StaffPasswordResetRequestsPage.testApiHandler != null) {
      return await StaffPasswordResetRequestsPage.testApiHandler!(
        action,
        values,
      );
    }
    try {
      final response = await Supabase.instance.client.functions.invoke(
        'manage-committee-members',
        body: {'action': action, ...values},
      );
      final data = response.data;
      if (response.status < 200 || response.status >= 300) {
        final msg = data is Map && data['error'] is String
            ? data['error'] as String
            : 'Request could not be completed.';
        throw Exception(msg);
      }
      return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
    } on FunctionException catch (e) {
      final details = e.details;
      if (details is Map && details['error'] is String) {
        throw Exception(details['error'] as String);
      }
      throw Exception('Failed to reach committee service.');
    }
  }

  Future<void> _loadRequests() async {
    setState(() {
      _loading = true;
      _error = null;
      _staffError = null;
    });

    List<Map<String, dynamic>> parsedResidents = _requests;
    String? residentErr;
    Future<void> fetchResidents() async {
      try {
        final res = await _callStaffApi('list_password_reset_requests');
        final rawList = res['requests'];
        parsedResidents = rawList is List
            ? rawList
                  .whereType<Map>()
                  .map((m) => Map<String, dynamic>.from(m))
                  .toList()
            : <Map<String, dynamic>>[];
      } catch (e) {
        residentErr = e.toString().replaceFirst('Exception: ', '');
      }
    }

    List<Map<String, dynamic>> parsedStaff = const [];
    String? staffErr;
    Future<void> fetchStaff() async {
      if (!widget.isAdmin) return;
      try {
        final res = await _callStaffApi('list_staff_password_reset_requests');
        final rawList = res['requests'];
        parsedStaff = rawList is List
            ? rawList
                  .whereType<Map>()
                  .map((m) => Map<String, dynamic>.from(m))
                  .toList()
            : <Map<String, dynamic>>[];
      } catch (e) {
        staffErr = e.toString().replaceFirst('Exception: ', '');
      }
    }

    await Future.wait([fetchResidents(), fetchStaff()]);
    if (!mounted) return;
    setState(() {
      if (residentErr == null) {
        _requests = parsedResidents;
      }
      if (widget.isAdmin && staffErr == null) {
        _staffRequests = parsedStaff;
      }
      _error = residentErr;
      _staffError = widget.isAdmin ? staffErr : null;
      _loading = false;
    });
  }

  Future<void> _issueCode(Map<String, dynamic> request) async {
    final requestId = request['id']?.toString() ?? '';
    if (requestId.isEmpty || _mutating) return;

    setState(() => _mutating = true);
    try {
      final result = await _callStaffApi(
        'issue_password_reset_code',
        values: {'request_id': requestId},
      );
      if (!mounted) return;
      setState(() => _mutating = false);
      await showResetCodeGeneratedDialog(
        context,
        houseNumber:
            result['house_number']?.toString() ??
            request['house_number']?.toString() ??
            '',
        resetCode: result['reset_code']?.toString() ?? '',
        residentName:
            result['resident_name']?.toString() ??
            request['head_name']?.toString(),
        phone: result['phone']?.toString() ?? request['phone']?.toString(),
        codeExpiresAt: result['code_expires_at']?.toString(),
      );
      if (mounted) await _loadRequests();
    } catch (e) {
      if (!mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      messenger
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(
            content: Text(e.toString().replaceFirst('Exception: ', '')),
            backgroundColor: const Color(0xFFE53935),
            behavior: SnackBarBehavior.floating,
          ),
        );
    } finally {
      if (mounted) setState(() => _mutating = false);
    }
  }

  Future<void> _issueStaffCode(Map<String, dynamic> request) async {
    if (!widget.isAdmin) return;
    final requestId = request['id']?.toString() ?? '';
    if (requestId.isEmpty || _mutating) return;

    setState(() => _mutating = true);
    try {
      final result = await _callStaffApi(
        'issue_staff_password_reset_code',
        values: {'request_id': requestId},
      );
      if (!mounted) return;
      setState(() => _mutating = false);
      await showResetCodeGeneratedDialog(
        context,
        isStaffReset: true,
        resetCode: result['reset_code']?.toString() ?? '',
        residentName:
            result['member_name']?.toString() ??
            request['member_name']?.toString(),
        phone: result['phone']?.toString() ?? request['phone']?.toString(),
        codeExpiresAt: result['code_expires_at']?.toString(),
      );
      if (mounted) await _loadRequests();
    } catch (e) {
      if (!mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      messenger
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(
            content: Text(e.toString().replaceFirst('Exception: ', '')),
            backgroundColor: const Color(0xFFE53935),
            behavior: SnackBarBehavior.floating,
          ),
        );
    } finally {
      if (mounted) setState(() => _mutating = false);
    }
  }

  Future<void> _cancelStaffRequest(Map<String, dynamic> request) async {
    if (!widget.isAdmin) return;
    final requestId = request['id']?.toString() ?? '';
    if (requestId.isEmpty || _mutating) return;

    final memberName = request['member_name']?.toString().trim() ?? 'this member';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Cancel Committee Reset Request?'),
        content: Text(
          'Cancel the password reset request for $memberName? Any issued 6-digit code will immediately become invalid.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Keep Request'),
          ),
          ElevatedButton(
            key: const ValueKey('confirm_cancel_staff_reset_request_button'),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFC62828),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Cancel Request'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _mutating = true);
    try {
      await _callStaffApi(
        'cancel_staff_password_reset_request',
        values: {'request_id': requestId},
      );
      if (!mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      messenger
        ..clearSnackBars()
        ..showSnackBar(
          const SnackBar(
            content: Text('Committee password reset request cancelled.'),
            backgroundColor: _green,
            behavior: SnackBarBehavior.floating,
          ),
        );
      await _loadRequests();
    } catch (e) {
      if (!mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      messenger
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(
            content: Text(e.toString().replaceFirst('Exception: ', '')),
            backgroundColor: const Color(0xFFE53935),
            behavior: SnackBarBehavior.floating,
          ),
        );
    } finally {
      if (mounted) setState(() => _mutating = false);
    }
  }

  Future<void> _cancelRequest(Map<String, dynamic> request) async {
    final requestId = request['id']?.toString() ?? '';
    if (requestId.isEmpty || _mutating) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Cancel Password Reset Request?'),
        content: Text(
          'Cancel the password reset request for House ${request['house_number'] ?? ''}? Any issued reset code will immediately become invalid.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Keep Request'),
          ),
          ElevatedButton(
            key: const ValueKey('confirm_cancel_reset_request_button'),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFC62828),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Cancel Request'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _mutating = true);
    try {
      await _callStaffApi(
        'cancel_password_reset_request',
        values: {'request_id': requestId},
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Password reset request cancelled.'),
          backgroundColor: _green,
          behavior: SnackBarBehavior.floating,
        ),
      );
      await _loadRequests();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: const Color(0xFFE53935),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } finally {
      if (mounted) setState(() => _mutating = false);
    }
  }

  Widget _statusChip(String status, String? codeExpiresAt) {
    final normalized = status.trim().toLowerCase();
    final (label, bg, fg) = switch (normalized) {
      'pending' => (
        'Pending Approval',
        const Color(0xFFFFFBEB),
        const Color(0xFF92400E),
      ),
      'code_issued' => (
        codeExpiresAt != null && _formatLocalTime(codeExpiresAt).isNotEmpty
            ? 'Code Active · Exp ${_formatLocalTime(codeExpiresAt)}'
            : 'Code Active',
        const Color(0xFFE8F5E9),
        _darkGreen,
      ),
      'completed' => (
        'Completed',
        const Color(0xFFEFF6FF),
        const Color(0xFF1E40AF),
      ),
      'cancelled' => (
        'Cancelled',
        const Color(0xFFFEF2F2),
        const Color(0xFF991B1B),
      ),
      _ => ('Expired', const Color(0xFFF3F4F6), const Color(0xFF4B5563)),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: fg),
      ),
    );
  }

  Widget _buildRequestCard(Map<String, dynamic> req, {required bool isActive}) {
    final id = req['id']?.toString() ?? '';
    final houseNumber = req['house_number']?.toString() ?? 'Unknown';
    final headName = req['head_name']?.toString().trim() ?? '';
    final houseName = req['house_name']?.toString().trim() ?? '';
    final phone = req['phone']?.toString().trim() ?? '';
    final status = req['status']?.toString() ?? 'pending';
    final requestedAt = _formatLocalDateTime(req['requested_at']?.toString());
    final codeExpiresAt = req['code_expires_at']?.toString();

    return Card(
      key: ValueKey('staff_reset_request_card_$id'),
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Color(0xFFE5E7EB)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'House $houseNumber',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF111827),
                  ),
                ),
                _statusChip(status, codeExpiresAt),
              ],
            ),
            const SizedBox(height: 8),
            if (headName.isNotEmpty || houseName.isNotEmpty)
              Text(
                [
                  if (headName.isNotEmpty) headName,
                  if (houseName.isNotEmpty) houseName,
                ].join(' · '),
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF374151),
                ),
              ),
            const SizedBox(height: 4),
            Text(
              'Mobile: ${phone.isNotEmpty ? phone : 'Not available'} · Requested: $requestedAt',
              style: const TextStyle(fontSize: 12.5, color: Color(0xFF6B7280)),
            ),
            if (isActive) ...[
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  if (status == 'pending')
                    FilledButton.icon(
                      key: ValueKey('issue_reset_code_btn_$id'),
                      onPressed: _mutating ? null : () => _issueCode(req),
                      icon: const Icon(Icons.key_rounded, size: 17),
                      label: const Text('Generate 6-Digit Code'),
                      style: FilledButton.styleFrom(
                        backgroundColor: _green,
                        foregroundColor: Colors.white,
                      ),
                    )
                  else
                    OutlinedButton.icon(
                      key: ValueKey('issue_reset_code_btn_$id'),
                      onPressed: _mutating ? null : () => _issueCode(req),
                      icon: const Icon(Icons.refresh_rounded, size: 17),
                      label: const Text('Generate New Code'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: _green,
                        side: const BorderSide(color: _green),
                      ),
                    ),
                  TextButton.icon(
                    key: ValueKey('cancel_reset_request_btn_$id'),
                    onPressed: _mutating ? null : () => _cancelRequest(req),
                    icon: const Icon(Icons.close_rounded, size: 17),
                    label: const Text('Cancel Request'),
                    style: TextButton.styleFrom(
                      foregroundColor: const Color(0xFFC62828),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildStaffRequestCard(Map<String, dynamic> req, {required bool isActive}) {
    final id = req['id']?.toString() ?? '';
    final name = req['member_name']?.toString().trim() ?? 'Committee Member';
    final phone = req['phone']?.toString().trim() ?? '';
    final status = req['status']?.toString() ?? 'pending';
    final requestedAt = _formatLocalDateTime(req['requested_at']?.toString());
    final codeExpiresAt = req['code_expires_at']?.toString();

    return Card(
      key: ValueKey('staff_committee_reset_request_card_$id'),
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Color(0xFFE5E7EB)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  name,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF111827),
                  ),
                ),
                _statusChip(status, codeExpiresAt),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Committee Member · Mobile: ${phone.isNotEmpty ? phone : 'Not available'} · Requested: $requestedAt',
              style: const TextStyle(fontSize: 12.5, color: Color(0xFF6B7280)),
            ),
            if (isActive) ...[
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  if (status == 'pending')
                    FilledButton.icon(
                      key: ValueKey('issue_staff_reset_code_btn_$id'),
                      onPressed: _mutating ? null : () => _issueStaffCode(req),
                      icon: const Icon(Icons.key_rounded, size: 17),
                      label: const Text('Generate 6-Digit Code'),
                      style: FilledButton.styleFrom(
                        backgroundColor: _green,
                        foregroundColor: Colors.white,
                      ),
                    )
                  else
                    OutlinedButton.icon(
                      key: ValueKey('issue_staff_reset_code_btn_$id'),
                      onPressed: _mutating ? null : () => _issueStaffCode(req),
                      icon: const Icon(Icons.refresh_rounded, size: 17),
                      label: const Text('Generate New Code'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: _green,
                        side: const BorderSide(color: _green),
                      ),
                    ),
                  TextButton.icon(
                    key: ValueKey('cancel_staff_reset_request_btn_$id'),
                    onPressed: _mutating
                        ? null
                        : () => _cancelStaffRequest(req),
                    icon: const Icon(Icons.close_rounded, size: 17),
                    label: const Text('Cancel Request'),
                    style: TextButton.styleFrom(
                      foregroundColor: const Color(0xFFC62828),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildFilterBar({
    required int residentActiveCount,
    required int committeeActiveCount,
  }) {
    Widget chip({
      required Key key,
      required String value,
      required String label,
    }) {
      final selected = _filter == value;
      return Expanded(
        child: InkWell(
          key: key,
          borderRadius: BorderRadius.circular(10),
          onTap: () => setState(() => _filter = value),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
            decoration: BoxDecoration(
              color: selected ? _green : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Center(
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: selected ? Colors.white : const Color(0xFF4B5563),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: Row(
        children: [
          chip(
            key: const ValueKey('reset_filter_all'),
            value: 'all',
            label: 'All',
          ),
          chip(
            key: const ValueKey('reset_filter_residents'),
            value: 'residents',
            label: residentActiveCount > 0
                ? 'Residents ($residentActiveCount)'
                : 'Residents',
          ),
          chip(
            key: const ValueKey('reset_filter_committee'),
            value: 'committee',
            label: committeeActiveCount > 0
                ? 'Committee ($committeeActiveCount)'
                : 'Committee',
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState({
    required String title,
    required String subtitle,
  }) {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Color(0xFFE5E7EB)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          children: [
            const Icon(
              Icons.mark_email_read_outlined,
              size: 40,
              color: _green,
            ),
            const SizedBox(height: 10),
            Text(
              title,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 13,
                color: Color(0xFF6B7280),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInlineErrorBanner(String message) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFFEBEE),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: const Color(0xFFE53935).withValues(alpha: 0.4),
        ),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline_rounded, color: Color(0xFFC62828)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(fontSize: 13, color: Color(0xFFC62828)),
            ),
          ),
          TextButton(
            onPressed: _loadRequests,
            child: const Text('Retry'),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildResidentSectionWidgets({
    required List<Map<String, dynamic>> activeRequests,
    required List<Map<String, dynamic>> recentRequests,
    required bool showSectionHeader,
  }) {
    return [
      if (showSectionHeader) ...[
        const Text(
          'Resident Password Reset Requests',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w800,
            color: _darkGreen,
          ),
        ),
        const SizedBox(height: 10),
      ],
      if (activeRequests.isNotEmpty) ...[
        Text(
          'Active Requests (${activeRequests.length})',
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: _darkGreen,
          ),
        ),
        const SizedBox(height: 10),
        for (final req in activeRequests)
          _buildRequestCard(req, isActive: true),
      ],
      if (recentRequests.isNotEmpty) ...[
        const SizedBox(height: 8),
        Text(
          'Recent History (Last 7 Days · ${recentRequests.length})',
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: Color(0xFF374151),
          ),
        ),
        const SizedBox(height: 10),
        for (final req in recentRequests)
          _buildRequestCard(req, isActive: false),
      ],
    ];
  }

  List<Widget> _buildStaffSectionWidgets({
    required List<Map<String, dynamic>> activeStaffRequests,
    required List<Map<String, dynamic>> recentStaffRequests,
    required bool showSectionHeader,
  }) {
    return [
      if (showSectionHeader) ...[
        const Text(
          'Committee Password Reset Requests',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w800,
            color: _darkGreen,
          ),
        ),
        const SizedBox(height: 10),
      ],
      if (activeStaffRequests.isNotEmpty) ...[
        Text(
          'Active Committee Requests (${activeStaffRequests.length})',
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: _darkGreen,
          ),
        ),
        const SizedBox(height: 10),
        for (final req in activeStaffRequests)
          _buildStaffRequestCard(req, isActive: true),
      ],
      if (recentStaffRequests.isNotEmpty) ...[
        const SizedBox(height: 8),
        Text(
          'Committee Recent History (Last 7 Days · ${recentStaffRequests.length})',
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: Color(0xFF374151),
          ),
        ),
        const SizedBox(height: 10),
        for (final req in recentStaffRequests)
          _buildStaffRequestCard(req, isActive: false),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final activeRequests = _requests
        .where((r) => const {'pending', 'code_issued'}.contains(r['status']))
        .toList();
    final recentRequests = _requests
        .where((r) => !const {'pending', 'code_issued'}.contains(r['status']))
        .toList();

    final activeStaffRequests = _staffRequests
        .where((r) => const {'pending', 'code_issued'}.contains(r['status']))
        .toList();
    final recentStaffRequests = _staffRequests
        .where((r) => !const {'pending', 'code_issued'}.contains(r['status']))
        .toList();

    final bothFailed = widget.isAdmin
        ? (_error != null && _staffError != null)
        : _error != null;

    return Scaffold(
      backgroundColor: const Color(0xFFF9FAFB),
      appBar: AppBar(
        toolbarHeight: 68,
        backgroundColor: _green,
        foregroundColor: Colors.white,
        leading: widget.onBack != null
            ? IconButton(
                tooltip: 'Back to overview',
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: widget.onBack,
              )
            : null,
        title: const Text(
          'Password Reset Requests',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
        actions: [
          IconButton(
            key: const ValueKey('staff_reset_requests_refresh_button'),
            tooltip: 'Refresh requests',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loading || _mutating ? null : _loadRequests,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: _green))
          : bothFailed
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.error_outline_rounded,
                      size: 40,
                      color: Color(0xFFC62828),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      _error ?? _staffError ?? 'Failed to load requests.',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 14),
                    ElevatedButton(
                      onPressed: _loadRequests,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _green,
                        foregroundColor: Colors.white,
                      ),
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            )
          : RefreshIndicator(
              color: _green,
              onRefresh: _loadRequests,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 860),
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      if (_mutating) const LinearProgressIndicator(),
                      if (widget.isAdmin)
                        _buildFilterBar(
                          residentActiveCount: activeRequests.length,
                          committeeActiveCount: activeStaffRequests.length,
                        ),
                      if (!widget.isAdmin) ...[
                        if (_requests.isEmpty)
                          _buildEmptyState(
                            title: 'No password reset requests',
                            subtitle:
                                'Resident reset requests and recent 7-day history will appear here.',
                          )
                        else
                          ..._buildResidentSectionWidgets(
                            activeRequests: activeRequests,
                            recentRequests: recentRequests,
                            showSectionHeader: false,
                          ),
                      ] else if (_filter == 'committee') ...[
                        if (_staffError != null)
                          _buildInlineErrorBanner(_staffError!)
                        else if (_staffRequests.isEmpty)
                          _buildEmptyState(
                            title: 'No committee password reset requests',
                            subtitle:
                                'Committee reset requests and recent 7-day history will appear here.',
                          )
                        else
                          ..._buildStaffSectionWidgets(
                            activeStaffRequests: activeStaffRequests,
                            recentStaffRequests: recentStaffRequests,
                            showSectionHeader: false,
                          ),
                      ] else if (_filter == 'residents') ...[
                        if (_error != null)
                          _buildInlineErrorBanner(_error!)
                        else if (_requests.isEmpty)
                          _buildEmptyState(
                            title: 'No resident password reset requests',
                            subtitle:
                                'Resident reset requests and recent 7-day history will appear here.',
                          )
                        else
                          ..._buildResidentSectionWidgets(
                            activeRequests: activeRequests,
                            recentRequests: recentRequests,
                            showSectionHeader: false,
                          ),
                      ] else ...[
                        if (_error == null &&
                            _staffError == null &&
                            _requests.isEmpty &&
                            _staffRequests.isEmpty)
                          _buildEmptyState(
                            title: 'No password reset requests',
                            subtitle:
                                'Resident and committee reset requests and recent 7-day history will appear here.',
                          )
                        else ...[
                          if (_staffError != null)
                            _buildInlineErrorBanner(_staffError!)
                          else if (_staffRequests.isNotEmpty) ...[
                            ..._buildStaffSectionWidgets(
                              activeStaffRequests: activeStaffRequests,
                              recentStaffRequests: recentStaffRequests,
                              showSectionHeader: true,
                            ),
                            if (_requests.isNotEmpty || _error != null)
                              const SizedBox(height: 16),
                          ],
                          if (_error != null)
                            _buildInlineErrorBanner(_error!)
                          else if (_requests.isNotEmpty)
                            ..._buildResidentSectionWidgets(
                              activeRequests: activeRequests,
                              recentRequests: recentRequests,
                              showSectionHeader: true,
                            ),
                        ],
                      ],
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}
