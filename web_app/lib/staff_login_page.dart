import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'home_page.dart';
import 'login_page.dart';
import 'main.dart';
import 'session.dart' as app_session;
import 'staff_activity_log_page.dart';
import 'staff_committee_accounts_page.dart';
import 'staff_household_management_page.dart';
import 'staff_password_reset_requests_page.dart';
import 'staff_universal_search_page.dart';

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
      if (AppSessionGate.isActive) {
        Navigator.of(context).popUntil((route) => route.isFirst);
      } else {
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => widget.fallback),
          (_) => false,
        );
      }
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
                            app_session
                                    .Session
                                    .instance
                                    .authorizedModules
                                    .length >
                                1)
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

enum _StaffSection {
  overview,
  households,
  universalSearch,
  passwordResetRequests,
  committeeAccounts,
  activityLog,
  security,
}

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

  /// Visible for testing: overrides `dashboard_summary` Edge Function call.
  @visibleForTesting
  static Future<Map<String, dynamic>> Function()? testSummaryHandler;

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

  bool get _canSetUpOwnHousehold {
    final modules = app_session.Session.instance.authorizedModules;
    final hasStaffAccess =
        (widget.profile.role == 'admin' || widget.profile.role == 'committee') &&
        (modules.isEmpty ||
            modules.contains('admin') ||
            modules.contains('committee'));
    return hasStaffAccess && !modules.contains('household');
  }

  Future<void> _handleSwitchModule() async {
    if (widget.onSwitchModule != null) {
      await widget.onSwitchModule!();
    }
  }

  Future<void> _openSetUpOwnHousehold() async {
    final linked = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const SetUpOwnHouseholdPage()),
    );
    if (linked != true || !mounted) return;
    setState(() {});
    _loadSummary();
    final canSwitch =
        widget.onSwitchModule != null &&
        app_session.Session.instance.authorizedModules.length > 1;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text(
          'Your household is linked to this account. Use Switch Module to open My Household Portal.',
        ),
        backgroundColor: _staffGreen,
        action: canSwitch
            ? SnackBarAction(
                label: 'Switch Module',
                textColor: Colors.white,
                onPressed: _handleSwitchModule,
              )
            : null,
      ),
    );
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
      final Map<String, dynamic> payload;
      if (StaffDashboardPage.testSummaryHandler != null) {
        payload = await StaffDashboardPage.testSummaryHandler!();
      } else {
        final response = await Supabase.instance.client.functions.invoke(
          'manage-committee-members',
          body: const {'action': 'dashboard_summary'},
        );
        if (response.status < 200 || response.status >= 300) {
          final errPayload = response.data;
          throw Exception(
            errPayload is Map && errPayload['error'] is String
                ? errPayload['error'] as String
                : 'Unable to load dashboard summary.',
          );
        }
        if (response.data is! Map) {
          throw Exception('The server returned an invalid dashboard summary.');
        }
        payload = Map<String, dynamic>.from(response.data as Map);
      }
      if (payload['summary'] is! Map) {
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
    const _StaffNavigationItem(
      section: _StaffSection.universalSearch,
      label: 'Filter & Sort',
      description: 'Search households & members',
      icon: Icons.manage_search_rounded,
    ),
    _StaffNavigationItem(
      section: _StaffSection.passwordResetRequests,
      label: 'Password Reset Requests',
      description: _isAdmin
          ? 'Issue 6-digit resident & committee codes'
          : 'Issue 6-digit resident reset codes',
      icon: Icons.lock_reset_rounded,
    ),
    const _StaffNavigationItem(
      section: _StaffSection.committeeAccounts,
      label: 'Committee accounts',
      description: 'Manage staff access',
      icon: Icons.manage_accounts_outlined,
    ),
    if (_isAdmin)
      const _StaffNavigationItem(
        section: _StaffSection.activityLog,
        label: 'Activity Log',
        description: 'Track committee actions',
        icon: Icons.history_rounded,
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
      if (AppSessionGate.isActive) {
        Navigator.of(context).popUntil((route) => route.isFirst);
      } else {
        final houseId = app_session.Session.instance.houseId;
        final houseNumber = app_session.Session.instance.houseNumber;
        final fallback = houseId != null && houseNumber != null
            ? HomePage(houseId: houseId, houseNumber: houseNumber)
            : const LoginPage();
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => fallback),
          (_) => false,
        );
      }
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
              padding: const EdgeInsets.fromLTRB(20, 14, 16, 10),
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
            const SizedBox(height: 6),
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
                        vertical: 1,
                      ),
                      child: ListTile(
                        key: item.section == _StaffSection.passwordResetRequests
                            ? const ValueKey(
                                'staff_password_reset_requests_nav',
                              )
                            : item.section == _StaffSection.activityLog
                            ? const ValueKey('staff_activity_log_nav')
                            : item.section == _StaffSection.universalSearch
                            ? const ValueKey('staff_universal_search_nav')
                            : null,
                        dense: true,
                        visualDensity: const VisualDensity(vertical: -2),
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
                  if (_canSetUpOwnHousehold ||
                      (widget.onSwitchModule != null &&
                          app_session
                                  .Session
                                  .instance
                                  .authorizedModules
                                  .length >
                              1))
                    const Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 6,
                      ),
                      child: Divider(),
                    ),
                  if (_canSetUpOwnHousehold)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 1,
                      ),
                      child: ListTile(
                        key: const ValueKey('nav_setup_my_household'),
                        dense: true,
                        visualDensity: const VisualDensity(vertical: -2),
                        leading: const Icon(Icons.home_outlined),
                        title: const Text('Set Up My Household'),
                        subtitle: extended
                            ? const Text('Link your own household')
                            : null,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        onTap: () async {
                          if (inDrawer) Navigator.of(context).pop();
                          await _openSetUpOwnHousehold();
                        },
                      ),
                    ),
                  if (widget.onSwitchModule != null &&
                      app_session.Session.instance.authorizedModules.length >
                          1)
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

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: _staffGreen,
            borderRadius: BorderRadius.circular(24),
            boxShadow: [
              BoxShadow(
                color: _staffGreen.withValues(alpha: 0.2),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(30),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _isAdmin
                          ? Icons.admin_panel_settings_rounded
                          : Icons.verified_user_rounded,
                      size: 14,
                      color: Colors.white,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      _isAdmin ? 'ADMIN' : 'COMMITTEE MEMBER',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: Colors.white,
                        letterSpacing: 1.0,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'Welcome${widget.profile.name.isEmpty ? '' : ', ${widget.profile.name}'}',
                style: theme.textTheme.headlineSmall?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _isAdmin
                    ? 'Your Admin workspace is ready.'
                    : 'Your Committee Member workspace is ready.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: Colors.white.withValues(alpha: 0.9),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        _buildSummary(context),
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
      return Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: const Color(0xFFFECACA)),
          boxShadow: const [
            BoxShadow(
              color: Color(0x0A000000),
              blurRadius: 16,
              offset: Offset(0, 4),
            ),
          ],
        ),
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
    final totalMembers = count('total_members');

    final clickableCards = <Widget>[
      _SummaryCard(
        label: 'Pending households',
        value: pendingHouseholds,
        icon: Icons.pending_actions_outlined,
        highlighted: true,
        onTap: () => _openHouseholds(statusFilter: 'pending'),
      ),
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
              child: Text(
                'Overview',
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: const Color(0xFF111827),
                ),
              ),
            ),
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
                border: Border.all(color: const Color(0xFFE5E7EB)),
              ),
              child: IconButton(
                tooltip: 'Refresh summary',
                onPressed: _summaryLoading ? null : _loadSummary,
                icon: const Icon(
                  Icons.refresh_rounded,
                  color: _staffGreen,
                  size: 20,
                ),
              ),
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
        if (totalHouseholds == 0 && !_summaryLoading)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              'No household records are available yet.',
              style: theme.textTheme.bodyMedium,
            ),
          ),
        LayoutBuilder(
          builder: (context, constraints) {
            final columns = constraints.maxWidth >= 820
                ? 4
                : constraints.maxWidth >= 520
                ? 2
                : 1;
            return GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: clickableCards.length,
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                mainAxisExtent: 118,
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
              ),
              itemBuilder: (_, index) => clickableCards[index],
            );
          },
        ),
        const SizedBox(height: 22),
        Text(
          'Additional Statistics',
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
            color: const Color(0xFF111827),
          ),
        ),
        const SizedBox(height: 12),
        Container(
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
            padding: const EdgeInsets.all(18),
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
                    Icons.groups_rounded,
                    color: Color(0xFF2E7D32),
                    size: 24,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '$totalMembers',
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w800,
                          color: const Color(0xFF111827),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Total members',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: const Color(0xFF6B7280),
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        Container(
          key: const ValueKey('staff_overview_password_reset_requests_card'),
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
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(20),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => _selectSection(_StaffSection.passwordResetRequests),
              child: Padding(
                padding: const EdgeInsets.all(18),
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
                        Icons.lock_reset_rounded,
                        color: Color(0xFF2E7D32),
                        size: 24,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Password Reset Requests',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: const Color(0xFF111827),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Review resident requests and generate 6-digit recovery codes',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: const Color(0xFF6B7280),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Icon(
                      Icons.chevron_right_rounded,
                      color: Color(0xFF6B7280),
                    ),
                  ],
                ),
              ),
            ),
          ),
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
      _StaffSection.universalSearch =>
        'Universal filter and sort for households and members.',
      _StaffSection.passwordResetRequests =>
        'Password reset requests are managed directly inside the Staff portal.',
      _StaffSection.committeeAccounts =>
        'Committee account administration will be connected in a later phase.',
      _StaffSection.activityLog =>
        'Activity logs are available to Admin accounts only.',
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
      backgroundColor: const Color(0xFFF9FAFB),
      drawer: wideLayout
          ? null
          : Drawer(
              backgroundColor: Colors.white,
              child: _buildNavigation(extended: true, inDrawer: true),
            ),
      appBar: selectedItem.section != _StaffSection.overview
          ? null
          : AppBar(
              toolbarHeight: 68,
              title: Text(
                selectedItem.label,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              backgroundColor: _staffGreen,
              foregroundColor: Colors.white,
              elevation: 0,
              shape: wideLayout
                  ? null
                  : const RoundedRectangleBorder(
                      borderRadius: BorderRadius.only(
                        bottomLeft: Radius.circular(18),
                        bottomRight: Radius.circular(18),
                      ),
                    ),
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
    if (item.section == _StaffSection.universalSearch) {
      return StaffUniversalSearchPage(
        isAdmin: _isAdmin,
        onDataChanged: _loadSummary,
        onBack: _returnToOverview,
      );
    }
    if (item.section == _StaffSection.passwordResetRequests) {
      return StaffPasswordResetRequestsPage(
        isAdmin: _isAdmin,
        onBack: _returnToOverview,
      );
    }
    if (item.section == _StaffSection.committeeAccounts) {
      return StaffCommitteeAccountsPage(
        isAdmin: _isAdmin,
        onBack: _returnToOverview,
      );
    }
    if (item.section == _StaffSection.activityLog && _isAdmin) {
      return StaffActivityLogPage(onBack: _returnToOverview);
    }
    if (item.section == _StaffSection.security) {
      return StaffOwnPasswordPage(
        onBack: _returnToOverview,
        isAdmin: _isAdmin,
      );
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

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.label,
    required this.value,
    required this.icon,
    this.highlighted = false,
    required this.onTap,
  });

  final String label;
  final int value;
  final IconData icon;
  final bool highlighted;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const green = Color(0xFF2E7D32);
    final accent = highlighted ? const Color(0xFFD97706) : green;
    final iconBg = highlighted
        ? const Color(0xFFFEF3C7)
        : const Color(0xFFE8F5E9);

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: highlighted
              ? const Color(0xFFFDE68A)
              : const Color(0xFFE5E7EB),
          width: highlighted ? 1.4 : 1,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0A000000),
            blurRadius: 16,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
            child: Row(
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: iconBg,
                    borderRadius: BorderRadius.circular(15),
                  ),
                  child: Icon(icon, color: accent, size: 24),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        '$value',
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                          color: const Color(0xFF111827),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        label,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: const Color(0xFF6B7280),
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: const Color(0xFFF3F4F6),
                    borderRadius: BorderRadius.circular(10),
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

class SetUpOwnHouseholdPage extends StatefulWidget {
  const SetUpOwnHouseholdPage({super.key});

  /// Visible for testing: intercepts `claim_household_for_authenticated_user`.
  @visibleForTesting
  static Future<void> Function(Map<String, dynamic> params)? testClaimHandler;

  /// Visible for testing: intercepts `Session.instance.fetchAuthorizedModules()`.
  @visibleForTesting
  static Future<List<String>> Function()? testRefreshModulesHandler;

  @override
  State<SetUpOwnHouseholdPage> createState() => _SetUpOwnHouseholdPageState();
}

class _SetUpOwnHouseholdPageState extends State<SetUpOwnHouseholdPage> {
  static const _staffGreen = Color(0xFF2E7D32);

  static const _wards = ['1', '2', '3', '4'];
  static const _localitiesByWard = <String, List<String>>{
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
      'Konganpara',
      'Urunian Kulambu',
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
      'Chovvana',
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
      'Karinchapadi',
      'Chovvana',
    ],
  };

  final _formKey = GlobalKey<FormState>();
  final _number = TextEditingController();
  final _houseName = TextEditingController();
  final _headName = TextEditingController();
  final _contactPhone = TextEditingController();
  final _whatsAppPhone = TextEditingController();

  String? _ward;
  String? _locality;
  bool _loading = false;
  String? _error;

  @override
  void dispose() {
    _number.dispose();
    _houseName.dispose();
    _headName.dispose();
    _contactPhone.dispose();
    _whatsAppPhone.dispose();
    super.dispose();
  }

  String? _normalizePhone(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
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
    return RegExp(r'^[6-9]\d{9}$').hasMatch(candidate) ? candidate : null;
  }

  String _friendlyClaimError(Object error) {
    final raw = (error is PostgrestException
            ? error.message
            : error.toString().replaceFirst('Exception: ', ''))
        .trim();
    final lower = raw.toLowerCase();

    if (lower.contains('already linked to a household')) {
      return 'Your account is already linked to a household. Use Switch Module to open My Household Portal.';
    }
    if (lower.contains('archived')) {
      return 'This Mahall house number is archived and cannot be claimed.';
    }
    if (lower.contains('not in unclaimed state') ||
        lower.contains('already mapped to a user') ||
        lower.contains('already has an associated phone number') ||
        lower.contains('already contains')) {
      return 'This Mahall house number is already registered or occupied.';
    }
    if (lower.contains('mahall house number')) {
      return raw;
    }
    if (lower.contains('unique_phone_number')) {
      return 'This contact phone number is already registered with another household. Please check the number and try again.';
    }
    if (lower.contains('phone') || lower.contains('identity')) {
      return raw;
    }
    if (lower.contains('ward') || lower.contains('locality')) {
      return raw;
    }
    if (lower.contains('deactivated') ||
        lower.contains('not a registered staff member') ||
        lower.contains('unauthorized')) {
      return 'Only an active Committee or Admin account can link its own household.';
    }
    return raw.isEmpty
        ? 'Unable to link your household right now. Please check your details and try again.'
        : raw;
  }

  Future<void> _submit() async {
    setState(() => _error = null);
    if (!_formKey.currentState!.validate()) return;

    final mahallNumber = _number.text.trim().toUpperCase();
    final houseName = _houseName.text.trim();
    final headName = _headName.text.trim();
    final contactPhone = _normalizePhone(_contactPhone.text);
    final rawWhatsApp = _whatsAppPhone.text.trim();
    final whatsAppPhone =
        rawWhatsApp.isEmpty ? null : _normalizePhone(rawWhatsApp);

    if (contactPhone == null) {
      setState(
        () => _error =
            'Please enter a valid 10-digit Indian household contact number',
      );
      return;
    }
    if (rawWhatsApp.isNotEmpty && whatsAppPhone == null) {
      setState(() => _error = 'Please enter a valid 10-digit WhatsApp number');
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final params = <String, dynamic>{
        'p_mahall_house_number': mahallNumber,
        'p_house_name': houseName,
        'p_head_name': headName,
        'p_contact_phone': contactPhone,
        'p_whatsapp_number': whatsAppPhone,
        'p_mahall_ward_number': _ward,
        'p_locality': _locality,
      };

      if (SetUpOwnHouseholdPage.testClaimHandler != null) {
        await SetUpOwnHouseholdPage.testClaimHandler!(params);
      } else {
        await Supabase.instance.client.rpc(
          'claim_household_for_authenticated_user',
          params: params,
        );
      }

      if (SetUpOwnHouseholdPage.testRefreshModulesHandler != null) {
        await SetUpOwnHouseholdPage.testRefreshModulesHandler!();
      } else {
        await app_session.Session.instance.fetchAuthorizedModules();
      }

      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = _friendlyClaimError(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final localities = _ward != null
        ? (_localitiesByWard[_ward] ?? const <String>[])
        : const <String>[];

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 68,
        title: const Text('Set Up My Household'),
        backgroundColor: _staffGreen,
        foregroundColor: Colors.white,
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 540),
          child: Form(
            key: _formKey,
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Card(
                  color: const Color(0xFFE8F5E9),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.home_outlined, color: _staffGreen),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Link Your Own Household',
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 4),
                              const Text(
                                'Links your personal household using your existing staff account and phone identity. Your sign-in phone, password, and committee access will not change.',
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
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
                  validator: (value) {
                    final trimmed = value?.trim() ?? '';
                    if (trimmed.isEmpty) return 'House number is required';
                    if (trimmed.length > 20) {
                      return 'House number must be 20 characters or fewer';
                    }
                    return null;
                  },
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
                  initialValue: _ward,
                  decoration: const InputDecoration(
                    labelText: 'Mahall Ward *',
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
                  onChanged: _loading
                      ? null
                      : (val) => setState(() {
                            _ward = val;
                            _locality = null;
                          }),
                  validator: (value) =>
                      value == null ? 'Please select Mahall Ward' : null,
                ),
                const SizedBox(height: 14),
                DropdownButtonFormField<String>(
                  initialValue: _locality,
                  decoration: const InputDecoration(
                    labelText: 'Locality *',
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
                  onChanged: _loading
                      ? null
                      : (val) => setState(() => _locality = val),
                  validator: (value) =>
                      value == null ? 'Please select Locality' : null,
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _contactPhone,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(
                    labelText: 'Household contact phone *',
                    hintText: '10-digit mobile number',
                    border: OutlineInputBorder(),
                  ),
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) {
                      return 'Contact phone is required';
                    }
                    if (_normalizePhone(value) == null) {
                      return 'Enter a valid 10-digit Indian mobile number';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _whatsAppPhone,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(
                    labelText: 'WhatsApp number',
                    hintText: 'Optional 10-digit WhatsApp number',
                    border: OutlineInputBorder(),
                  ),
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) return null;
                    if (_normalizePhone(value) == null) {
                      return 'Enter a valid 10-digit Indian WhatsApp number';
                    }
                    return null;
                  },
                ),
                if (_error != null) ...[
                  const SizedBox(height: 14),
                  _StaffDashboardError(message: _error!),
                ],
                const SizedBox(height: 18),
                FilledButton.icon(
                  key: const ValueKey('setup_own_household_submit'),
                  onPressed: _loading ? null : _submit,
                  style: FilledButton.styleFrom(
                    backgroundColor: _staffGreen,
                    minimumSize: const Size.fromHeight(48),
                  ),
                  icon: _loading
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.link_rounded),
                  label: Text(
                    _loading ? 'Linking Household...' : 'Set Up My Household',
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
