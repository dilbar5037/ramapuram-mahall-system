import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'session.dart' as app_session;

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

  /// Visible for testing: constructs the staff member form page.
  @visibleForTesting
  static Widget buildStaffMemberFormPage({
    required String houseId,
    Map<String, dynamic>? existingMember,
  }) {
    return _StaffMemberFormPage(
      houseId: houseId,
      existingMember: existingMember,
    );
  }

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
    ('committee_managed', 'Committee Managed'),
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

  Future<void> _addHousehold() async {
    final created = await Navigator.of(context).push<Map<String, dynamic>>(
      MaterialPageRoute(builder: (_) => const CreateHouseholdPage()),
    );

    if (created == null || !mounted) return;

    await _loadHouseholds(reset: true);

    await widget.onStatusChanged();

    if (!mounted) return;

    await _openHousehold(created);
  }

  Future<void> _openHousehold(Map<String, dynamic> household) async {
    final removed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _HouseholdDetailPage(
          household: household,
          isAdmin: widget.isAdmin,
          onStatusChanged: () async {
            await _loadHouseholds(reset: true);
            await widget.onStatusChanged();
          },
        ),
      ),
    );

    if (!mounted) return;

    await _loadHouseholds(reset: true);

    if (removed == true) await widget.onStatusChanged();

    if (!mounted) return;

    if (removed == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Household removed successfully')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      backgroundColor: const Color(0xFFF5F7F6),
      appBar: AppBar(
        title: const Text('Households & members'),
        backgroundColor: _green,
        foregroundColor: Colors.white,
        leading: IconButton(
          tooltip: 'Back to dashboard',
          onPressed: widget.onBack,
          icon: const Icon(Icons.arrow_back),
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh households',
            onPressed: _loading ? null : () => _loadHouseholds(reset: true),
            icon: const Icon(Icons.refresh),
          ),
          const SizedBox(width: 8),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _addHousehold,
        icon: const Icon(Icons.add_home_outlined),
        label: const Text('Add household'),
        backgroundColor: _green,
        foregroundColor: Colors.white,
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1000),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: TextField(
                  controller: _searchController,
                  textInputAction: TextInputAction.search,
                  onChanged: (_) {
                    _searchDebounce?.cancel();
                    _searchDebounce = Timer(
                      const Duration(milliseconds: 350),
                      () => _loadHouseholds(reset: true),
                    );
                  },
                  onSubmitted: (_) => _loadHouseholds(reset: true),
                  decoration: InputDecoration(
                    hintText: 'Search by household number',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _searchController.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            onPressed: () {
                              _searchController.clear();
                              _loadHouseholds(reset: true);
                            },
                            icon: const Icon(Icons.clear),
                          ),
                    filled: true,
                    fillColor: theme.colorScheme.surface,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    for (final (value, label) in _statusFilters)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: FilterChip(
                          label: Text(label),
                          selected: _statusFilter == value,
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
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Showing ${_households.length} of $_total '
                    '${_statusFilter == 'all' ? 'households' : '$_statusFilter households'}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ),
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
    if (_loading) {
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
      return _StateMessage(
        icon: Icons.home_work_outlined,
        title: 'No households found',
        message: _searchController.text.trim().isEmpty
            ? _statusFilter == 'all'
                  ? 'There are no household records yet.'
                  : 'There are no $_statusFilter households.'
            : 'Try a different household number or status.',
        actionLabel:
            _searchController.text.trim().isEmpty && _statusFilter == 'all'
            ? 'Add household'
            : _searchController.text.trim().isEmpty
            ? 'Show all'
            : 'Clear search',
        onAction:
            _searchController.text.trim().isEmpty && _statusFilter == 'all'
            ? _addHousehold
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

          return Card(
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 18,
                vertical: 8,
              ),
              leading: CircleAvatar(
                backgroundColor: const Color(0xFFE8F5E9),
                child: const Icon(Icons.home_outlined, color: _green),
              ),
              title: Text(
                'Household ${_display(household['mahall_house_number'])}',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 5),
                child: Text(
                  '${_display(details['head_name'], fallback: 'House details not added')}'
                  '  •  ${household['member_count'] ?? 0} members'
                  '  •  ${_householdStatusLabel(household)}',
                ),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _openHousehold(household),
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
  });

  final Map<String, dynamic> household;
  final bool isAdmin;
  final Future<void> Function() onStatusChanged;

  @override
  State<_HouseholdDetailPage> createState() => _HouseholdDetailPageState();
}

class _HouseholdDetailPageState extends State<_HouseholdDetailPage> {
  late Future<Map<String, dynamic>> _householdFuture;
  bool _removing = false;
  bool _approving = false;
  bool _submitting = false;

  String get _houseId => widget.household['id'].toString();

  @override
  void initState() {
    super.initState();
    _householdFuture = _load();
  }

  Future<Map<String, dynamic>> _load() async =>
      _StaffManagementApi.call('get_household', values: {'house_id': _houseId});

  Future<void> _refresh() async {
    setState(() => _householdFuture = _load());
    await _householdFuture;
  }

  Future<void> _editDetails(
    Map<String, dynamic>? details, [
    Map<String, dynamic>? house,
  ]) async {
    final houseNumber = _display(
      house?['mahall_house_number'] ?? widget.household['mahall_house_number'],
    );
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _StaffHouseDetailsPage(
          houseId: _houseId,
          houseNumber: houseNumber,
          existingData: details,
          defaultWard: house?['mahall_ward_number']?.toString(),
          defaultLocality: house?['locality']?.toString(),
        ),
      ),
    );

    if (saved == true && mounted) {
      await _refresh();
      await widget.onStatusChanged();
    }
  }

  Future<void> _addMember() async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _StaffMemberFormPage(houseId: _houseId),
      ),
    );

    if (saved == true && mounted) {
      await _refresh();
      await widget.onStatusChanged();
    }
  }

  Future<void> _openMember(Map<String, dynamic> member) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) =>
            _StaffMemberFormPage(houseId: _houseId, existingMember: member),
      ),
    );

    if (saved == true && mounted) {
      await _refresh();
      await widget.onStatusChanged();
    } else if (mounted) {
      _refresh();
    }
  }

  Future<void> _approveHousehold() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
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
      setState(() => _householdFuture = _load());
      await _householdFuture;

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
      setState(() => _householdFuture = _load());
      await _householdFuture;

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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          'Household ${_display(widget.household['mahall_house_number'])}',
        ),
        backgroundColor: const Color(0xFF2E7D32),
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            tooltip: 'Remove household permanently',
            onPressed: _removing || _approving ? null : _removeHousehold,
            icon: _removing
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.delete_outline),
          ),
          IconButton(
            tooltip: 'Refresh details',
            onPressed: _removing || _approving ? null : _refresh,
            icon: const Icon(Icons.refresh),
          ),
          const SizedBox(width: 8),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _addMember,
        icon: const Icon(Icons.person_add_alt_1),
        label: const Text('Add member'),
        backgroundColor: const Color(0xFF2E7D32),
        foregroundColor: Colors.white,
      ),
      body: FutureBuilder<Map<String, dynamic>>(
        future: _householdFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }

          if (snapshot.hasError) {
            return _StateMessage(
              icon: Icons.cloud_off_outlined,
              title: 'Could not load household',
              message: snapshot.error.toString(),
              actionLabel: 'Try again',
              onAction: _refresh,
            );
          }

          final response = snapshot.data!;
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

          return RefreshIndicator(
            onRefresh: _refresh,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
              children: [
                if (isDraft || isPending)
                  Card(
                    color: isDraft
                        ? const Color(0xFFE8F5E9)
                        : Theme.of(context).colorScheme.primaryContainer,
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            isDraft
                                ? 'This household is currently incomplete. It must be submitted for approval before it can be approved.'
                                : 'This household is pending review.',
                            style: const TextStyle(fontWeight: FontWeight.w500),
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              if (isDraft)
                                FilledButton.icon(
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
                                          ),
                                        )
                                      : const Icon(Icons.send_outlined),
                                  label: Text(
                                    _submitting
                                        ? 'Submitting'
                                        : 'Submit for Approval',
                                  ),
                                ),
                              if (isPending)
                                FilledButton.icon(
                                  onPressed: _approving || _removing
                                      ? null
                                      : _approveHousehold,
                                  icon: _approving
                                      ? const SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Icon(Icons.check_circle_outline),
                                  label: Text(
                                    _approving ? 'Approving' : 'Approve',
                                  ),
                                ),
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: Theme.of(
                                    context,
                                  ).colorScheme.error,
                                  side: BorderSide(
                                    color: Theme.of(context).colorScheme.error,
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
                                        ),
                                      )
                                    : const Icon(Icons.delete_outline),
                                label: Text(_removing ? 'Removing' : 'Remove'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                _InfoCard(
                  title: 'Household details',
                  trailing: TextButton.icon(
                    onPressed: () => _editDetails(details, house),
                    icon: Icon(
                      details == null ? Icons.add : Icons.edit_outlined,
                      size: 18,
                    ),
                    label: Text(details == null ? 'Add details' : 'Edit'),
                  ),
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
                  ],
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Members (${members.length})',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                    TextButton.icon(
                      onPressed: _addMember,
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('Add'),
                    ),
                  ],
                ),
                if (members.isEmpty)
                  const _InlineEmptyState(
                    icon: Icons.groups_outlined,
                    message: 'No members are recorded for this household.',
                  )
                else
                  ...members.map((member) {
                    final age = _resolveMemberAge(member);
                    return Card(
                      clipBehavior: Clip.antiAlias,
                      child: ListTile(
                        leading: const CircleAvatar(
                          child: Icon(Icons.person_outline),
                        ),
                        title: Text(_display(member['full_name'])),
                        subtitle: Text(
                          [
                            if (member['gender'] != null) member['gender'],
                            if (age != null) '$age years',
                            if (member['relation'] != null) member['relation'],
                          ].join(' • ').ifEmpty('Member details'),
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => _openMember(member),
                      ),
                    );
                  }),
              ],
            ),
          );
        },
      ),
    );
  }
}

class CreateHouseholdPage extends StatefulWidget {
  const CreateHouseholdPage({super.key});

  @override
  State<CreateHouseholdPage> createState() => _CreateHouseholdPageState();
}

class _CreateHouseholdPageState extends State<CreateHouseholdPage> {
  final _formKey = GlobalKey<FormState>();
  final _number = TextEditingController();
  final _houseName = TextEditingController();
  final _headName = TextEditingController();
  final _contactPhone = TextEditingController();
  final _phone = TextEditingController();
  final _rePhone = TextEditingController();
  final _password = TextEditingController();
  final _confirmPassword = TextEditingController();
  bool _obscurePassword = true;
  bool _obscureConfirmPassword = true;
  String _registrationMode = 'resident_login';
  final _whatsAppPhone = TextEditingController();

  bool get _committeeManaged => _registrationMode == 'committee_managed';
  bool get _registerOwnHousehold => _registrationMode == 'self_household';
  String? _ward;
  String? _locality;
  bool _loading = false;
  String? _error;

  static const _wards = ['1', '2', '3', '4'];
  static const _localitiesByWard = {
    '1': [
      'Naranath',
      'Melechola',
      'Blockpadi',
      'Pallipadi',
      'Konimukk',
      'Schoolpadi',
      'Kallaramkunnu',
      'Avathkattil Kulambu',
      'Mele Kalavu',
    ],
    '2': [
      'Konganpara',
      'Manakkalthodi',
      'Avathkattil',
      'Valiyakulam',
      'Pee paadam',
      'Nellisheri Mukk',
      'Kalakkapara Mukk',
      'Erikkinkode',
      'Mollakka School',
      'Veluthedath Mukk',
    ],
    '3': [
      'Thayyil Mukk',
      'Thekkepuram',
      'Poolenkunnan Kulambu',
      'Rahath Nagar',
      'Schoolpadi',
      'Mambatta kunnu',
      'Kallayi mukk',
    ],
    '4': [
      'Punarppa',
      'Naranath',
      'porunnunparambu',
      'Blockpadi',
      'palliayal',
      'Thottathodi Kadavu',
      'Kallayi mukk',
      'pallipadi',
      'Kodumbally',
    ],
  };

  @override
  void dispose() {
    _number.dispose();
    _houseName.dispose();
    _headName.dispose();
    _contactPhone.dispose();
    _whatsAppPhone.dispose();
    _phone.dispose();
    _rePhone.dispose();
    _password.dispose();
    _confirmPassword.dispose();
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

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;

    final mahallNumber = _number.text.trim();
    final houseName = _houseName.text.trim();
    final headName = _headName.text.trim();
    final rawContactPhone = _contactPhone.text.trim();
    final rawWhatsAppPhone = _whatsAppPhone.text.trim();
    final rawPhone = _phone.text.trim();
    final rawRePhone = _rePhone.text.trim();
    final password = _password.text;
    final confirmPassword = _confirmPassword.text;

    if (!_committeeManaged &&
        !_registerOwnHousehold &&
        rawPhone != rawRePhone) {
      setState(() => _error = 'Login mobile numbers do not match');
      return;
    }

    final phone = (_committeeManaged || _registerOwnHousehold)
        ? null
        : _normalizePhone(rawPhone);
    if (!_committeeManaged &&
        !_registerOwnHousehold &&
        (phone == null || !RegExp(r'^[6-9]\d{9}$').hasMatch(phone))) {
      setState(
        () =>
            _error = 'Please enter a valid 10-digit Indian login mobile number',
      );
      return;
    }

    final contactPhone = _normalizePhone(rawContactPhone);
    if (contactPhone == null ||
        !RegExp(r'^[6-9]\d{9}$').hasMatch(contactPhone)) {
      setState(
        () => _error =
            'Please enter a valid 10-digit Indian household contact number',
      );
      return;
    }

    final whatsAppPhone = rawWhatsAppPhone.isEmpty
        ? null
        : _normalizePhone(rawWhatsAppPhone);
    if (rawWhatsAppPhone.isNotEmpty &&
        (whatsAppPhone == null ||
            !RegExp(r'^[6-9]\d{9}$').hasMatch(whatsAppPhone))) {
      setState(() => _error = 'Please enter a valid 10-digit WhatsApp number');
      return;
    }

    if (!_committeeManaged && !_registerOwnHousehold && password.length < 6) {
      setState(() => _error = 'Password must be at least 6 characters long');
      return;
    }

    if (!_committeeManaged &&
        !_registerOwnHousehold &&
        password != confirmPassword) {
      setState(() => _error = 'Passwords do not match');
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      if (_registerOwnHousehold) {
        await Supabase.instance.client.rpc(
          'claim_household_for_authenticated_user',
          params: {
            'p_mahall_house_number': mahallNumber,
            'p_house_name': houseName,
            'p_head_name': headName,
            'p_contact_phone': contactPhone,
            'p_whatsapp_number': whatsAppPhone,
            'p_mahall_ward_number': _ward,
            'p_locality': _locality,
          },
        );
        await app_session.Session.instance.fetchAuthorizedModules();

        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Your household has been registered. Switch to the Household module to complete it and submit for approval.',
            ),
            backgroundColor: Color(0xFF2E7D32),
          ),
        );
        Navigator.of(context).pop();
        return;
      }

      final response = await _StaffManagementApi.call(
        'create_household',
        values: {
          'mahall_house_number': mahallNumber,
          'house_name': houseName,
          'head_name': headName,
          'contact_phone': contactPhone,
          'registration_mode': _registrationMode,
          if (!_committeeManaged && !_registerOwnHousehold)
            'phone_number': phone,
          if (!_committeeManaged && !_registerOwnHousehold)
            'password': password,
          if (!_committeeManaged && !_registerOwnHousehold)
            'confirm_password': confirmPassword,
          'mahall_ward_number': _ward,
          'locality': _locality,
        },
      );

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _committeeManaged
                ? 'Committee-managed household registered successfully'
                : 'Household registered successfully in incomplete status',
          ),
          backgroundColor: Color(0xFF2E7D32),
        ),
      );
      Navigator.of(context).pop(_map(response['household']));
    } catch (error) {
      if (!mounted) return;
      final message = error is PostgrestException
          ? error.message
          : error.toString().replaceFirst('Exception: ', '');
      setState(
        () => _error = _registerOwnHousehold
            ? 'Unable to register your household: $message'
            : message,
      );
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final localities = _ward != null
        ? (_localitiesByWard[_ward] ?? const <String>[])
        : const <String>[];

    return Scaffold(
      appBar: AppBar(
        title: const Text('Register Household'),
        backgroundColor: const Color(0xFF2E7D32),
        foregroundColor: Colors.white,
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 540),
          child: Form(
            key: _formKey,
            child: ListView(
              padding: const EdgeInsets.all(20),
              shrinkWrap: true,
              children: [
                _FormIntro(
                  title: 'Register Household (Committee-Assisted)',
                  message: _committeeManaged
                      ? 'Create an offline committee-managed household. No resident account or household login will be created.'
                      : _registerOwnHousehold
                      ? 'Claim your own household using your current staff account. Your staff session and credentials will not change.'
                      : 'Register a normal Household User account for the resident. Enter the resident\'s official house number, contact details, login mobile number, and password. You will then proceed to complete house details and family members.',
                ),
                const SizedBox(height: 18),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment<String>(
                      value: 'resident_login',
                      label: Text('Resident login'),
                      icon: Icon(Icons.person_outline),
                    ),
                    ButtonSegment<String>(
                      value: 'committee_managed',
                      label: Text('Committee managed'),
                      icon: Icon(Icons.groups_outlined),
                    ),
                    ButtonSegment<String>(
                      value: 'self_household',
                      label: Text('My household'),
                      icon: Icon(Icons.home_outlined),
                    ),
                  ],
                  selected: {_registrationMode},
                  onSelectionChanged: (selected) =>
                      setState(() => _registrationMode = selected.first),
                ),
                const SizedBox(height: 18),
                TextFormField(
                  controller: _number,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(
                    labelText: 'Official Mahall house number *',
                    hintText: 'e.g. M-104',
                    border: OutlineInputBorder(),
                  ),
                  validator: (value) => value == null || value.trim().isEmpty
                      ? 'House number is required'
                      : null,
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _houseName,
                  decoration: const InputDecoration(
                    labelText: 'House name *',
                    hintText: 'e.g. Baitul Noor',
                    border: OutlineInputBorder(),
                  ),
                  validator: (value) => value == null || value.trim().isEmpty
                      ? 'House name is required'
                      : null,
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _headName,
                  decoration: const InputDecoration(
                    labelText: 'Head of family name *',
                    hintText: 'e.g. Abdul Rahman',
                    border: OutlineInputBorder(),
                  ),
                  validator: (value) => value == null || value.trim().isEmpty
                      ? 'Head of family name is required'
                      : null,
                ),
                const SizedBox(height: 14),
                DropdownButtonFormField<String>(
                  value: _ward,
                  decoration: const InputDecoration(
                    labelText: 'Mahall Ward',
                    border: OutlineInputBorder(),
                  ),
                  items: _wards
                      .map(
                        (w) => DropdownMenuItem<String>(
                          value: w,
                          child: Text('Ward $w'),
                        ),
                      )
                      .toList(),
                  onChanged: (val) => setState(() {
                    _ward = val;
                    _locality = null;
                  }),
                ),
                const SizedBox(height: 14),
                DropdownButtonFormField<String>(
                  value: _locality,
                  decoration: const InputDecoration(
                    labelText: 'Locality',
                    border: OutlineInputBorder(),
                  ),
                  items: localities
                      .map(
                        (loc) => DropdownMenuItem<String>(
                          value: loc,
                          child: Text(loc),
                        ),
                      )
                      .toList(),
                  onChanged: (val) => setState(() => _locality = val),
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _contactPhone,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(
                    labelText: 'Household contact phone *',
                    hintText: 'Family contact number',
                    border: OutlineInputBorder(),
                  ),
                  validator: (value) => value == null || value.trim().isEmpty
                      ? 'Contact phone is required'
                      : null,
                ),
                if (_registerOwnHousehold) ...[
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _whatsAppPhone,
                    keyboardType: TextInputType.phone,
                    decoration: const InputDecoration(
                      labelText: 'WhatsApp number',
                      hintText: 'Optional 10-digit WhatsApp number',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
                if (!_committeeManaged && !_registerOwnHousehold) ...[
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _phone,
                    keyboardType: TextInputType.phone,
                    decoration: const InputDecoration(
                      labelText: 'Login mobile number *',
                      hintText: '10-digit mobile number for resident login',
                      border: OutlineInputBorder(),
                    ),
                    validator: (value) => value == null || value.trim().isEmpty
                        ? 'Login mobile number is required'
                        : null,
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _rePhone,
                    keyboardType: TextInputType.phone,
                    decoration: const InputDecoration(
                      labelText: 'Confirm login mobile number *',
                      hintText: 'Re-enter login mobile number',
                      border: OutlineInputBorder(),
                    ),
                    validator: (value) => value == null || value.trim().isEmpty
                        ? 'Please confirm login mobile number'
                        : null,
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _password,
                    obscureText: _obscurePassword,
                    decoration: InputDecoration(
                      labelText: 'Password *',
                      hintText: 'Minimum 6 characters',
                      border: const OutlineInputBorder(),
                      suffixIcon: IconButton(
                        icon: Icon(
                          _obscurePassword
                              ? Icons.visibility_off
                              : Icons.visibility,
                          color: Colors.grey,
                        ),
                        onPressed: () => setState(
                          () => _obscurePassword = !_obscurePassword,
                        ),
                      ),
                    ),
                    validator: (value) => value == null || value.length < 6
                        ? 'Password must be at least 6 characters'
                        : null,
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _confirmPassword,
                    obscureText: _obscureConfirmPassword,
                    decoration: InputDecoration(
                      labelText: 'Confirm password *',
                      border: const OutlineInputBorder(),
                      suffixIcon: IconButton(
                        icon: Icon(
                          _obscureConfirmPassword
                              ? Icons.visibility_off
                              : Icons.visibility,
                          color: Colors.grey,
                        ),
                        onPressed: () => setState(
                          () => _obscureConfirmPassword =
                              !_obscureConfirmPassword,
                        ),
                      ),
                    ),
                    validator: (value) => value == null || value.isEmpty
                        ? 'Please confirm password'
                        : null,
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 8),
                  _ErrorBanner(message: _error!),
                ],
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: _loading ? null : _submit,
                  icon: const Icon(Icons.how_to_reg_outlined),
                  label: Text(
                    _loading
                        ? 'Registering...'
                        : _committeeManaged
                        ? 'Register Committee-Managed Household'
                        : _registerOwnHousehold
                        ? 'Register My Own Household'
                        : 'Register Household & Continue',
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

class _StaffHouseDetailsPage extends StatefulWidget {
  final String houseId;
  final String houseNumber;
  final Map<String, dynamic>? existingData;
  final String? defaultWard;
  final String? defaultLocality;

  const _StaffHouseDetailsPage({
    required this.houseId,
    required this.houseNumber,
    this.existingData,
    this.defaultWard,
    this.defaultLocality,
  });

  @override
  State<_StaffHouseDetailsPage> createState() => _StaffHouseDetailsPageState();
}

class _StaffHouseDetailsPageState extends State<_StaffHouseDetailsPage> {
  final _formKey = GlobalKey<FormState>();

  final _headNameController = TextEditingController();
  final _fatherNameController = TextEditingController();
  final _houseNameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _whatsAppNumberController = TextEditingController();
  final _rationCardController = TextEditingController();

  String? _houseType;
  String? _wardNumber;
  String? _locality;
  String? _rationCardType;
  bool? _fatherAlive;

  static const _fatherAliveOptions = ['Yes', 'No'];
  static const _houseTypes = ['Oodu', 'Terrace', 'Rented'];
  static const _wardNumbers = ['1', '2', '3', '4'];
  static const _localitiesByWard = {
    '1': [
      'Naranath',
      'Melechola',
      'Blockpadi',
      'Pallipadi',
      'Konimukk',
      'Schoolpadi',
      'Kallaramkunnu',
      'Avathkattil Kulambu',
      'Mele Kalavu',
    ],
    '2': [
      'Konganpara',
      'Manakkalthodi',
      'Avathkattil',
      'Valiyakulam',
      'Pee paadam',
      'Nellisheri Mukk',
      'Kalakkapara Mukk',
      'Erikkinkode',
      'Mollakka School',
      'Veluthedath Mukk',
    ],
    '3': [
      'Thayyil Mukk',
      'Thekkepuram',
      'Poolenkunnan Kulambu',
      'Rahath Nagar',
      'Schoolpadi',
      'Mambatta kunnu',
      'Kallayi mukk',
    ],
    '4': [
      'Punarppa',
      'Naranath',
      'porunnunparambu',
      'Blockpadi',
      'palliayal',
      'Thottathodi Kadavu',
      'Kallayi mukk',
      'pallipadi',
      'Kodumbally',
    ],
  };
  static const _rationCardTypes = [
    'Yellow (BPL)',
    'Pink (AAY)',
    'Blue (APL)',
    'White (NPHH)',
  ];

  static const _green = Color(0xFF2E7D32);

  bool _submitting = false;
  bool get _isEditMode => widget.existingData != null;

  @override
  void initState() {
    super.initState();
    final d = widget.existingData;
    if (d != null) {
      _headNameController.text = d['head_name']?.toString() ?? '';
      _fatherNameController.text = d['father_name']?.toString() ?? '';
      _houseNameController.text = d['house_name']?.toString() ?? '';
      _wardNumber = _valid(d['mahall_ward_number'], _wardNumbers);
      _locality = d['locality']?.toString();
      if (_locality?.isEmpty == true) _locality = null;
      _phoneController.text = d['phone_number']?.toString() ?? '';
      _whatsAppNumberController.text = d['whatsapp_number']?.toString() ?? '';
      _rationCardController.text = d['ration_card_no']?.toString() ?? '';

      _houseType = _valid(d['house_type'], _houseTypes);
      _rationCardType = _valid(d['ration_card_type'], _rationCardTypes);

      final fa = d['father_alive'];
      if (fa == true) {
        _fatherAlive = true;
      } else if (fa == false) {
        _fatherAlive = false;
      }
    } else {
      _wardNumber = _valid(widget.defaultWard, _wardNumbers);
      final loc = widget.defaultLocality?.toString().trim();
      if (loc != null && loc.isNotEmpty) {
        _locality = loc;
      }
    }
  }

  String? _valid(dynamic value, List<String> opts) {
    if (value == null) return null;
    final s = value.toString();
    return opts.contains(s) ? s : null;
  }

  List<String> _localitiesFor(String? ward) =>
      _localitiesByWard[ward] ?? const [];

  @override
  void dispose() {
    _headNameController.dispose();
    _fatherNameController.dispose();
    _houseNameController.dispose();
    _phoneController.dispose();
    _whatsAppNumberController.dispose();
    _rationCardController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (widget.houseNumber.trim().isEmpty) return;
    if (!_formKey.currentState!.validate()) return;
    setState(() => _submitting = true);

    final details = <String, dynamic>{
      'head_name': _headNameController.text.trim(),
      'father_name': _fatherNameController.text.trim().isNotEmpty
          ? _fatherNameController.text.trim()
          : null,
      'father_alive': _fatherAlive,
      'house_name': _houseNameController.text.trim(),
      'mahall_ward_number': _wardNumber,
      'locality': _locality,
      'phone_number': _phoneController.text.trim().isNotEmpty
          ? _phoneController.text.trim()
          : null,
      'whatsapp_number': _whatsAppNumberController.text.trim().isNotEmpty
          ? _whatsAppNumberController.text.trim()
          : null,
      'ration_card_no': _rationCardController.text.trim().isNotEmpty
          ? _rationCardController.text.trim()
          : null,
      'house_type': _houseType,
      'ration_card_type': _rationCardType,
    };

    try {
      await _StaffManagementApi.call(
        'save_house_details',
        values: {'house_id': widget.houseId, 'details': details},
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _isEditMode
                ? 'House details updated successfully'
                : 'House details saved successfully',
          ),
          backgroundColor: _green,
        ),
      );
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Widget _sectionCard({required String title, required List<Widget> children}) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0A000000),
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: Color(0xFF9CA3AF),
                letterSpacing: 1.0,
              ),
            ),
            const SizedBox(height: 16),
            ...children,
          ],
        ),
      ),
    );
  }

  Widget _fieldLabel(String label, {bool required = false}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Text(
            label,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: Color(0xFF374151),
            ),
          ),
          if (required)
            const Text(
              ' *',
              style: TextStyle(
                color: Color(0xFFD32F2F),
                fontWeight: FontWeight.bold,
              ),
            ),
        ],
      ),
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    required IconData icon,
    TextInputType keyboardType = TextInputType.text,
    List<TextInputFormatter>? formatters,
    int maxLines = 1,
    bool required = false,
    String? hint,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _fieldLabel(label, required: required),
          TextFormField(
            controller: controller,
            keyboardType: keyboardType,
            inputFormatters: formatters,
            maxLines: maxLines,
            textCapitalization: keyboardType == TextInputType.text
                ? TextCapitalization.words
                : TextCapitalization.none,
            style: const TextStyle(fontSize: 14, color: Color(0xFF111827)),
            decoration: InputDecoration(
              hintText: hint,
              hintStyle: const TextStyle(
                color: Color(0xFF9CA3AF),
                fontSize: 13,
              ),
              prefixIcon: Icon(icon, color: _green, size: 18),
              filled: true,
              fillColor: const Color(0xFFF9FAFB),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 14,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: _green, width: 1.8),
              ),
              errorBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: Color(0xFFEF4444)),
              ),
            ),
            validator: (v) {
              if (required && (v == null || v.trim().isEmpty)) {
                return 'Required';
              }
              return null;
            },
          ),
        ],
      ),
    );
  }

  Widget _dropdown({
    required String label,
    required IconData icon,
    required List<String> items,
    required String? value,
    required void Function(String?) onChanged,
    bool required = false,
    String? helperText,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _fieldLabel(label, required: required),
          DropdownButtonFormField<String>(
            value: value,
            style: const TextStyle(fontSize: 14, color: Color(0xFF111827)),
            decoration: InputDecoration(
              prefixIcon: Icon(icon, color: _green, size: 18),
              filled: true,
              fillColor: const Color(0xFFF9FAFB),
              helperText: helperText,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 14,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: _green, width: 1.8),
              ),
            ),
            items: items
                .map((e) => DropdownMenuItem(value: e, child: Text(e)))
                .toList(),
            onChanged: onChanged,
            validator: required
                ? (v) => (v == null || v.isEmpty) ? 'Required' : null
                : null,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF9FAFB),
      appBar: AppBar(
        backgroundColor: _green,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(
          _isEditMode ? 'Edit House Details' : 'Fill House Details',
          style: const TextStyle(
            color: Colors.white,
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            child: Form(
              key: _formKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    margin: const EdgeInsets.only(bottom: 16),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFE8F5E9),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.home_rounded, color: _green, size: 20),
                        const SizedBox(width: 10),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Mahall House Number',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF4B5563),
                              ),
                            ),
                            Text(
                              '#${widget.houseNumber}',
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.bold,
                                color: _green,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  _sectionCard(
                    title: 'BASIC INFORMATION',
                    children: [
                      _field(
                        controller: _headNameController,
                        label: 'Head Name',
                        icon: Icons.person_outline_rounded,
                        required: true,
                        hint: 'Family head name',
                      ),
                      _field(
                        controller: _fatherNameController,
                        label: 'Father Name',
                        icon: Icons.supervisor_account_outlined,
                        hint: 'Father of head',
                      ),
                      _dropdown(
                        label: 'Father Alive',
                        icon: Icons.favorite_border_rounded,
                        items: _fatherAliveOptions,
                        value: _fatherAlive == null
                            ? null
                            : (_fatherAlive! ? 'Yes' : 'No'),
                        onChanged: (v) => setState(() {
                          if (v == 'Yes') {
                            _fatherAlive = true;
                          } else if (v == 'No') {
                            _fatherAlive = false;
                          } else {
                            _fatherAlive = null;
                          }
                        }),
                      ),
                      _field(
                        controller: _houseNameController,
                        label: 'House Name',
                        icon: Icons.house_outlined,
                        required: true,
                        hint: 'House name',
                      ),
                      _dropdown(
                        label: 'Mahall Ward Number',
                        icon: Icons.map_outlined,
                        items: _wardNumbers,
                        value: _wardNumber,
                        onChanged: (v) => setState(() {
                          _wardNumber = v;
                          if (!_localitiesFor(v).contains(_locality)) {
                            _locality = null;
                          }
                        }),
                      ),
                      _dropdown(
                        label: 'Locality',
                        icon: Icons.place_outlined,
                        items: _localitiesFor(_wardNumber),
                        value: _localitiesFor(_wardNumber).contains(_locality)
                            ? _locality
                            : null,
                        helperText:
                            _locality != null &&
                                !_localitiesFor(_wardNumber).contains(_locality)
                            ? 'Existing locality "$_locality" is not listed for Ward ${_wardNumber ?? '—'}; select a locality to replace it.'
                            : null,
                        onChanged: (v) => setState(() => _locality = v),
                      ),
                      _field(
                        controller: _phoneController,
                        label: 'Phone Number',
                        icon: Icons.phone_outlined,
                        keyboardType: TextInputType.phone,
                        formatters: [FilteringTextInputFormatter.digitsOnly],
                        hint: '10-digit mobile number',
                      ),
                      _field(
                        controller: _whatsAppNumberController,
                        label: 'WhatsApp Number',
                        icon: Icons.phone_android_outlined,
                        keyboardType: TextInputType.phone,
                        formatters: [FilteringTextInputFormatter.digitsOnly],
                        hint: 'WhatsApp number',
                      ),
                    ],
                  ),
                  _sectionCard(
                    title: 'HOUSE INFORMATION',
                    children: [
                      _dropdown(
                        label: 'House Type',
                        icon: Icons.house_rounded,
                        items: _houseTypes,
                        value: _houseType,
                        onChanged: (v) => setState(() => _houseType = v),
                      ),
                      _field(
                        controller: _rationCardController,
                        label: 'Ration Card Number',
                        icon: Icons.credit_card_rounded,
                        hint: 'e.g. RC12345',
                      ),
                      _dropdown(
                        label: 'Ration Card Type',
                        icon: Icons.category_outlined,
                        items: _rationCardTypes,
                        value: _rationCardType,
                        onChanged: (v) => setState(() => _rationCardType = v),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 50,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _green,
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: _submitting ? null : _submit,
                      child: _submitting
                          ? const SizedBox(
                              height: 20,
                              width: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : Text(
                              _isEditMode ? 'Update Details' : 'Save Details',
                              style: const TextStyle(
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
    );
  }
}

class _StaffMemberFormPage extends StatefulWidget {
  final String houseId;
  final Map<String, dynamic>? existingMember;

  const _StaffMemberFormPage({required this.houseId, this.existingMember});

  @override
  State<_StaffMemberFormPage> createState() => _StaffMemberFormPageState();
}

class _StaffMemberFormPageState extends State<_StaffMemberFormPage> {
  final _formKey = GlobalKey<FormState>();

  final _nameController = TextEditingController();
  final _dobController = TextEditingController();
  final _ageController = TextEditingController();
  final _relationController = TextEditingController();
  String? _gender;
  DateTime? _dateOfBirth;

  DateTime _kolkataNow() {
    if (StaffHouseholdManagementPage.testCurrentTimeProvider != null) {
      return StaffHouseholdManagementPage.testCurrentTimeProvider!();
    }
    return DateTime.now().toUtc().add(const Duration(hours: 5, minutes: 30));
  }

  String _formatDate(DateTime d) {
    return '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year.toString().padLeft(4, '0')}';
  }

  String _toIsoDate(DateTime d) {
    return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  int _calculateAge(DateTime dob, DateTime today) {
    int age = today.year - dob.year;
    if (today.month < dob.month ||
        (today.month == dob.month && today.day < dob.day)) {
      age--;
    }
    return age;
  }

  Future<void> _pickDateOfBirth() async {
    final now = _kolkataNow();
    final today = DateTime(now.year, now.month, now.day);
    final initial = _dateOfBirth ?? DateTime(now.year - 20, now.month, now.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: initial.isAfter(today) ? today : initial,
      firstDate: DateTime(now.year - 130),
      lastDate: today,
      helpText: 'Select Date of Birth',
      cancelText: 'Cancel',
      confirmText: 'Select',
    );
    if (picked != null) {
      setState(() {
        _dateOfBirth = DateTime(picked.year, picked.month, picked.day);
        _dobController.text = _formatDate(_dateOfBirth!);
        final age = _calculateAge(_dateOfBirth!, today);
        _ageController.text = age.toString();
      });
    }
  }

  void _clearDateOfBirth() {
    setState(() {
      _dateOfBirth = null;
      _dobController.clear();
      _ageController.clear();
    });
  }

  String? _maritalStatus;
  final _educationController = TextEditingController();
  final _occupationController = TextEditingController();
  final _madrasaController = TextEditingController();
  final _diseaseController = TextEditingController();
  final _remarksController = TextEditingController();

  bool _submitting = false;
  bool get _isEditMode => widget.existingMember != null;

  static const _genders = ['Male', 'Female', 'Other'];
  static const _maritalOptions = ['Single', 'Married', 'Divorced', 'Widowed'];
  static const _green = Color(0xFF2E7D32);

  @override
  void initState() {
    super.initState();
    final m = widget.existingMember;
    if (m != null) {
      _nameController.text = m['full_name']?.toString() ?? '';
      _relationController.text = m['relation']?.toString() ?? '';

      if (m['date_of_birth'] != null &&
          m['date_of_birth'].toString().trim().isNotEmpty) {
        final parsed = DateTime.tryParse(m['date_of_birth'].toString().trim());
        if (parsed != null) {
          _dateOfBirth = DateTime(parsed.year, parsed.month, parsed.day);
          _dobController.text = _formatDate(_dateOfBirth!);
          final calculatedAge = _calculateAge(_dateOfBirth!, _kolkataNow());
          _ageController.text = calculatedAge.toString();
        }
      }

      if (_dateOfBirth == null) {
        _ageController.text = m['age'] != null ? m['age'].toString() : '';
      }

      _gender = _valid(m['gender'], _genders);
      _maritalStatus = _valid(m['marital_status'], _maritalOptions);

      _madrasaController.text = m['madrasa_education']?.toString() ?? '';
      _educationController.text = m['education']?.toString() ?? '';
      _occupationController.text = m['occupation']?.toString() ?? '';
      _diseaseController.text = m['disease']?.toString() ?? '';
      _remarksController.text = m['remarks']?.toString() ?? '';
    }
  }

  String? _valid(dynamic value, List<String> opts) {
    if (value == null) return null;
    final s = value.toString();
    return opts.contains(s) ? s : null;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _dobController.dispose();
    _ageController.dispose();
    _relationController.dispose();
    _educationController.dispose();
    _occupationController.dispose();
    _madrasaController.dispose();
    _diseaseController.dispose();
    _remarksController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _submitting = true);

    final ageText = _ageController.text.trim();
    final age = ageText.isNotEmpty ? int.tryParse(ageText) : null;

    final values = <String, dynamic>{
      'house_id': widget.houseId,
      'full_name': _nameController.text.trim(),
      'gender': _gender,
      'date_of_birth': _dateOfBirth != null ? _toIsoDate(_dateOfBirth!) : null,
      'age': age,
      'relation': _relationController.text.trim().isNotEmpty
          ? _relationController.text.trim()
          : null,
      'marital_status': _maritalStatus,
      'education': _educationController.text.trim().isNotEmpty
          ? _educationController.text.trim()
          : null,
      'occupation': _occupationController.text.trim().isNotEmpty
          ? _occupationController.text.trim()
          : null,
      'madrasa_education': _madrasaController.text.trim().isNotEmpty
          ? _madrasaController.text.trim()
          : null,
      'disease': _diseaseController.text.trim().isNotEmpty
          ? _diseaseController.text.trim()
          : null,
      'remarks': _remarksController.text.trim().isNotEmpty
          ? _remarksController.text.trim()
          : null,
    };

    if (_isEditMode) {
      values['member_id'] = widget.existingMember!['id'].toString();
    }

    try {
      await _StaffManagementApi.call('save_member', values: values);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _isEditMode
                ? 'Member updated successfully'
                : 'Member added successfully',
          ),
          backgroundColor: _green,
        ),
      );
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Widget _sectionCard({required String title, required List<Widget> children}) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0A000000),
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: Color(0xFF9CA3AF),
                letterSpacing: 1.0,
              ),
            ),
            const SizedBox(height: 16),
            ...children,
          ],
        ),
      ),
    );
  }

  Widget _fieldLabel(String label, {bool required = false}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Text(
            label,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: Color(0xFF374151),
            ),
          ),
          if (required)
            const Text(
              ' *',
              style: TextStyle(
                color: Color(0xFFD32F2F),
                fontWeight: FontWeight.bold,
              ),
            ),
        ],
      ),
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    required IconData icon,
    TextInputType keyboardType = TextInputType.text,
    List<TextInputFormatter>? formatters,
    int maxLines = 1,
    bool required = false,
    String? hint,
    TextCapitalization? textCapitalization,
    bool readOnly = false,
    VoidCallback? onTap,
    Widget? suffixIcon,
    String? helperText,
    String? Function(String?)? validator,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _fieldLabel(label, required: required),
          TextFormField(
            controller: controller,
            readOnly: readOnly,
            onTap: onTap,
            keyboardType: keyboardType,
            inputFormatters: formatters,
            maxLines: maxLines,
            textCapitalization:
                textCapitalization ??
                (keyboardType == TextInputType.text
                    ? TextCapitalization.words
                    : TextCapitalization.none),
            style: TextStyle(
              fontSize: 14,
              color: readOnly && onTap == null
                  ? const Color(0xFF4B5563)
                  : const Color(0xFF111827),
            ),
            decoration: InputDecoration(
              hintText: hint,
              hintStyle: const TextStyle(
                color: Color(0xFF9CA3AF),
                fontSize: 13,
              ),
              helperText: helperText,
              helperStyle: const TextStyle(
                color: Color(0xFF6B7280),
                fontSize: 11,
              ),
              prefixIcon: Icon(icon, color: _green, size: 18),
              suffixIcon: suffixIcon,
              filled: true,
              fillColor: readOnly && onTap == null
                  ? const Color(0xFFF3F4F6)
                  : const Color(0xFFF9FAFB),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 14,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: _green, width: 1.8),
              ),
              errorBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: Color(0xFFEF4444)),
              ),
            ),
            validator:
                validator ??
                (required
                    ? (v) => (v == null || v.trim().isEmpty) ? 'Required' : null
                    : null),
          ),
        ],
      ),
    );
  }

  Widget _dropdown({
    required String label,
    required IconData icon,
    required List<String> items,
    required String? value,
    required void Function(String?) onChanged,
    bool required = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _fieldLabel(label, required: required),
          DropdownButtonFormField<String>(
            value: value,
            style: const TextStyle(fontSize: 14, color: Color(0xFF111827)),
            decoration: InputDecoration(
              prefixIcon: Icon(icon, color: _green, size: 18),
              filled: true,
              fillColor: const Color(0xFFF9FAFB),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 14,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: _green, width: 1.8),
              ),
            ),
            items: items
                .map((e) => DropdownMenuItem(value: e, child: Text(e)))
                .toList(),
            onChanged: onChanged,
            validator: required
                ? (v) => (v == null || v.isEmpty) ? 'Required' : null
                : null,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF9FAFB),
      appBar: AppBar(
        backgroundColor: _green,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(
          _isEditMode ? 'Edit Member' : 'Add Member',
          style: const TextStyle(
            color: Colors.white,
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            child: Form(
              key: _formKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _sectionCard(
                    title: 'BASIC DETAILS',
                    children: [
                      _field(
                        controller: _nameController,
                        label: 'Full Name',
                        icon: Icons.person_outline_rounded,
                        required: true,
                        hint: 'Member full name',
                      ),
                      _dropdown(
                        label: 'Gender',
                        icon: Icons.wc_rounded,
                        items: _genders,
                        value: _gender,
                        onChanged: (v) => setState(() => _gender = v),
                        required: true,
                      ),
                      _field(
                        controller: _dobController,
                        label: 'Date of Birth (Optional)',
                        icon: Icons.calendar_today_rounded,
                        hint: 'DD/MM/YYYY',
                        readOnly: true,
                        onTap: _pickDateOfBirth,
                        suffixIcon: _dateOfBirth != null
                            ? IconButton(
                                icon: const Icon(
                                  Icons.clear_rounded,
                                  size: 18,
                                  color: Color(0xFF6B7280),
                                ),
                                tooltip: 'Clear Date of Birth',
                                onPressed: _clearDateOfBirth,
                              )
                            : null,
                      ),
                      _field(
                        controller: _ageController,
                        label: 'Age',
                        icon: Icons.cake_outlined,
                        keyboardType: TextInputType.number,
                        formatters: [FilteringTextInputFormatter.digitsOnly],
                        hint: 'Years',
                        readOnly: _dateOfBirth != null,
                        helperText: _dateOfBirth != null
                            ? 'Calculated automatically from Date of Birth'
                            : null,
                        validator: (v) {
                          if (v != null && v.trim().isNotEmpty) {
                            final parsed = int.tryParse(v.trim());
                            if (parsed == null || parsed < 0 || parsed > 130) {
                              return 'Age must be a whole number from 0 to 130';
                            }
                          }
                          return null;
                        },
                      ),
                      _field(
                        controller: _relationController,
                        label: 'Relation to Head',
                        icon: Icons.family_restroom_rounded,
                        hint: 'e.g. Son, Daughter, Wife, Mother',
                      ),
                    ],
                  ),
                  _sectionCard(
                    title: 'PERSONAL & EDUCATION',
                    children: [
                      _dropdown(
                        label: 'Marital Status',
                        icon: Icons.favorite_border_rounded,
                        items: _maritalOptions,
                        value: _maritalStatus,
                        onChanged: (v) => setState(() => _maritalStatus = v),
                      ),
                      _field(
                        controller: _educationController,
                        label: 'Education',
                        icon: Icons.school_outlined,
                        hint: 'e.g. SSLC, Plus Two, Degree',
                      ),
                      _field(
                        controller: _occupationController,
                        label: 'Occupation',
                        icon: Icons.work_outline_rounded,
                        hint: 'e.g. Farmer, Teacher, Student',
                      ),
                      _field(
                        controller: _madrasaController,
                        label: 'Madrasa Education',
                        icon: Icons.menu_book_rounded,
                        hint: 'e.g. 7th class, 10th class, None',
                        textCapitalization: TextCapitalization.words,
                      ),
                    ],
                  ),
                  _sectionCard(
                    title: 'HEALTH & SPECIAL NEEDS',
                    children: [
                      _field(
                        controller: _diseaseController,
                        label: 'Disease / Chronic Illness',
                        icon: Icons.medical_services_outlined,
                        hint: 'Leave blank if healthy',
                      ),
                    ],
                  ),
                  _sectionCard(
                    title: 'REMARKS',
                    children: [
                      _field(
                        controller: _remarksController,
                        label: 'Remarks',
                        icon: Icons.notes_rounded,
                        maxLines: 3,
                        hint: 'Any additional notes or details',
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 50,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _green,
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: _submitting ? null : _submit,
                      child: _submitting
                          ? const SizedBox(
                              height: 20,
                              width: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : Text(
                              _isEditMode ? 'Update Member' : 'Save Member',
                              style: const TextStyle(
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
    );
  }
}

class _FormIntro extends StatelessWidget {
  const _FormIntro({required this.title, required this.message});

  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Card(
      color: const Color(0xFFE8F5E9),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(message),
          ],
        ),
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
    required this.actionLabel,
    required this.onAction,
  });

  final IconData icon;
  final String title;
  final String message;
  final String actionLabel;
  final VoidCallback onAction;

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
            const SizedBox(height: 16),
            OutlinedButton(onPressed: onAction, child: Text(actionLabel)),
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
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            Icon(icon, size: 36, color: Theme.of(context).colorScheme.primary),
            const SizedBox(height: 10),
            Text(message, textAlign: TextAlign.center),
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
  final Widget? trailing;
  final List<Widget> children;

  const _InfoCard({required this.title, this.trailing, required this.children});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                if (trailing != null) trailing!,
              ],
            ),
            const Divider(height: 24),
            ...children,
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
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 140,
            child: Text(
              label,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}
