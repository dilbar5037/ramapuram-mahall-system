import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'home_page.dart';
import 'login_page.dart';
import 'session.dart' as app_session;
import 'staff_committee_accounts_page.dart';
import 'staff_household_management_page.dart';

class StaffProfile {
  const StaffProfile({required this.name, required this.role});

  final String name;
  final String role;
}

typedef _StaffProfile = StaffProfile;

class _StaffAuthService {
  static final _client = Supabase.instance.client;
  static const _edgeFunction = 'manage-committee-members';

  static Future<_StaffProfile> fetchProfile() async {
    final response = await _client.functions.invoke(
      _edgeFunction,
      body: const {'action': 'profile'},
    );
    if (response.status < 200 || response.status >= 300) {
      throw const _StaffAccessException(
        'Could not verify this staff account. Please try again.',
      );
    }

    final payload = response.data;
    if (payload is! Map || payload['profile'] is! Map) {
      throw const _StaffAccessException(
        'This account has no valid staff role record.',
      );
    }
    final profile = Map<String, dynamic>.from(payload['profile'] as Map);
    final role = profile['role'];
    if (role != 'admin' && role != 'committee') {
      throw const _StaffAccessException(
        'This account has an invalid staff role record.',
      );
    }
    return _StaffProfile(
      name: profile['name'] is String ? profile['name'] as String : '',
      role: role as String,
    );
  }

  static Future<void> signOut() async {
    await _client.auth.signOut(scope: SignOutScope.local);
  }

  static String errorMessage(Object error) {
    if (error is _StaffAccessException) return error.message;
    if (error is AuthException) {
      if (error.message.toLowerCase().contains('banned')) {
        return 'This staff account is inactive. Contact an administrator.';
      }
      return 'Incorrect phone number or password.';
    }
    if (error is FunctionException) {
      final details = error.details;
      if (details is Map && details['error'] is String) {
        final message = details['error'] as String;
        if (message.toLowerCase().contains('deactivated')) {
          return 'This staff account is inactive. Contact an administrator.';
        }
        if (message.toLowerCase().contains('not a committee member')) {
          return 'This account has no staff role record.';
        }
        if (message.toLowerCase().contains('role record is invalid')) {
          return 'This account has an invalid staff role record.';
        }
      }
      return 'Could not verify this staff account. Please try again.';
    }
    return 'Unable to sign in right now. Check your connection and try again.';
  }
}

class _StaffAccessException implements Exception {
  const _StaffAccessException(this.message);

  final String message;
}

class StaffSessionGate extends StatefulWidget {
  const StaffSessionGate({
    super.key,
    required this.fallback,
    this.onSwitchModule,
  });

  final Widget fallback;
  final Future<void> Function()? onSwitchModule;

  @override
  State<StaffSessionGate> createState() => _StaffSessionGateState();
}

class _StaffSessionGateState extends State<StaffSessionGate> {
  late Future<_StaffProfile> _profileFuture;

  @override
  void initState() {
    super.initState();
    _profileFuture = _StaffAuthService.fetchProfile();
  }

  void _retry() {
    setState(() => _profileFuture = _StaffAuthService.fetchProfile());
  }

  Future<void> _signOut() async {
    try {
      await _StaffAuthService.signOut();
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => widget.fallback),
        (_) => false,
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Could not sign out: $error')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_StaffProfile>(
      future: _profileFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        if (snapshot.hasData) {
          return _StaffDashboardPage(
            profile: snapshot.data!,
            onSwitchModule: widget.onSwitchModule,
          );
        }
        return Scaffold(
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _StaffAuthService.errorMessage(
                        snapshot.error ?? 'Could not verify staff account',
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 12,
                      children: [
                        OutlinedButton(
                          onPressed: _retry,
                          child: const Text('Retry'),
                        ),
                        if (widget.onSwitchModule != null &&
                            app_session.Session.instance.authorizedModules.length > 1)
                          OutlinedButton(
                            onPressed: () async {
                              await widget.onSwitchModule!();
                            },
                            child: const Text('Switch Module'),
                          ),
                        ElevatedButton(
                          onPressed: _signOut,
                          child: const Text('Sign out'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

enum _StaffSection { overview, households, committeeAccounts, security }

class _StaffNavigationItem {
  const _StaffNavigationItem({
    required this.section,
    required this.label,
    required this.description,
    required this.icon,
  });

  final _StaffSection section;
  final String label;
  final String description;
  final IconData icon;
}

class StaffDashboardPage extends StatefulWidget {
  const StaffDashboardPage({
    super.key,
    required this.profile,
    this.onSwitchModule,
  });

  final StaffProfile profile;
  final Future<void> Function()? onSwitchModule;

  @override
  State<StaffDashboardPage> createState() => _StaffDashboardPageState();
}

typedef _StaffDashboardPage = StaffDashboardPage;

class _StaffDashboardPageState extends State<StaffDashboardPage> {
  static const _staffGreen = Color(0xFF2E7D32);
  _StaffSection _selectedSection = _StaffSection.overview;
  Map<String, dynamic>? _summary;
  String? _summaryError;
  bool _summaryLoading = true;
  int _summaryRequestSequence = 0;

  bool get _isAdmin => widget.profile.role == 'admin';

  Future<void> _handleSwitchModule() async {
    if (widget.onSwitchModule != null) {
      await widget.onSwitchModule!();
    }
  }

  @override
  void initState() {
    super.initState();
    _loadSummary();
  }

  Future<void> _loadSummary() async {
    final requestSequence = ++_summaryRequestSequence;
    setState(() {
      _summaryLoading = true;
      _summaryError = null;
    });
    try {
      final response = await Supabase.instance.client.functions.invoke(
        'manage-committee-members',
        body: const {'action': 'dashboard_summary'},
      );
      if (response.status < 200 || response.status >= 300) {
        final payload = response.data;
        throw Exception(
          payload is Map && payload['error'] is String
              ? payload['error'] as String
              : 'Unable to load dashboard summary.',
        );
      }
      final payload = response.data;
      if (payload is! Map || payload['summary'] is! Map) {
        throw Exception('The server returned an invalid dashboard summary.');
      }
      if (requestSequence != _summaryRequestSequence) return;
      if (!mounted) return;
      setState(() {
        _summary = Map<String, dynamic>.from(payload['summary'] as Map);
        _summaryError = null;
      });
    } catch (error) {
      if (requestSequence != _summaryRequestSequence) return;
      if (!mounted) return;
      setState(() {
        _summaryError = error.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted && requestSequence == _summaryRequestSequence) {
        setState(() => _summaryLoading = false);
      }
    }
  }

  List<_StaffNavigationItem> get _navigationItems => [
    const _StaffNavigationItem(
      section: _StaffSection.overview,
      label: 'Dashboard overview',
      description: 'Your workspace at a glance',
      icon: Icons.dashboard_outlined,
    ),
    const _StaffNavigationItem(
      section: _StaffSection.households,
      label: 'Households & members',
      description: 'Browse household records',
      icon: Icons.groups_outlined,
    ),
    if (_isAdmin)
      const _StaffNavigationItem(
        section: _StaffSection.committeeAccounts,
        label: 'Committee accounts',
        description: 'Manage staff access',
        icon: Icons.manage_accounts_outlined,
      ),
    _StaffNavigationItem(
      section: _StaffSection.security,
      label: _isAdmin ? 'Account & security' : 'My password',
      description: _isAdmin ? 'Security controls' : 'Manage your own password',
      icon: Icons.lock_outline,
    ),
  ];

  Future<void> _signOut(BuildContext context) async {
    try {
      await _StaffAuthService.signOut();
      if (!context.mounted) return;
      final houseId = app_session.Session.instance.houseId;
      final houseNumber = app_session.Session.instance.houseNumber;
      final fallback = houseId != null && houseNumber != null
          ? HomePage(houseId: houseId, houseNumber: houseNumber)
          : const LoginPage();
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => fallback),
        (_) => false,
      );
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Could not sign out: $error')));
    }
  }

  void _selectSection(_StaffSection section) {
    setState(() => _selectedSection = section);
    if (section == _StaffSection.overview) _loadSummary();
  }

  void _openHouseholds({String statusFilter = 'all'}) {
    setState(() {
      _selectedSection = _StaffSection.households;
      _householdStatusFilter = statusFilter;
    });
  }

  String _householdStatusFilter = 'all';

  void _returnToOverview() {
    setState(() {
      _selectedSection = _StaffSection.overview;
      _householdStatusFilter = 'all';
    });
    _loadSummary();
  }

  Widget _buildNavigation({required bool extended, required bool inDrawer}) {
    return SafeArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (extended) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 24, 16, 20),
              child: Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: _staffGreen.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Icon(Icons.account_balance, color: _staffGreen),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Ramapuram Mahall',
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text(
                _isAdmin ? 'ADMIN WORKSPACE' : 'COMMITTEE WORKSPACE',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  letterSpacing: 1.1,
                  color: _staffGreen,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final item in _navigationItems)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 2,
                      ),
                      child: ListTile(
                        selected: _selectedSection == item.section,
                        selectedColor: _staffGreen,
                        selectedTileColor: _staffGreen.withValues(alpha: 0.1),
                        leading: Icon(item.icon),
                        title: Text(item.label),
                        subtitle: extended ? Text(item.description) : null,
                        isThreeLine: false,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        onTap: () {
                          setState(() => _selectedSection = item.section);
                          if (inDrawer) Navigator.of(context).pop();
                        },
                      ),
                    ),
                  if (widget.onSwitchModule != null &&
                      app_session.Session.instance.authorizedModules.length > 1) ...[
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                      child: Divider(),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 2,
                      ),
                      child: ListTile(
                        leading: const Icon(Icons.dashboard_customize_outlined),
                        title: const Text('Switch Module'),
                        subtitle: extended
                            ? const Text('Switch to another portal')
                            : null,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        onTap: () async {
                          if (inDrawer) Navigator.of(context).pop();
                          await _handleSwitchModule();
                        },
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (extended)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'Signed in as ${widget.profile.name.isEmpty ? (_isAdmin ? 'Admin' : 'Committee Member') : widget.profile.name}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildOverview(BuildContext context) {
    final theme = Theme.of(context);
    final actions = _navigationItems
        .where((item) => item.section != _StaffSection.overview)
        .toList();
    final width = MediaQuery.sizeOf(context).width;
    final columns = width >= 1100
        ? 3
        : width >= 650
        ? 2
        : 1;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [_staffGreen, _staffGreen.withValues(alpha: 0.82)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(24),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Welcome${widget.profile.name.isEmpty ? '' : ', ${widget.profile.name}'}',
                style: theme.textTheme.headlineSmall?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _isAdmin
                    ? 'Your Admin workspace is ready.'
                    : 'Your Committee Member workspace is ready.',
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: Colors.white.withValues(alpha: 0.9),
                ),
              ),
              const SizedBox(height: 18),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(30),
                ),
                child: Text(
                  _isAdmin ? 'ADMIN' : 'COMMITTEE MEMBER',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: Colors.white,
                    letterSpacing: 1,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        _buildSummary(context),
        const SizedBox(height: 24),
        Text('Workspace sections', style: theme.textTheme.titleLarge),
        const SizedBox(height: 12),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: actions.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisExtent: 220,
            crossAxisSpacing: 14,
            mainAxisSpacing: 14,
          ),
          itemBuilder: (context, index) {
            final item = actions[index];
            return _DashboardActionCard(
              item: item,
              onTap: () => _selectSection(item.section),
            );
          },
        ),
        const SizedBox(height: 24),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline, color: _staffGreen),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Dashboard data',
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Counts are retrieved from the secure staff service. '
                        'Household approval and account actions remain available '
                        'only to their authorized roles.',
                        style: theme.textTheme.bodyMedium,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSummary(BuildContext context) {
    final theme = Theme.of(context);
    if (_summaryLoading && _summary == null) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 32),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_summaryError != null && _summary == null) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Row(
            children: [
              Icon(Icons.cloud_off_outlined, color: theme.colorScheme.error),
              const SizedBox(width: 12),
              Expanded(child: Text(_summaryError!)),
              TextButton(
                onPressed: _summaryLoading ? null : _loadSummary,
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }

    final summary = _summary ?? const <String, dynamic>{};
    int count(String key) => summary[key] is int ? summary[key] as int : 0;
    final totalHouseholds = count('total_households');
    final pendingHouseholds = count('pending_households');
    final columns = MediaQuery.sizeOf(context).width >= 1100
        ? 3
        : MediaQuery.sizeOf(context).width >= 650
        ? 2
        : 1;
    final cards = <Widget>[
      _SummaryCard(
        label: 'Total households',
        value: totalHouseholds,
        icon: Icons.home_work_outlined,
        onTap: () => _openHouseholds(),
      ),
      _SummaryCard(
        label: 'Approved',
        value: count('approved_households'),
        icon: Icons.verified_outlined,
        onTap: () => _openHouseholds(statusFilter: 'approved'),
      ),
      _SummaryCard(
        label: 'Total members',
        value: count('total_members'),
        icon: Icons.groups_outlined,
      ),
      if (_isAdmin)
        _SummaryCard(
          label: 'Committee accounts',
          value: count('committee_accounts'),
          icon: Icons.manage_accounts_outlined,
          onTap: () => _selectSection(_StaffSection.committeeAccounts),
        ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text('Overview', style: theme.textTheme.titleLarge),
            ),
            IconButton(
              tooltip: 'Refresh summary',
              onPressed: _summaryLoading ? null : _loadSummary,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        if (_summaryLoading) const LinearProgressIndicator(),
        if (_summaryError != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _StaffDashboardError(message: _summaryError!),
          ),
        const SizedBox(height: 10),
        Card(
          clipBehavior: Clip.antiAlias,
          color: theme.colorScheme.primaryContainer,
          child: InkWell(
            onTap: () => _openHouseholds(statusFilter: 'pending'),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Row(
                children: [
                  CircleAvatar(
                    backgroundColor: theme.colorScheme.primary,
                    foregroundColor: theme.colorScheme.onPrimary,
                    child: const Icon(Icons.pending_actions_outlined),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Pending households',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          pendingHouseholds == 0
                              ? 'No households are waiting for review.'
                              : 'Review and process households awaiting review.',
                        ),
                      ],
                    ),
                  ),
                  Text(
                    '$pendingHouseholds',
                    style: theme.textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(width: 8),
                  const Icon(Icons.arrow_forward),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (totalHouseholds == 0 && !_summaryLoading)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              'No household records are available yet.',
              style: theme.textTheme.bodyMedium,
            ),
          ),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: cards.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisExtent: 118,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
          ),
          itemBuilder: (_, index) => cards[index],
        ),
      ],
    );
  }

  Widget _buildPlaceholder(BuildContext context, _StaffNavigationItem item) {
    final theme = Theme.of(context);
    final isSecuritySection = item.section == _StaffSection.security;
    final detail = switch (item.section) {
      _StaffSection.households =>
        'Household and member records will be connected in a later phase. No records are loaded or changed here.',
      _StaffSection.committeeAccounts when _isAdmin =>
        'Committee account administration will be connected in a later phase. Admin-only controls are not active yet.',
      _StaffSection.committeeAccounts =>
        'Committee account creation will be connected in a later phase. No account can be created from this screen yet.',
      _StaffSection.security when _isAdmin =>
        'Admin account and security controls will be connected in a later phase.',
      _StaffSection.security =>
        'Own-password management will be connected in a later phase. No password changes are available here yet.',
      _StaffSection.overview => '',
    };

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircleAvatar(
                  radius: 30,
                  backgroundColor: _staffGreen.withValues(alpha: 0.1),
                  child: Icon(item.icon, size: 30, color: _staffGreen),
                ),
                const SizedBox(height: 18),
                Text(
                  item.label,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.headlineSmall,
                ),
                const SizedBox(height: 10),
                Text(
                  detail,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyLarge,
                ),
                const SizedBox(height: 18),
                Chip(
                  avatar: Icon(
                    isSecuritySection
                        ? Icons.lock_outline
                        : Icons.pending_outlined,
                    size: 18,
                  ),
                  label: const Text('Not connected in Phase 2'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final selectedItem = _navigationItems.firstWhere(
      (item) => item.section == _selectedSection,
    );
    final wideLayout = MediaQuery.sizeOf(context).width >= 900;

    return Scaffold(
      drawer: wideLayout
          ? null
          : Drawer(child: _buildNavigation(extended: true, inDrawer: true)),
      appBar: selectedItem.section == _StaffSection.households
          ? null
          : AppBar(
              title: Text(selectedItem.label),
              backgroundColor: _staffGreen,
              foregroundColor: Colors.white,
              actions: [
                if (widget.onSwitchModule != null &&
                    app_session.Session.instance.authorizedModules.length > 1)
                  IconButton(
                    tooltip: 'Switch Module',
                    onPressed: _handleSwitchModule,
                    icon: const Icon(Icons.dashboard_customize_rounded),
                  ),
                IconButton(
                  tooltip: 'Sign out',
                  onPressed: () => _signOut(context),
                  icon: const Icon(Icons.logout),
                ),
              ],
            ),
      body: wideLayout
          ? Row(
              children: [
                SizedBox(
                  width: 280,
                  child: Material(
                    color: theme.colorScheme.surfaceContainerLow,
                    child: _buildNavigation(extended: true, inDrawer: false),
                  ),
                ),
                const VerticalDivider(width: 1),
                Expanded(child: _buildSection(context, selectedItem)),
              ],
            )
          : _buildSection(context, selectedItem),
    );
  }

  Widget _buildSection(BuildContext context, _StaffNavigationItem item) {
    if (item.section == _StaffSection.households) {
      return StaffHouseholdManagementPage(
        isAdmin: _isAdmin,
        initialStatusFilter: _householdStatusFilter,
        onStatusChanged: _loadSummary,
        onBack: _returnToOverview,
      );
    }
    if (item.section == _StaffSection.committeeAccounts) {
      return StaffCommitteeAccountsPage(
        isAdmin: _isAdmin,
        onBack: _returnToOverview,
      );
    }
    if (item.section == _StaffSection.security) {
      return StaffOwnPasswordPage(onBack: _returnToOverview);
    }
    final content = item.section == _StaffSection.overview
        ? _buildOverview(context)
        : _buildPlaceholder(context, item);
    if (item.section != _StaffSection.overview) return content;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1200),
          child: content,
        ),
      ),
    );
  }
}

class _DashboardActionCard extends StatelessWidget {
  const _DashboardActionCard({required this.item, required this.onTap});

  static const _staffGreen = Color(0xFF2E7D32);

  final _StaffNavigationItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(item.icon, color: _staffGreen, size: 28),
              const Spacer(),
              Text(
                item.label,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 5),
              Text(item.description, style: theme.textTheme.bodySmall),
              const SizedBox(height: 8),
              Row(
                children: [
                  Text(
                    'Open section',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: _staffGreen,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(Icons.arrow_forward, size: 16, color: _staffGreen),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.label,
    required this.value,
    required this.icon,
    this.onTap,
  });

  final String label;
  final int value;
  final IconData icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Icon(icon, color: const Color(0xFF2E7D32), size: 28),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      '$value',
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    Text(label, style: theme.textTheme.bodySmall),
                  ],
                ),
              ),
              if (onTap != null)
                const Icon(Icons.chevron_right, color: Colors.grey),
            ],
          ),
        ),
      ),
    );
  }
}

class _StaffDashboardError extends StatelessWidget {
  const _StaffDashboardError({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.errorContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        message,
        style: TextStyle(color: Theme.of(context).colorScheme.onErrorContainer),
      ),
    );
  }
}
