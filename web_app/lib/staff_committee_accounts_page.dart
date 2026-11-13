import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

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
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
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
      }
    }
  }

  Future<void> _retryCleanup(String committeeMemberId) async {
    if (committeeMemberId.isEmpty) return;
    setState(() => _actionBusy = true);
    try {
      final response = await _CommitteeAccountApi.call(
        'retry_auth_cleanup',
        values: {'committee_member_id': committeeMemberId},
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
      }
    }
  }

  Widget _buildPendingCleanupsSection() {
    if (_pendingCleanups.isEmpty) return const SizedBox.shrink();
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
            const SizedBox(height: 6),
            const Text(
              'Committee access has been removed, but Auth account cleanup still requires completion.',
              style: TextStyle(fontSize: 13, color: Color(0xFF5D4037)),
            ),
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
    final committeeMemberId =
        cleanup['committee_member_id']?.toString() ?? '';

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
          onPressed: (_actionBusy || _creating)
              ? null
              : () => _retryCleanup(committeeMemberId),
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
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'This password is shown once. Copy it and provide it to the member securely. It will not be stored by this screen.',
            ),
            const SizedBox(height: 16),
            SelectableText(
              password,
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                fontFamily: 'monospace',
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        actions: [
          OutlinedButton(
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
        title: const Row(
          children: [
            Icon(Icons.link, color: _green),
            SizedBox(width: 8),
            Text('Committee Access Granted'),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Committee access has been successfully granted to the existing resident account for $name ($phone).',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 12),
            Text(
              message ??
                  'The member must continue using their existing mobile number and password.',
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: _green.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: _green.withValues(alpha: 0.2)),
              ),
              child: const Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.info_outline, size: 20, color: _green),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'No temporary password was generated. The member must continue using their existing mobile number and password to sign in.',
                      style: TextStyle(fontSize: 13),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          FilledButton(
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
      backgroundColor: const Color(0xFFF5F7F6),
      appBar: AppBar(
        title: const Text('Committee accounts'),
        leading: IconButton(
          tooltip: 'Back to dashboard',
          onPressed: widget.onBack,
          icon: const Icon(Icons.arrow_back),
        ),
        backgroundColor: _green,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            tooltip: 'Refresh accounts',
            onPressed: _loading ? null : () => _loadAccounts(reset: true),
            icon: const Icon(Icons.refresh),
          ),
          const SizedBox(width: 8),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _creating || _actionBusy ? null : _createAccount,
        icon: _creating
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.person_add_alt_1),
        label: Text(_creating ? 'Creating…' : 'Create account'),
        backgroundColor: _green,
        foregroundColor: Colors.white,
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1000),
          child: Column(
            children: [
              if (_actionBusy || _creating) const LinearProgressIndicator(),
              Padding(
                padding: const EdgeInsets.all(16),
                child: TextField(
                  controller: _searchController,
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
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _searchController.text.isEmpty
                        ? null
                        : IconButton(
                            onPressed: () {
                              _searchController.clear();
                              _loadAccounts(reset: true);
                            },
                            icon: const Icon(Icons.clear),
                          ),
                    filled: true,
                    fillColor: Colors.white,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              if (_pendingCleanups.isNotEmpty) _buildPendingCleanupsSection(),
              Expanded(child: _buildAccountList()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAccountList() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null && _accounts.isEmpty) {
      return _AccountState(
        title: 'Could not load committee accounts',
        message: _error!,
        actionLabel: 'Try again',
        onAction: () => _loadAccounts(reset: true),
      );
    }
    if (_accounts.isEmpty) {
      return _AccountState(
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
      );
    }
    return Column(
      children: [
        if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _AccountError(message: _error!),
          ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () => _loadAccounts(reset: true),
            child: ListView.separated(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 100),
              itemCount: _accounts.length + (_accounts.length < _total ? 1 : 0),
              separatorBuilder: (_, __) => const SizedBox(height: 10),
              itemBuilder: (context, index) {
                if (index == _accounts.length) {
                  return Center(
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
                  );
                }
                return _AccountCard(
                  account: _accounts[index],
                  isAdmin: widget.isAdmin,
                  currentUserId: StaffCommitteeAccountsPage.testCurrentUserId ??
                      Supabase.instance.client.auth.currentUser?.id,
                  actionsEnabled: !_actionBusy && !_creating,
                  onEdit: () => _editAccount(_accounts[index]),
                  onResetPassword: () => _resetPassword(_accounts[index]),
                  onRemove: () => _confirmRemove(_accounts[index]),
                );
              },
            ),
          ),
        ),
      ],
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
    required this.onRemove,
  });

  final Map<String, dynamic> account;
  final bool isAdmin;
  final String? currentUserId;
  final bool actionsEnabled;
  final VoidCallback onEdit;
  final VoidCallback onResetPassword;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final isSelf = account['user_id'] == currentUserId;
    return Card(
      child: ExpansionTile(
        leading: CircleAvatar(
          backgroundColor: const Color(0xFFE8F5E9),
          child: const Icon(Icons.person_outline, color: Color(0xFF2E7D32)),
        ),
        title: Text(
          account['name']?.toString() ?? 'Unnamed member',
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: Text(
          '${account['phone_number'] ?? ''} • Committee Member${account['has_household_account'] == true ? ' • Linked Household' : ''}',
        ),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: actionsEnabled ? onEdit : null,
                icon: const Icon(Icons.edit_outlined),
                label: const Text('Edit details'),
              ),
              if (!isSelf) ...[
                OutlinedButton.icon(
                  onPressed: actionsEnabled ? onResetPassword : null,
                  icon: const Icon(Icons.password),
                  label: const Text('Reset password'),
                ),
                OutlinedButton.icon(
                  onPressed: actionsEnabled ? onRemove : null,
                  icon: const Icon(Icons.person_remove_outlined),
                  label: const Text('Remove'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Theme.of(context).colorScheme.error,
                  ),
                ),
              ],
              if (isSelf)
                const Chip(
                  avatar: Icon(Icons.info_outline, size: 18),
                  label: Text('Self role/status changes unavailable'),
                ),
            ],
          ),
        ],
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
    return AlertDialog(
      title: const Text('Create Committee Member'),
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              controller: _name,
              autofocus: true,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(
                labelText: 'Full name *',
                border: OutlineInputBorder(),
              ),
              validator: (value) => value == null || value.trim().isEmpty
                  ? 'Name is required'
                  : null,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _phone,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(
                labelText: 'Phone number *',
                helperText: '10 digits, 0-prefix, or 91/+91 prefix',
                border: OutlineInputBorder(),
              ),
              validator: (value) => _normalizeStaffPhone(value ?? '') == null
                  ? 'Enter a valid Indian mobile number'
                  : null,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Create account')),
      ],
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
    return AlertDialog(
      title: const Text('Edit committee account'),
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              controller: _name,
              decoration: const InputDecoration(
                labelText: 'Name *',
                border: OutlineInputBorder(),
              ),
              validator: (value) => value == null || value.trim().isEmpty
                  ? 'Name is required'
                  : null,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _phone,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(
                labelText: 'Phone number *',
                border: OutlineInputBorder(),
              ),
              validator: (value) => _normalizeStaffPhone(value ?? '') == null
                  ? 'Enter a valid Indian mobile number'
                  : null,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Save')),
      ],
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
    return Scaffold(
      appBar: AppBar(
        title: const Text('Change my password'),
        leading: IconButton(
          tooltip: 'Back to dashboard',
          onPressed: widget.onBack,
          icon: const Icon(Icons.arrow_back),
        ),
        backgroundColor: const Color(0xFF2E7D32),
        foregroundColor: Colors.white,
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Form(
            key: _formKey,
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.all(24),
              children: [
                const Text(
                  'Your current password is required to authorize this change.',
                ),
                const SizedBox(height: 18),
                for (final entry in <(String, TextEditingController)>[
                  ('Current password', _currentPassword),
                  ('New password', _newPassword),
                  ('Confirm new password', _confirmPassword),
                ]) ...[
                  TextFormField(
                    controller: entry.$2,
                    obscureText: _obscure,
                    decoration: InputDecoration(
                      labelText: entry.$1,
                      border: const OutlineInputBorder(),
                      suffixIcon: IconButton(
                        onPressed: () => setState(() => _obscure = !_obscure),
                        icon: Icon(
                          _obscure ? Icons.visibility : Icons.visibility_off,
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
                  const SizedBox(height: 14),
                ],
                if (_error != null) ...[
                  _AccountError(message: _error!),
                  const SizedBox(height: 12),
                ],
                FilledButton(
                  onPressed: _loading ? null : _submit,
                  child: _loading
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Change password'),
                ),
              ],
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
