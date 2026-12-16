import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'staff_password_reset_requests_page.dart';

class _CommitteeAccountApi {
  static final _client = Supabase.instance.client;

  static Future<Map<String, dynamic>> call(
    String action, {
    Map<String, dynamic> values = const {},
  }) async {
    if (StaffCommitteeAccountsPage.testApiHandler != null) {
      return StaffCommitteeAccountsPage.testApiHandler!(action, values);
    }
    late final FunctionResponse response;
    try {
      response = await _client.functions.invoke(
        'manage-committee-members',
        body: {'action': action, ...values},
      );
    } on FunctionException catch (error) {
      final details = error.details;
      if (details is Map && details['error'] is String) {
        throw Exception(details['error'] as String);
      }
      throw Exception('The secure account service could not be reached.');
    }
    final data = response.data;
    if (response.status < 200 || response.status >= 300) {
      throw Exception(
        data is Map && data['error'] is String
            ? data['error'] as String
            : 'The request could not be completed.',
      );
    }
    if (data is! Map) {
      throw Exception('The server returned an invalid response.');
    }
    return Map<String, dynamic>.from(data);
  }
}

String _accountError(Object error) =>
    error.toString().replaceFirst('Exception: ', '');

@visibleForTesting
String? normalizeStaffPhone(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) return null;
  // Reject numbers containing letters or invalid characters (allow only digits, whitespace, +, -, (, ))
  if (RegExp(r'[^\d\s+\-()]').hasMatch(trimmed)) return null;

  final digits = trimmed.replaceAll(RegExp(r'\D'), '');
  String? candidate;
  if (digits.length == 10) {
    candidate = digits;
  } else if (digits.length == 11 && digits.startsWith('0')) {
    candidate = digits.substring(1);
  } else if (digits.length == 12 && digits.startsWith('91')) {
    candidate = digits.substring(2);
  } else if (digits.length == 13 && digits.startsWith('091')) {
    candidate = digits.substring(3);
  } else {
    return null;
  }

  if (RegExp(r'^[6-9][0-9]{9}$').hasMatch(candidate)) {
    return candidate;
  }
  return null;
}

String? _normalizeStaffPhone(String value) => normalizeStaffPhone(value);

Map<String, dynamic> _accountMap(Object? value) =>
    value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};

class StaffCommitteeAccountsPage extends StatelessWidget {
  const StaffCommitteeAccountsPage({
    super.key,
    required this.isAdmin,
    required this.onBack,
  });

  final bool isAdmin;
  final VoidCallback onBack;

  @visibleForTesting
  static Future<Map<String, dynamic>> Function(
    String action,
    Map<String, dynamic> values,
  )?
  testApiHandler;

  @visibleForTesting
  static String? testCurrentUserId;

  @override
  Widget build(BuildContext context) {
    return _CommitteeAccountsView(isAdmin: isAdmin, onBack: onBack);
  }
}

class _CommitteeAccountsView extends StatefulWidget {
  const _CommitteeAccountsView({required this.isAdmin, required this.onBack});

  final bool isAdmin;
  final VoidCallback onBack;

  @override
  State<_CommitteeAccountsView> createState() => _CommitteeAccountsViewState();
}

class _CommitteeAccountsViewState extends State<_CommitteeAccountsView> {
  static const _green = Color(0xFF2E7D32);
  final _searchController = TextEditingController();
  Timer? _debounce;
  List<Map<String, dynamic>> _accounts = [];
  List<Map<String, dynamic>> _pendingCleanups = [];
  List<Map<String, dynamic>> _staffResetRequests = [];
  bool _loadingStaffResetRequests = false;
  String? _staffResetRequestsError;
  int _total = 0;
  int _offset = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _creating = false;
  bool _actionBusy = false;
  String? _error;
  int _sequence = 0;
  static const _pageSize = 50;

  @override
  void initState() {
    super.initState();
    _loadAccounts(reset: true);
    if (widget.isAdmin) {
      _loadStaffResetRequests();
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadAccounts({required bool reset}) async {
    final sequence = ++_sequence;
    if (reset) {
      setState(() {
        _loading = true;
        _error = null;
        _offset = 0;
      });
    } else {
      setState(() => _loadingMore = true);
    }
    try {
      final response = await _CommitteeAccountApi.call(
        'list',
        values: {
          'search': _searchController.text.trim(),
          'offset': reset ? 0 : _offset,
          'limit': _pageSize,
        },
      );
      if (sequence != _sequence) return;
      final rows = (response['members'] as List? ?? const [])
          .map(_accountMap)
          .toList();
      final pending = (response['pending_cleanups'] as List? ?? const [])
          .map(_accountMap)
          .toList();
      if (!mounted) return;
      setState(() {
        _accounts = reset ? rows : [..._accounts, ...rows];
        _pendingCleanups = pending;
        _total = response['total'] is int ? response['total'] as int : 0;
        _offset = _accounts.length;
        _error = null;
      });
    } catch (error) {
      if (sequence != _sequence || !mounted) return;
      setState(() => _error = _accountError(error));
    } finally {
      if (sequence == _sequence && mounted) {
        setState(() {
          _loading = false;
          _loadingMore = false;
        });
      }
    }
  }

  Future<void> _createAccount() async {
    final credentials = await showDialog<Map<String, String>>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const _CreateCommitteeAccountDialog(),
    );
    if (credentials == null || !mounted) return;

    setState(() => _creating = true);
    try {
      final response = await _CommitteeAccountApi.call(
        'create',
        values: {
          'name': credentials['name'],
          'phone_number': credentials['phone'],
        },
      );
      if (!mounted) return;
      setState(() => _creating = false);

      final isExistingAccount = response['is_existing_account'] == true;
      if (isExistingAccount) {
        await _showExistingAccountLinked(
          context,
          name: credentials['name'] ?? '',
          phone: credentials['phone'] ?? '',
          message: response['message'] as String?,
        );
      } else {
        final password = response['temporary_password'];
        if (password is! String || password.isEmpty) {
          throw Exception(
            'Account was created, but the temporary password was not returned. Contact an administrator.',
          );
        }
        await _showTemporaryPassword(
          context,
          title: 'Committee account created',
          password: password,
        );
      }
      if (mounted) _loadAccounts(reset: true);
    } catch (error) {
      if (!mounted) return;
      _showMessage(_accountError(error), isError: true);
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  Future<void> _editAccount(Map<String, dynamic> account) async {
    final changes = await showDialog<Map<String, String>>(
      context: context,
      builder: (_) => _EditCommitteeAccountDialog(account: account),
    );
    if (changes == null || changes.isEmpty || !mounted) return;
    setState(() => _actionBusy = true);
    try {
      await _CommitteeAccountApi.call(
        'update',
        values: {'target_id': account['id'].toString(), ...changes},
      );
      if (!mounted) return;
      _showMessage('Committee account details updated');
      await _loadAccounts(reset: true);
    } catch (error) {
      if (!mounted) return;
      _showMessage(_accountError(error), isError: true);
      await _loadAccounts(reset: true);
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<bool> _confirm({
    required String title,
    required String message,
    required String action,
  }) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
          ),
          title: Text(
            title,
            style: const TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: Color(0xFF111827),
            ),
          ),
          content: Text(
            message,
            style: const TextStyle(
              fontSize: 13.5,
              color: Color(0xFF4B5563),
              height: 1.45,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              style: TextButton.styleFrom(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(30),
                ),
              ),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: _green,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(30),
                ),
              ),
              onPressed: () => Navigator.pop(context, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _confirmRemove(Map<String, dynamic> account) async {
    final hasHousehold = account['has_household_account'] == true;
    final String title;
    final String message;
    final String actionLabel;

    if (hasHousehold) {
      title = 'Remove Committee Access?';
      message =
          'Committee access will be removed immediately for this member.\n\n'
          'Their household account mapping, household records, family data, and phone identity mapping will be preserved.\n\n'
          'Their existing sign-in status and any account ban status will remain unchanged. This action does not unban the account or guarantee that sign-in is currently available.';
      actionLabel = 'Remove committee access';
    } else {
      title = 'Permanently Remove Committee Member?';
      message =
          'This committee member will be permanently deleted.\n\n'
          'Their associated authentication account will also be deleted via backend cleanup. If authentication cleanup cannot be completed immediately, it will remain pending and retryable.';
      actionLabel = 'Remove permanently';
    }

    final confirmed = await _confirm(
      title: title,
      message: message,
      action: actionLabel,
    );
    if (!confirmed || !mounted) return;
    await _removeAccount(account);
  }

  Future<void> _removeAccount(Map<String, dynamic> account) async {
    setState(() => _actionBusy = true);
    try {
      final response = await _CommitteeAccountApi.call(
        'remove',
        values: {'target_id': account['id'].toString()},
      );
      if (!mounted) return;
      final message = response['message'] as String? ??
          'Committee member removed successfully.';
      _showMessage(message);
    } catch (error) {
      if (!mounted) return;
      _showMessage(_accountError(error), isError: true);
    } finally {
      if (mounted) {
        setState(() => _actionBusy = false);
        await _loadAccounts(reset: true);
        if (widget.isAdmin) {
          await _loadStaffResetRequests();
        }
      }
    }
  }

  Future<void> _loadStaffResetRequests() async {
    if (!widget.isAdmin) return;
    if (mounted) {
      setState(() {
        _loadingStaffResetRequests = true;
        _staffResetRequestsError = null;
      });
    }
    try {
      final res = await _CommitteeAccountApi.call(
        'list_staff_password_reset_requests',
      );
      if (!mounted) return;
      final rawList = res['requests'];
      final parsed = rawList is List
          ? rawList.map(_accountMap).toList()
          : <Map<String, dynamic>>[];
      setState(() {
        _staffResetRequests = parsed;
        _staffResetRequestsError = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _staffResetRequestsError = _accountError(error));
    } finally {
      if (mounted) setState(() => _loadingStaffResetRequests = false);
    }
  }

  Future<void> _issueStaffResetCode({
    String? requestId,
    Map<String, dynamic>? account,
    String? memberName,
    String? phone,
  }) async {
    if (!widget.isAdmin || _actionBusy || _creating) return;

    if (account != null) {
      final hasHousehold = account['has_household_account'] == true;
      final cleanName = account['name']?.toString().trim() ?? 'this member';
      final cleanPhone = account['phone_number']?.toString().trim() ?? '';
      final targetDesc = cleanPhone.isNotEmpty
          ? '$cleanName ($cleanPhone)'
          : cleanName;
      final message = hasHousehold
          ? 'Issue a 6-digit password reset code for $targetDesc?\n\n'
                'This member also has a linked household account. Resetting their password will update their sign-in password for both Committee and Household portals.'
          : 'Issue a 6-digit password reset code for $targetDesc? Any previously active code will be replaced.';
      final confirmed = await _confirm(
        title: 'Issue Committee Reset Code?',
        message: message,
        action: 'Issue Reset Code',
      );
      if (!confirmed || !mounted) return;
    }

    setState(() => _actionBusy = true);
    try {
      final payload = <String, dynamic>{
        if (requestId != null && requestId.isNotEmpty) 'request_id': requestId,
        if (account != null) 'committee_member_id': account['id'].toString(),
      };
      final result = await _CommitteeAccountApi.call(
        'issue_staff_password_reset_code',
        values: payload,
      );
      if (!mounted) return;
      setState(() => _actionBusy = false);
      await showResetCodeGeneratedDialog(
        context,
        isStaffReset: true,
        resetCode: result['reset_code']?.toString() ?? '',
        residentName:
            result['member_name']?.toString() ??
            memberName ??
            account?['name']?.toString(),
        phone:
            result['phone']?.toString() ??
            phone ??
            account?['phone_number']?.toString(),
        codeExpiresAt: result['code_expires_at']?.toString(),
      );
      if (mounted) await _loadStaffResetRequests();
    } catch (error) {
      if (!mounted) return;
      _showMessage(_accountError(error), isError: true);
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _cancelStaffResetRequest(Map<String, dynamic> req) async {
    if (!widget.isAdmin || _actionBusy || _creating) return;
    final requestId = req['id']?.toString() ?? '';
    if (requestId.isEmpty) return;

    final memberName = req['member_name']?.toString().trim() ?? 'this member';
    final confirmed = await _confirm(
      title: 'Cancel Committee Reset Request?',
      message:
          'Cancel the password reset request for $memberName? Any issued 6-digit code will immediately become invalid.',
      action: 'Cancel Request',
    );
    if (!confirmed || !mounted) return;

    setState(() => _actionBusy = true);
    try {
      await _CommitteeAccountApi.call(
        'cancel_staff_password_reset_request',
        values: {'request_id': requestId},
      );
      if (!mounted) return;
      _showMessage('Committee password reset request cancelled.');
      await _loadStaffResetRequests();
    } catch (error) {
      if (!mounted) return;
      _showMessage(_accountError(error), isError: true);
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  String _formatStaffResetTime(String? rawIso) {
    if (rawIso == null || rawIso.trim().isEmpty) return '';
    final parsed = DateTime.tryParse(rawIso.trim());
    if (parsed == null) return rawIso.trim();
    final local = parsed.toLocal();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  String _formatStaffResetDateTime(String? rawIso) {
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

  Widget _staffResetStatusChip(String status, String? codeExpiresAt) {
    final normalized = status.trim().toLowerCase();
    final (label, bg, fg) = switch (normalized) {
      'pending' => (
        'Pending Approval',
        const Color(0xFFFFFBEB),
        const Color(0xFF92400E),
      ),
      'code_issued' => (
        codeExpiresAt != null && _formatStaffResetTime(codeExpiresAt).isNotEmpty
            ? 'Code Issued · Exp ${_formatStaffResetTime(codeExpiresAt)}'
            : 'Code Issued',
        const Color(0xFFE8F5E9),
        const Color(0xFF1B5E20),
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

  Widget _buildStaffResetRequestsSection() {
    if (!widget.isAdmin) return const SizedBox.shrink();

    final activeRequests = _staffResetRequests
        .where((r) => const {'pending', 'code_issued'}.contains(r['status']))
        .toList();
    final recentRequests = _staffResetRequests
        .where((r) => !const {'pending', 'code_issued'}.contains(r['status']))
        .toList();

    return Container(
      key: const ValueKey('admin_staff_reset_requests_section'),
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFE5E7EB)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0A000000),
            blurRadius: 12,
            offset: Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: const Color(0xFFE8F5E9),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.key_rounded, color: _green, size: 18),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      activeRequests.isNotEmpty
                          ? 'Committee Password Reset Requests (${activeRequests.length} active)'
                          : 'Committee Password Reset Requests',
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF111827),
                      ),
                    ),
                    const Text(
                      'Admin-only 6-digit recovery codes for Committee Members',
                      style: TextStyle(fontSize: 12, color: Color(0xFF6B7280)),
                    ),
                  ],
                ),
              ),
              IconButton(
                key: const ValueKey('admin_staff_reset_refresh_button'),
                tooltip: 'Refresh committee reset requests',
                onPressed: _loadingStaffResetRequests || _actionBusy
                    ? null
                    : _loadStaffResetRequests,
                icon: _loadingStaffResetRequests
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: _green,
                        ),
                      )
                    : const Icon(Icons.refresh_rounded, size: 20),
              ),
            ],
          ),
          if (_staffResetRequestsError != null) ...[
            const SizedBox(height: 10),
            _AccountError(message: _staffResetRequestsError!),
          ] else if (activeRequests.isEmpty && recentRequests.isEmpty) ...[
            const SizedBox(height: 10),
            const Text(
              'No pending or recent committee password reset requests.',
              style: TextStyle(fontSize: 12.5, color: Color(0xFF6B7280)),
            ),
          ] else ...[
            if (activeRequests.isNotEmpty) ...[
              const SizedBox(height: 12),
              for (final req in activeRequests)
                _buildStaffResetRequestRow(req, isActive: true),
            ],
            if (recentRequests.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                'Recent History (Last 7 Days · ${recentRequests.length})',
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF4B5563),
                ),
              ),
              const SizedBox(height: 6),
              for (final req in recentRequests)
                _buildStaffResetRequestRow(req, isActive: false),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildStaffResetRequestRow(
    Map<String, dynamic> req, {
    required bool isActive,
  }) {
    final id = req['id']?.toString() ?? '';
    final name = req['member_name']?.toString().trim() ?? 'Committee Member';
    final phone = req['phone']?.toString().trim() ?? '';
    final status = req['status']?.toString() ?? 'pending';
    final requestedAt = _formatStaffResetDateTime(
      req['requested_at']?.toString(),
    );
    final codeExpiresAt = req['code_expires_at']?.toString();

    return Container(
      key: ValueKey('staff_reset_req_item_$id'),
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFF9FAFB),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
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
                phone.isNotEmpty ? '$name · $phone' : name,
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF111827),
                ),
              ),
              _staffResetStatusChip(status, codeExpiresAt),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Requested: $requestedAt',
            style: const TextStyle(fontSize: 12, color: Color(0xFF6B7280)),
          ),
          if (isActive) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (status == 'pending')
                  FilledButton.icon(
                    key: ValueKey('issue_staff_reset_code_btn_$id'),
                    onPressed: _actionBusy || _creating
                        ? null
                        : () => _issueStaffResetCode(
                            requestId: id,
                            memberName: name,
                            phone: phone,
                          ),
                    icon: const Icon(Icons.key_rounded, size: 16),
                    label: const Text('Generate 6-Digit Code'),
                    style: FilledButton.styleFrom(
                      backgroundColor: _green,
                      foregroundColor: Colors.white,
                    ),
                  )
                else
                  OutlinedButton.icon(
                    key: ValueKey('issue_staff_reset_code_btn_$id'),
                    onPressed: _actionBusy || _creating
                        ? null
                        : () => _issueStaffResetCode(
                            requestId: id,
                            memberName: name,
                            phone: phone,
                          ),
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('Generate New Code'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: _green,
                      side: const BorderSide(color: _green),
                    ),
                  ),
                TextButton.icon(
                  key: ValueKey('cancel_staff_reset_request_btn_$id'),
                  onPressed: _actionBusy || _creating
                      ? null
                      : () => _cancelStaffResetRequest(req),
                  icon: const Icon(Icons.close_rounded, size: 16),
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
    );
  }

  Future<void> _retryCleanup({
    required String reason,
    required String committeeMemberId,
    required String cleanupJobId,
  }) async {
    final isClaimCompensation = reason == 'claim_compensation';
    final Map<String, dynamic> values;
    if (isClaimCompensation) {
      if (cleanupJobId.isEmpty) return;
      values = {'cleanup_job_id': cleanupJobId};
    } else {
      if (committeeMemberId.isEmpty) return;
      values = {'committee_member_id': committeeMemberId};
    }

    setState(() => _actionBusy = true);
    try {
      final response = await _CommitteeAccountApi.call(
        'retry_auth_cleanup',
        values: values,
      );
      if (!mounted) return;
      final message = response['message'] as String? ??
          'Auth cleanup completed successfully.';
      _showMessage(message);
    } catch (error) {
      if (!mounted) return;
      _showMessage(_accountError(error), isError: true);
    } finally {
      if (mounted) {
        setState(() => _actionBusy = false);
        await _loadAccounts(reset: true);
        if (widget.isAdmin) {
          await _loadStaffResetRequests();
        }
      }
    }
  }

  Widget _buildPendingCleanupsSection() {
    if (_pendingCleanups.isEmpty) return const SizedBox.shrink();
    final hasCommitteeCleanups = _pendingCleanups.any(
      (cleanup) => cleanup['reason']?.toString() != 'claim_compensation',
    );
    final hasRegistrationCleanups = _pendingCleanups.any(
      (cleanup) => cleanup['reason']?.toString() == 'claim_compensation',
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: const Color(0xFFFFF3E0),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFFFB74D)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.warning_amber_rounded,
                  color: Color(0xFFE65100),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Pending Authentication Cleanups (${_pendingCleanups.length})',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFFE65100),
                    ),
                  ),
                ),
              ],
            ),
            if (hasCommitteeCleanups) ...[
              const SizedBox(height: 6),
              const Text(
                'Committee access has been removed, but Auth account cleanup still requires completion.',
                style: TextStyle(fontSize: 13, color: Color(0xFF5D4037)),
              ),
            ],
            if (hasRegistrationCleanups) ...[
              const SizedBox(height: 6),
              const Text(
                'Failed registration compensation cleanup still requires completion for unlinked Auth accounts.',
                style: TextStyle(fontSize: 13, color: Color(0xFF5D4037)),
              ),
            ],
            const SizedBox(height: 12),
            for (var i = 0; i < _pendingCleanups.length; i++) ...[
              if (i > 0) const Divider(height: 16),
              _buildPendingCleanupCard(_pendingCleanups[i], i + 1),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildPendingCleanupCard(Map<String, dynamic> cleanup, int index) {
    final status = cleanup['status']?.toString() ?? 'pending';
    final attempts = cleanup['attempts']?.toString() ?? '0';
    final lastAttempt = cleanup['last_attempt_at']?.toString();
    final reason = cleanup['reason']?.toString() ?? 'committee_removal';
    final committeeMemberId =
        cleanup['committee_member_id']?.toString() ?? '';
    final cleanupJobId = cleanup['id']?.toString() ?? '';
    final isClaimCompensation = reason == 'claim_compensation';
    final canRetry = isClaimCompensation
        ? cleanupJobId.isNotEmpty
        : committeeMemberId.isNotEmpty;

    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Job #$index • Status: $status • Attempts: $attempts',
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
              if (isClaimCompensation) ...[
                const SizedBox(height: 2),
                const Text(
                  'Type: Registration compensation cleanup',
                  style: TextStyle(fontSize: 12, color: Color(0xFF5D4037)),
                ),
              ],
              if (lastAttempt != null && lastAttempt.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  'Last attempt: $lastAttempt',
                  style: const TextStyle(fontSize: 12, color: Colors.black54),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(width: 8),
        OutlinedButton.icon(
          onPressed: (_actionBusy || _creating || !canRetry)
              ? null
              : () => _retryCleanup(
                  reason: reason,
                  committeeMemberId: committeeMemberId,
                  cleanupJobId: cleanupJobId,
                ),
          icon: const Icon(Icons.refresh, size: 16),
          label: const Text('Retry Cleanup'),
          style: OutlinedButton.styleFrom(
            foregroundColor: const Color(0xFFE65100),
            side: const BorderSide(color: Color(0xFFFFB74D)),
          ),
        ),
      ],
    );
  }

  Future<void> _resetPassword(Map<String, dynamic> account) async {
    final hasHousehold = account['has_household_account'] == true;
    final message = hasHousehold
        ? 'Warning: This member also has a linked household account. Resetting their password will change the sign-in password for both their Committee and Household portal access.\n\nA new temporary password will replace this member’s current password. Share it securely.'
        : 'A new temporary password will replace this member’s current password. Share it securely.';
    final confirmed = await _confirm(
      title: 'Reset password?',
      message: message,
      action: 'Reset password',
    );
    if (!confirmed || !mounted) return;
    setState(() => _actionBusy = true);
    try {
      final response = await _CommitteeAccountApi.call(
        'reset_password',
        values: {'target_id': account['id'].toString()},
      );
      if (!mounted) return;
      final password = response['temporary_password'];
      if (password is! String || password.isEmpty) {
        throw Exception(
          'Password reset completed but no temporary password was returned.',
        );
      }
      setState(() => _actionBusy = false);
      await _showTemporaryPassword(
        context,
        title: 'Temporary password',
        password: password,
      );
    } catch (error) {
      if (!mounted) return;
      _showMessage(_accountError(error), isError: true);
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _showTemporaryPassword(
    BuildContext context, {
    required String title,
    required String password,
  }) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        title: Text(
          title,
          style: const TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: Color(0xFF111827),
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'This password is shown once. Copy it and provide it to the member securely. It will not be stored by this screen.',
              style: TextStyle(fontSize: 13.5, color: Color(0xFF4B5563)),
            ),
            const SizedBox(height: 16),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: const Color(0xFFF9FAFB),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFFE5E7EB)),
              ),
              child: SelectableText(
                password,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  fontFamily: 'monospace',
                  fontWeight: FontWeight.w700,
                  color: const Color(0xFF111827),
                ),
              ),
            ),
          ],
        ),
        actions: [
          OutlinedButton(
            style: OutlinedButton.styleFrom(
              foregroundColor: _green,
              side: const BorderSide(color: _green),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(30),
              ),
            ),
            onPressed: () async {
              try {
                await Clipboard.setData(ClipboardData(text: password));
                if (!dialogContext.mounted) return;
                ScaffoldMessenger.of(dialogContext).showSnackBar(
                  const SnackBar(content: Text('Password copied successfully')),
                );
              } on PlatformException {
                if (!dialogContext.mounted) return;
                ScaffoldMessenger.of(dialogContext).showSnackBar(
                  const SnackBar(content: Text('Could not copy password')),
                );
              } on MissingPluginException {
                if (!dialogContext.mounted) return;
                ScaffoldMessenger.of(dialogContext).showSnackBar(
                  const SnackBar(content: Text('Could not copy password')),
                );
              }
            },
            child: const Text('Copy'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: _green,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(30),
              ),
            ),
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  Future<void> _showExistingAccountLinked(
    BuildContext context, {
    required String name,
    required String phone,
    String? message,
  }) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        title: const Row(
          children: [
            Icon(Icons.link_rounded, color: _green),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Committee Access Granted',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Committee access has been successfully granted to the existing resident account for $name ($phone).',
              style: const TextStyle(
                fontWeight: FontWeight.w600,
                color: Color(0xFF111827),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              message ??
                  'The member must continue using their existing mobile number and password.',
              style: const TextStyle(color: Color(0xFF4B5563), fontSize: 13.5),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFF0FDF4),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFFBBF7D0)),
              ),
              child: const Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.info_outline_rounded, size: 20, color: _green),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'No temporary password was generated. The member must continue using their existing mobile number and password to sign in.',
                      style: TextStyle(fontSize: 13, color: Color(0xFF1B5E20)),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: _green,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(30),
              ),
            ),
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  void _showMessage(String message, {bool isError = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? Theme.of(context).colorScheme.error : _green,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF9FAFB),
      appBar: AppBar(
        toolbarHeight: 68,
        title: const Text(
          'Committee accounts',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        leading: IconButton(
          tooltip: 'Back to dashboard',
          onPressed: widget.onBack,
          icon: const Icon(Icons.arrow_back_rounded),
        ),
        backgroundColor: _green,
        foregroundColor: Colors.white,
        elevation: 0,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.only(
            bottomLeft: Radius.circular(18),
            bottomRight: Radius.circular(18),
          ),
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh accounts',
            onPressed: _loading
                ? null
                : () {
                    _loadAccounts(reset: true);
                    if (widget.isAdmin) _loadStaffResetRequests();
                  },
            icon: const Icon(Icons.refresh_rounded),
          ),
          const SizedBox(width: 8),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _creating || _actionBusy ? null : _createAccount,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(30)),
        elevation: 2,
        icon: _creating
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              )
            : const Icon(Icons.person_add_alt_1_rounded, size: 20),
        label: Text(
          _creating ? 'Creating…' : 'Create account',
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        backgroundColor: _green,
        foregroundColor: Colors.white,
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1000),
          child: Column(
            children: [
              if (_actionBusy || _creating)
                const LinearProgressIndicator(color: _green),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
                child: Container(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x0A000000),
                        blurRadius: 12,
                        offset: Offset(0, 3),
                      ),
                    ],
                  ),
                  child: TextField(
                    controller: _searchController,
                    style: const TextStyle(
                      fontSize: 14,
                      color: Color(0xFF111827),
                    ),
                    onChanged: (_) {
                      setState(() {});
                      _debounce?.cancel();
                      _debounce = Timer(
                        const Duration(milliseconds: 350),
                        () => _loadAccounts(reset: true),
                      );
                    },
                    decoration: InputDecoration(
                      hintText: 'Search by name or phone',
                      hintStyle: const TextStyle(
                        color: Color(0xFF9CA3AF),
                        fontSize: 13.5,
                      ),
                      prefixIcon: const Icon(
                        Icons.search_rounded,
                        color: _green,
                        size: 20,
                      ),
                      suffixIcon: _searchController.text.isEmpty
                          ? null
                          : IconButton(
                              onPressed: () {
                                _searchController.clear();
                                _loadAccounts(reset: true);
                              },
                              icon: const Icon(
                                Icons.clear_rounded,
                                size: 18,
                                color: Color(0xFF6B7280),
                              ),
                            ),
                      filled: true,
                      fillColor: Colors.white,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 14,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: const BorderSide(color: _green, width: 1.6),
                      ),
                    ),
                  ),
                ),
              ),
              Expanded(child: _buildAccountList()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAccountList() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null && _accounts.isEmpty && !widget.isAdmin) {
      return _AccountState(
        title: 'Could not load committee accounts',
        message: _error!,
        actionLabel: 'Try again',
        onAction: () => _loadAccounts(reset: true),
      );
    }

    return RefreshIndicator(
      onRefresh: () async {
        await _loadAccounts(reset: true);
        if (widget.isAdmin) await _loadStaffResetRequests();
      },
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 100),
        children: [
          if (_pendingCleanups.isNotEmpty) _buildPendingCleanupsSection(),
          if (widget.isAdmin) _buildStaffResetRequestsSection(),
          if (_error != null && _accounts.isEmpty)
            _AccountState(
              title: 'Could not load committee accounts',
              message: _error!,
              actionLabel: 'Try again',
              onAction: () => _loadAccounts(reset: true),
            )
          else if (_accounts.isEmpty)
            _AccountState(
              title: 'No committee accounts found',
              message: _searchController.text.trim().isEmpty
                  ? 'Create the first Committee Member account.'
                  : 'Try a different name or phone number.',
              actionLabel: _searchController.text.trim().isEmpty
                  ? 'Create account'
                  : 'Clear search',
              onAction: _searchController.text.trim().isEmpty
                  ? _createAccount
                  : () {
                      _searchController.clear();
                      _loadAccounts(reset: true);
                    },
            )
          else ...[
            if (_error != null) _AccountError(message: _error!),
            for (var index = 0; index < _accounts.length; index++) ...[
              if (index > 0) const SizedBox(height: 10),
              _AccountCard(
                account: _accounts[index],
                isAdmin: widget.isAdmin,
                currentUserId: StaffCommitteeAccountsPage.testCurrentUserId ??
                    Supabase.instance.client.auth.currentUser?.id,
                actionsEnabled: !_actionBusy && !_creating,
                onEdit: () => _editAccount(_accounts[index]),
                onResetPassword: () => _resetPassword(_accounts[index]),
                onIssueStaffResetCode: widget.isAdmin
                    ? () => _issueStaffResetCode(account: _accounts[index])
                    : null,
                onRemove: () => _confirmRemove(_accounts[index]),
              ),
            ],
            if (_accounts.length < _total)
              Center(
                child: TextButton(
                  onPressed: _loadingMore
                      ? null
                      : () => _loadAccounts(reset: false),
                  child: _loadingMore
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Load more accounts'),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class _AccountCard extends StatelessWidget {
  const _AccountCard({
    required this.account,
    required this.isAdmin,
    required this.currentUserId,
    required this.actionsEnabled,
    required this.onEdit,
    required this.onResetPassword,
    this.onIssueStaffResetCode,
    required this.onRemove,
  });

  final Map<String, dynamic> account;
  final bool isAdmin;
  final String? currentUserId;
  final bool actionsEnabled;
  final VoidCallback onEdit;
  final VoidCallback onResetPassword;
  final VoidCallback? onIssueStaffResetCode;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final isSelf = account['user_id'] == currentUserId;
    final hasHousehold = account['has_household_account'] == true;
    final isActiveCommitteeMember =
        (account['role']?.toString() ?? 'committee') == 'committee' &&
        account['is_active'] != false;
    const green = Color(0xFF2E7D32);

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFE5E7EB)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0A000000),
            blurRadius: 14,
            offset: Offset(0, 3),
          ),
        ],
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          collapsedShape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          leading: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: const Color(0xFFE8F5E9),
              borderRadius: BorderRadius.circular(14),
            ),
            child: const Icon(Icons.person_outline_rounded, color: green),
          ),
          title: Text(
            account['name']?.toString() ?? 'Unnamed member',
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 15,
              color: Color(0xFF111827),
            ),
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '${account['phone_number'] ?? ''} • Committee Member${hasHousehold ? ' • Linked Household' : ''}',
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: Color(0xFF6B7280),
                  ),
                ),
              ],
            ),
          ),
          childrenPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          children: [
            const Divider(height: 1, color: Color(0xFFF3F4F6)),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: actionsEnabled ? onEdit : null,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: green,
                    side: const BorderSide(color: green),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(30),
                    ),
                  ),
                  icon: const Icon(Icons.edit_outlined, size: 17),
                  label: const Text('Edit details'),
                ),
                if (!isSelf) ...[
                  if (isAdmin &&
                      isActiveCommitteeMember &&
                      onIssueStaffResetCode != null)
                    OutlinedButton.icon(
                      key: ValueKey(
                        'admin_issue_staff_reset_code_button_${account['id']}',
                      ),
                      onPressed: actionsEnabled ? onIssueStaffResetCode : null,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: green,
                        side: const BorderSide(color: green),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(30),
                        ),
                      ),
                      icon: const Icon(Icons.key_rounded, size: 17),
                      label: const Text('Issue Reset Code'),
                    ),
                  OutlinedButton.icon(
                    onPressed: actionsEnabled ? onResetPassword : null,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF374151),
                      side: const BorderSide(color: Color(0xFFD1D5DB)),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(30),
                      ),
                    ),
                    icon: const Icon(Icons.password_rounded, size: 17),
                    label: const Text('Reset password'),
                  ),
                  OutlinedButton.icon(
                    onPressed: actionsEnabled ? onRemove : null,
                    icon: const Icon(Icons.person_remove_outlined, size: 17),
                    label: const Text('Remove'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFFDC2626),
                      side: const BorderSide(color: Color(0xFFFCA5A5)),
                      backgroundColor: const Color(0xFFFEF2F2),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(30),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _CreateCommitteeAccountDialog extends StatefulWidget {
  const _CreateCommitteeAccountDialog();

  @override
  State<_CreateCommitteeAccountDialog> createState() =>
      _CreateCommitteeAccountDialogState();
}

class _CreateCommitteeAccountDialogState
    extends State<_CreateCommitteeAccountDialog> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _phone = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    final phone = _normalizeStaffPhone(_phone.text);
    if (phone == null) return;
    Navigator.pop(context, {'name': _name.text.trim(), 'phone': phone});
  }

  @override
  Widget build(BuildContext context) {
    const green = Color(0xFF2E7D32);
    return Dialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      child: SizedBox(
        width: 420,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 22, 22, 20),
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: const Color(0xFFE8F5E9),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.person_add_alt_1_rounded,
                        color: green,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Text(
                        'Create Committee Member',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF111827),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                const Padding(
                  padding: EdgeInsets.only(bottom: 6),
                  child: Text(
                    'Full name *',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF374151),
                    ),
                  ),
                ),
                TextFormField(
                  controller: _name,
                  autofocus: true,
                  textCapitalization: TextCapitalization.words,
                  style: const TextStyle(
                    fontSize: 14,
                    color: Color(0xFF111827),
                  ),
                  decoration: InputDecoration(
                    hintText: 'Enter full name',
                    hintStyle: const TextStyle(
                      color: Color(0xFFBBBBBB),
                      fontSize: 13,
                    ),
                    prefixIcon: const Icon(
                      Icons.person_outline_rounded,
                      color: green,
                      size: 18,
                    ),
                    filled: true,
                    fillColor: const Color(0xFFF9FAFB),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: green, width: 1.8),
                    ),
                    errorBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: Color(0xFFEF4444)),
                    ),
                  ),
                  validator: (value) => value == null || value.trim().isEmpty
                      ? 'Name is required'
                      : null,
                ),
                const SizedBox(height: 16),
                const Padding(
                  padding: EdgeInsets.only(bottom: 6),
                  child: Text(
                    'Phone number *',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF374151),
                    ),
                  ),
                ),
                TextFormField(
                  controller: _phone,
                  keyboardType: TextInputType.phone,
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
                    helperText: '10 digits, 0-prefix, or 91/+91 prefix',
                    helperStyle: const TextStyle(
                      color: Color(0xFF6B7280),
                      fontSize: 11.5,
                    ),
                    prefixIcon: const Icon(
                      Icons.phone_outlined,
                      color: green,
                      size: 18,
                    ),
                    filled: true,
                    fillColor: const Color(0xFFF9FAFB),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: green, width: 1.8),
                    ),
                    errorBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: Color(0xFFEF4444)),
                    ),
                  ),
                  validator: (value) =>
                      _normalizeStaffPhone(value ?? '') == null
                      ? 'Enter a valid Indian mobile number'
                      : null,
                ),
                const SizedBox(height: 22),
                Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      style: TextButton.styleFrom(
                        foregroundColor: const Color(0xFF6B7280),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 11,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(30),
                        ),
                      ),
                      child: const Text('Cancel'),
                    ),
                    FilledButton(
                      onPressed: _submit,
                      style: FilledButton.styleFrom(
                        backgroundColor: green,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 12,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(30),
                        ),
                      ),
                      child: const Text(
                        'Create account',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EditCommitteeAccountDialog extends StatefulWidget {
  const _EditCommitteeAccountDialog({required this.account});

  final Map<String, dynamic> account;

  @override
  State<_EditCommitteeAccountDialog> createState() =>
      _EditCommitteeAccountDialogState();
}

class _EditCommitteeAccountDialogState
    extends State<_EditCommitteeAccountDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _phone;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.account['name']?.toString());
    _phone = TextEditingController(
      text: widget.account['phone_number']?.toString(),
    );
  }

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    final phone = _normalizeStaffPhone(_phone.text);
    if (phone == null) return;
    final changes = <String, String>{};
    final name = _name.text.trim();
    if (name != widget.account['name']) changes['name'] = name;
    if (phone != widget.account['phone_number']) {
      changes['phone_number'] = phone;
    }
    Navigator.pop(context, changes);
  }

  @override
  Widget build(BuildContext context) {
    const green = Color(0xFF2E7D32);
    return Dialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      child: SizedBox(
        width: 420,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 22, 22, 20),
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: const Color(0xFFE8F5E9),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.edit_outlined,
                        color: green,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Text(
                        'Edit committee account',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF111827),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                const Padding(
                  padding: EdgeInsets.only(bottom: 6),
                  child: Text(
                    'Name *',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF374151),
                    ),
                  ),
                ),
                TextFormField(
                  controller: _name,
                  style: const TextStyle(
                    fontSize: 14,
                    color: Color(0xFF111827),
                  ),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(
                      Icons.person_outline_rounded,
                      color: green,
                      size: 18,
                    ),
                    filled: true,
                    fillColor: const Color(0xFFF9FAFB),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: green, width: 1.8),
                    ),
                    errorBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: Color(0xFFEF4444)),
                    ),
                  ),
                  validator: (value) => value == null || value.trim().isEmpty
                      ? 'Name is required'
                      : null,
                ),
                const SizedBox(height: 16),
                const Padding(
                  padding: EdgeInsets.only(bottom: 6),
                  child: Text(
                    'Phone number *',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF374151),
                    ),
                  ),
                ),
                TextFormField(
                  controller: _phone,
                  keyboardType: TextInputType.phone,
                  style: const TextStyle(
                    fontSize: 14,
                    color: Color(0xFF111827),
                  ),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(
                      Icons.phone_outlined,
                      color: green,
                      size: 18,
                    ),
                    filled: true,
                    fillColor: const Color(0xFFF9FAFB),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: green, width: 1.8),
                    ),
                    errorBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: Color(0xFFEF4444)),
                    ),
                  ),
                  validator: (value) =>
                      _normalizeStaffPhone(value ?? '') == null
                      ? 'Enter a valid Indian mobile number'
                      : null,
                ),
                const SizedBox(height: 22),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      style: TextButton.styleFrom(
                        foregroundColor: const Color(0xFF6B7280),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 11,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(30),
                        ),
                      ),
                      child: const Text('Cancel'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: _submit,
                      style: FilledButton.styleFrom(
                        backgroundColor: green,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 22,
                          vertical: 12,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(30),
                        ),
                      ),
                      child: const Text(
                        'Save',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class StaffOwnPasswordPage extends StatefulWidget {
  const StaffOwnPasswordPage({super.key, required this.onBack});

  final VoidCallback onBack;

  @override
  State<StaffOwnPasswordPage> createState() => _StaffOwnPasswordPageState();
}

class _StaffOwnPasswordPageState extends State<StaffOwnPasswordPage> {
  final _formKey = GlobalKey<FormState>();
  final _currentPassword = TextEditingController();
  final _newPassword = TextEditingController();
  final _confirmPassword = TextEditingController();
  bool _loading = false;
  bool _obscure = true;
  String? _error;

  @override
  void dispose() {
    _currentPassword.dispose();
    _newPassword.dispose();
    _confirmPassword.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await _CommitteeAccountApi.call(
        'change_own_password',
        values: {
          'current_password': _currentPassword.text,
          'new_password': _newPassword.text,
        },
      );
      if (!mounted) return;
      _currentPassword.clear();
      _newPassword.clear();
      _confirmPassword.clear();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Password changed successfully')),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = _accountError(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    const green = Color(0xFF2E7D32);
    return Scaffold(
      backgroundColor: const Color(0xFFF9FAFB),
      appBar: AppBar(
        toolbarHeight: 68,
        title: const Text(
          'Change my password',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        leading: IconButton(
          tooltip: 'Back to dashboard',
          onPressed: widget.onBack,
          icon: const Icon(Icons.arrow_back_rounded),
        ),
        backgroundColor: green,
        foregroundColor: Colors.white,
        elevation: 0,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.only(
            bottomLeft: Radius.circular(18),
            bottomRight: Radius.circular(18),
          ),
        ),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Container(
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: const Color(0xFFE5E7EB)),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x0A000000),
                    blurRadius: 16,
                    offset: Offset(0, 4),
                  ),
                ],
              ),
              child: Form(
                key: _formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 42,
                          height: 42,
                          decoration: BoxDecoration(
                            color: const Color(0xFFE8F5E9),
                            borderRadius: BorderRadius.circular(13),
                          ),
                          child: const Icon(
                            Icons.shield_outlined,
                            color: green,
                            size: 21,
                          ),
                        ),
                        const SizedBox(width: 12),
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Update Password',
                                style: TextStyle(
                                  fontSize: 16.5,
                                  fontWeight: FontWeight.w700,
                                  color: Color(0xFF111827),
                                ),
                              ),
                              SizedBox(height: 2),
                              Text(
                                'Your current password is required to authorize this change.',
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
                    const Divider(height: 28, color: Color(0xFFF3F4F6)),
                    for (final entry in <(String, TextEditingController)>[
                      ('Current password', _currentPassword),
                      ('New password', _newPassword),
                      ('Confirm new password', _confirmPassword),
                    ]) ...[
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text(
                          entry.$1,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF374151),
                          ),
                        ),
                      ),
                      TextFormField(
                        controller: entry.$2,
                        obscureText: _obscure,
                        style: const TextStyle(
                          fontSize: 14,
                          color: Color(0xFF111827),
                        ),
                        decoration: InputDecoration(
                          prefixIcon: const Icon(
                            Icons.lock_outline_rounded,
                            color: green,
                            size: 18,
                          ),
                          filled: true,
                          fillColor: const Color(0xFFF9FAFB),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 14,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: const BorderSide(
                              color: Color(0xFFE5E7EB),
                            ),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: const BorderSide(
                              color: Color(0xFFE5E7EB),
                            ),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: const BorderSide(
                              color: green,
                              width: 1.8,
                            ),
                          ),
                          errorBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: const BorderSide(
                              color: Color(0xFFEF4444),
                            ),
                          ),
                          suffixIcon: IconButton(
                            onPressed: () =>
                                setState(() => _obscure = !_obscure),
                            icon: Icon(
                              _obscure
                                  ? Icons.visibility_rounded
                                  : Icons.visibility_off_rounded,
                              color: const Color(0xFF9CA3AF),
                              size: 20,
                            ),
                          ),
                        ),
                        validator: (value) {
                          if (value == null || value.isEmpty) {
                            return '${entry.$1} is required';
                          }
                          if (entry.$2 == _newPassword && value.length < 8) {
                            return 'Use at least 8 characters';
                          }
                          if (entry.$2 == _confirmPassword &&
                              value != _newPassword.text) {
                            return 'Passwords do not match';
                          }
                          if (entry.$2 == _newPassword &&
                              value == _currentPassword.text) {
                            return 'Choose a different password';
                          }
                          return null;
                        },
                      ),
                      const SizedBox(height: 16),
                    ],
                    if (_error != null) ...[
                      _AccountError(message: _error!),
                      const SizedBox(height: 12),
                    ],
                    const SizedBox(height: 4),
                    SizedBox(
                      height: 50,
                      child: FilledButton(
                        onPressed: _loading ? null : _submit,
                        style: FilledButton.styleFrom(
                          backgroundColor: green,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(30),
                          ),
                        ),
                        child: _loading
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Text(
                                'Change password',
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
          ),
        ),
      ),
    );
  }
}

class _AccountState extends StatelessWidget {
  const _AccountState({
    required this.title,
    required this.message,
    required this.actionLabel,
    required this.onAction,
  });

  final String title;
  final String message;
  final String actionLabel;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.manage_accounts_outlined,
            size: 48,
            color: Color(0xFF2E7D32),
          ),
          const SizedBox(height: 12),
          Text(title, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          Text(message, textAlign: TextAlign.center),
          const SizedBox(height: 16),
          OutlinedButton(onPressed: onAction, child: Text(actionLabel)),
        ],
      ),
    ),
  );
}

class _AccountError extends StatelessWidget {
  const _AccountError({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.errorContainer,
      borderRadius: BorderRadius.circular(10),
    ),
    child: Text(
      message,
      style: TextStyle(color: Theme.of(context).colorScheme.onErrorContainer),
    ),
  );
}
