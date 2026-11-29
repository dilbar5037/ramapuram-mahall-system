import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'backup_export_service.dart';
import 'health_conditions_section.dart';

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

      if (details is Map && details['error'] is String) {
        throw Exception(details['error'] as String);
      }

      throw Exception('The secure household service could not be reached.');
    }

    final data = response.data;

    if (response.status < 200 || response.status >= 300) {
      final message = data is Map && data['error'] is String
          ? data['error'] as String
          : 'The request could not be completed.';

      throw Exception(message);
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
  }) {
    return _HouseholdDetailPage(
      household: household,
      isAdmin: isAdmin,
      onStatusChanged: () async {},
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
          '(official, incomplete, pending, approved, unclaimed, committee-managed, '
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

  String get _houseId => widget.household['id'].toString();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load({bool rethrowOnError = false}) async {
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
      if (!mounted) return;
      setState(() {
        _householdResponse = response;
        _error = null;
      });
      widget.onHouseholdRefreshed?.call(response);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString().replaceFirst('Exception: ', '');
      });
      if (rethrowOnError) rethrow;
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _refresh() async {
    if (_loading) return;
    await _load();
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

  void _openMember(Map<String, dynamic> member) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => _StaffMemberDetailPage(
          member: member,
          resolvedAge: _resolveMemberAge(member),
          onMemberRefreshed: _applyRefreshedMember,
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
            onPressed: _removing || _approving || _loading ? null : _refresh,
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
    final isDraft =
        house['status'] == 'draft' && house['is_approved'] != true;
    final isPending =
        house['status'] == 'pending' && house['is_approved'] != true;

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
                if (isDraft || isPending)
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
                                  isDraft
                                      ? 'This household is currently incomplete. It must be submitted for approval before it can be approved.'
                                      : 'This household is pending review.',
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
                                    _submitting || _approving || _removing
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
                                onPressed: _approving || _removing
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
                  children: [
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
                      label: 'Ration card',
                      value: _display(details?['ration_card_no']),
                    ),
                    _InfoRow(
                      label: 'Card type',
                      value: _display(details?['ration_card_type']),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: Row(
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
                ),
                const SizedBox(height: 12),
                if (members.isEmpty)
                  const _InlineEmptyState(
                    icon: Icons.groups_outlined,
                    message: 'No members are recorded for this household.',
                  )
                else
                  ...members.map((member) {
                    final age = _resolveMemberAge(member);
                    final isFemale = member['gender'] == 'Female';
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
                        child: InkWell(
                          onTap: () => _openMember(member),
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
                                      Text(
                                        _display(member['full_name']),
                                        style: const TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w700,
                                          color: Color(0xFF111827),
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        [
                                          if (member['gender'] != null)
                                            member['gender'],
                                          if (age != null) '$age years',
                                          if (member['relation'] != null)
                                            member['relation'],
                                        ].join(' • ').ifEmpty('Member details'),
                                        style: const TextStyle(
                                          fontSize: 12.5,
                                          color: Color(0xFF6B7280),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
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
                  }),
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

  const _StaffMemberDetailPage({
    required this.member,
    required this.resolvedAge,
    this.onMemberRefreshed,
  });

  @override
  State<_StaffMemberDetailPage> createState() => _StaffMemberDetailPageState();
}

class _StaffMemberDetailPageState extends State<_StaffMemberDetailPage> {
  static const _green = Color(0xFF2E7D32);

  late Map<String, dynamic> _member;
  bool _hasRefreshed = false;
  bool _refreshing = false;
  String? _refreshError;

  @override
  void initState() {
    super.initState();
    _member = Map<String, dynamic>.from(widget.member);
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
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
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => Navigator.of(context).pop(),
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh member',
            onPressed: _refreshing ? null : _refresh,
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
                          _InfoRow(
                            label: 'Education',
                            value: _display(_member['education']),
                          ),
                          _InfoRow(
                            label: 'Occupation',
                            value: _display(_member['occupation']),
                          ),
                          _InfoRow(
                            label: 'Madrasa education',
                            value: _display(_member['madrasa_education']),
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

  const _InfoCard({required this.title, required this.children});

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
