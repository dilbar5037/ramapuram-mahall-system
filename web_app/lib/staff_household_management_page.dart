import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'backup_export_service.dart';
import 'health_conditions_section.dart';
import 'household_head_transfer_dialog.dart';
import 'household_population_progress_card.dart';
import 'staff_household_details_edit_page.dart';
import 'staff_member_edit_page.dart';
import 'staff_password_reset_requests_page.dart';

class _StaffApiException implements Exception {
  const _StaffApiException(
    this.message, {
    this.statusCode,
    this.isVersionConflict = false,
    this.appCode,
  });

  final String message;
  final int? statusCode;
  final bool isVersionConflict;
  final String? appCode;

  @override
  String toString() => 'Exception: $message';
}

class _StaffManagementApi {
  static final _client = Supabase.instance.client;

  static Future<Map<String, dynamic>> call(
    String action, {
    Map<String, dynamic> values = const {},
  }) async {
    if (StaffHouseholdManagementPage.testApiHandler != null) {
      return StaffHouseholdManagementPage.testApiHandler!(action, values);
    }

    late final FunctionResponse response;

    try {
      response = await _client.functions.invoke(
        'manage-committee-members',
        body: {'action': action, ...values},
      );
    } on FunctionException catch (error) {
      final details = error.details;
      final isVersionConflict =
          error.status == 409 && details is Map && details['conflict'] == true;
      final appCode = details is Map && details['code'] is String
          ? details['code'] as String
          : null;

      if (details is Map && details['error'] is String) {
        throw _StaffApiException(
          details['error'] as String,
          statusCode: error.status,
          isVersionConflict: isVersionConflict,
          appCode: appCode,
        );
      }

      throw _StaffApiException(
        'The secure household service could not be reached.',
        statusCode: error.status,
      );
    }

    final data = response.data;

    if (response.status < 200 || response.status >= 300) {
      final isVersionConflict =
          response.status == 409 && data is Map && data['conflict'] == true;
      final message = data is Map && data['error'] is String
          ? data['error'] as String
          : 'The request could not be completed.';
      final appCode = data is Map && data['code'] is String
          ? data['code'] as String
          : null;

      throw _StaffApiException(
        message,
        statusCode: response.status,
        isVersionConflict: isVersionConflict,
        appCode: appCode,
      );
    }

    if (data is! Map) {
      throw Exception('The server returned an invalid response.');
    }

    return Map<String, dynamic>.from(data);
  }
}

Map<String, dynamic> _map(Object? value) {
  if (value is Map) return Map<String, dynamic>.from(value);

  return <String, dynamic>{};
}

String _display(Object? value, {String fallback = 'Not provided'}) {
  if (value == null || value.toString().trim().isEmpty) return fallback;

  return value.toString();
}

Widget _buildDesignateHeadButton({
  required Key buttonKey,
  required bool busy,
  required VoidCallback? onPressed,
}) {
  const green = Color(0xFF2E7D32);
  return OutlinedButton.icon(
    key: buttonKey,
    style: OutlinedButton.styleFrom(
      foregroundColor: green,
      side: const BorderSide(color: green, width: 1.2),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(30)),
    ),
    onPressed: onPressed,
    icon: busy
        ? const SizedBox(
            width: 15,
            height: 15,
            child: CircularProgressIndicator(strokeWidth: 2, color: green),
          )
        : const Icon(Icons.verified_user_outlined, size: 17),
    label: Text(
      busy ? 'Designating Head' : 'Designate as Household Head',
      style: const TextStyle(fontWeight: FontWeight.w600),
    ),
  );
}

String _householdStatusLabel(Map<String, dynamic> household) {
  final status = household['status']?.toString().toLowerCase();

  final approved = household['is_approved'] == true;

  if (status == 'approved' && approved) return 'Approved';

  if (status == 'pending' && !approved) return 'Pending';

  if (status == 'draft' && !approved) return 'Incomplete';

  return 'Status: ${_display(status, fallback: 'unknown')} • '
      'Approval flag: ${approved ? 'approved' : 'not approved'}';
}

int? _resolveMemberAge(Map<String, dynamic> m) {
  final rawDob = m['date_of_birth'];
  if (rawDob != null && rawDob.toString().trim().isNotEmpty) {
    final parsed = DateTime.tryParse(rawDob.toString().trim());
    if (parsed != null) {
      final now = StaffHouseholdManagementPage.testCurrentTimeProvider != null
          ? StaffHouseholdManagementPage.testCurrentTimeProvider!()
          : DateTime.now().toUtc().add(const Duration(hours: 5, minutes: 30));
      int age = now.year - parsed.year;
      if (now.month < parsed.month ||
          (now.month == parsed.month && now.day < parsed.day)) {
        age--;
      }
      return age;
    }
  }
  final rawAge = m['age'];
  if (rawAge is int) return rawAge;
  if (rawAge != null) return int.tryParse(rawAge.toString());
  return null;
}

class StaffHouseholdManagementPage extends StatelessWidget {
  const StaffHouseholdManagementPage({
    super.key,
    required this.isAdmin,
    required this.initialStatusFilter,
    required this.onStatusChanged,
    required this.onBack,
  });

  final bool isAdmin;
  final String initialStatusFilter;
  final Future<void> Function() onStatusChanged;
  final VoidCallback onBack;

  /// Visible for testing: mock hook for API calls.
  @visibleForTesting
  static Future<Map<String, dynamic>> Function(
    String action,
    Map<String, dynamic> values,
  )?
  testApiHandler;

  /// Visible for testing: mock hook for current time in age calculations.
  @visibleForTesting
  static DateTime Function()? testCurrentTimeProvider;

  /// Visible for testing: mock hook for capturing downloaded backup ZIP bytes.
  @visibleForTesting
  static Future<void> Function(String filename, Uint8List bytes)?
  testBackupDownloadHandler;

  /// Visible for testing: constructs the staff household detail page.
  @visibleForTesting
  static Widget buildStaffHouseholdDetailPage({
    required Map<String, dynamic> household,
    bool isAdmin = true,
    Future<void> Function()? onStatusChanged,
  }) {
    return _HouseholdDetailPage(
      household: household,
      isAdmin: isAdmin,
      onStatusChanged: onStatusChanged ?? () async {},
    );
  }

  @override
  Widget build(BuildContext context) {
    return _HouseholdListPage(
      isAdmin: isAdmin,
      initialStatusFilter: initialStatusFilter,
      onStatusChanged: onStatusChanged,
      onBack: onBack,
    );
  }
}

class _HouseholdListPage extends StatefulWidget {
  const _HouseholdListPage({
    required this.isAdmin,
    required this.initialStatusFilter,
    required this.onStatusChanged,
    required this.onBack,
  });

  final bool isAdmin;
  final String initialStatusFilter;
  final Future<void> Function() onStatusChanged;
  final VoidCallback onBack;

  @override
  State<_HouseholdListPage> createState() => _HouseholdListPageState();
}

class _HouseholdListPageState extends State<_HouseholdListPage> {
  final _searchController = TextEditingController();

  Timer? _searchDebounce;

  List<Map<String, dynamic>> _households = [];

  int _total = 0;

  bool _loading = true;

  bool _loadingMore = false;

  bool _exporting = false;

  String? _error;

  int _offset = 0;

  int _requestSequence = 0;

  String _statusFilter = 'all';

  static const _pageSize = 50;

  static const _green = Color(0xFF2E7D32);

  static const _statusFilters = <(String, String)>[
    ('all', 'All Active'),
    ('draft', 'Incomplete'),
    ('pending', 'Pending'),
    ('approved', 'Approved'),
    ('unclaimed', 'Unclaimed Official'),
  ];

  @override
  void initState() {
    super.initState();

    _statusFilter = widget.initialStatusFilter;

    _loadHouseholds(reset: true);
  }

  @override
  void didUpdateWidget(covariant _HouseholdListPage oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.initialStatusFilter != widget.initialStatusFilter &&
        widget.initialStatusFilter != _statusFilter) {
      _statusFilter = widget.initialStatusFilter;

      _loadHouseholds(reset: true);
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();

    _searchController.dispose();

    super.dispose();
  }

  Future<void> _loadHouseholds({required bool reset}) async {
    final requestSequence = ++_requestSequence;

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
      final response = await _StaffManagementApi.call(
        'list_households',
        values: {
          'search': _searchController.text.trim(),
          'status_filter': _statusFilter,
          'offset': reset ? 0 : _offset,
          'limit': _pageSize,
        },
      );

      if (requestSequence != _requestSequence) return;

      final rows = (response['households'] as List? ?? const [])
          .map((row) => _map(row))
          .toList();

      if (!mounted) return;

      setState(() {
        _households = reset ? rows : [..._households, ...rows];
        _total = response['total'] is int ? response['total'] as int : 0;
        _offset = _households.length;
        _error = null;
      });
    } catch (error) {
      if (requestSequence != _requestSequence) return;

      if (!mounted) return;

      setState(() => _error = error.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted && requestSequence == _requestSequence) {
        setState(() {
          _loading = false;
          _loadingMore = false;
        });
      }
    }
  }

  void _applyHouseholdDetailSnapshot(Map<String, dynamic> detailResponse) {
    final updatedHouse = _map(detailResponse['household']);
    final houseId = updatedHouse['id']?.toString();
    if (houseId == null || houseId.isEmpty) return;

    final index = _households.indexWhere(
      (item) => item['id']?.toString() == houseId,
    );
    if (index == -1 || !mounted) return;

    final membersList = detailResponse['members'];
    final nextRow = <String, dynamic>{
      ..._households[index],
      ...updatedHouse,
      'details': detailResponse['details'],
      if (membersList is List) 'member_count': membersList.length,
    };

    setState(() {
      _households = [
        ..._households.sublist(0, index),
        nextRow,
        ..._households.sublist(index + 1),
      ];
    });
  }

  Future<void> _openHousehold(Map<String, dynamic> household) async {
    final removed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _HouseholdDetailPage(
          household: household,
          isAdmin: widget.isAdmin,
          onHouseholdRefreshed: _applyHouseholdDetailSnapshot,
          onStatusChanged: () async {
            await _loadHouseholds(reset: true);
            await widget.onStatusChanged();
          },
        ),
      ),
    );

    if (!mounted) return;

    if (removed == true) {
      await _loadHouseholds(reset: true);
      if (!mounted) return;
      await widget.onStatusChanged();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Household removed successfully')),
      );
    }
  }

  Future<void> _startBackupExportFlow() async {
    if (_exporting) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.shield_outlined, color: _green, size: 22),
            SizedBox(width: 8),
            Expanded(child: Text('Export Full Mahall Backup')),
          ],
        ),
        content: const Text(
          'This backup exports all Mahall household records across all statuses '
          '(official, incomplete, pending, approved, unclaimed, '
          'and archived), regardless of the current search or filter.\n\n'
          'Warning: The archive contains sensitive personal, contact, and medical/'
          'health information. Store it securely and never share it over insecure '
          'channels. Login PINs, passwords, and authentication tokens are excluded.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: _green,
              foregroundColor: Colors.white,
              elevation: 0,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            icon: const Icon(Icons.download_rounded, size: 18),
            label: const Text('Confirm & Export'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;
    await _runBackupExport();
  }

  Future<void> _runBackupExport() async {
    if (_exporting || !mounted) return;

    setState(() => _exporting = true);

    final progressMessage = ValueNotifier<String>(
      'Creating consistent database snapshot...',
    );
    final navigator = Navigator.of(context, rootNavigator: true);
    final progressRoute = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PopScope(
        canPop: false,
        child: AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          title: const Text('Exporting Full Backup'),
          content: Row(
            children: [
              const SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: _green,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: ValueListenableBuilder<String>(
                  valueListenable: progressMessage,
                  builder: (_, message, _) => Text(message),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    unawaited(navigator.push(progressRoute));

    void closeProgressAndStopSpinning() {
      if (progressRoute.isActive) {
        navigator.removeRoute(progressRoute);
      }
      if (mounted && _exporting) {
        setState(() => _exporting = false);
      }
    }

    var retryRequested = false;
    try {
      final result = await BackupExportService.exportFullBackup(
        callApi: (action, values) =>
            _StaffManagementApi.call(action, values: values),
        downloadHandler: StaffHouseholdManagementPage.testBackupDownloadHandler,
        nowProvider: StaffHouseholdManagementPage.testCurrentTimeProvider,
        onProgress: (message) {
          if (mounted) progressMessage.value = message;
        },
      );

      closeProgressAndStopSpinning();
      if (!mounted) return;

      final counts = result.tableSummaries;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          title: const Row(
            children: [
              Icon(Icons.check_circle_outline, color: _green, size: 24),
              SizedBox(width: 8),
              Expanded(child: Text('Backup Export Complete')),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Downloaded ${result.archiveFileName}'),
              const SizedBox(height: 12),
              Text('Houses: ${counts['houses']?.csvRowCount ?? 0}'),
              Text(
                'House Details: ${counts['house_details']?.csvRowCount ?? 0}',
              ),
              Text('Members: ${counts['members']?.csvRowCount ?? 0}'),
              Text(
                'Household Users: ${counts['household_users']?.csvRowCount ?? 0}',
              ),
              Text('Approvals: ${counts['approvals']?.csvRowCount ?? 0}'),
              const SizedBox(height: 12),
              const Text(
                'All snapshot counts, record IDs, and household references were verified.',
                style: TextStyle(fontSize: 12, color: Color(0xFF4B5563)),
              ),
            ],
          ),
          actions: [
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: _green,
                foregroundColor: Colors.white,
                elevation: 0,
              ),
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('OK'),
            ),
          ],
        ),
      );
    } catch (error) {
      closeProgressAndStopSpinning();
      if (mounted) {
        final message = error
            .toString()
            .replaceFirst('Exception: ', '')
            .replaceFirst('Bad state: ', '');
        final shouldRetry = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            title: const Row(
              children: [
                Icon(Icons.error_outline, color: Color(0xFFD32F2F), size: 24),
                SizedBox(width: 8),
                Expanded(child: Text('Backup Export Failed')),
              ],
            ),
            content: Text(
              '$message\n\nNo partial backup was downloaded and temporary snapshot data was cleaned up.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('Close'),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _green,
                  foregroundColor: Colors.white,
                  elevation: 0,
                ),
                onPressed: () => Navigator.of(ctx).pop(true),
                child: const Text('Retry'),
              ),
            ],
          ),
        );
        retryRequested = shouldRetry == true;
      }
    } finally {
      closeProgressAndStopSpinning();
      progressMessage.dispose();
    }

    if (retryRequested && mounted) {
      await _runBackupExport();
    }
  }

  @override
  Widget build(BuildContext context) {
    final showExportLabel = MediaQuery.sizeOf(context).width >= 520;

    return Scaffold(
      backgroundColor: const Color(0xFFF9FAFB),
      appBar: AppBar(
        toolbarHeight: 68,
        title: const Text(
          'Households & members',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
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
        leading: IconButton(
          tooltip: 'Back to dashboard',
          onPressed: widget.onBack,
          icon: const Icon(Icons.arrow_back_rounded),
        ),
        actions: [
          if (showExportLabel)
            Tooltip(
              message: 'Export Data',
              child: TextButton.icon(
                onPressed: _exporting ? null : _startBackupExportFlow,
                style: TextButton.styleFrom(foregroundColor: Colors.white),
                icon: _exporting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.download_for_offline_outlined, size: 20),
                label: Text(_exporting ? 'Exporting...' : 'Export Data'),
              ),
            )
          else
            IconButton(
              tooltip: 'Export Data',
              onPressed: _exporting ? null : _startBackupExportFlow,
              icon: _exporting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.download_for_offline_outlined),
            ),
          IconButton(
            tooltip: 'Refresh households',
            onPressed: _loading ? null : () => _loadHouseholds(reset: true),
            icon: const Icon(Icons.refresh_rounded),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1000),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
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
                    textInputAction: TextInputAction.search,
                    style: const TextStyle(fontSize: 14, color: Color(0xFF111827)),
                    onChanged: (_) {
                      _searchDebounce?.cancel();
                      _searchDebounce = Timer(
                        const Duration(milliseconds: 350),
                        () => _loadHouseholds(reset: true),
                      );
                    },
                    onSubmitted: (_) {
                      _searchDebounce?.cancel();
                      _loadHouseholds(reset: true);
                    },
                    decoration: InputDecoration(
                      hintText: 'Search by household number',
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
                              tooltip: 'Clear search',
                              onPressed: () {
                                _searchController.clear();
                                _loadHouseholds(reset: true);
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
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                child: Row(
                  children: [
                    for (final (value, label) in _statusFilters)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: FilterChip(
                          label: Text(
                            label,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: _statusFilter == value
                                  ? Colors.white
                                  : const Color(0xFF4B5563),
                            ),
                          ),
                          selected: _statusFilter == value,
                          selectedColor: _green,
                          backgroundColor: Colors.white,
                          checkmarkColor: Colors.white,
                          showCheckmark: true,
                          elevation: 0,
                          pressElevation: 0,
                          shape: const StadiumBorder(),
                          side: BorderSide(
                            color: _statusFilter == value
                                ? _green
                                : const Color(0xFFE5E7EB),
                          ),
                          onSelected: (selected) {
                            if (!selected || _statusFilter == value) return;
                            setState(() => _statusFilter = value);
                            _loadHouseholds(reset: true);
                          },
                        ),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Showing ${_households.length} of $_total '
                    '${_statusFilter == 'all' ? 'households' : '$_statusFilter households'}',
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: Color(0xFF6B7280),
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
              if (_loading && _households.isNotEmpty)
                const LinearProgressIndicator(color: _green),
              if (_error != null && _households.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: _ErrorBanner(message: _error!),
                ),
              Expanded(child: _buildContent()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildContent() {
    if (_loading && _households.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_error != null && _households.isEmpty) {
      return _StateMessage(
        icon: Icons.cloud_off_outlined,
        title: 'Could not load households',
        message: _error!,
        actionLabel: 'Try again',
        onAction: () => _loadHouseholds(reset: true),
      );
    }

    if (_households.isEmpty) {
      final hasFilterOrSearch =
          _searchController.text.trim().isNotEmpty || _statusFilter != 'all';
      return _StateMessage(
        icon: Icons.home_work_outlined,
        title: 'No households found',
        message: _searchController.text.trim().isEmpty
            ? _statusFilter == 'all'
                  ? 'There are no household records yet.'
                  : 'There are no $_statusFilter households.'
            : 'Try a different household number or status.',
        actionLabel: !hasFilterOrSearch
            ? null
            : _searchController.text.trim().isEmpty
            ? 'Show all'
            : 'Clear search',
        onAction: !hasFilterOrSearch
            ? null
            : () {
                if (_searchController.text.trim().isNotEmpty) {
                  _searchController.clear();
                }
                if (_statusFilter != 'all') {
                  setState(() => _statusFilter = 'all');
                }
                _loadHouseholds(reset: true);
              },
      );
    }

    return RefreshIndicator(
      onRefresh: () => _loadHouseholds(reset: true),
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
        itemCount: _households.length + (_households.length < _total ? 1 : 0),
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (context, index) {
          if (index == _households.length) {
            return Center(
              child: TextButton(
                onPressed: _loadingMore
                    ? null
                    : () => _loadHouseholds(reset: false),
                child: _loadingMore
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Load more households'),
              ),
            );
          }

          final household = _households[index];
          final details = _map(household['details']);
          final statusLabel = _householdStatusLabel(household);
          final Color statusBg;
          final Color statusFg;
          if (statusLabel == 'Approved') {
            statusBg = const Color(0xFFE8F5E9);
            statusFg = _green;
          } else if (statusLabel == 'Pending') {
            statusBg = const Color(0xFFFEF3C7);
            statusFg = const Color(0xFFB45309);
          } else {
            statusBg = const Color(0xFFF3F4F6);
            statusFg = const Color(0xFF4B5563);
          }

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
            child: Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(20),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => _openHousehold(household),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 46,
                        height: 46,
                        decoration: BoxDecoration(
                          color: const Color(0xFFE8F5E9),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: const Icon(
                          Icons.home_rounded,
                          color: _green,
                          size: 22,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    'Household ${_display(household['mahall_house_number'])}',
                                    style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                      color: Color(0xFF111827),
                                    ),
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: statusBg,
                                    borderRadius: BorderRadius.circular(20),
                                  ),
                                  child: Text(
                                    statusLabel,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: statusFg,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 5),
                            Text(
                              '${_display(details['head_name'], fallback: 'House details not added')}'
                              '  •  ${household['member_count'] ?? 0} members',
                              style: const TextStyle(
                                fontSize: 13,
                                color: Color(0xFF6B7280),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: const Color(0xFFF3F4F6),
                          borderRadius: BorderRadius.circular(9),
                        ),
                        child: const Icon(
                          Icons.chevron_right_rounded,
                          color: Color(0xFF6B7280),
                          size: 18,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _HouseholdDetailPage extends StatefulWidget {
  const _HouseholdDetailPage({
    required this.household,
    required this.isAdmin,
    required this.onStatusChanged,
    this.onHouseholdRefreshed,
  });

  final Map<String, dynamic> household;
  final bool isAdmin;
  final Future<void> Function() onStatusChanged;
  final ValueChanged<Map<String, dynamic>>? onHouseholdRefreshed;

  @override
  State<_HouseholdDetailPage> createState() => _HouseholdDetailPageState();
}

class _HouseholdDetailPageState extends State<_HouseholdDetailPage> {
  Map<String, dynamic>? _householdResponse;
  bool _loading = true;
  String? _error;
  bool _removing = false;
  bool _approving = false;
  bool _submitting = false;
  bool _reconciling = false;
  bool _addingHead = false;
  bool _addingFamilyMember = false;
  bool _designatingHead = false;
  bool _transferringHead = false;
  bool _deletingMember = false;
  bool _issuingResetCode = false;
  bool _showPostTransferRelationReminder = false;
  int _loadRequestSequence = 0;

  bool get _anyMutationBusy =>
      _removing ||
      _approving ||
      _submitting ||
      _reconciling ||
      _addingHead ||
      _addingFamilyMember ||
      _designatingHead ||
      _transferringHead ||
      _deletingMember ||
      _issuingResetCode;

  static bool _isHeadMemberMap(Map<String, dynamic> m) =>
      (m['relation']?.toString().trim().toLowerCase() ?? '') == 'head';

  static bool _isCanonicalUuid(Object? value) => RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  ).hasMatch(value?.toString().trim() ?? '');

  static String? _normalizedNameForHeadMatch(Object? value) {
    final trimmed = value?.toString().trim().toLowerCase() ?? '';
    return trimmed.isEmpty ? null : trimmed;
  }

  static bool _isMemberEligibleForHeadDesignation(
    Map<String, dynamic> member, {
    required Map<String, dynamic> house,
    required Map<String, dynamic>? details,
    required List<Map<String, dynamic>> members,
    required Map<String, dynamic> completeness,
  }) {
    if (!_isCanonicalUuid(house['id'])) return false;
    final status = house['status']?.toString().trim().toLowerCase();
    if (status != 'approved' || house['is_approved'] != true) {
      return false;
    }
    if (details == null || details['expected_member_count'] == null) {
      return false;
    }
    final hasHeadFromCompleteness =
        completeness['has_head_member'] == true ||
        ((completeness['head_member_count'] as num?)?.toInt() ?? 0) > 0;
    final hasLegacyHeadMissingField =
        completeness['missing_fields'] is List &&
        (completeness['missing_fields'] as List).any(
          (item) => item?.toString().trim() == 'legacy_head_relation',
        );
    final hasLegacyHea =
        ((completeness['legacy_hea_member_count'] as num?)?.toInt() ?? 0) > 0 ||
        hasLegacyHeadMissingField ||
        members.any(isLegacyHeaMemberRecord);
    if (hasHeadFromCompleteness ||
        members.any(_isHeadMemberMap) ||
        hasLegacyHea) {
      return false;
    }
    return _isMemberRecordEligibleForHeadDesignation(
      member,
      expectedHeadName: details['head_name'],
    );
  }

  static bool _isMemberRecordEligibleForHeadDesignation(
    Map<String, dynamic> member, {
    required Object? expectedHeadName,
  }) {
    final memberId = member['id']?.toString().trim() ?? '';
    if (!_isCanonicalUuid(memberId)) return false;
    const validGenders = {'Male', 'Female', 'Other'};
    if (!validGenders.contains(member['gender']?.toString().trim())) {
      return false;
    }
    final relation = member['relation']?.toString().trim() ?? '';
    if (relation.isNotEmpty) return false;
    if (_parsePositiveRowVersion(member) == null) return false;

    final headName = _normalizedNameForHeadMatch(expectedHeadName);
    final memberName = _normalizedNameForHeadMatch(member['full_name']);
    return headName != null && memberName != null && headName == memberName;
  }

  String get _houseId => widget.household['id'].toString();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load({bool rethrowOnError = false}) async {
    final requestSequence = ++_loadRequestSequence;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }

    try {
      final response = await _StaffManagementApi.call(
        'get_household',
        values: {'house_id': _houseId},
      );
      if (!mounted || requestSequence != _loadRequestSequence) return;
      setState(() {
        _householdResponse = response;
        _error = null;
      });
      widget.onHouseholdRefreshed?.call(response);
    } catch (error) {
      if (!mounted || requestSequence != _loadRequestSequence) return;
      setState(() {
        _error = error.toString().replaceFirst('Exception: ', '');
      });
      if (rethrowOnError) rethrow;
    } finally {
      if (mounted && requestSequence == _loadRequestSequence) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _refresh() async {
    if (_loading || _anyMutationBusy) return;
    await _load();
  }

  Future<void> _issueHouseholdResetCode(
    Map<String, dynamic> house,
    Map<String, dynamic>? details,
  ) async {
    if (_loading || _anyMutationBusy) return;
    final houseNumber =
        house['mahall_house_number']?.toString().trim() ??
        (widget.household['mahall_house_number']?.toString().trim() ?? '');

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Issue Password Reset Code?'),
        content: Text(
          'Generate a 6-digit password reset code for House $houseNumber? It will be valid for 30 minutes and replaces any previously active code.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            key: const ValueKey('confirm_staff_issue_reset_code_button'),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF2E7D32),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Generate 6-Digit Code'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _issuingResetCode = true);
    try {
      final result = await _StaffManagementApi.call(
        'issue_password_reset_code',
        values: {'house_id': _houseId},
      );
      if (!mounted) return;
      setState(() => _issuingResetCode = false);
      await showResetCodeGeneratedDialog(
        context,
        houseNumber: result['house_number']?.toString() ?? houseNumber,
        resetCode: result['reset_code']?.toString() ?? '',
        residentName:
            result['resident_name']?.toString() ??
            details?['head_name']?.toString(),
        phone:
            result['phone']?.toString() ?? details?['phone_number']?.toString(),
        codeExpiresAt: result['code_expires_at']?.toString(),
      );
    } catch (e) {
      if (!mounted) return;
      _showFeedback(
        e.toString().replaceFirst('Exception: ', ''),
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _issuingResetCode = false);
    }
  }

  Future<void> _editHouseholdDetails(
    Map<String, dynamic> house,
    Map<String, dynamic> details,
  ) async {
    var transitionedToPending = false;
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => StaffHouseholdDetailsEditPage(
          houseId: _houseId,
          household: house,
          details: details,
          onSave: ({
            required int expectedRowVersion,
            required Map<String, dynamic> updates,
          }) async {
            try {
              final res = await _StaffManagementApi.call(
                'save_house_details',
                values: {
                  'house_id': _houseId,
                  'expected_row_version': expectedRowVersion,
                  'updates': updates,
                },
              );
              if (res['transitioned_to_pending'] == true) {
                transitionedToPending = true;
              }
              return res;
            } on _StaffApiException catch (error) {
              if (error.isVersionConflict) {
                throw StaffHouseholdSaveConflictException(error.message);
              }
              rethrow;
            } on Exception catch (error) {
              final text = error.toString().toLowerCase();
              if (text.contains('modified by someone else') ||
                  text.contains('updated by someone else')) {
                throw StaffHouseholdSaveConflictException(
                  error.toString().replaceFirst('Exception: ', ''),
                );
              }
              rethrow;
            }
          },
          onReload: () async {
            final latest = await _StaffManagementApi.call(
              'get_household',
              values: {'house_id': _houseId},
            );
            if (mounted) {
              setState(() {
                _householdResponse = latest;
                _error = null;
              });
              widget.onHouseholdRefreshed?.call(latest);
            }
            return latest;
          },
        ),
      ),
    );

    if (saved == true && mounted) {
      try {
        await _load(rethrowOnError: true);
        if (!mounted) return;
        if (transitionedToPending) {
          await widget.onStatusChanged();
        }
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              transitionedToPending
                  ? 'Household details updated and moved to Pending review'
                  : 'Household details updated successfully',
            ),
          ),
        );
      } catch (_) {
        // Error banner already updated by _load().
      }
    }
  }

  void _applyRefreshedMember(Map<String, dynamic> updatedMember) {
    final current = _householdResponse;
    final updatedId = updatedMember['id']?.toString();
    if (current == null || updatedId == null || updatedId.isEmpty) return;

    final existingMembers = (current['members'] as List? ?? const [])
        .map(_map)
        .toList();
    var replaced = false;
    final nextMembers = <Map<String, dynamic>>[];
    for (final m in existingMembers) {
      if (m['id']?.toString() == updatedId) {
        nextMembers.add(Map<String, dynamic>.from(updatedMember));
        replaced = true;
      } else {
        nextMembers.add(m);
      }
    }
    if (!replaced) return;

    final nextResponse = <String, dynamic>{
      ...current,
      'members': nextMembers,
    };
    if (!mounted) return;
    setState(() {
      _householdResponse = nextResponse;
    });
    widget.onHouseholdRefreshed?.call(nextResponse);
  }

  void _applyMemberEditResponse(Map<String, dynamic> response) {
    final current = _householdResponse;
    if (current == null) return;

    final nextResponse = Map<String, dynamic>.from(current);
    final rawMember = response['member'];
    if (rawMember is Map) {
      final updatedMember = Map<String, dynamic>.from(rawMember);
      final updatedId = updatedMember['id']?.toString();
      if (updatedId != null && updatedId.isNotEmpty) {
        final existingMembers = (current['members'] as List? ?? const [])
            .map(_map)
            .toList();
        final nextMembers = <Map<String, dynamic>>[];
        var replaced = false;
        for (final m in existingMembers) {
          if (m['id']?.toString() == updatedId) {
            nextMembers.add(updatedMember);
            replaced = true;
          } else {
            nextMembers.add(m);
          }
        }
        if (replaced) {
          nextResponse['members'] = nextMembers;
        }
      }
    }
    if (response['details'] is Map) {
      nextResponse['details'] = Map<String, dynamic>.from(
        response['details'] as Map,
      );
    }
    if (response['household'] is Map) {
      nextResponse['household'] = Map<String, dynamic>.from(
        response['household'] as Map,
      );
    }
    if (response['completeness'] is Map) {
      nextResponse['completeness'] = Map<String, dynamic>.from(
        response['completeness'] as Map,
      );
    }
    if (!mounted) return;
    setState(() {
      _householdResponse = nextResponse;
    });
    widget.onHouseholdRefreshed?.call(nextResponse);
  }

  Future<Map<String, dynamic>?> _editMemberDetails(
    Map<String, dynamic> member, {
    required Map<String, dynamic> house,
  }) async {
    final liveHouse = _householdResponse?['household'] is Map
        ? _map(_householdResponse!['household'])
        : house;
    final houseNumber = liveHouse['mahall_house_number']?.toString() ?? '';
    final houseStatus =
        liveHouse['status']?.toString().trim().toLowerCase() ?? '';
    if (!const {'draft', 'pending', 'approved'}.contains(houseStatus)) {
      return null;
    }

    final result = await Navigator.of(context).push<Map<String, dynamic>?>(
      MaterialPageRoute(
        builder: (_) => StaffMemberEditPage(
          houseId: _houseId,
          mahallHouseNumber: houseNumber,
          householdStatus: houseStatus,
          initialMember: Map<String, dynamic>.from(member),
          onSave: (payload) async {
            try {
              return await _StaffManagementApi.call(
                'update_member',
                values: payload,
              );
            } on _StaffApiException catch (error) {
              if (error.isVersionConflict) {
                throw StaffMemberSaveConflictException(
                  error.message,
                  appCode: error.appCode,
                );
              }
              rethrow;
            } on Exception catch (error) {
              final text = error.toString().toLowerCase();
              if (text.contains('modified elsewhere') ||
                  text.contains('already designated') ||
                  text.contains('legacy incomplete head') ||
                  text.contains('ward or locality conflicts')) {
                throw StaffMemberSaveConflictException(
                  error.toString().replaceFirst('Exception: ', ''),
                );
              }
              rethrow;
            }
          },
          onReloadLatest: (houseId, memberId) async {
            final res = await _StaffManagementApi.call(
              'get_member',
              values: {'member_id': memberId},
            );
            final raw = res['member'];
            if (raw is Map) {
              final refreshed = Map<String, dynamic>.from(raw);
              _applyRefreshedMember(refreshed);
              return refreshed;
            }
            return null;
          },
        ),
      ),
    );

    if (!mounted || result == null) return null;

    if (result['member'] is Map) {
      _applyMemberEditResponse(result);
      if (result['transitioned_to_pending'] == true) {
        await widget.onStatusChanged();
      }
      if (mounted) {
        try {
          await _load(rethrowOnError: true);
        } catch (_) {
          // Local response snapshot already reflects the saved update.
        }
      }
    } else if (result['id'] != null) {
      _applyRefreshedMember(result);
    }

    return result;
  }

  void _openMember(
    Map<String, dynamic> member, {
    required Map<String, dynamic> house,
    required Map<String, dynamic>? details,
    required bool canDesignateAsHead,
  }) {
    final houseStatus =
        house['status']?.toString().trim().toLowerCase() ?? '';
    final canEditMember = const {
      'draft',
      'pending',
      'approved',
    }.contains(houseStatus);

    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => _StaffMemberDetailPage(
          member: member,
          resolvedAge: _resolveMemberAge(member),
          onMemberRefreshed: _applyRefreshedMember,
          designationHouseholdResponse: _householdResponse,
          onEditMember: canEditMember
              ? (latestMember) =>
                    _editMemberDetails(latestMember, house: house)
              : null,
          onDeleteMember: canEditMember
              ? (latestMember) => _deleteMember(latestMember, house: house)
              : null,
          onDesignateAsHead: canDesignateAsHead
              ? (latestMember, onExecutionStarted, onReloaded, onEligibilityReloaded) =>
                    _designateApprovedExistingHead(
                      latestMember,
                      house: house,
                      onExecutionStarted: onExecutionStarted,
                      onMemberUpdatedAfterReload: onReloaded,
                      onHouseholdEligibilityReloaded: onEligibilityReloaded,
                    )
              : null,
        ),
      ),
    );
  }

  Future<void> _approveHousehold() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Approve household?'),
        content: Text(
          'Approve household ${_display(widget.household['mahall_house_number'])}? Its status will change to approved.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF2E7D32),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(30),
              ),
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Approve'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _approving = true);
    var approved = false;

    try {
      await _StaffManagementApi.call(
        'approve_household',
        values: {'house_id': _houseId},
      );

      approved = true;
      await _load(rethrowOnError: true);

      if (!mounted) return;
      await widget.onStatusChanged();

      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Household approved')));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            approved
                ? 'Household approved, but its details could not be refreshed.'
                : error.toString().replaceFirst('Exception: ', ''),
          ),
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _approving = false);
    }
  }

  Future<void> _submitHousehold() async {
    setState(() => _submitting = true);

    try {
      await _StaffManagementApi.call(
        'submit_household',
        values: {'house_id': _houseId},
      );

      if (!mounted) return;
      await _load(rethrowOnError: true);

      if (!mounted) return;
      await widget.onStatusChanged();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Household submitted for approval')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(error.toString().replaceFirst('Exception: ', '')),
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  static int? _parsePositiveRowVersion(Map<String, dynamic> details) {
    final rawVersion = details['row_version'];
    final parsed = rawVersion is int
        ? rawVersion
        : (rawVersion is num && rawVersion == rawVersion.truncateToDouble()
              ? rawVersion.toInt()
              : int.tryParse(rawVersion?.toString() ?? ''));
    return (parsed != null && parsed >= 1) ? parsed : null;
  }

  static bool _isVersionConflictError(Object error) {
    if (error is _StaffApiException && error.isVersionConflict) return true;
    final text = error.toString().toLowerCase();
    return text.contains('modified by someone else') ||
        text.contains('changed concurrently');
  }

  void _showFeedback(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor: isError ? Theme.of(context).colorScheme.error : null,
        ),
      );
  }

  Future<int?> _requireDetailsRowVersion(Map<String, dynamic> details) async {
    final parsed = _parsePositiveRowVersion(details);
    if (parsed != null) return parsed;
    try {
      await _load(rethrowOnError: true);
      if (!mounted) return null;
      final refreshedDetails = _householdResponse?['details'];
      final refreshedVersion = refreshedDetails is Map
          ? _parsePositiveRowVersion(_map(refreshedDetails))
          : null;
      _showFeedback(
        refreshedVersion != null
            ? 'Household version metadata was unavailable and has now been reloaded. Please retry your action.'
            : 'Missing household version metadata after reload. Refresh and try again.',
        isError: true,
      );
    } catch (error) {
      _showFeedback(
        'Missing household version metadata and reload failed: ${error.toString().replaceFirst('Exception: ', '')}',
        isError: true,
      );
    }
    return null;
  }

  Future<void> _reconcileExpectedMemberCount(
    Map<String, dynamic> details,
    List<Map<String, dynamic>> members, {
    required bool isApproved,
  }) async {
    if (_loading || _anyMutationBusy) return;
    final actualMembers = members.length;
    if (actualMembers < 1) {
      _showFeedback(
        'Cannot reconcile expected member count before at least one family member is registered.',
        isError: true,
      );
      return;
    }
    if (!members.any(_isHeadMemberMap)) {
      _showFeedback(
        'Add the verified Household Head record before reconciling the expected member count.',
        isError: true,
      );
      return;
    }

    final expectedRowVersion = await _requireDetailsRowVersion(details);
    if (expectedRowVersion == null || !mounted) return;

    final confirmedCount = await showDialog<int>(
      context: context,
      builder: (_) => _ReconcileExpectedCountDialog(
        actualMembers: actualMembers,
        isApproved: isApproved,
      ),
    );

    if (confirmedCount == null || !mounted) return;

    setState(() => _reconciling = true);
    try {
      await _StaffManagementApi.call(
        'reconcile_expected_member_count',
        values: {
          'house_id': _houseId,
          'expected_member_count': confirmedCount,
          'expected_row_version': expectedRowVersion,
        },
      );
      if (!mounted) return;
      await _load(rethrowOnError: true);
      if (!mounted) return;
      await widget.onStatusChanged();
      _showFeedback('Expected member count reconciled');
    } catch (error) {
      _showFeedback(
        error.toString().replaceFirst('Exception: ', ''),
        isError: true,
      );
      if (_isVersionConflictError(error)) {
        try {
          await _load(rethrowOnError: true);
        } catch (_) {}
      }
    } finally {
      if (mounted) setState(() => _reconciling = false);
    }
  }

  Future<bool> _confirmReplaceExistingHeadDialog({
    String? existingHeadName,
  }) async {
    final trimmedHead = existingHeadName?.trim() ?? '';
    final headDetail = trimmedHead.isNotEmpty ? ' ($trimmedHead)' : '';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Replace Household Head?'),
        content: Text(
          'A Household Head already exists$headDetail. '
          'Adding a new Household Head will permanently delete the existing Head record. '
          'Do you want to continue?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFC62828),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Replace Head'),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  Future<bool> _deleteMember(
    Map<String, dynamic> member, {
    required Map<String, dynamic> house,
    List<Map<String, dynamic>>? members,
  }) async {
    if (_loading || _anyMutationBusy) return false;
    final houseStatus =
        house['status']?.toString().trim().toLowerCase() ?? '';
    if (!const {'draft', 'pending', 'approved'}.contains(houseStatus)) {
      _showFeedback(
        'Members can only be deleted for draft, pending, or approved households.',
        isError: true,
      );
      return false;
    }

    final memberId = member['id']?.toString().trim() ?? '';
    if (memberId.isEmpty) {
      _showFeedback('Member identifier is missing.', isError: true);
      return false;
    }

    final effectiveMembers =
        members ??
        ((_householdResponse?['members'] as List? ?? const [])
            .map(_map)
            .toList());
    final isHead = _isHeadMemberMap(member);
    if (!isHead && houseStatus != 'draft' && effectiveMembers.length <= 1) {
      _showFeedback(
        'Cannot delete the only family member in a submitted or approved household.',
        isError: true,
      );
      return false;
    }

    final rawName = member['full_name']?.toString().trim() ?? '';
    final memberLabel = rawName.isEmpty
        ? (isHead ? 'this Household Head' : 'this member')
        : rawName;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(isHead ? 'Delete Household Head?' : 'Delete Member?'),
        content: Text(
          isHead
              ? 'Permanently delete "$memberLabel" as Household Head? '
                    'This removes the Household Head record everywhere until a new Head is added or assigned.'
              : 'Permanently delete "$memberLabel" from this household? This action cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('confirm_staff_delete_member_button'),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFC62828),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return false;

    final rawVersion = member['row_version'];
    final expectedRowVersion = rawVersion is int
        ? rawVersion
        : (rawVersion is num ? rawVersion.toInt() : int.tryParse('$rawVersion'));

    setState(() => _deletingMember = true);
    try {
      await _StaffManagementApi.call(
        'delete_member',
        values: {
          'house_id': _houseId,
          'member_id': memberId,
          if (expectedRowVersion != null)
            'expected_row_version': expectedRowVersion,
        },
      );
      if (!mounted) return true;
      setState(() {
        _showPostTransferRelationReminder = false;
      });
      await _load(rethrowOnError: true);
      if (!mounted) return true;
      await widget.onStatusChanged();
      _showFeedback(
        isHead ? 'Household Head deleted' : 'Member deleted',
      );
      return true;
    } catch (error) {
      if (mounted) {
        _showFeedback(
          error
              .toString()
              .replaceFirst('Exception: ', '')
              .replaceFirst('Bad state: ', ''),
          isError: true,
        );
      }
      if (_isVersionConflictError(error) ||
          (error is _StaffApiException &&
              (error.statusCode == 409 || error.statusCode == 404))) {
        try {
          await _load(rethrowOnError: true);
        } catch (_) {}
      }
      return false;
    } finally {
      if (mounted) {
        setState(() => _deletingMember = false);
      }
    }
  }

  Future<void> _addLegacyApprovedMember(
    Map<String, dynamic> details, {
    required bool asHead,
    bool hasExistingHead = false,
    String? existingHeadName,
  }) async {
    if (_loading || _anyMutationBusy) return;

    final expectedRowVersion = await _requireDetailsRowVersion(details);
    if (expectedRowVersion == null || !mounted) return;

    final initialHeadName = details['head_name']?.toString().trim() ?? '';
    final effectiveExistingHeadName =
        (existingHeadName?.trim().isNotEmpty == true)
        ? existingHeadName!.trim()
        : (hasExistingHead && initialHeadName.isNotEmpty
              ? initialHeadName
              : null);
    final memberPayload = await showDialog<Map<String, dynamic>>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _AddLegacyApprovedMemberDialog(
        asHead: asHead,
        initialHeadName: (asHead && !hasExistingHead) ? initialHeadName : '',
        hasExistingHead: asHead && hasExistingHead,
        existingHeadName: effectiveExistingHeadName,
      ),
    );

    if (memberPayload == null || !mounted) return;

    if (asHead && hasExistingHead) {
      final confirmed = await _confirmReplaceExistingHeadDialog(
        existingHeadName: effectiveExistingHeadName,
      );
      if (!confirmed || !mounted) return;
    }

    setState(() {
      if (asHead) {
        _addingHead = true;
      } else {
        _addingFamilyMember = true;
      }
    });
    try {
      await _StaffManagementApi.call(
        asHead ? 'add_legacy_approved_head' : 'add_legacy_approved_family_member',
        values: {
          'house_id': _houseId,
          'expected_row_version': expectedRowVersion,
          if (asHead) 'replace_existing_head': hasExistingHead,
          'member': memberPayload,
        },
      );
      if (!mounted) return;
      await _load(rethrowOnError: true);
      if (!mounted) return;
      await widget.onStatusChanged();
      _showFeedback(
        asHead
            ? (hasExistingHead
                  ? 'Household Head replaced'
                  : 'Household Head member added')
            : 'Legacy family member added',
      );
    } catch (error) {
      final isHeadExistsConflict =
          asHead &&
          !hasExistingHead &&
          ((error is _StaffApiException &&
                  error.appCode == 'HOUSEHOLD_HEAD_EXISTS') ||
              error.toString().toLowerCase().contains(
                'already has a household head',
              ));
      if (isHeadExistsConflict && mounted) {
        final confirmed = await _confirmReplaceExistingHeadDialog(
          existingHeadName: effectiveExistingHeadName,
        );
        if (confirmed && mounted) {
          try {
            await _StaffManagementApi.call(
              'add_legacy_approved_head',
              values: {
                'house_id': _houseId,
                'expected_row_version': expectedRowVersion,
                'replace_existing_head': true,
                'member': memberPayload,
              },
            );
            if (!mounted) return;
            await _load(rethrowOnError: true);
            if (!mounted) return;
            await widget.onStatusChanged();
            _showFeedback('Household Head replaced');
            return;
          } catch (retryError) {
            if (mounted) {
              _showFeedback(
                retryError.toString().replaceFirst('Exception: ', ''),
                isError: true,
              );
            }
            if (_isVersionConflictError(retryError)) {
              try {
                await _load(rethrowOnError: true);
              } catch (_) {}
            }
            return;
          }
        }
      }
      _showFeedback(
        error.toString().replaceFirst('Exception: ', ''),
        isError: true,
      );
      if (_isVersionConflictError(error)) {
        try {
          await _load(rethrowOnError: true);
        } catch (_) {}
      }
    } finally {
      if (mounted) {
        setState(() {
          _addingHead = false;
          _addingFamilyMember = false;
        });
      }
    }
  }

  static bool _shouldRefreshAfterDesignationError(
    Object error,
    int? statusCode,
  ) {
    if (error is _StaffApiException && error.isVersionConflict) return true;
    final appCode = error is _StaffApiException ? error.appCode : null;
    if (const {
      'STALE_MEMBER_ROW_VERSION',
      'HOUSEHOLD_HEAD_EXISTS',
      'LEGACY_HEAD_RESOLUTION_REQUIRED',
      'HOUSEHOLD_NO_LONGER_ELIGIBLE',
      'MEMBER_NOT_FOUND_OR_INELIGIBLE',
    }.contains(appCode)) {
      return true;
    }
    if (statusCode == 409 || statusCode == 404) return true;
    final lower = error.toString().toLowerCase();
    return lower.contains('changed') ||
        lower.contains('concurrent') ||
        lower.contains('modified by someone else') ||
        lower.contains('already exists') ||
        lower.contains('cannot be designated') ||
        lower.contains('no longer') ||
        lower.contains('approved') ||
        lower.contains('not found') ||
        lower.contains('40001') ||
        lower.contains('23505') ||
        lower.contains('p0002') ||
        lower.contains('p0004') ||
        lower.contains('23514');
  }

  static String _safeDesignationErrorMessage(Object error, int? statusCode) {
    final raw = (error is _StaffApiException
            ? error.message
            : error
                  .toString()
                  .replaceFirst('Exception: ', '')
                  .replaceFirst('Bad state: ', ''))
        .trim();
    final lower = raw.toLowerCase();
    final appCode = error is _StaffApiException ? error.appCode : null;

    switch (appCode) {
      case 'HEAD_NAME_MISMATCH':
        return 'Existing member full name must match the household Head Name.';
      case 'MEMBER_GENDER_INVALID':
        return 'The existing member must have a valid gender before Head designation.';
      case 'STALE_MEMBER_ROW_VERSION':
        return 'The member record changed elsewhere. Latest household details have been refreshed \u2014 please try again.';
      case 'HOUSEHOLD_HEAD_EXISTS':
        return 'A Household Head already exists for this household.';
      case 'LEGACY_HEAD_RESOLUTION_REQUIRED':
        return 'An existing member has an incomplete "hea" relationship. Update their relationship or set that member directly as Household Head first.';
      case 'HOUSEHOLD_NO_LONGER_ELIGIBLE':
        return 'Existing Head designation is restricted to eligible Approved households.';
      case 'MEMBER_NOT_FOUND_OR_INELIGIBLE':
        return 'The selected member is no longer eligible for Head designation.';
      case 'UNAUTHORIZED_STAFF':
        return 'Only active Admin or Committee staff members can designate an existing Household Head.';
      case 'TEMPORARY_DATABASE_CONTENTION':
        return 'Temporary database contention occurred. Please try again.';
      case 'INVALID_DESIGNATION_REQUEST':
      case 'UNKNOWN_DESIGNATION_ERROR':
        return 'Could not designate this member as Household Head. Please try again.';
    }

    if (error is _StaffApiException && error.isVersionConflict ||
        lower.contains('40001') ||
        lower.contains('modified by someone else') ||
        lower.contains('changed concurrently') ||
        lower.contains('record changed')) {
      return 'The member record changed elsewhere. Latest household details have been refreshed — please try again.';
    }
    if (lower.contains('40p01') ||
        lower.contains('contention') ||
        lower.contains('try again')) {
      return 'Temporary database contention occurred. Please try again.';
    }
    if (lower.contains('23505') ||
        (lower.contains('head') && lower.contains('already exists'))) {
      return 'A Household Head already exists for this household.';
    }
    if (lower.contains('incomplete "hea"') ||
        lower.contains('incomplete head ("hea")') ||
        lower.contains('legacy incomplete head')) {
      return 'An existing member has an incomplete "hea" relationship. Update their relationship or set that member directly as Household Head first.';
    }
    if (lower.contains('gender')) {
      return 'The existing member must have a valid gender before Head designation.';
    }
    if (lower.contains('name') &&
        (lower.contains('match') || lower.contains('mismatch'))) {
      return 'Existing member full name must match the household Head Name.';
    }
    if (lower.contains('not approved') ||
        lower.contains('no longer approved') ||
        lower.contains('restricted to approved')) {
      return 'Existing Head designation is restricted to Approved households.';
    }
    if (statusCode == 404 ||
        lower.contains('p0002') ||
        lower.contains('not found')) {
      return 'Household or member record was not found.';
    }
    if (statusCode == 401 ||
        statusCode == 403 ||
        lower.contains('42501') ||
        lower.contains('forbidden') ||
        lower.contains('unauthorized') ||
        lower.contains('active staff') ||
        lower.contains('inactive')) {
      return 'Only active Admin or Committee staff members can designate an existing Household Head.';
    }
    if (lower.contains('p0004') ||
        lower.contains('23514') ||
        lower.contains('cannot be designated') ||
        lower.contains('blank')) {
      return 'This member cannot be designated as Head for the household\'s current state.';
    }

    return 'Could not designate this member as Household Head. Please try again.';
  }

  Future<void> _designateApprovedExistingHead(
    Map<String, dynamic> member, {
    required Map<String, dynamic> house,
    VoidCallback? onExecutionStarted,
    ValueChanged<Map<String, dynamic>>? onMemberUpdatedAfterReload,
    ValueChanged<Map<String, dynamic>>? onHouseholdEligibilityReloaded,
  }) async {
    if (_loading || _anyMutationBusy) return;

    final memberId = member['id']?.toString().trim() ?? '';
    final expectedMemberRowVersion = _parsePositiveRowVersion(member);
    if (!_isCanonicalUuid(_houseId) ||
        !_isCanonicalUuid(memberId) ||
        expectedMemberRowVersion == null) {
      _showFeedback(
        'Member or household metadata is invalid. Refresh the household and try again.',
        isError: true,
      );
      return;
    }

    final memberName = _display(member['full_name'], fallback: 'this member');
    final houseNumber = _display(house['mahall_house_number'], fallback: _houseId);

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Designate as Household Head?'),
        content: Text(
          'Designate $memberName as the Household Head for Household $houseNumber?\n\n'
          '• Updates $memberName\'s existing member record relationship to Head.\n'
          '• Does not create a new member record.\n'
          '• Keeps the Approved status and expected member count unchanged.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF2E7D32),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(30),
              ),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Designate as Head'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    onExecutionStarted?.call();
    setState(() => _designatingHead = true);
    var designated = false;

    void notifyReloadedMember() {
      if (onMemberUpdatedAfterReload == null) return;
      final refreshedMembers = (_householdResponse?['members'] as List? ?? const [])
          .map(_map)
          .toList();
      for (final m in refreshedMembers) {
        if (m['id']?.toString().trim() == memberId) {
          onMemberUpdatedAfterReload(m);
          return;
        }
      }
    }

    void notifyReloadedEligibility() {
      final response = _householdResponse;
      if (response != null) onHouseholdEligibilityReloaded?.call(response);
    }

    try {
      final result = await _StaffManagementApi.call(
        'designate_approved_existing_head',
        values: {
          'house_id': _houseId,
          'member_id': memberId,
          'expected_member_row_version': expectedMemberRowVersion,
        },
      );
      final rawError = result['error'];
      final appCode = result['code'];
      if (result['success'] == false ||
          (rawError is String && rawError.trim().isNotEmpty)) {
        throw _StaffApiException(
          rawError is String && rawError.trim().isNotEmpty
              ? rawError.trim()
              : 'Could not designate this member as Household Head.',
          appCode: appCode is String ? appCode : null,
          isVersionConflict: appCode == 'STALE_MEMBER_ROW_VERSION',
        );
      }

      designated = true;
      if (!mounted) return;
      try {
        await _load(rethrowOnError: true);
        if (!mounted) return;
        notifyReloadedMember();
        notifyReloadedEligibility();
      } catch (_) {
        _showFeedback(
          'Household Head was designated, but latest household details could not be refreshed.',
          isError: true,
        );
        return;
      }
      try {
        await widget.onStatusChanged();
      } catch (_) {
        _showFeedback(
          '$memberName was designated as Household Head, but the dashboard could not be refreshed.',
          isError: true,
        );
        return;
      }
      if (!mounted) return;
      _showFeedback('$memberName designated as Household Head');
    } catch (error) {
      final statusCode = error is _StaffApiException ? error.statusCode : null;
      if (designated) {
        _showFeedback(
          'Household Head was designated, but a follow-up action could not be completed.',
          isError: true,
        );
      } else {
        if (_shouldRefreshAfterDesignationError(error, statusCode)) {
          try {
            await _load(rethrowOnError: true);
            notifyReloadedMember();
            notifyReloadedEligibility();
          } catch (_) {}
        }
        if (mounted) {
          _showFeedback(
            _safeDesignationErrorMessage(error, statusCode),
            isError: true,
          );
        }
      }
    } finally {
      if (mounted) {
        setState(() => _designatingHead = false);
      }
    }
  }

  static bool _shouldRefreshAfterTransferError(Object error, int? statusCode) {
    if (error is _StaffApiException && error.isVersionConflict) return true;
    final appCode = error is _StaffApiException ? error.appCode : null;
    if (const {
      'STALE_HEAD_TRANSFER_VERSION',
      'HEAD_UNIQUENESS_CONFLICT',
      'NO_CURRENT_HEAD',
      'AMBIGUOUS_LEGACY_HEAD',
      'LEGACY_HEAD_RESOLUTION_REQUIRED',
      'INELIGIBLE_HOUSEHOLD_STATUS',
      'HOUSEHOLD_STATUS_INCONSISTENT',
      'WARD_RECONCILIATION_REQUIRED',
      'LOCALITY_RECONCILIATION_REQUIRED',
      'MULTIPLE_HOUSEHOLD_DETAILS',
      'HEAD_TRANSFER_COMPLETENESS_FAILED',
      'TRANSFER_TARGET_NOT_FOUND',
      'TRANSFER_PRECONDITION_FAILED',
    }.contains(appCode)) {
      return true;
    }
    if (statusCode == 409 || statusCode == 404) return true;
    return _isVersionConflictError(error);
  }

  static String _safeTransferErrorMessage(Object error, int? statusCode) {
    final appCode = error is _StaffApiException ? error.appCode : null;
    final rawLower =
        (error is _StaffApiException ? error.message : error.toString())
            .toLowerCase();
    switch (appCode) {
      case 'UNAUTHORIZED_STAFF':
        return 'Only active Admin or Committee staff members can transfer Household Head.';
      case 'STALE_HEAD_TRANSFER_VERSION':
        return 'Household or member records changed elsewhere. Latest details have been refreshed — please try again.';
      case 'TEMPORARY_DATABASE_CONTENTION':
        return 'Temporary database contention occurred. Please try again.';
      case 'INVALID_SUCCESSOR_GENDER':
        return 'Selected successor must have a valid gender (Male, Female, or Other).';
      case 'INVALID_SUCCESSOR_NAME':
        return 'Selected successor must have a valid full name before becoming Household Head.';
      case 'NO_CURRENT_HEAD':
        return 'No current Household Head record exists for this household.';
      case 'AMBIGUOUS_LEGACY_HEAD':
        if (rawLower.contains('both a household head')) {
          return 'This household has both a Household Head and unresolved incomplete "hea" member relationship(s). Have the household update the "hea" member relationship before transferring Household Head.';
        }
        return 'Multiple members have incomplete "hea" relationships. Update those members before setting the Household Head.';
      case 'LEGACY_HEAD_RESOLUTION_REQUIRED':
        return 'An existing member has an incomplete "hea" relationship. Choose their new family relationship or set that member directly as Household Head.';
      case 'INELIGIBLE_HOUSEHOLD_STATUS':
        return 'Household Head transfer is only allowed for Incomplete, Pending review, or Approved households.';
      case 'HOUSEHOLD_STATUS_INCONSISTENT':
        return 'Household status and approval state are inconsistent. Reconcile household status before transferring Household Head.';
      case 'WARD_RECONCILIATION_REQUIRED':
        return 'Stored household ward conflicts with the official house assignment. Reconcile household ward before transferring Household Head.';
      case 'LOCALITY_RECONCILIATION_REQUIRED':
        return 'Stored household locality conflicts with the official house assignment. Reconcile household locality before transferring Household Head.';
      case 'INVALID_MEMBER_AGE_OR_DOB':
        return 'The current Household Head or selected successor has an invalid age or date of birth. Have the household update that member record before transferring Household Head.';
      case 'MULTIPLE_HOUSEHOLD_DETAILS':
        return 'Multiple household details records exist for this household. Resolve duplicates before transferring Household Head.';
      case 'HEAD_TRANSFER_COMPLETENESS_FAILED':
        return 'Household Head transfer could not satisfy household completeness rules. Verify member and household details and try again.';
      case 'HEAD_UNIQUENESS_CONFLICT':
        return 'Multiple Household Head records exist for this household. Resolve Head uniqueness first.';
      case 'TRANSFER_TARGET_NOT_FOUND':
        return 'Selected household or member record was not found. Latest details have been refreshed.';
      case 'TRANSFER_PRECONDITION_FAILED':
        return 'Household Head transfer could not be completed in the current household state.';
      case 'INVALID_HEAD_TRANSFER_REQUEST':
        if (rawLower.contains('"hea"') ||
            rawLower.contains('incomplete value')) {
          return 'Previous Household Head relationship cannot be incomplete value "hea". Enter a full family relationship.';
        }
        return 'Please check the selected household member and relationship details and try again.';
      case 'HEAD_TRANSFER_FAILED':
        return 'Could not transfer Household Head. Please try again.';
    }

    if (error is _StaffApiException && error.isVersionConflict) {
      return 'Household or member records changed elsewhere. Latest details have been refreshed — please try again.';
    }
    if (_isVersionConflictError(error)) {
      return 'Household or member records changed elsewhere. Latest details have been refreshed — please try again.';
    }
    final text = error.toString().replaceFirst('Exception: ', '').toLowerCase();
    if (text.contains('40p01') || text.contains('contention')) {
      return 'Temporary database contention occurred. Please try again.';
    }
    if (text.contains('both a household head')) {
      return 'This household has both a Household Head and unresolved incomplete "hea" member relationship(s). Have the household update the "hea" member relationship before transferring Household Head.';
    }
    if (text.contains('ambiguous') || text.contains('multiple members have')) {
      return 'Multiple members have incomplete "hea" relationships. Update those members before setting the Household Head.';
    }
    if (text.contains('legacy incomplete head')) {
      return 'An existing member has an incomplete "hea" relationship. Choose their new family relationship or set that member directly as Household Head.';
    }
    if (statusCode == 403 || text.contains('unauthorized') || text.contains('forbidden')) {
      return 'Only active Admin or Committee staff members can transfer Household Head.';
    }
    return 'Could not transfer Household Head. Please try again.';
  }

  Future<void> _executeStaffHeadAction({
    required String? prevHeadId,
    required int? prevHeadVersion,
    required String? prevHeadNewRelation,
    required String newHeadId,
    required int newHeadVersion,
    required String newHeadName,
    required int? detailsVersion,
    required String? transferReason,
    required bool showRelationReminder,
  }) async {
    setState(() => _transferringHead = true);
    var transferred = false;

    try {
      final result = await _StaffManagementApi.call(
        'transfer_household_head',
        values: {
          'house_id': _houseId,
          if (prevHeadId != null) 'previous_head_member_id': prevHeadId,
          'new_head_member_id': newHeadId,
          if (prevHeadNewRelation != null)
            'previous_head_new_relation': prevHeadNewRelation,
          if (prevHeadVersion != null)
            'expected_previous_head_row_version': prevHeadVersion,
          'expected_new_head_row_version': newHeadVersion,
          if (detailsVersion != null)
            'expected_details_row_version': detailsVersion,
          if (transferReason != null) 'transfer_reason': transferReason,
        },
      );
      final rawError = result['error'];
      final appCode = result['code'];
      if (result['success'] == false ||
          (rawError is String && rawError.trim().isNotEmpty)) {
        throw _StaffApiException(
          rawError is String && rawError.trim().isNotEmpty
              ? rawError.trim()
              : 'Could not transfer Household Head.',
          appCode: appCode is String ? appCode : null,
          isVersionConflict: appCode == 'STALE_HEAD_TRANSFER_VERSION',
        );
      }

      transferred = true;
      if (!mounted) return;
      try {
        await _load(rethrowOnError: true);
      } catch (_) {
        _showFeedback(
          'Household Head changed to $newHeadName, but latest household details could not be refreshed.',
          isError: true,
        );
        return;
      }
      if (!mounted) return;
      setState(() {
        _showPostTransferRelationReminder = showRelationReminder;
      });
      try {
        await widget.onStatusChanged();
      } catch (_) {
        _showFeedback(
          'Household Head changed to $newHeadName, but the dashboard could not be refreshed.',
          isError: true,
        );
        return;
      }
      if (!mounted) return;
      _showFeedback('$newHeadName is now the Household Head');
    } catch (error) {
      final statusCode = error is _StaffApiException ? error.statusCode : null;
      if (transferred) {
        _showFeedback(
          'Household Head was updated, but a follow-up refresh failed.',
          isError: true,
        );
      } else {
        if (_shouldRefreshAfterTransferError(error, statusCode)) {
          try {
            await _load(rethrowOnError: true);
          } catch (_) {}
        }
        if (mounted) {
          _showFeedback(
            _safeTransferErrorMessage(error, statusCode),
            isError: true,
          );
        }
      }
    } finally {
      if (mounted) {
        setState(() => _transferringHead = false);
      }
    }
  }

  Future<void> _setOrTransferHeadForStaff({
    required Map<String, dynamic> house,
    required Map<String, dynamic>? details,
    required List<Map<String, dynamic>> members,
    Map<String, dynamic>? preselectedMember,
  }) async {
    if (_loading || _anyMutationBusy) return;

    final status = house['status']?.toString().trim().toLowerCase() ?? '';
    final isApprovedFlag = house['is_approved'] == true;
    final hasConsistentStatus =
        (status == 'approved' && isApprovedFlag) ||
        ((status == 'draft' || status == 'pending') && !isApprovedFlag);
    if (!hasConsistentStatus || !_isCanonicalUuid(_houseId)) {
      _showFeedback(
        'Household Head change is not available for this household state.',
        isError: true,
      );
      return;
    }

    final analysis = analyzeHouseholdHeadRecords(members);
    if (analysis.isAmbiguous) {
      final String message;
      switch (analysis.state) {
        case HouseholdHeadRecordState.multipleHeads:
          message =
              'Multiple Household Head records exist; resolve duplicates first.';
        case HouseholdHeadRecordState.headWithLegacyHea:
          message =
              'This household has both a Household Head and unresolved incomplete "hea" member relationship(s); have the household update the "hea" member relationship before transferring Household Head.';
        case HouseholdHeadRecordState.ambiguousLegacyHea:
        case HouseholdHeadRecordState.singleLegacyHea:
        case HouseholdHeadRecordState.singleHead:
        case HouseholdHeadRecordState.headless:
          message =
              'Multiple members have incomplete "hea" relationships; update those members before setting the Household Head.';
      }
      _showFeedback(message, isError: true);
      return;
    }

    int? detailsVersion;
    if (details != null) {
      detailsVersion = await _requireDetailsRowVersion(details);
      if (detailsVersion == null || !mounted) return;
    }

    final singleHead = analysis.singleHead;
    final singleHea = analysis.singleLegacyHea;
    final targetId = preselectedMember?['id']?.toString().trim() ?? '';

    final Map<String, dynamic>? priorMember =
        singleHead ??
        (singleHea != null &&
                (preselectedMember == null ||
                    (singleHea['id']?.toString().trim() ?? '') != targetId)
            ? singleHea
            : null);

    // First-Head designation (headless) OR normalizing the single legacy 'hea' member directly
    if (priorMember == null) {
      if (preselectedMember != null) {
        final issue = successorEligibilityIssue(
          preselectedMember,
          currentHeadId: '',
        );
        if (issue != null) {
          _showFeedback(issue, isError: true);
          return;
        }
      }
      final input = await showFirstHouseholdHeadDialog(
        context: context,
        members: members,
        preselectedMember: preselectedMember,
        detailsHeadName: details?['head_name']?.toString(),
        isNormalizingLegacyHea: singleHea != null,
      );
      if (input == null || !mounted) return;

      Map<String, dynamic>? selected;
      for (final m in members) {
        if (m['id']?.toString().trim() == input.newHeadMemberId) {
          selected = m;
          break;
        }
      }
      final newHeadVersion = selected == null
          ? null
          : _parsePositiveRowVersion(selected);
      if (!_isCanonicalUuid(input.newHeadMemberId) ||
          selected == null ||
          newHeadVersion == null) {
        try {
          await _load(rethrowOnError: true);
        } catch (_) {}
        _showFeedback(
          'Selected member metadata changed. Latest details have been refreshed — please try again.',
          isError: true,
        );
        return;
      }

      await _executeStaffHeadAction(
        prevHeadId: null,
        prevHeadVersion: null,
        prevHeadNewRelation: null,
        newHeadId: input.newHeadMemberId,
        newHeadVersion: newHeadVersion,
        newHeadName: input.newHeadFullName,
        detailsVersion: detailsVersion,
        transferReason: input.transferReason,
        showRelationReminder: false,
      );
      return;
    }

    final prevHeadId = priorMember['id']?.toString().trim() ?? '';
    final prevHeadVersion = _parsePositiveRowVersion(priorMember);
    if (!_isCanonicalUuid(prevHeadId)) {
      _showFeedback(
        'Household Head metadata is invalid. Refresh and try again.',
        isError: true,
      );
      return;
    }
    if (prevHeadVersion == null) {
      try {
        await _load(rethrowOnError: true);
      } catch (_) {}
      _showFeedback(
        'Member version metadata was refreshed. Please try changing Household Head again.',
        isError: true,
      );
      return;
    }

    final input = await showHouseholdHeadTransferDialog(
      context: context,
      currentHead: priorMember,
      members: members,
      preselectedNewHeadMemberId: preselectedMember != null ? targetId : null,
      isLegacyHeaReplacement: singleHead == null && singleHea != null,
    );
    if (input == null || !mounted) return;

    Map<String, dynamic>? selectedNewHead;
    for (final m in members) {
      if (m['id']?.toString().trim() == input.newHeadMemberId) {
        selectedNewHead = m;
        break;
      }
    }
    final newHeadVersion = selectedNewHead == null
        ? null
        : _parsePositiveRowVersion(selectedNewHead);
    if (!_isCanonicalUuid(input.newHeadMemberId) ||
        selectedNewHead == null ||
        newHeadVersion == null) {
      try {
        await _load(rethrowOnError: true);
      } catch (_) {}
      _showFeedback(
        'Selected member metadata changed. Latest details have been refreshed — please try again.',
        isError: true,
      );
      return;
    }

    final hasOtherFamilyMembers = members.any((m) {
      final id = m['id']?.toString().trim();
      return id != null && id != prevHeadId && id != input.newHeadMemberId;
    });

    await _executeStaffHeadAction(
      prevHeadId: prevHeadId,
      prevHeadVersion: prevHeadVersion,
      prevHeadNewRelation: input.previousHeadNewRelation,
      newHeadId: input.newHeadMemberId,
      newHeadVersion: newHeadVersion,
      newHeadName: input.newHeadFullName,
      detailsVersion: detailsVersion,
      transferReason: input.transferReason,
      showRelationReminder: hasOtherFamilyMembers,
    );
  }

  Future<void> _transferHouseholdHead({
    required Map<String, dynamic> house,
    required Map<String, dynamic>? details,
    required List<Map<String, dynamic>> members,
  }) =>
      _setOrTransferHeadForStaff(
        house: house,
        details: details,
        members: members,
      );

  Future<void> _removeHousehold() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Release household claim & remove data?'),
        content: Text(
          'Household ${_display(widget.household['mahall_house_number'])}, its household details, members, and approval records will be permanently removed. The official Mahall house record will be released back to unclaimed status.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(30),
              ),
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove permanently'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _removing = true);

    try {
      final response = await _StaffManagementApi.call(
        'remove_household',
        values: {'house_id': _houseId},
      );

      if (mounted) {
        final authStatus = response['auth_cleanup_status'];
        if (authStatus == 'pending_cleanup') {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Household claim released, but Auth account cleanup is pending reconciliation.',
              ),
              backgroundColor: Colors.orange,
              duration: Duration(seconds: 5),
            ),
          );
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Household claim released successfully.'),
              backgroundColor: Color(0xFF2E7D32),
            ),
          );
        }
        Navigator.of(context).pop(true);
      }
    } catch (error) {
      if (!mounted) return;

      final msg = error.toString().replaceFirst('Exception: ', '');
      final isPendingCleanup =
          msg.contains('pending reconciliation') ||
          msg.contains('Auth account cleanup');

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(msg),
          backgroundColor: isPendingCleanup
              ? Colors.orange
              : Theme.of(context).colorScheme.error,
          duration: isPendingCleanup
              ? const Duration(seconds: 6)
              : const Duration(seconds: 4),
        ),
      );

      if (isPendingCleanup) {
        Navigator.of(context).pop(true);
      } else {
        setState(() => _removing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF9FAFB),
      appBar: AppBar(
        toolbarHeight: 68,
        title: Text(
          'Household ${_display(widget.household['mahall_house_number'])}',
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        backgroundColor: const Color(0xFF2E7D32),
        foregroundColor: Colors.white,
        elevation: 0,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.only(
            bottomLeft: Radius.circular(18),
            bottomRight: Radius.circular(18),
          ),
        ),
        leading: IconButton(
          tooltip: MaterialLocalizations.of(context).backButtonTooltip,
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => Navigator.of(context).pop(),
        ),
        actions: [
          IconButton(
            tooltip: 'Remove household permanently',
            onPressed: _removing || _approving ? null : _removeHousehold,
            icon: _removing
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.delete_outline_rounded),
          ),
          IconButton(
            tooltip: 'Refresh details',
            onPressed: _loading || _anyMutationBusy ? null : _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: _buildDetailBody(context),
    );
  }

  Widget _buildDetailBody(BuildContext context) {
    if (_loading && _householdResponse == null) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_error != null && _householdResponse == null) {
      return _StateMessage(
        icon: Icons.cloud_off_outlined,
        title: 'Could not load household',
        message: _error!,
        actionLabel: 'Try again',
        onAction: _refresh,
      );
    }

    final response = _householdResponse!;
    final house = _map(response['household']);
    final details = response['details'] == null
        ? null
        : _map(response['details']);
    final members = (response['members'] as List? ?? const [])
        .map(_map)
        .toList();
    final isApproved =
        house['is_approved'] == true || house['status'] == 'approved';
    final isDraft = house['status'] == 'draft' && !isApproved;
    final isPending = house['status'] == 'pending' && !isApproved;
    final orderedMembers = [
      ...members.where(_isHeadMemberMap),
      ...members.where((m) => !_isHeadMemberMap(m)),
    ];
    final completeness = _map(response['completeness']);
    final progressSummary = HouseholdProgressSummary.fromCompleteness(
      completeness.isEmpty ? null : completeness,
    );
    final hasHeadMember = completeness.containsKey('has_head_member') &&
            completeness['has_head_member'] is bool
        ? completeness['has_head_member'] == true
        : members.any(_isHeadMemberMap);
    final headMemberValid = completeness['head_member_valid'] == true;
    final headNameMatches = completeness['head_name_matches'] == true;
    final incompleteMemberCount =
        (completeness['incomplete_member_count'] as num?)?.toInt() ?? 0;
    final serverLegacyHeaCount =
        (completeness['legacy_hea_member_count'] as num?)?.toInt() ?? 0;
    final localLegacyHeaCount = members.where(isLegacyHeaMemberRecord).length;
    final legacyHeaCount = serverLegacyHeaCount > localLegacyHeaCount
        ? serverLegacyHeaCount
        : localLegacyHeaCount;
    final hasLegacyHeadMissingField =
        completeness['missing_fields'] is List &&
        (completeness['missing_fields'] as List).any(
          (item) => item?.toString().trim() == 'legacy_head_relation',
        );
    final hasUnresolvedLegacyHea =
        legacyHeaCount > 0 || hasLegacyHeadMissingField;
    final otherIncompleteCount = (incompleteMemberCount - legacyHeaCount).clamp(
      0,
      incompleteMemberCount,
    );
    final allMembersValidAndEntered =
        progressSummary.isVerified &&
        progressSummary.allMembersEntered &&
        progressSummary.membersValid &&
        progressSummary.hasHeadMember &&
        progressSummary.headMemberValid &&
        progressSummary.headNameMatches;
    final legacyMissingCount =
        (isPending || isApproved) &&
        details != null &&
        details['expected_member_count'] == null;
    final legacyPendingMissingCount = isPending && legacyMissingCount;
    final legacyApprovedMissingCount = isApproved && legacyMissingCount;
    final legacyApprovedMissingHead =
        isApproved &&
        details != null &&
        !hasHeadMember &&
        !hasUnresolvedLegacyHea;
    final showStatusOrLegacyBanner =
        isDraft ||
        isPending ||
        legacyApprovedMissingHead ||
        legacyApprovedMissingCount ||
        (isApproved && hasUnresolvedLegacyHea);
    final pendingIncompleteWarning =
        isPending && completeness.isNotEmpty && completeness['is_complete'] != true;

    String statusBannerText() {
      if (isDraft) {
        if (hasUnresolvedLegacyHea) {
          if (legacyHeaCount > 0 && otherIncompleteCount > 0) {
            return 'Incomplete — missing information. $legacyHeaCount family member(s) have an incomplete "hea" relationship and $otherIncompleteCount other family member(s) need Full Name or Gender.';
          }
          if (legacyHeaCount > 0) {
            return 'Incomplete — missing information. $legacyHeaCount family member(s) have an incomplete "hea" relationship that must be resolved before submission.';
          }
          return 'Incomplete — missing information. Unresolved legacy "hea" relationship(s) must be updated before submission.';
        }
        if (incompleteMemberCount > 0) {
          return 'Incomplete — missing information. $incompleteMemberCount family member(s) still need Full Name or Gender.';
        }
        if (!hasHeadMember) {
          return 'Incomplete — missing information. Household Head member record must be registered before submission.';
        }
        if (!headMemberValid || !headNameMatches) {
          return 'Incomplete — missing information. Verify Household Head Full Name and Gender match House Details.';
        }
        if (allMembersValidAndEntered) {
          return 'Incomplete — missing information. All household members entered; complete remaining details so it moves to Pending review automatically.';
        }
        return 'Incomplete — missing information. Once household details, expected member count, and all family members are entered, it moves to Pending review automatically.';
      }
      if (isApproved) {
        if (hasUnresolvedLegacyHea) {
          return legacyApprovedMissingCount
              ? 'Approved legacy household — unresolved incomplete "hea" relationship(s) detected. Update or set Household Head safely first before adding a Head or reconciling expected member count.'
              : 'Approved legacy household — unresolved incomplete "hea" relationship(s) detected. Update or resolve those member relationships cleanly.';
        }
        if (legacyApprovedMissingHead && legacyApprovedMissingCount) {
          return 'Approved legacy household — Household Head member record and expected count need verification. Add the Household Head and any missing family members first, then reconcile exact expected member count.';
        }
        if (legacyApprovedMissingHead) {
          return 'Approved legacy household — Household Head member record is missing. Add the verified Household Head without affecting approval status or existing members.';
        }
        return 'Approved legacy household — expected member count is unset. Add any missing family members first, then reconcile expected count to match total registered members (${members.length}).';
      }
      if (hasUnresolvedLegacyHea) {
        if (legacyHeaCount > 0 && otherIncompleteCount > 0) {
          return 'Pending review — $legacyHeaCount member(s) have an incomplete "hea" relationship and $otherIncompleteCount other member(s) need Full Name or Gender before approval.';
        }
        return 'Pending review — unresolved incomplete "hea" member relationship(s) must be updated before approval.';
      }
      if (!hasHeadMember) {
        return 'Pending review — Household Head member record is missing and must be registered before approval.';
      }
      if (!headMemberValid || !headNameMatches) {
        return 'Pending review — Household Head Full Name and Gender must match House Details before approval.';
      }
      if (legacyPendingMissingCount) {
        return 'Pending review — legacy household missing expected member count. Reconcile the expected count before approving.';
      }
      if (pendingIncompleteWarning) {
        if (incompleteMemberCount > 0) {
          return 'Pending review — $incompleteMemberCount member(s) missing Full Name or Gender; complete before approval.';
        }
        return 'Pending review — household completeness requirements must be met before approval.';
      }
      if (allMembersValidAndEntered) {
        return 'Pending review — All household members entered.';
      }
      return 'Pending review';
    }

    return Column(
      children: [
        if (_loading) const LinearProgressIndicator(),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: SizedBox(
              width: double.infinity,
              child: _ErrorBanner(message: _error!),
            ),
          ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _refresh,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
              children: [
                if (showStatusOrLegacyBanner)
                  Container(
                    margin: const EdgeInsets.only(bottom: 16),
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      color: isDraft
                          ? const Color(0xFFF0FDF4)
                          : const Color(0xFFFFFBEB),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: isDraft
                            ? const Color(0xFFBBF7D0)
                            : const Color(0xFFFDE68A),
                        width: 1.2,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(7),
                              decoration: BoxDecoration(
                                color: isDraft
                                    ? const Color(0xFFDCFCE7)
                                    : const Color(0xFFFEF3C7),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Icon(
                                isDraft
                                    ? Icons.edit_note_rounded
                                    : Icons.hourglass_top_rounded,
                                size: 18,
                                color: isDraft
                                    ? const Color(0xFF2E7D32)
                                    : const Color(0xFFB45309),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Text(
                                  statusBannerText(),
                                  style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 13.5,
                                    color: isDraft
                                        ? const Color(0xFF1B5E20)
                                        : const Color(0xFF92400E),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          children: [
                            if (isDraft)
                              FilledButton.icon(
                                style: FilledButton.styleFrom(
                                  backgroundColor: const Color(0xFF2E7D32),
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 18,
                                    vertical: 11,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(30),
                                  ),
                                ),
                                onPressed:
                                    _submitting ||
                                        _approving ||
                                        _removing ||
                                        _reconciling ||
                                        _addingHead
                                    ? null
                                    : _submitHousehold,
                                icon: _submitting
                                    ? const SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Colors.white,
                                        ),
                                      )
                                    : const Icon(Icons.send_rounded, size: 17),
                                label: Text(
                                  _submitting
                                      ? 'Submitting'
                                      : 'Submit for Approval',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            if (legacyApprovedMissingHead)
                              FilledButton.icon(
                                style: FilledButton.styleFrom(
                                  backgroundColor: const Color(0xFFB45309),
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 11,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(30),
                                  ),
                                ),
                                onPressed: _anyMutationBusy
                                    ? null
                                    : () => _addLegacyApprovedMember(
                                        details,
                                        asHead: true,
                                      ),
                                icon: _addingHead
                                    ? const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Colors.white,
                                        ),
                                      )
                                    : const Icon(
                                        Icons.person_add_alt_1_rounded,
                                        size: 18,
                                      ),
                                label: Text(
                                  _addingHead
                                      ? 'Adding Head'
                                      : 'Add Household Head',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            if (isApproved &&
                                legacyApprovedMissingCount &&
                                hasHeadMember &&
                                !hasUnresolvedLegacyHea)
                              OutlinedButton.icon(
                                key: const ValueKey(
                                  'staff_replace_household_head_button',
                                ),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: const Color(0xFFB45309),
                                  backgroundColor: Colors.white,
                                  side: const BorderSide(
                                    color: Color(0xFFB45309),
                                    width: 1.3,
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 11,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(30),
                                  ),
                                ),
                                onPressed: _anyMutationBusy
                                    ? null
                                    : () => _addLegacyApprovedMember(
                                        details,
                                        asHead: true,
                                        hasExistingHead: true,
                                        existingHeadName: members
                                            .where(_isHeadMemberMap)
                                            .firstOrNull?['full_name']
                                            ?.toString()
                                            .trim(),
                                      ),
                                icon: _addingHead
                                    ? const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Color(0xFFB45309),
                                        ),
                                      )
                                    : const Icon(
                                        Icons.swap_horiz_rounded,
                                        size: 18,
                                      ),
                                label: Text(
                                  _addingHead
                                      ? 'Replacing Head'
                                      : 'Replace Household Head',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            if (legacyApprovedMissingCount)
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: const Color(0xFF2E7D32),
                                  backgroundColor: Colors.white,
                                  side: const BorderSide(
                                    color: Color(0xFF2E7D32),
                                    width: 1.3,
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 11,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(30),
                                  ),
                                ),
                                onPressed: _anyMutationBusy
                                    ? null
                                    : () => _addLegacyApprovedMember(
                                        details,
                                        asHead: false,
                                      ),
                                icon: _addingFamilyMember
                                    ? const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Color(0xFF2E7D32),
                                        ),
                                      )
                                    : const Icon(
                                        Icons.group_add_outlined,
                                        size: 18,
                                      ),
                                label: Text(
                                  _addingFamilyMember
                                      ? 'Adding Member'
                                      : 'Add Family Member',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            if (legacyMissingCount)
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: const Color(0xFFB45309),
                                  backgroundColor: Colors.white,
                                  side: const BorderSide(
                                    color: Color(0xFFF59E0B),
                                    width: 1.3,
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 11,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(30),
                                  ),
                                ),
                                onPressed:
                                    _anyMutationBusy ||
                                        !hasHeadMember ||
                                        members.isEmpty ||
                                        incompleteMemberCount > 0 ||
                                        hasUnresolvedLegacyHea
                                    ? null
                                    : () => _reconcileExpectedMemberCount(
                                        details,
                                        members,
                                        isApproved: isApproved,
                                      ),
                                icon: _reconciling
                                    ? const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Color(0xFFB45309),
                                        ),
                                      )
                                    : const Icon(
                                        Icons.groups_outlined,
                                        size: 18,
                                      ),
                                label: Text(
                                  _reconciling
                                      ? 'Reconciling'
                                      : 'Reconcile Expected Count',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            if (isPending)
                              FilledButton.icon(
                                style: FilledButton.styleFrom(
                                  backgroundColor: const Color(0xFF2E7D32),
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 18,
                                    vertical: 11,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(30),
                                  ),
                                ),
                                onPressed: _approving || _removing || _reconciling
                                    ? null
                                    : _approveHousehold,
                                icon: _approving
                                    ? const SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Colors.white,
                                        ),
                                      )
                                    : const Icon(
                                        Icons.check_circle_outline_rounded,
                                        size: 18,
                                      ),
                                label: Text(
                                  _approving ? 'Approving' : 'Approve',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            if (isDraft || isPending)
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: const Color(0xFFDC2626),
                                  backgroundColor: Colors.white,
                                  side: const BorderSide(
                                    color: Color(0xFFFCA5A5),
                                    width: 1.3,
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 18,
                                    vertical: 11,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(30),
                                  ),
                                ),
                                onPressed: _approving || _removing
                                    ? null
                                    : _removeHousehold,
                                icon: _removing
                                    ? const SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Color(0xFFDC2626),
                                        ),
                                      )
                                    : const Icon(
                                        Icons.delete_outline_rounded,
                                        size: 18,
                                      ),
                                label: Text(
                                  _removing ? 'Removing' : 'Remove',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                _InfoCard(
                  title: 'Household details',
                  trailing:
                      const {
                        'draft',
                        'pending',
                        'approved',
                      }.contains(
                        house['status']?.toString().trim().toLowerCase() ?? '',
                      )
                      ? Wrap(
                          spacing: 4,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            TextButton.icon(
                              key: const ValueKey(
                                'staff_issue_household_reset_code_button',
                              ),
                              onPressed: _loading || _anyMutationBusy
                                  ? null
                                  : () =>
                                        _issueHouseholdResetCode(house, details),
                              icon: _issuingResetCode
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Color(0xFF2E7D32),
                                      ),
                                    )
                                  : const Icon(
                                      Icons.lock_reset_rounded,
                                      size: 17,
                                    ),
                              label: Text(
                                _issuingResetCode
                                    ? 'Generating...'
                                    : 'Issue Reset Code',
                              ),
                              style: TextButton.styleFrom(
                                foregroundColor: const Color(0xFF2E7D32),
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                ),
                              ),
                            ),
                            if (details != null)
                              TextButton.icon(
                                key: const ValueKey(
                                  'staff_edit_household_details_button',
                                ),
                                onPressed: _loading || _anyMutationBusy
                                    ? null
                                    : () =>
                                          _editHouseholdDetails(house, details),
                                icon: const Icon(Icons.edit_outlined, size: 17),
                                label: const Text('Edit'),
                                style: TextButton.styleFrom(
                                  foregroundColor: const Color(0xFF2E7D32),
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                  ),
                                ),
                              ),
                          ],
                        )
                      : null,
                  children: [
                    if (details == null)
                      const Padding(
                        padding: EdgeInsets.only(bottom: 8),
                        child: Text(
                          'Household details have not been entered yet and cannot be edited here.',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: Color(0xFF6B7280),
                          ),
                        ),
                      ),
                    _InfoRow(
                      label: 'House number',
                      value: _display(house['mahall_house_number']),
                    ),
                    _InfoRow(
                      label: 'Household status',
                      value: _display(house['status'], fallback: 'Pending'),
                    ),
                    _InfoRow(
                      label: 'Head of household',
                      value: _display(details?['head_name']),
                    ),
                    _InfoRow(
                      label: 'Father name',
                      value: _display(details?['father_name']),
                    ),
                    _InfoRow(
                      label: 'Father alive',
                      value: details?['father_alive'] == null
                          ? 'Not provided'
                          : (details!['father_alive'] == true ? 'Yes' : 'No'),
                    ),
                    _InfoRow(
                      label: 'House name',
                      value: _display(details?['house_name']),
                    ),
                    _InfoRow(
                      label: 'Ward / locality',
                      value: [
                        if (_display(
                              details?['mahall_ward_number'],
                              fallback: '',
                            ) !=
                            '')
                          'Ward ${details?['mahall_ward_number']}',
                        if (_display(details?['locality'], fallback: '') != '')
                          details?['locality'],
                      ].join(' • ').ifEmpty('Not provided'),
                    ),
                    _InfoRow(
                      label: 'Contact phone',
                      value: _display(details?['phone_number']),
                    ),
                    _InfoRow(
                      label: 'WhatsApp number',
                      value: _display(details?['whatsapp_number']),
                    ),
                    _InfoRow(
                      label: 'House type',
                      value: _display(details?['house_type']),
                    ),
                    _InfoRow(
                      label: 'Card type',
                      value: _display(details?['ration_card_type']),
                    ),
                    _InfoRow(
                      label: 'Expected members',
                      value: _display(details?['expected_member_count']),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.groups_rounded,
                            size: 20,
                            color: Color(0xFF2E7D32),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Members (${members.length})',
                            style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF111827),
                            ),
                          ),
                        ],
                      ),
                      if ((((house['status']?.toString().trim().toLowerCase() ??
                                      '') ==
                                  'approved' &&
                              house['is_approved'] == true) ||
                          (const {'draft', 'pending'}.contains(
                                house['status']
                                        ?.toString()
                                        .trim()
                                        .toLowerCase() ??
                                    '',
                              ) &&
                              house['is_approved'] != true)) &&
                          analyzeHouseholdHeadRecords(members).state ==
                              HouseholdHeadRecordState.singleHead &&
                          members.any((m) => !_isHeadMemberMap(m)))
                        OutlinedButton.icon(
                          key: const ValueKey('staff_change_head_button'),
                          onPressed: _loading || _anyMutationBusy
                              ? null
                              : () => _transferHouseholdHead(
                                    house: house,
                                    details: details,
                                    members: members,
                                  ),
                          icon: _transferringHead
                              ? const SizedBox(
                                  width: 15,
                                  height: 15,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Color(0xFF2E7D32),
                                  ),
                                )
                              : const Icon(Icons.swap_horiz_rounded, size: 17),
                          label: Text(
                            _transferringHead
                                ? 'Updating Head'
                                : 'Change Household Head',
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFF2E7D32),
                            backgroundColor: Colors.white,
                            side: const BorderSide(
                              color: Color(0xFF2E7D32),
                              width: 1.2,
                            ),
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(24),
                            ),
                          ),
                        )
                      else if ((((house['status']?.toString().trim().toLowerCase() ??
                                      '') ==
                                  'approved' &&
                              house['is_approved'] == true) ||
                          (const {'draft', 'pending'}.contains(
                                house['status']
                                        ?.toString()
                                        .trim()
                                        .toLowerCase() ??
                                    '',
                              ) &&
                              house['is_approved'] != true)) &&
                          (analyzeHouseholdHeadRecords(members).state ==
                                  HouseholdHeadRecordState.headless ||
                              analyzeHouseholdHeadRecords(members).state ==
                                  HouseholdHeadRecordState.singleLegacyHea) &&
                          members.any(
                            (m) =>
                                !_isHeadMemberMap(m) &&
                                successorEligibilityIssue(
                                      m,
                                      currentHeadId: '',
                                    ) ==
                                    null,
                          ))
                        OutlinedButton.icon(
                          key: const ValueKey('staff_set_first_head_button'),
                          onPressed: _loading || _anyMutationBusy
                              ? null
                              : () => _setOrTransferHeadForStaff(
                                    house: house,
                                    details: details,
                                    members: members,
                                  ),
                          icon: _transferringHead
                              ? const SizedBox(
                                  width: 15,
                                  height: 15,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Color(0xFF2E7D32),
                                  ),
                                )
                              : const Icon(
                                  Icons.verified_user_outlined,
                                  size: 17,
                                ),
                          label: Text(
                            _transferringHead
                                ? 'Updating Head'
                                : 'Set Household Head',
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFF2E7D32),
                            backgroundColor: Colors.white,
                            side: const BorderSide(
                              color: Color(0xFF2E7D32),
                              width: 1.2,
                            ),
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(24),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (analyzeHouseholdHeadRecords(members).isAmbiguous ||
                    analyzeHouseholdHeadRecords(members).singleLegacyHea !=
                        null) ...[
                  const SizedBox(height: 10),
                  Container(
                    key: const ValueKey('staff_legacy_head_notice_banner'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFFBEB),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xFFFDE68A)),
                    ),
                    child: Text(
                      switch (analyzeHouseholdHeadRecords(members).state) {
                        HouseholdHeadRecordState.multipleHeads =>
                          'Multiple Household Head records exist; resolve duplicates before changing Household Head.',
                        HouseholdHeadRecordState.headWithLegacyHea =>
                          'This household has both a Household Head and unresolved incomplete "hea" member relationship(s). Have the household update the "hea" member relationship before changing Household Head.',
                        HouseholdHeadRecordState.ambiguousLegacyHea =>
                          'Multiple members have incomplete "hea" relationships; update them before setting the Household Head.',
                        HouseholdHeadRecordState.singleLegacyHea =>
                          'Legacy "hea" relationship detected on an existing member. Use "Set as Household Head" on any eligible member to resolve safely.',
                        HouseholdHeadRecordState.singleHead ||
                        HouseholdHeadRecordState.headless => '',
                      },
                      style: const TextStyle(
                        fontSize: 12,
                        color: Color(0xFF92400E),
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
                if (_showPostTransferRelationReminder) ...[
                  const SizedBox(height: 10),
                  buildPostTransferRelationReviewBanner(
                    message:
                        'Household Head updated. Other family members\' relationships are preserved as entered; the household can review and update them via Edit Member if needed.',
                    onDismiss: () {
                      setState(() => _showPostTransferRelationReminder = false);
                    },
                  ),
                ],
                const SizedBox(height: 12),
                if (members.isEmpty)
                  const _InlineEmptyState(
                    icon: Icons.groups_outlined,
                    message: 'No members are recorded for this household.',
                  )
                else
                  ...orderedMembers.map((member) {
                    final isHead = _isHeadMemberMap(member);
                    final canDesignateAsHead =
                        _isMemberEligibleForHeadDesignation(
                          member,
                          house: house,
                          details: details,
                          members: members,
                          completeness: completeness,
                        );
                    final age = _resolveMemberAge(member);
                    final isFemale = member['gender'] == 'Female';
                    final memberId = member['id']?.toString().trim() ?? '';
                    return Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: const Color(0xFFE5E7EB)),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x0A000000),
                            blurRadius: 12,
                            offset: Offset(0, 3),
                          ),
                        ],
                      ),
                      child: Material(
                        color: Colors.transparent,
                        borderRadius: BorderRadius.circular(18),
                        clipBehavior: Clip.antiAlias,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            InkWell(
                              onTap: () => _openMember(
                                member,
                                house: house,
                                details: details,
                                canDesignateAsHead: canDesignateAsHead,
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 14,
                                ),
                                child: Row(
                                  children: [
                                    Container(
                                      width: 44,
                                      height: 44,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: isFemale
                                            ? const Color(0xFFFCE7F3)
                                            : const Color(0xFFE8F5E9),
                                      ),
                                      child: Icon(
                                        isFemale
                                            ? Icons.female_rounded
                                            : member['gender'] == 'Male'
                                            ? Icons.male_rounded
                                            : Icons.person_outline_rounded,
                                        color: isFemale
                                            ? const Color(0xFFDB2777)
                                            : const Color(0xFF2E7D32),
                                        size: 22,
                                      ),
                                    ),
                                    const SizedBox(width: 14),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Wrap(
                                            spacing: 8,
                                            runSpacing: 4,
                                            crossAxisAlignment:
                                                WrapCrossAlignment.center,
                                            children: [
                                              Text(
                                                _display(member['full_name']),
                                                style: const TextStyle(
                                                  fontSize: 15,
                                                  fontWeight: FontWeight.w700,
                                                  color: Color(0xFF111827),
                                                ),
                                              ),
                                              if (isHead)
                                                Container(
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: 8,
                                                        vertical: 2,
                                                      ),
                                                  decoration: BoxDecoration(
                                                    color: const Color(
                                                      0xFFE8F5E9,
                                                    ),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          20,
                                                        ),
                                                    border: Border.all(
                                                      color: const Color(
                                                        0xFF2E7D32,
                                                      ).withValues(alpha: 0.4),
                                                    ),
                                                  ),
                                                  child: const Text(
                                                    'Household Head',
                                                    style: TextStyle(
                                                      fontSize: 11,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      color: Color(0xFF2E7D32),
                                                    ),
                                                  ),
                                                ),
                                            ],
                                          ),
                                          const SizedBox(height: 4),
                                          Text(
                                            [
                                              if (member['gender'] != null)
                                                member['gender'],
                                              if (age != null) '$age years',
                                              if (member['relation'] != null)
                                                member['relation'],
                                            ].join(' • ').ifEmpty(
                                              'Member details',
                                            ),
                                            style: const TextStyle(
                                              fontSize: 12.5,
                                              color: Color(0xFF6B7280),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (memberId.isNotEmpty &&
                                        const {
                                          'draft',
                                          'pending',
                                          'approved',
                                        }.contains(
                                          house['status']
                                              ?.toString()
                                              .trim()
                                              .toLowerCase(),
                                        )) ...[
                                      IconButton(
                                        key: ValueKey(
                                          'staff_member_card_delete_$memberId',
                                        ),
                                        tooltip: 'Delete Member',
                                        visualDensity: VisualDensity.compact,
                                        onPressed: _loading || _anyMutationBusy
                                            ? null
                                            : () => _deleteMember(
                                                member,
                                                house: house,
                                                members: members,
                                              ),
                                        icon: const Icon(
                                          Icons.delete_outline_rounded,
                                          color: Color(0xFFC62828),
                                          size: 20,
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                    ],
                                    Container(
                                      width: 28,
                                      height: 28,
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFF3F4F6),
                                        borderRadius: BorderRadius.circular(9),
                                      ),
                                      child: const Icon(
                                        Icons.chevron_right_rounded,
                                        color: Color(0xFF6B7280),
                                        size: 18,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            if (canDesignateAsHead) ...[
                              const Divider(
                                height: 1,
                                color: Color(0xFFF3F4F6),
                              ),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  10,
                                  16,
                                  12,
                                ),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: _buildDesignateHeadButton(
                                    buttonKey: ValueKey(
                                      'designate_existing_head_button_$memberId',
                                    ),
                                    busy: _designatingHead,
                                    onPressed: _loading || _anyMutationBusy
                                        ? null
                                        : () => _designateApprovedExistingHead(
                                            member,
                                            house: house,
                                          ),
                                  ),
                                ),
                              ),
                            ] else if (!isHead &&
                                !analyzeHouseholdHeadRecords(members)
                                    .isAmbiguous &&
                                ((((house['status']
                                                    ?.toString()
                                                    .trim()
                                                    .toLowerCase() ??
                                                '') ==
                                            'approved' &&
                                        house['is_approved'] == true) ||
                                    (const {'draft', 'pending'}.contains(
                                          house['status']
                                                  ?.toString()
                                                  .trim()
                                                  .toLowerCase() ??
                                              '',
                                        ) &&
                                        house['is_approved'] != true))) &&
                                successorEligibilityIssue(
                                      member,
                                      currentHeadId:
                                          analyzeHouseholdHeadRecords(
                                            members,
                                          ).singleHead?['id']?.toString().trim() ??
                                          '',
                                    ) ==
                                    null) ...[
                              const Divider(
                                height: 1,
                                color: Color(0xFFF3F4F6),
                              ),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  10,
                                  16,
                                  12,
                                ),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: OutlinedButton.icon(
                                    key: ValueKey(
                                      'staff_member_set_head_button_$memberId',
                                    ),
                                    onPressed: _loading || _anyMutationBusy
                                        ? null
                                        : () => _setOrTransferHeadForStaff(
                                            house: house,
                                            details: details,
                                            members: members,
                                            preselectedMember: member,
                                          ),
                                    icon: const Icon(
                                      Icons.verified_user_outlined,
                                      size: 16,
                                    ),
                                    label: const Text(
                                      'Set as Household Head',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: const Color(0xFF2E7D32),
                                      side: BorderSide(
                                        color: const Color(
                                          0xFF2E7D32,
                                        ).withValues(alpha: 0.45),
                                      ),
                                      visualDensity: VisualDensity.compact,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(20),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    );
                  }),
                if (details != null) ...[
                  const SizedBox(height: 16),
                  HouseholdPopulationProgressCard(
                    summary: progressSummary,
                    householdStatus: isApproved
                        ? 'approved'
                        : (isPending ? 'pending' : 'draft'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _StaffMemberDetailPage extends StatefulWidget {
  final Map<String, dynamic> member;
  final int? resolvedAge;
  final ValueChanged<Map<String, dynamic>>? onMemberRefreshed;
  final Map<String, dynamic>? designationHouseholdResponse;
  final Future<Map<String, dynamic>?> Function(Map<String, dynamic> member)?
  onEditMember;
  final Future<bool> Function(Map<String, dynamic> member)? onDeleteMember;
  final Future<void> Function(
    Map<String, dynamic> member,
    VoidCallback onExecutionStarted,
    ValueChanged<Map<String, dynamic>> onMemberUpdatedAfterReload,
    ValueChanged<Map<String, dynamic>> onHouseholdEligibilityReloaded,
  )?
  onDesignateAsHead;

  const _StaffMemberDetailPage({
    required this.member,
    required this.resolvedAge,
    this.onMemberRefreshed,
    this.designationHouseholdResponse,
    this.onEditMember,
    this.onDeleteMember,
    this.onDesignateAsHead,
  });

  @override
  State<_StaffMemberDetailPage> createState() => _StaffMemberDetailPageState();
}

class _StaffMemberDetailPageState extends State<_StaffMemberDetailPage> {
  static const _green = Color(0xFF2E7D32);

  late Map<String, dynamic> _member;
  Map<String, dynamic>? _designationHouseholdResponse;
  bool _hasRefreshed = false;
  bool _refreshing = false;
  bool _awaitingConfirmation = false;
  bool _designating = false;
  bool _editingMember = false;
  bool _deleting = false;
  String? _refreshError;

  @override
  void initState() {
    super.initState();
    _member = Map<String, dynamic>.from(widget.member);
    _designationHouseholdResponse = widget.designationHouseholdResponse == null
        ? null
        : Map<String, dynamic>.from(widget.designationHouseholdResponse!);
  }

  bool get _canDesignateAsHead {
    final response = _designationHouseholdResponse;
    if (response == null) return false;
    final house = _map(response['household']);
    final details = response['details'] is Map ? _map(response['details']) : null;
    final members = (response['members'] as List? ?? const [])
        .map(_map)
        .toList();
    return _HouseholdDetailPageState._isMemberEligibleForHeadDesignation(
      _member,
      house: house,
      details: details,
      members: members,
      completeness: _map(response['completeness']),
    );
  }

  Future<void> _refresh() async {
    if (_refreshing ||
        _awaitingConfirmation ||
        _designating ||
        _editingMember ||
        _deleting) {
      return;
    }
    final memberId = _member['id']?.toString().trim() ?? '';
    if (memberId.isEmpty) {
      setState(() {
        _refreshError = 'Unable to refresh: missing member identifier.';
      });
      return;
    }

    setState(() {
      _refreshing = true;
      _refreshError = null;
    });

    try {
      final response = await _StaffManagementApi.call(
        'get_member',
        values: {'member_id': memberId},
      );
      final rawMember = response['member'];
      if (rawMember is! Map) {
        throw Exception('Member details were not found in the server response.');
      }
      final refreshed = Map<String, dynamic>.from(rawMember);
      if (!mounted) return;
      setState(() {
        _member = refreshed;
        _hasRefreshed = true;
        _refreshError = null;
      });
      widget.onMemberRefreshed?.call(refreshed);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _refreshError = error.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) {
        setState(() => _refreshing = false);
      }
    }
  }

  Future<void> _handleDeleteMember() async {
    final callback = widget.onDeleteMember;
    if (callback == null ||
        _refreshing ||
        _awaitingConfirmation ||
        _designating ||
        _editingMember ||
        _deleting) {
      return;
    }
    setState(() {
      _deleting = true;
      _refreshError = null;
    });
    try {
      final deleted = await callback(Map<String, dynamic>.from(_member));
      if (!mounted) return;
      if (deleted) {
        Navigator.of(context).pop();
      }
    } finally {
      if (mounted) {
        setState(() => _deleting = false);
      }
    }
  }

  Future<void> _handleEditMember() async {
    final callback = widget.onEditMember;
    if (callback == null ||
        _refreshing ||
        _awaitingConfirmation ||
        _designating ||
        _editingMember ||
        _deleting) {
      return;
    }
    setState(() {
      _editingMember = true;
      _refreshError = null;
    });
    try {
      final result = await callback(Map<String, dynamic>.from(_member));
      if (!mounted || result == null) return;
      final updatedMemberRaw = result['member'];
      final updatedMember = updatedMemberRaw is Map
          ? Map<String, dynamic>.from(updatedMemberRaw)
          : (result['id'] != null ? Map<String, dynamic>.from(result) : null);
      setState(() {
        if (updatedMember != null) {
          _member = updatedMember;
          _hasRefreshed = true;
        }
        final currentDesignation = _designationHouseholdResponse;
        if (currentDesignation != null) {
          final nextDesignation = Map<String, dynamic>.from(
            currentDesignation,
          );
          if (updatedMember != null) {
            final nextMembers = <Map<String, dynamic>>[];
            for (final m in (currentDesignation['members'] as List? ?? const [])) {
              final mm = _map(m);
              if (mm['id']?.toString() == updatedMember['id']?.toString()) {
                nextMembers.add(updatedMember);
              } else {
                nextMembers.add(mm);
              }
            }
            nextDesignation['members'] = nextMembers;
          }
          if (result['details'] is Map) {
            nextDesignation['details'] = Map<String, dynamic>.from(
              result['details'] as Map,
            );
          }
          if (result['household'] is Map) {
            nextDesignation['household'] = Map<String, dynamic>.from(
              result['household'] as Map,
            );
          }
          if (result['completeness'] is Map) {
            nextDesignation['completeness'] = Map<String, dynamic>.from(
              result['completeness'] as Map,
            );
          }
          _designationHouseholdResponse = nextDesignation;
        }
      });
      if (result['success'] == true) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              result['transitioned_to_pending'] == true
                  ? 'Member updated and household moved to Pending review'
                  : 'Member details updated successfully',
            ),
            backgroundColor: _green,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _editingMember = false);
      }
    }
  }

  Future<void> _handleDesignateAsHead() async {
    final callback = widget.onDesignateAsHead;
    if (callback == null ||
        _refreshing ||
        _awaitingConfirmation ||
        _designating) {
      return;
    }
    setState(() => _awaitingConfirmation = true);
    try {
      await callback(
        _member,
        () {
          if (!mounted) return;
          setState(() {
            _awaitingConfirmation = false;
            _designating = true;
          });
        },
        (updatedMember) {
          if (!mounted) return;
          setState(() {
            _member = Map<String, dynamic>.from(updatedMember);
            _hasRefreshed = true;
            _refreshError = null;
          });
        },
        (updatedEligibility) {
          if (!mounted) return;
          setState(() {
            _designationHouseholdResponse =
                Map<String, dynamic>.from(updatedEligibility);
          });
        },
      );
    } finally {
      if (mounted) {
        setState(() {
          _awaitingConfirmation = false;
          _designating = false;
        });
      }
    }
  }

  String _formatDob(Object? rawDob) {
    if (rawDob == null) return 'Not provided';
    final s = rawDob.toString().trim();
    if (s.isEmpty) return 'Not provided';
    final parsed = DateTime.tryParse(s);
    if (parsed == null) return s;
    return '${parsed.day.toString().padLeft(2, '0')}/'
        '${parsed.month.toString().padLeft(2, '0')}/'
        '${parsed.year.toString().padLeft(4, '0')}';
  }

  String _triStateLabel(dynamic value) {
    if (value == true) return 'Yes';
    if (value == false) return 'No';
    return 'Not answered';
  }

  @override
  Widget build(BuildContext context) {
    final legacyNote = _member['disease']?.toString().trim() ?? '';
    final allMarkedNo = healthConditionSpecs.every(
      (spec) => _member[spec.key] == false,
    );
    final otherDetails =
        _member['other_health_condition_details']?.toString().trim() ?? '';
    final effectiveAge = _hasRefreshed
        ? _resolveMemberAge(_member)
        : (widget.resolvedAge ?? _resolveMemberAge(_member));

    return Scaffold(
      backgroundColor: const Color(0xFFF9FAFB),
      appBar: AppBar(
        toolbarHeight: 68,
        title: Text(
          _display(_member['full_name'], fallback: 'Member Details'),
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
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
        leading: IconButton(
          tooltip: MaterialLocalizations.of(context).backButtonTooltip,
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => Navigator.of(context).pop(),
        ),
        actions: [
          if (widget.onEditMember != null)
            TextButton.icon(
              key: const ValueKey('staff_edit_member_button'),
              onPressed: _refreshing ||
                      _awaitingConfirmation ||
                      _designating ||
                      _editingMember ||
                      _deleting
                  ? null
                  : _handleEditMember,
              icon: const Icon(
                Icons.edit_outlined,
                color: Colors.white,
                size: 18,
              ),
              label: const Text(
                'Edit',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          if (widget.onDeleteMember != null)
            IconButton(
              key: const ValueKey('staff_delete_member_button'),
              tooltip: 'Delete Member',
              onPressed: _refreshing ||
                      _awaitingConfirmation ||
                      _designating ||
                      _editingMember ||
                      _deleting
                  ? null
                  : _handleDeleteMember,
              icon: const Icon(Icons.delete_outline_rounded, color: Colors.white),
            ),
          IconButton(
            tooltip: 'Refresh member',
            onPressed: _refreshing ||
                    _awaitingConfirmation ||
                    _designating ||
                    _editingMember ||
                    _deleting
                ? null
                : _refresh,
            icon: _refreshing
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.refresh_rounded),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Column(
        children: [
          if (_refreshing) const LinearProgressIndicator(),
          if (_refreshError != null)
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: SizedBox(
                    width: double.infinity,
                    child: _ErrorBanner(message: _refreshError!),
                  ),
                ),
              ),
            ),
          Expanded(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: RefreshIndicator(
                  onRefresh: _refresh,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                    children: [
                      _InfoCard(
                        title: 'Basic details',
                        children: [
                          _InfoRow(
                            label: 'Full name',
                            value: _display(_member['full_name']),
                          ),
                          _InfoRow(
                            label: 'Gender',
                            value: _display(_member['gender']),
                          ),
                          _InfoRow(
                            label: 'Date of birth',
                            value: _formatDob(_member['date_of_birth']),
                          ),
                          _InfoRow(
                            label: 'Age',
                            value: effectiveAge != null
                                ? '$effectiveAge years'
                                : 'Not provided',
                          ),
                          _InfoRow(
                            label: 'Relation to head',
                            value: _display(_member['relation']),
                          ),
                          if (widget.onDesignateAsHead != null &&
                              _canDesignateAsHead) ...[
                            const SizedBox(height: 12),
                            _buildDesignateHeadButton(
                              buttonKey: const ValueKey(
                                'member_detail_designate_existing_head_button',
                              ),
                              busy: _designating,
                              onPressed:
                                  _refreshing ||
                                      _awaitingConfirmation ||
                                      _designating
                                  ? null
                                  : _handleDesignateAsHead,                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 12),
                      _InfoCard(
                        title: 'Personal & education',
                        children: [
                          _InfoRow(
                            label: 'Marital status',
                            value: _display(_member['marital_status']),
                          ),
                          if (const {'single', 'divorced', 'widowed'}.contains(
                            _member['marital_status']
                                ?.toString()
                                .trim()
                                .toLowerCase(),
                          ))
                            _InfoRow(
                              label: 'Unmarried After 30 Years of Age',
                              value: _display(_member['unmarried_after_30']),
                            ),
                          _InfoRow(
                            label: 'Educational Qualification',
                            value: _display(_member['education']),
                          ),
                          if ((_member['education_details']
                                      ?.toString()
                                      .trim() ??
                                  '')
                              .isNotEmpty)
                            _InfoRow(
                              label: 'Class / Course',
                              value: _display(_member['education_details']),
                            ),
                          _InfoRow(
                            label: 'Education status',
                            value: _display(_member['education_status']),
                          ),
                          if (isOccupationHiddenForEducationStatus(
                            _member['education_status']?.toString(),
                          ))
                            const _InfoRow(
                              label: 'Occupation',
                              value: 'Student (Currently Studying)',
                            )
                          else ...[
                            _InfoRow(
                              label: 'Occupation',
                              value: _display(_member['occupation']),
                            ),
                            if ((_member['occupation_details']
                                        ?.toString()
                                        .trim() ??
                                    '')
                                .isNotEmpty)
                              _InfoRow(
                                label: 'Job / Occupation Details',
                                value: _display(_member['occupation_details']),
                              ),
                          ],
                          _InfoRow(
                            label: 'Madrasa Educational Qualification',
                            value: _display(_member['madrasa_education']),
                          ),
                          _InfoRow(
                            label: 'Competitive Examination Training',
                            value: _triStateLabel(
                              _member['wants_competitive_exam_training'],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      _InfoCard(
                        title: 'Health Conditions & Special Needs',
                        children: [
                          if (legacyNote.isNotEmpty) ...[
                            _InfoRow(
                              label: 'Legacy Health Note (Preserved)',
                              value: legacyNote,
                            ),
                            const SizedBox(height: 4),
                          ],
                          if (allMarkedNo)
                            Container(
                              margin: const EdgeInsets.only(bottom: 10),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFFF0FDF4),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: const Color(0xFFBBF7D0),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.check_circle_outline_rounded,
                                    size: 16,
                                    color: _green,
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    'None of these (All marked No)',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: _green,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          for (final spec in healthConditionSpecs)
                            _InfoRow(
                              label: spec.label,
                              value: _triStateLabel(_member[spec.key]),
                            ),
                          if (_member['has_other_health_condition'] == true &&
                              otherDetails.isNotEmpty)
                            _InfoRow(
                              label: 'Other condition details',
                              value: otherDetails,
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      _InfoCard(
                        title: 'Additional Information',
                        children: [
                          _InfoRow(
                            label: 'Orphan (under 18 years old)',
                            value: _triStateLabel(
                              _member['is_orphan_under_18'],
                            ),
                          ),
                          _InfoRow(
                            label: 'Blood Group',
                            value: _display(_member['blood_group']),
                          ),
                          _InfoRow(
                            label: 'Interested in donating blood?',
                            value: _triStateLabel(
                              _member['interested_in_blood_donation'],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      _InfoCard(
                        title: 'Remarks',
                        children: [
                          _InfoRow(
                            label: 'Remarks',
                            value: _display(_member['remarks']),
                          ),
                        ],
                      ),
                    ],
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

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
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
}

class _StateMessage extends StatelessWidget {
  const _StateMessage({
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: Theme.of(context).colorScheme.primary),
            const SizedBox(height: 12),
            Text(title, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            Text(message, textAlign: TextAlign.center),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 16),
              OutlinedButton(onPressed: onAction, child: Text(actionLabel!)),
            ],
          ],
        ),
      ),
    );
  }
}

class _InlineEmptyState extends StatelessWidget {
  const _InlineEmptyState({required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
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
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                color: const Color(0xFFE8F5E9),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Icon(icon, size: 28, color: const Color(0xFF2E7D32)),
            ),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Color(0xFF6B7280), fontSize: 13.5),
            ),
          ],
        ),
      ),
    );
  }
}

extension on String {
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
}

class _InfoCard extends StatelessWidget {
  final String title;
  final List<Widget> children;
  final Widget? trailing;

  const _InfoCard({
    required this.title,
    required this.children,
    this.trailing,
  });

  IconData _iconForTitle() {
    final lower = title.toLowerCase();
    if (lower.contains('household')) return Icons.home_outlined;
    if (lower.contains('basic')) return Icons.person_outline_rounded;
    if (lower.contains('personal')) return Icons.school_outlined;
    if (lower.contains('health')) return Icons.medical_services_outlined;
    if (lower.contains('additional')) return Icons.info_outline_rounded;
    if (lower.contains('remarks')) return Icons.notes_rounded;
    return Icons.info_outline_rounded;
  }

  @override
  Widget build(BuildContext context) {
    const green = Color(0xFF2E7D32);
    final rowsWithDividers = <Widget>[];
    for (int i = 0; i < children.length; i++) {
      rowsWithDividers.add(children[i]);
      if (i < children.length - 1) {
        rowsWithDividers.add(
          const Divider(height: 1, color: Color(0xFFF3F4F6)),
        );
      }
    }

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFE5E7EB)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0A000000),
            blurRadius: 16,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE8F5E9),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Icon(_iconForTitle(), color: green, size: 15),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    title.toUpperCase(),
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: green,
                      letterSpacing: 0.9,
                    ),
                  ),
                ),
                if (trailing != null) trailing!,
              ],
            ),
            const Divider(height: 22, color: Color(0xFFF3F4F6)),
            ...rowsWithDividers,
          ],
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  final String label;
  final String value;

  const _InfoRow({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 140,
            child: Text(
              label,
              style: const TextStyle(
                color: Color(0xFF9CA3AF),
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 13.5,
                color: Color(0xFF111827),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ReconcileExpectedCountDialog extends StatefulWidget {
  final int actualMembers;
  final bool isApproved;

  const _ReconcileExpectedCountDialog({
    required this.actualMembers,
    required this.isApproved,
  });

  @override
  State<_ReconcileExpectedCountDialog> createState() =>
      _ReconcileExpectedCountDialogState();
}

class _ReconcileExpectedCountDialogState
    extends State<_ReconcileExpectedCountDialog> {
  static const int _maxExpectedMemberCount = 2147483647;
  late final TextEditingController _controller;
  final _formKey = GlobalKey<FormState>();

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: '${widget.actualMembers}');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: const Text('Reconcile Expected Member Count'),
      content: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Confirm the one-time verified expected member count (must equal all ${widget.actualMembers} registered members including Household Head) for this legacy ${widget.isApproved ? 'approved' : 'pending'} household. If any family members are missing, add them first.',
                style: const TextStyle(fontSize: 13, color: Color(0xFF4B5563)),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _controller,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(
                  labelText: 'Expected Number of Members *',
                  hintText: 'Must equal registered member count',
                  border: OutlineInputBorder(),
                ),
                validator: (value) {
                  final trimmed = value?.trim() ?? '';
                  final parsed = int.tryParse(trimmed);
                  if (parsed == null || parsed < 1) {
                    return 'Enter a whole number of 1 or more';
                  }
                  if (parsed > _maxExpectedMemberCount) {
                    return 'Cannot exceed $_maxExpectedMemberCount';
                  }
                  if (parsed < widget.actualMembers) {
                    return 'Cannot be fewer than ${widget.actualMembers} registered member(s)';
                  }
                  if (parsed > widget.actualMembers) {
                    final missing = parsed - widget.actualMembers;
                    return '$missing member record(s) still missing — add missing members first before reconciling.';
                  }
                  return null;
                },
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, null),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF2E7D32),
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(30),
            ),
          ),
          onPressed: () {
            if (!(_formKey.currentState?.validate() ?? false)) return;
            final parsed = int.tryParse(_controller.text.trim());
            if (parsed != null) {
              Navigator.pop(context, parsed);
            }
          },
          child: const Text('Save One-Time Count'),
        ),
      ],
    );
  }
}

class _AddLegacyApprovedMemberDialog extends StatefulWidget {
  final bool asHead;
  final String initialHeadName;
  final bool hasExistingHead;
  final String? existingHeadName;

  const _AddLegacyApprovedMemberDialog({
    required this.asHead,
    this.initialHeadName = '',
    this.hasExistingHead = false,
    this.existingHeadName,
  });

  @override
  State<_AddLegacyApprovedMemberDialog> createState() =>
      _AddLegacyApprovedMemberDialogState();
}

class _AddLegacyApprovedMemberDialogState
    extends State<_AddLegacyApprovedMemberDialog> {
  static const List<String> _genderOptions = ['Male', 'Female', 'Other'];
  static const List<String> _maritalOptions = [
    'Single',
    'Married',
    'Divorced',
    'Widowed',
  ];
  static const List<String> _bloodGroupOptions = [
    'A+',
    'A-',
    'B+',
    'B-',
    'AB+',
    'AB-',
    'O+',
    'O-',
  ];

  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _fullNameController;
  final _relationController = TextEditingController();
  final _dobController = TextEditingController();
  final _ageController = TextEditingController();
  String? _selectedEducationOption;
  final _educationDetailsController = TextEditingController();
  String? _educationStatus;
  String? _selectedOccupationOption;
  final _occupationDetailsController = TextEditingController();
  final _madrasaController = TextEditingController();
  final _remarksController = TextEditingController();
  final _healthController = HealthConditionsController();

  static const List<String> _unmarriedAfter30Options = [
    'Yes',
    'No',
    'Not Applicable',
  ];

  static bool _isUnmarriedAfter30Eligible(String? maritalStatus) =>
      const {'single', 'divorced', 'widowed'}.contains(
        maritalStatus?.trim().toLowerCase(),
      );

  String? _gender;
  DateTime? _selectedDob;
  String? _maritalStatus;
  String? _unmarriedAfter30;
  String? _bloodGroup;
  bool? _isOrphanUnder18;
  bool? _interestedInBloodDonation;
  bool? _wantsCompetitiveExamTraining;
  String? _inlineHealthError;

  @override
  void initState() {
    super.initState();
    _fullNameController = TextEditingController(
      text: widget.asHead ? widget.initialHeadName : '',
    );
  }

  @override
  void dispose() {
    _fullNameController.dispose();
    _relationController.dispose();
    _dobController.dispose();
    _ageController.dispose();
    _educationDetailsController.dispose();
    _occupationDetailsController.dispose();
    _madrasaController.dispose();
    _remarksController.dispose();
    _healthController.dispose();
    super.dispose();
  }

  static int _computeAgeFromDob(DateTime dob) {
    final now = DateTime.now();
    var age = now.year - dob.year;
    if (now.month < dob.month ||
        (now.month == dob.month && now.day < dob.day)) {
      age--;
    }
    return age < 0 ? 0 : age;
  }

  static String _toIsoDate(DateTime dt) =>
      '${dt.year.toString().padLeft(4, '0')}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Text(
        widget.asHead
            ? (widget.hasExistingHead
                  ? 'Replace Household Head'
                  : 'Add Verified Household Head')
            : 'Add Legacy Family Member',
      ),
      content: SizedBox(
        width: 500,
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  key: widget.asHead && widget.hasExistingHead
                      ? const ValueKey('legacy_head_replace_warning')
                      : null,
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: (widget.asHead && widget.hasExistingHead)
                        ? const Color(0xFFFFFBEB)
                        : const Color(0xFFE8F5E9),
                    borderRadius: BorderRadius.circular(10),
                    border: (widget.asHead && widget.hasExistingHead)
                        ? Border.all(color: const Color(0xFFFDE68A))
                        : null,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        (widget.asHead && widget.hasExistingHead)
                            ? Icons.warning_amber_rounded
                            : Icons.verified_user_rounded,
                        size: 18,
                        color: (widget.asHead && widget.hasExistingHead)
                            ? const Color(0xFFB45309)
                            : const Color(0xFF2E7D32),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          widget.asHead
                              ? (widget.hasExistingHead
                                    ? 'Warning: Saving this new Household Head${widget.existingHeadName != null ? ' will permanently delete the existing Head (${widget.existingHeadName!})' : ' will permanently delete the existing Head record'}.'
                                    : 'Adds a complete Household Head member record (relation: Head) without altering existing members or approval status.')
                              : 'Adds an additional verified family member (relation cannot be Head) without altering approval status or existing records.',
                          style: TextStyle(
                            fontSize: 12,
                            color: (widget.asHead && widget.hasExistingHead)
                                ? const Color(0xFF92400E)
                                : const Color(0xFF1B5E20),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                TextFormField(
                  controller: _fullNameController,
                  decoration: const InputDecoration(
                    labelText: 'Full Name *',
                    border: OutlineInputBorder(),
                  ),
                  validator: (v) =>
                      (v == null || v.trim().isEmpty) ? 'Full Name is required' : null,
                ),
                if (!widget.asHead) ...[
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _relationController,
                    decoration: const InputDecoration(
                      labelText: 'Relation to Head *',
                      hintText: 'e.g. Wife, Son, Daughter, Mother',
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) {
                      final trimmed = v?.trim() ?? '';
                      if (trimmed.isEmpty) {
                        return 'Relation to Head is required';
                      }
                      if (trimmed.length > 80) {
                        return 'Relation must not exceed 80 characters';
                      }
                      if (trimmed.toLowerCase() == 'head') {
                        return 'Relation cannot be Head here. Use Add Household Head instead.';
                      }
                      if (trimmed.toLowerCase() == 'hea') {
                        return 'Relation cannot be incomplete "hea". Enter a full family relationship instead.';
                      }
                      return null;
                    },
                  ),
                ],
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: _gender,
                  decoration: const InputDecoration(
                    labelText: 'Gender *',
                    border: OutlineInputBorder(),
                  ),
                  items: _genderOptions
                      .map((g) => DropdownMenuItem(value: g, child: Text(g)))
                      .toList(),
                  onChanged: (v) => setState(() => _gender = v),
                  validator: (v) =>
                      (v == null || v.isEmpty) ? 'Gender is required' : null,
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: _dobController,
                        readOnly: true,
                        decoration: InputDecoration(
                          labelText: 'Date of Birth (Optional)',
                          hintText: 'Tap calendar',
                          border: const OutlineInputBorder(),
                          suffixIcon: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (_selectedDob != null)
                                IconButton(
                                  icon: const Icon(Icons.clear, size: 18),
                                  onPressed: () {
                                    setState(() {
                                      _selectedDob = null;
                                      _dobController.clear();
                                      _ageController.clear();
                                    });
                                  },
                                ),
                              IconButton(
                                icon: const Icon(
                                  Icons.calendar_today_outlined,
                                  size: 18,
                                ),
                                onPressed: () async {
                                  final picked = await showDatePicker(
                                    context: context,
                                    initialDate:
                                        _selectedDob ?? DateTime(1980, 1, 1),
                                    firstDate: DateTime(1900, 1, 1),
                                    lastDate: DateTime.now(),
                                  );
                                  if (picked != null && mounted) {
                                    setState(() {
                                      _selectedDob = picked;
                                      _dobController.text = _toIsoDate(picked);
                                      _ageController.text =
                                          '${_computeAgeFromDob(picked)}';
                                    });
                                  }
                                },
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextFormField(
                        controller: _ageController,
                        readOnly: _selectedDob != null,
                        keyboardType: TextInputType.number,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                        ],
                        decoration: const InputDecoration(
                          labelText: 'Age (Optional)',
                          border: OutlineInputBorder(),
                        ),
                        validator: (v) {
                          final t = v?.trim() ?? '';
                          if (t.isEmpty) return null;
                          final parsed = int.tryParse(t);
                          if (parsed == null || parsed < 0 || parsed > 130) {
                            return '0–130';
                          }
                          return null;
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String?>(
                  initialValue: _maritalStatus,
                  decoration: const InputDecoration(
                    labelText: 'Marital Status (Optional)',
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('Not specified'),
                    ),
                    ..._maritalOptions.map(
                      (m) =>
                          DropdownMenuItem<String?>(value: m, child: Text(m)),
                    ),
                  ],
                  onChanged: (v) => setState(() {
                    _maritalStatus = v;
                    if (!_isUnmarriedAfter30Eligible(v)) {
                      _unmarriedAfter30 = null;
                    }
                  }),
                ),
                if (_isUnmarriedAfter30Eligible(_maritalStatus)) ...[
                  const SizedBox(height: 12),
                  const Text(
                    'Are you unmarried after 30 years of age?',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF374151),
                    ),
                  ),
                  const SizedBox(height: 6),
                  InputDecorator(
                    decoration: InputDecoration(
                      border: const OutlineInputBorder(),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                      suffixIcon: _unmarriedAfter30 != null
                          ? IconButton(
                              key: const ValueKey(
                                'legacy_member_unmarried_after_30_clear',
                              ),
                              icon: const Icon(
                                Icons.clear_rounded,
                                size: 18,
                                color: Color(0xFF6B7280),
                              ),
                              tooltip:
                                  'Clear Unmarried After 30 Years of Age',
                              onPressed: () =>
                                  setState(() => _unmarriedAfter30 = null),
                            )
                          : null,
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String?>(
                        key: const ValueKey(
                          'legacy_member_unmarried_after_30_dropdown',
                        ),
                        value: _unmarriedAfter30,
                        isExpanded: true,
                        hint: const Text(
                          'Select Yes, No, or Not Applicable',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Color(0xFF9CA3AF)),
                        ),
                        items: _unmarriedAfter30Options
                            .map(
                              (o) => DropdownMenuItem<String?>(
                                value: o,
                                child: Text(o),
                              ),
                            )
                            .toList(),
                        onChanged: (v) =>
                            setState(() => _unmarriedAfter30 = v),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                DropdownButtonFormField<String?>(
                  key: const ValueKey('legacy_member_education_dropdown'),
                  initialValue: _selectedEducationOption,
                  decoration: const InputDecoration(
                    labelText: 'Educational Qualification (Optional)',
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('Not specified'),
                    ),
                    ...memberEducationDropdownOptions.map(
                      (e) =>
                          DropdownMenuItem<String?>(value: e, child: Text(e)),
                    ),
                  ],
                  onChanged: (v) {
                    setState(() {
                      _selectedEducationOption = v;
                      if (v == null || v == 'NIL') {
                        _educationDetailsController.clear();
                        _educationStatus = null;
                      }
                    });
                  },
                ),
                if (doesEducationSupportDetails(_selectedEducationOption)) ...[
                  const SizedBox(height: 12),
                  TextFormField(
                    key: const ValueKey('legacy_member_education_details'),
                    controller: _educationDetailsController,
                    maxLength: 100,
                    decoration: InputDecoration(
                      labelText:
                          isEducationDetailsRequired(_selectedEducationOption)
                          ? 'Specify Educational Qualification / Course *'
                          : 'Specify Class / Course',
                      hintText: educationDetailsHintText(
                        _selectedEducationOption,
                      ),
                      counterText: '',
                      border: const OutlineInputBorder(),
                    ),
                    validator: (v) => validateMemberEducationDetails(
                      v,
                      selectedEducation: _selectedEducationOption,
                    ),
                  ),
                ],
                if (_selectedEducationOption != null &&
                    _selectedEducationOption != 'NIL') ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String?>(
                    key: const ValueKey(
                      'legacy_member_education_status_dropdown',
                    ),
                    initialValue: _educationStatus,
                    decoration: const InputDecoration(
                      labelText: 'Education Status (Optional)',
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      const DropdownMenuItem<String?>(
                        value: null,
                        child: Text('Not specified'),
                      ),
                      ...memberEducationStatusOptions.map(
                        (s) => DropdownMenuItem<String?>(
                          value: s,
                          child: Text(s),
                        ),
                      ),
                    ],
                    onChanged: (v) {
                      setState(() {
                        _educationStatus = v;
                        if (isOccupationHiddenForEducationStatus(v)) {
                          _selectedOccupationOption = null;
                          _occupationDetailsController.clear();
                        }
                      });
                    },
                  ),
                ],
                if (!doesEducationSupportDetails(_selectedEducationOption) ||
                    !isOccupationHiddenForEducationStatus(_educationStatus)) ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String?>(
                    key: const ValueKey(
                      'legacy_member_occupation_dropdown',
                    ),
                    initialValue: _selectedOccupationOption,
                    decoration: const InputDecoration(
                      labelText: 'Occupation (Optional)',
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      const DropdownMenuItem<String?>(
                        value: null,
                        child: Text('Not specified'),
                      ),
                      ...memberOccupationDropdownOptions.map(
                        (o) => DropdownMenuItem<String?>(
                          value: o,
                          child: Text(o),
                        ),
                      ),
                    ],
                    onChanged: (v) {
                      setState(() {
                        _selectedOccupationOption = v;
                        if (v == null || v == 'NIL') {
                          _occupationDetailsController.clear();
                        }
                      });
                    },
                  ),
                  if (doesOccupationSupportDetails(_selectedOccupationOption)) ...[
                    const SizedBox(height: 12),
                    TextFormField(
                      key: const ValueKey('legacy_member_occupation_details'),
                      controller: _occupationDetailsController,
                      maxLength: 100,
                      decoration: InputDecoration(
                        labelText: isOccupationDetailsRequired(
                          _selectedOccupationOption,
                        )
                            ? 'Specify Occupation *'
                            : 'Specify Job / Occupation',
                        hintText: occupationDetailsHintText(
                          _selectedOccupationOption,
                        ),
                        counterText: '',
                        border: const OutlineInputBorder(),
                      ),
                      validator: (v) => validateMemberOccupationDetails(
                        v,
                        selectedOccupation: _selectedOccupationOption,
                      ),
                    ),
                  ],
                ],
                const SizedBox(height: 12),
                TextFormField(
                  controller: _madrasaController,
                  decoration: const InputDecoration(
                    labelText: 'Madrasa Educational Qualification (Optional)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Do you want training for competitive examinations?',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF374151),
                  ),
                ),
                const SizedBox(height: 6),
                DropdownButtonFormField<bool?>(
                  key: const ValueKey(
                    'legacy_member_wants_competitive_exam_training_dropdown',
                  ),
                  initialValue: _wantsCompetitiveExamTraining,
                  isExpanded: true,
                  hint: const Text(
                    'PSC, Entrance, and other competitive examinations',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Color(0xFF9CA3AF),
                      fontSize: 13,
                    ),
                  ),
                  decoration: InputDecoration(
                    border: const OutlineInputBorder(),
                    suffixIcon: _wantsCompetitiveExamTraining != null
                        ? IconButton(
                            key: const ValueKey(
                              'legacy_member_wants_competitive_exam_training_clear',
                            ),
                            tooltip: 'Clear Competitive Examination Training',
                            icon: const Icon(Icons.clear_rounded, size: 18),
                            onPressed: () => setState(
                              () => _wantsCompetitiveExamTraining = null,
                            ),
                          )
                        : null,
                  ),
                  items: const [
                    DropdownMenuItem<bool?>(value: true, child: Text('Yes')),
                    DropdownMenuItem<bool?>(value: false, child: Text('No')),
                  ],
                  onChanged: (v) =>
                      setState(() => _wantsCompetitiveExamTraining = v),
                ),
                const SizedBox(height: 14),
                HealthConditionsSection(controller: _healthController),
                if (_inlineHealthError != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Text(
                      _inlineHealthError!,
                      style: const TextStyle(
                        fontSize: 12,
                        color: Color(0xFFC62828),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                DropdownButtonFormField<String?>(
                  initialValue: _bloodGroup,
                  decoration: const InputDecoration(
                    labelText: 'Blood Group (Optional)',
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('Not specified'),
                    ),
                    ..._bloodGroupOptions.map(
                      (b) =>
                          DropdownMenuItem<String?>(value: b, child: Text(b)),
                    ),
                  ],
                  onChanged: (v) => setState(() => _bloodGroup = v),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<bool?>(
                        initialValue: _interestedInBloodDonation,
                        decoration: const InputDecoration(
                          labelText: 'Blood Donation',
                          border: OutlineInputBorder(),
                        ),
                        items: const [
                          DropdownMenuItem<bool?>(
                            value: null,
                            child: Text('Not answered'),
                          ),
                          DropdownMenuItem<bool?>(
                            value: true,
                            child: Text('Yes'),
                          ),
                          DropdownMenuItem<bool?>(
                            value: false,
                            child: Text('No'),
                          ),
                        ],
                        onChanged: (v) =>
                            setState(() => _interestedInBloodDonation = v),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: DropdownButtonFormField<bool?>(
                        initialValue: _isOrphanUnder18,
                        decoration: const InputDecoration(
                          labelText: 'Orphan (<18)',
                          border: OutlineInputBorder(),
                        ),
                        items: const [
                          DropdownMenuItem<bool?>(
                            value: null,
                            child: Text('Not answered'),
                          ),
                          DropdownMenuItem<bool?>(
                            value: true,
                            child: Text('Yes'),
                          ),
                          DropdownMenuItem<bool?>(
                            value: false,
                            child: Text('No'),
                          ),
                        ],
                        onChanged: (v) => setState(() => _isOrphanUnder18 = v),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _remarksController,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Remarks (Optional)',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, null),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF2E7D32),
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(30),
            ),
          ),
          onPressed: () {
            if (!(_formKey.currentState?.validate() ?? false)) return;
            if (_healthController.isOtherSelected &&
                _healthController.otherDetailsController.text.trim().isEmpty) {
              setState(() {
                _inlineHealthError =
                    'Please describe the other health condition before saving.';
              });
              return;
            }
            setState(() => _inlineHealthError = null);

            String? optText(TextEditingController c) {
              final t = c.text.trim();
              return t.isEmpty ? null : t;
            }

            final parsedAge = _ageController.text.trim().isNotEmpty
                ? int.tryParse(_ageController.text.trim())
                : null;

            Navigator.pop(context, <String, dynamic>{
              'full_name': _fullNameController.text.trim(),
              'gender': _gender,
              'relation': widget.asHead ? 'Head' : _relationController.text.trim(),
              'date_of_birth': _selectedDob != null
                  ? _toIsoDate(_selectedDob!)
                  : null,
              'age': parsedAge,
              'marital_status': _maritalStatus,
              if (_unmarriedAfter30 != null &&
                  _isUnmarriedAfter30Eligible(_maritalStatus))
                'unmarried_after_30': _unmarriedAfter30,
              'education': _selectedEducationOption,
              'education_details':
                  doesEducationSupportDetails(_selectedEducationOption)
                  ? optText(_educationDetailsController)
                  : null,
              'education_status':
                  doesEducationSupportDetails(_selectedEducationOption)
                  ? _educationStatus
                  : null,
              'occupation':
                  (doesEducationSupportDetails(_selectedEducationOption) &&
                      isOccupationHiddenForEducationStatus(_educationStatus))
                  ? null
                  : _selectedOccupationOption,
              'occupation_details':
                  (!(doesEducationSupportDetails(_selectedEducationOption) &&
                          isOccupationHiddenForEducationStatus(
                            _educationStatus,
                          )) &&
                      doesOccupationSupportDetails(_selectedOccupationOption))
                  ? optText(_occupationDetailsController)
                  : null,
              'madrasa_education': optText(_madrasaController),
              if (_wantsCompetitiveExamTraining != null)
                'wants_competitive_exam_training':
                    _wantsCompetitiveExamTraining,
              ..._healthController.toPayload(),
              'blood_group': _bloodGroup,
              'interested_in_blood_donation': _interestedInBloodDonation,
              'is_orphan_under_18': _isOrphanUnder18,
              'remarks': optText(_remarksController),
            });
          },
          child: Text(
            widget.asHead ? 'Save Household Head' : 'Save Family Member',
          ),
        ),
      ],
    );
  }
}
