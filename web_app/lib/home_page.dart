import 'main.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'household_population_progress_card.dart';
import 'members_list_page.dart';
import 'member_form_page.dart';
import 'house_details_page.dart';
import 'session.dart' as app_session;
import 'login_page.dart';

class HomePage extends StatefulWidget {
  final String houseId;
  final String houseNumber;

  /// Visible for testing: mock hook for fetching house status.
  @visibleForTesting
  static Future<String?> Function(String houseId)? testFetchStatusHandler;

  /// Visible for testing: mock hook for fetching house details row.
  @visibleForTesting
  static Future<Map<String, dynamic>?> Function(String houseId)?
  testFetchHouseDetailsHandler;

  /// Visible for testing: mock hook for fetching member count.
  @visibleForTesting
  static Future<int> Function(String houseId)? testFetchMemberCountHandler;

  /// Visible for testing: mock hook for fetching live completion status.
  @visibleForTesting
  static Future<Map<String, dynamic>?> Function(String houseId)?
  testFetchCompletionStatusHandler;

  /// Visible for testing: mock hook for resident password recovery status & updates.
  @visibleForTesting
  static Future<Map<String, dynamic>?> Function(
    String action,
    Map<String, dynamic> body,
  )? testPasswordRecoveryHandler;

  const HomePage({super.key, required this.houseId, required this.houseNumber});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  String? _status;
  String? _fallbackStatus;
  bool _statusLoading = true;
  bool _statusFromCompleteness = false;

  Map<String, dynamic>? _houseDetails;
  bool _houseDetailsLoading = true;
  int? _memberCount;
  Map<String, dynamic>? _completeness;
  bool _completenessLoading = true;
  bool _completenessFailed = false;
  bool? _hasSecurityQuestions;
  int _refreshGeneration = 0;

  static const _green = Color(0xFF2E7D32);

  @override
  void initState() {
    super.initState();
    _refreshAllData();
  }

  Future<void> _refreshAllData() async {
    final generation = ++_refreshGeneration;
    if (generation > 1 && mounted) {
      setState(() {
        _status = null;
        _fallbackStatus = null;
        _statusLoading = true;
        _statusFromCompleteness = false;
        _completeness = null;
        _completenessFailed = false;
        _completenessLoading = true;
        _houseDetailsLoading = true;
      });
    }
    await Future.wait([
      _fetchStatus(generation),
      _checkHouseDetails(generation),
      _fetchMemberCount(generation),
      _fetchCompletionStatus(generation),
      _fetchRecoveryStatus(generation),
    ]);
  }

  Future<Map<String, dynamic>?> _invokePasswordRecovery(
    String action,
    Map<String, dynamic> payload,
  ) async {
    final body = <String, dynamic>{'action': action, ...payload};
    if (HomePage.testPasswordRecoveryHandler != null) {
      return await HomePage.testPasswordRecoveryHandler!(action, body);
    }
    if (HomePage.testFetchStatusHandler != null ||
        HomePage.testFetchHouseDetailsHandler != null ||
        HomePage.testFetchMemberCountHandler != null ||
        HomePage.testFetchCompletionStatusHandler != null) {
      return null;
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
            : 'Request could not be completed.';
        throw Exception(msg);
      }
      return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
    } on FunctionException catch (e) {
      final details = e.details;
      if (details is Map && details['error'] is String) {
        throw Exception(details['error'] as String);
      }
      throw Exception('Failed to update security questions.');
    }
  }

  Future<void> _fetchRecoveryStatus(int generation) async {
    try {
      final res = await _invokePasswordRecovery('get_recovery_status', const {});
      if (!mounted || generation != _refreshGeneration || res == null) return;
      if (res['has_security_questions'] is bool) {
        setState(() {
          _hasSecurityQuestions = res['has_security_questions'] as bool;
        });
      }
    } catch (_) {
      // Fail silently on transient/offline errors so recovery checks never block dashboard.
    }
  }

  Future<void> _showSecurityQuestionsDialog() async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _SecurityQuestionsDialog(
        hasExistingQuestions: _hasSecurityQuestions == true,
        onSave: (answer1, answer2) => _invokePasswordRecovery(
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

  Widget _passwordRecoveryCard() {
    final hasQuestions = _hasSecurityQuestions;
    final badgeLabel = hasQuestions == null
        ? null
        : (hasQuestions ? 'Active' : 'Not Set');
    final badgeBg = hasQuestions == true
        ? const Color(0xFFE8F5E9)
        : const Color(0xFFFFFBEB);
    final badgeFg = hasQuestions == true
        ? const Color(0xFF1B5E20)
        : const Color(0xFF92400E);
    final subtitle = hasQuestions == true
        ? 'Update your 2 security answers for instant password resets'
        : 'Set 2 security answers so you can reset your password anytime';

    return Card(
      key: const ValueKey('home_password_recovery_card'),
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
                            key: const ValueKey('home_recovery_status_badge'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: badgeBg,
                              borderRadius: BorderRadius.circular(12),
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
                      subtitle,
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
    );
  }

  String? _normalizeHouseholdStatus(dynamic rawStatus) {
    if (rawStatus is! String) return null;
    final normalized = rawStatus.trim().toLowerCase();
    if (normalized == 'draft' ||
        normalized == 'pending' ||
        normalized == 'approved') {
      return normalized;
    }
    return null;
  }

  int? _toWholeInt(dynamic value, {required int min}) {
    if (value is int) return value >= min ? value : null;
    if (value is num && !value.isNaN && value.isFinite) {
      if (value == value.truncateToDouble() && value >= min) {
        return value.toInt();
      }
    }
    return null;
  }

  bool _hasValidCompletenessFields(Map<String, dynamic> map) {
    final rawAllMembersEntered = map['all_members_entered'];
    final rawMembersValid = map['members_valid'];
    if (rawAllMembersEntered is! bool || rawMembersValid is! bool) {
      return false;
    }

    final incompleteCount = _toWholeInt(map['incomplete_member_count'], min: 0);
    final actualCount = _toWholeInt(map['actual_member_count'], min: 0);
    if (incompleteCount == null || actualCount == null) {
      return false;
    }

    // Key must always exist; NULL represents a legitimate legacy household without declared count.
    if (!map.containsKey('expected_member_count')) {
      return false;
    }
    final rawExpectedCount = map['expected_member_count'];
    final int? expectedCount = rawExpectedCount == null
        ? null
        : _toWholeInt(rawExpectedCount, min: 1);
    if (rawExpectedCount != null && expectedCount == null) {
      return false;
    }

    // Reject impossible or contradictory field combinations relative to SQL compute_household_completeness.
    if (incompleteCount > actualCount) {
      return false;
    }
    if (actualCount == 0 && (rawMembersValid || incompleteCount > 0)) {
      return false;
    }
    if (actualCount > 0 && incompleteCount == 0 && !rawMembersValid) {
      return false;
    }
    if (rawMembersValid && incompleteCount > 0) {
      return false;
    }
    if (rawAllMembersEntered) {
      if (expectedCount == null ||
          expectedCount < 1 ||
          actualCount < 1 ||
          actualCount != expectedCount) {
        return false;
      }
    } else if (expectedCount != null &&
        actualCount >= 1 &&
        actualCount == expectedCount) {
      return false;
    }

    final headMemberCount = _toWholeInt(map['head_member_count'], min: 0);
    if (headMemberCount == null || headMemberCount > actualCount) {
      return false;
    }

    final rawHasHead = map['has_head_member'];
    final rawHeadValid = map['head_member_valid'];
    final rawHeadMatches = map['head_name_matches'];
    final rawHouseholdComplete = map['household_complete'];
    final rawIsComplete = map['is_complete'];
    if (rawHasHead is! bool ||
        rawHeadValid is! bool ||
        rawHeadMatches is! bool ||
        rawHouseholdComplete is! bool ||
        rawIsComplete is! bool) {
      return false;
    }

    if (actualCount == 0 && rawHasHead) return false;
    if (rawHasHead != (headMemberCount == 1)) {
      return false;
    }
    if (!rawHasHead && rawHeadValid) {
      return false;
    }
    if (!rawHeadValid && rawHeadMatches) {
      return false;
    }
    final expectedOverallComplete =
        rawHouseholdComplete &&
        rawHasHead &&
        rawHeadValid &&
        rawHeadMatches &&
        rawAllMembersEntered &&
        rawMembersValid;
    if (rawIsComplete != expectedOverallComplete) {
      return false;
    }

    return true;
  }

  bool get _hasValidCompleteness =>
      !_completenessLoading &&
      !_completenessFailed &&
      _completeness != null &&
      _hasValidCompletenessFields(_completeness!);

  int? get _effectiveMemberCount {
    if (_hasValidCompleteness) {
      final rpcActual = _toWholeInt(
        _completeness!['actual_member_count'],
        min: 0,
      );
      if (rpcActual != null) return rpcActual;
    }
    return _memberCount;
  }

  Future<void> _openAddHeadMember() async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => MemberFormPage(
          houseId: widget.houseId,
          initialHouseStatus: _status,
          isAddingHead: true,
          initialHeadName: _houseDetails?['head_name']?.toString(),
          initialHouseHasHead: false,
        ),
      ),
    );
    if (mounted) {
      await _refreshAllData();
    }
  }

  Map<String, dynamic>? _extractValidCompleteness(Map<String, dynamic>? raw) {
    if (raw == null) return null;
    final dynamic nested = raw.containsKey('completeness')
        ? raw['completeness']
        : raw;
    if (nested is! Map) return null;
    final map = Map<String, dynamic>.from(nested);
    return _hasValidCompletenessFields(map) ? map : null;
  }

  Future<void> _fetchCompletionStatus(int generation) async {
    try {
      final Map<String, dynamic>? raw;
      if (HomePage.testFetchCompletionStatusHandler != null) {
        raw = await HomePage.testFetchCompletionStatusHandler!(widget.houseId);
      } else if (HomePage.testFetchStatusHandler != null ||
          HomePage.testFetchHouseDetailsHandler != null ||
          HomePage.testFetchMemberCountHandler != null) {
        raw = null;
      } else {
        final res = await Supabase.instance.client.rpc(
          'get_household_completion_status',
          params: {'p_house_id': widget.houseId},
        );
        raw = res is Map ? Map<String, dynamic>.from(res) : null;
      }
      final validated = _extractValidCompleteness(raw);
      final rawRpcStatus = raw?['household_status'] ?? validated?['household_status'];
      final normalizedRpcStatus = _normalizeHouseholdStatus(rawRpcStatus);
      final hasMalformedRpcStatus =
          rawRpcStatus != null &&
          rawRpcStatus.toString().trim().isNotEmpty &&
          normalizedRpcStatus == null;
      if (!mounted || generation != _refreshGeneration) return;
      if (raw == null || validated == null || hasMalformedRpcStatus) {
        setState(() {
          _completeness = null;
          _completenessFailed = true;
          _completenessLoading = false;
          if (!_statusFromCompleteness) {
            _status = _fallbackStatus;
          }
        });
        return;
      }
      setState(() {
        if (normalizedRpcStatus != null) {
          _status = normalizedRpcStatus;
          _statusFromCompleteness = true;
          _statusLoading = false;
        } else if (!_statusFromCompleteness) {
          _status = _fallbackStatus;
        }
        _completeness = validated;
        _completenessFailed = false;
        _completenessLoading = false;
      });
    } catch (e) {
      debugPrint('Fetch completion status error: $e');
      if (!mounted || generation != _refreshGeneration) return;
      setState(() {
        _completeness = null;
        _completenessFailed = true;
        _completenessLoading = false;
        if (!_statusFromCompleteness) {
          _status = _fallbackStatus;
        }
      });
    }
  }

  Future<void> _fetchMemberCount(int generation) async {
    try {
      if (HomePage.testFetchMemberCountHandler != null) {
        final count = await HomePage.testFetchMemberCountHandler!(
          widget.houseId,
        );
        if (!mounted || generation != _refreshGeneration) return;
        setState(() => _memberCount = count);
        return;
      }
      final count = await Supabase.instance.client
          .from('members')
          .count()
          .eq('house_id', widget.houseId);
      if (!mounted || generation != _refreshGeneration) return;
      setState(() => _memberCount = count);
    } catch (e) {
      debugPrint('Fetch member count error: $e');
      if (!mounted || generation != _refreshGeneration) return;
      _showSnack('Error loading member count: $e', isError: true);
    }
  }

  Future<Map<String, dynamic>?> _fetchHouseDetailsRow() async {
    try {
      if (HomePage.testFetchHouseDetailsHandler != null) {
        return await HomePage.testFetchHouseDetailsHandler!(widget.houseId);
      }
      final data = await Supabase.instance.client
          .from('house_details')
          .select()
          .eq('house_id', widget.houseId)
          .limit(1);
      final list = data as List;
      return list.isNotEmpty ? Map<String, dynamic>.from(list.first) : null;
    } catch (e) {
      debugPrint('checkHouseDetails error: $e');
      return null;
    }
  }

  Future<void> _checkHouseDetails(int generation) async {
    final row = await _fetchHouseDetailsRow();
    if (!mounted || generation != _refreshGeneration) return;
    setState(() {
      _houseDetails = row;
      _houseDetailsLoading = false;
    });
  }

  Future<void> _fetchStatus(int generation) async {
    String? fallback;
    try {
      if (HomePage.testFetchStatusHandler != null) {
        fallback = _normalizeHouseholdStatus(
          await HomePage.testFetchStatusHandler!(widget.houseId),
        );
      } else {
        final data = await Supabase.instance.client
            .from('houses')
            .select('status')
            .eq('id', widget.houseId)
            .single();
        fallback = _normalizeHouseholdStatus(data['status']);
      }
    } catch (e) {
      debugPrint('Fetch status error: $e');
      fallback = null;
    }
    if (!mounted || generation != _refreshGeneration) return;
    setState(() {
      _fallbackStatus = fallback;
      _statusLoading = false;
      if (!_completenessLoading && !_statusFromCompleteness) {
        _status = fallback;
      }
    });
  }

  Future<void> _showModuleSelectorDialog() async {
    final modules = app_session.Session.instance.authorizedModules;
    final activeModule = app_session.Session.instance.activeModule;
    await showDialog<void>(
      context: context,
      builder: (ctx) {
        return Dialog(
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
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
                          Icons.dashboard_customize_rounded,
                          color: _green,
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Switch Portal',
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF111827),
                              ),
                            ),
                            SizedBox(height: 2),
                            Text(
                              'Select which portal to open',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: Color(0xFF6B7280),
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.of(ctx).pop(),
                        icon: const Icon(
                          Icons.close_rounded,
                          size: 20,
                          color: Color(0xFF9CA3AF),
                        ),
                        splashRadius: 20,
                        tooltip: 'Close',
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  ...modules.map((mod) {
                    String label;
                    String subtitle;
                    IconData icon;
                    Color accent;
                    switch (mod) {
                      case 'admin':
                        label = 'Admin Management Portal';
                        subtitle = 'Administration & oversight';
                        icon = Icons.admin_panel_settings_rounded;
                        accent = const Color(0xFF1B5E20);
                        break;
                      case 'committee':
                        label = 'Committee Member Portal';
                        subtitle = 'Review & verify records';
                        icon = Icons.groups_rounded;
                        accent = _green;
                        break;
                      case 'household':
                      default:
                        label = 'My Household Portal';
                        subtitle = 'Family & house details';
                        icon = Icons.home_rounded;
                        accent = const Color(0xFF0F766E);
                        break;
                    }
                    final isCurrent = activeModule == mod;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Material(
                        color: isCurrent
                            ? accent.withValues(alpha: 0.06)
                            : const Color(0xFFF9FAFB),
                        borderRadius: BorderRadius.circular(16),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: () async {
                            await app_session.Session.instance
                                .setActiveModule(mod);
                            if (ctx.mounted) Navigator.of(ctx).pop();
                            if (!mounted) return;
                            // ignore: use_build_context_synchronously
                            Navigator.of(context).pushAndRemoveUntil(
                              MaterialPageRoute(
                                builder: (_) => const AppSessionGate(),
                              ),
                              (_) => false,
                            );
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 12,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: isCurrent
                                    ? accent.withValues(alpha: 0.45)
                                    : const Color(0xFFE5E7EB),
                                width: isCurrent ? 1.4 : 1,
                              ),
                            ),
                            child: Row(
                              children: [
                                Container(
                                  width: 40,
                                  height: 40,
                                  decoration: BoxDecoration(
                                    color: accent.withValues(alpha: 0.12),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Icon(icon, color: accent, size: 20),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        label,
                                        style: const TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600,
                                          color: Color(0xFF111827),
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        subtitle,
                                        style: const TextStyle(
                                          fontSize: 12,
                                          color: Color(0xFF6B7280),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (isCurrent)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: accent.withValues(alpha: 0.14),
                                      borderRadius: BorderRadius.circular(20),
                                    ),
                                    child: Text(
                                      'Active',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: accent,
                                      ),
                                    ),
                                  )
                                else
                                  Icon(
                                    Icons.arrow_forward_ios_rounded,
                                    size: 14,
                                    color: Colors.grey[400],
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
        );
      },
    );
  }

  void _showSnack(String message, {required bool isError}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            Icon(
              isError ? Icons.error_outline : Icons.check_circle_outline,
              color: Colors.white,
              size: 18,
            ),
            const SizedBox(width: 8),
            Expanded(child: Text(message)),
          ],
        ),
        backgroundColor: isError ? const Color(0xFFD32F2F) : _green,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        margin: const EdgeInsets.all(16),
      ),
    );
  }

  // ── Guidance banner ───────────────────────────────────────

  int? _parsePositiveInt(dynamic value) {
    if (value is int) return value >= 1 ? value : null;
    if (value is num) {
      final asInt = value.toInt();
      return asInt >= 1 ? asInt : null;
    }
    if (value is String) {
      final parsed = int.tryParse(value.trim());
      return (parsed != null && parsed >= 1) ? parsed : null;
    }
    return null;
  }

  Widget _guidanceBanner() {
    final status = _normalizeHouseholdStatus(_status);
    final completeness = _completeness;
    final hasValidCompleteness =
        !_completenessLoading &&
        !_completenessFailed &&
        completeness != null &&
        _hasValidCompletenessFields(completeness);
    final rpcExpectedCount = hasValidCompleteness
        ? _toWholeInt(completeness['expected_member_count'], min: 1)
        : null;
    final rpcActualCount = hasValidCompleteness
        ? _toWholeInt(completeness['actual_member_count'], min: 0)
        : null;
    final expectedCount =
        rpcExpectedCount ??
        _parsePositiveInt(_houseDetails?['expected_member_count']);
    final actualCount = rpcActualCount ?? _memberCount ?? 0;
    final int incompleteMemberCount = hasValidCompleteness
        ? (_toWholeInt(completeness['incomplete_member_count'], min: 0) ?? 0)
        : 0;
    final int legacyHeaCount = hasValidCompleteness
        ? (_toWholeInt(completeness['legacy_hea_member_count'], min: 0) ?? 0)
        : 0;
    final bool hasLegacyHeadMissingField =
        hasValidCompleteness &&
        completeness['missing_fields'] is List &&
        (completeness['missing_fields'] as List).any(
          (item) => item?.toString().trim() == 'legacy_head_relation',
        );
    final bool hasUnresolvedLegacyHea =
        legacyHeaCount > 0 || hasLegacyHeadMissingField;
    final int otherIncompleteCount = hasValidCompleteness
        ? (incompleteMemberCount - legacyHeaCount).clamp(
            0,
            incompleteMemberCount,
          )
        : 0;
    final bool membersValid =
        hasValidCompleteness &&
        completeness['members_valid'] == true &&
        incompleteMemberCount == 0;
    final bool countsMatch =
        hasValidCompleteness &&
        rpcExpectedCount != null &&
        rpcExpectedCount >= 1 &&
        rpcActualCount != null &&
        rpcActualCount >= 1 &&
        rpcActualCount == rpcExpectedCount &&
        completeness['all_members_entered'] == true;
    final bool allMembersEntered =
        hasValidCompleteness &&
        countsMatch &&
        membersValid &&
        incompleteMemberCount == 0;
    final bool hasHeadMember =
        hasValidCompleteness && completeness['has_head_member'] == true;
    final bool headMemberValid =
        hasValidCompleteness && completeness['head_member_valid'] == true;
    final bool headNameMatches =
        hasValidCompleteness && completeness['head_name_matches'] == true;
    final bool headReady = hasHeadMember && headMemberValid && headNameMatches;
    final bool isChecking =
        _completenessLoading || (status == null && _statusLoading);
    final bool showRetryAction =
        !isChecking &&
        status != 'approved' &&
        (status == null || !hasValidCompleteness);

    late final Color bgColor;
    late final Color borderColor;
    late final Color iconBgColor;
    late final Color accentColor;
    late final IconData icon;
    late final String badgeText;
    late final String headline;
    late final String message;

    if (status == null) {
      bgColor = const Color(0xFFFFFBEB);
      borderColor = const Color(0xFFFDE68A);
      iconBgColor = const Color(0xFFFEF3C7);
      accentColor = const Color(0xFFB45309);
      if (isChecking) {
        icon = Icons.hourglass_top_rounded;
        badgeText = 'Checking status';
        headline = 'Checking household completion';
        message =
            'Loading household member and details verification status...';
      } else {
        icon = Icons.warning_amber_rounded;
        badgeText = 'Verification unavailable';
        headline = 'Could not verify household completion';
        message =
            'Household status and completion could not be verified right now. Tap Retry to refresh.';
      }
    } else if (status == 'approved') {
      bgColor = const Color(0xFFF0FDF4);
      borderColor = const Color(0xFFBBF7D0);
      iconBgColor = const Color(0xFFDCFCE7);
      accentColor = _green;
      icon = Icons.verified_outlined;
      badgeText = 'Approved';
      headline = 'Approved';
      message =
          'Your household registration has been approved by the Mahall Committee.';
    } else if (status == 'pending') {
      if (!hasValidCompleteness) {
        if (_completenessLoading) {
          bgColor = const Color(0xFFF0FDF4);
          borderColor = const Color(0xFFBBF7D0);
          iconBgColor = const Color(0xFFDCFCE7);
          accentColor = _green;
          icon = Icons.hourglass_top_rounded;
          badgeText = 'Pending review';
          headline = 'Pending review';
          message = 'Checking detailed household completion status...';
        } else {
          bgColor = const Color(0xFFFFFBEB);
          borderColor = const Color(0xFFFDE68A);
          iconBgColor = const Color(0xFFFEF3C7);
          accentColor = const Color(0xFFB45309);
          icon = Icons.warning_amber_rounded;
          badgeText = 'Pending review';
          headline = 'Completion check unavailable';
          message =
              'Your household is pending review, but member completion status could not be verified right now. Tap Retry to refresh.';
        }
      } else {
        bgColor = const Color(0xFFF0FDF4);
        borderColor = const Color(0xFFBBF7D0);
        iconBgColor = const Color(0xFFDCFCE7);
        accentColor = _green;
        icon = Icons.check_circle_outline_rounded;
        badgeText = 'Pending review';
        headline = 'Pending review';
        if (hasUnresolvedLegacyHea) {
          if (legacyHeaCount > 0 && otherIncompleteCount > 0) {
            message =
                '$legacyHeaCount family member${legacyHeaCount == 1 ? '' : 's'} ${legacyHeaCount == 1 ? 'has' : 'have'} an incomplete "hea" relationship and $otherIncompleteCount other member${otherIncompleteCount == 1 ? ' is' : 's are'} missing Full Name or Gender. Tap View / Manage Members to resolve them.';
          } else if (legacyHeaCount > 0) {
            message =
                '$legacyHeaCount family member${legacyHeaCount == 1 ? '' : 's'} ${legacyHeaCount == 1 ? 'has' : 'have'} an incomplete "hea" relationship. Tap View / Manage Members to set their family relationship or Household Head status.';
          } else {
            message =
                'One or more family members have an incomplete "hea" relationship. Tap View / Manage Members to set their family relationship or Household Head status.';
          }
        } else if (incompleteMemberCount > 0 || (actualCount > 0 && !membersValid)) {
          final countLabel = incompleteMemberCount > 0
              ? '$incompleteMemberCount family member${incompleteMemberCount == 1 ? '' : 's'} ${incompleteMemberCount == 1 ? 'is' : 'are'} missing'
              : 'One or more family members are missing';
          message =
              '$countLabel Full Name or Gender. Tap View / Manage Members to complete member details.';
        } else if (!hasHeadMember) {
          message =
              'Household Head member record is missing. Open View / Manage Members or contact staff.';
        } else if (!headMemberValid || !headNameMatches) {
          message =
              'Verify the Household Head member record has valid Full Name and Gender matching House Details.';
        } else if (allMembersEntered) {
          message =
              'All household members entered. Your household is waiting for committee review.';
        } else {
          message =
              'Your household information is complete and waiting for committee review.';
        }
      }
    } else if (!hasValidCompleteness) {
      bgColor = const Color(0xFFFFFBEB);
      borderColor = const Color(0xFFFDE68A);
      iconBgColor = const Color(0xFFFEF3C7);
      accentColor = const Color(0xFFB45309);
      if (_completenessLoading) {
        icon = Icons.hourglass_top_rounded;
        badgeText = 'Checking status';
        headline = 'Checking household completion';
        message =
            'Loading household member and details verification status...';
      } else {
        icon = Icons.warning_amber_rounded;
        badgeText = 'Verification unavailable';
        headline = 'Could not verify household completion';
        message =
            'Household completion status could not be verified right now. Tap Retry to refresh.';
      }
    } else {
      bgColor = const Color(0xFFFFFBEB);
      borderColor = const Color(0xFFFDE68A);
      iconBgColor = const Color(0xFFFEF3C7);
      accentColor = const Color(0xFFB45309);
      icon = Icons.info_outline_rounded;
      badgeText = 'Incomplete';
      headline = 'Incomplete — missing information';
      if (allMembersEntered && headReady && !hasUnresolvedLegacyHea) {
        message =
            'All household members entered. Complete remaining House Details so your household moves to Pending review automatically.';
      } else if (hasUnresolvedLegacyHea) {
        late final String fieldMessage;
        if (legacyHeaCount > 0 && otherIncompleteCount > 0) {
          fieldMessage =
              '$legacyHeaCount family member${legacyHeaCount == 1 ? '' : 's'} ${legacyHeaCount == 1 ? 'has' : 'have'} an incomplete "hea" relationship and $otherIncompleteCount other member${otherIncompleteCount == 1 ? '' : 's'} missing Full Name or Gender. Open View / Manage Members to resolve them.';
        } else if (legacyHeaCount > 0) {
          fieldMessage =
              '$legacyHeaCount family member${legacyHeaCount == 1 ? '' : 's'} ${legacyHeaCount == 1 ? 'has' : 'have'} an incomplete "hea" relationship. Open View / Manage Members to update their relationship or set Household Head.';
        } else if (incompleteMemberCount > 0) {
          fieldMessage =
              'One or more family members have an incomplete "hea" relationship or missing Full Name/Gender. Open View / Manage Members to resolve them.';
        } else {
          fieldMessage =
              'One or more family members have an incomplete "hea" relationship. Open View / Manage Members to update their relationship or set Household Head.';
        }
        if (expectedCount == null) {
          message =
              '$fieldMessage\nAlso set Expected Number of Members in House Details.';
        } else if (actualCount != expectedCount) {
          message =
              '$fieldMessage\nMember count: $actualCount of $expectedCount expected household members entered.';
        } else {
          message = fieldMessage;
        }
      } else if (incompleteMemberCount > 0 ||
          (actualCount > 0 && !membersValid)) {
        final fieldMessage = incompleteMemberCount > 0
            ? '$incompleteMemberCount family member${incompleteMemberCount == 1 ? '' : 's'} missing Full Name or Gender. Open View / Manage Members to complete member details.'
            : 'Complete Full Name and Gender for all family members in View / Manage Members.';
        if (expectedCount == null) {
          message =
              '$fieldMessage\nAlso set Expected Number of Members in House Details.';
        } else if (actualCount != expectedCount) {
          message =
              '$fieldMessage\nMember count: $actualCount of $expectedCount expected household members entered.';
        } else {
          message = fieldMessage;
        }
      } else if (!hasHeadMember && _houseDetails != null) {
        if (expectedCount == null) {
          message =
              'Add your Household Head record and set Expected Number of Members in House Details.';
        } else if (actualCount == expectedCount && expectedCount > 0) {
          message =
              'Registered $actualCount of $expectedCount members, but the Household Head record is missing. Add the Household Head so the family roster is complete.';
        } else {
          message =
              'Add the Household Head record first ($actualCount of $expectedCount expected members entered, including Head).';
        }
      } else if (hasHeadMember && (!headMemberValid || !headNameMatches)) {
        message =
            'Update the Household Head member record so its Full Name and Gender match House Details.';
      } else if (_houseDetails == null) {
        message =
            'Fill in your house details, expected number of members, and all family members (starting with Household Head). Information saves automatically and moves to Pending review automatically once complete.';
      } else if (expectedCount == null) {
        message =
            'Set your Expected Number of Members in House Details and add every member living in this household.';
      } else if (actualCount < expectedCount) {
        final remaining = expectedCount - actualCount;
        message =
            '$actualCount of $expectedCount expected household members entered (including Head). Add $remaining more member${remaining == 1 ? '' : 's'} to finish setup.';
      } else {
        message =
            '$actualCount members entered (expected $expectedCount, including Head). Update Expected Number of Members or member records so they match.';
      }
    }

    return Container(
      key: const ValueKey('home_household_status_banner'),
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: borderColor, width: 1),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: iconBgColor,
            ),
            child: Icon(icon, color: accentColor, size: 16),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: iconBgColor,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        badgeText,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: accentColor,
                        ),
                      ),
                    ),
                    if (headline != badgeText)
                      Text(
                        headline,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: accentColor,
                        ),
                      ),
                    if (allMembersEntered && headReady && status == 'draft')
                      const Text(
                        '• All household members entered',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: _green,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 5),
                Text(
                  message,
                  style: TextStyle(
                    fontSize: 13,
                    color: accentColor,
                    height: 1.4,
                  ),
                ),
                if (showRetryAction) ...[
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      key: const ValueKey('home_completeness_retry_button'),
                      onPressed: _refreshAllData,
                      style: TextButton.styleFrom(
                        foregroundColor: accentColor,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      icon: const Icon(Icons.refresh_rounded, size: 16),
                      label: const Text(
                        'Retry',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Single info row ───────────────────────────────────────

  Widget _infoRow(String label, String? value) {
    if (value == null || value.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 2),
      child: Row(
        children: [
          SizedBox(
            width: 140,
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 13,
                color: Color(0xFF9CA3AF),
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: Color(0xFF111827),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── White info card with section title ────────────────────

  Widget _infoCard(String title, List<Widget> rows) {
    // Filter out empty SizedBox.shrink() rows to avoid empty dividers
    final validRows = rows
        .where((w) => w is! SizedBox || w.width != 0 || w.height != 0)
        .toList();

    final rowsWithDividers = <Widget>[];
    for (int i = 0; i < validRows.length; i++) {
      rowsWithDividers.add(validRows[i]);
      if (i < validRows.length - 1) {
        rowsWithDividers.add(
          const Divider(height: 1, color: Color(0xFFF3F4F6)),
        );
      }
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 4),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(5),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE8F5E9),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(
                    title == 'BASIC INFORMATION'
                        ? Icons.info_outline_rounded
                        : Icons.home_outlined,
                    color: _green,
                    size: 14,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: _green,
                    letterSpacing: 1.0,
                  ),
                ),
              ],
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 18),
            child: Divider(height: 16, color: Color(0xFFF3F4F6)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: rowsWithDividers,
            ),
          ),
        ],
      ),
    );
  }

  // ── Summary hero card ─────────────────────────────────────

  Widget _heroCard(Map<String, dynamic> d) {
    final headName =
        d['head_name']?.toString() ?? 'House ${widget.houseNumber}';
    final effectiveCount = _effectiveMemberCount;
    final totalMembers = effectiveCount?.toString();

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 20,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Row(
        children: [
          // Avatar circle
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              color: const Color(0xFFE8F5E9),
            ),
            child: const Icon(Icons.person_rounded, color: _green, size: 28),
          ),
          const SizedBox(width: 16),
          // Name & house
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  headName,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF111827),
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  'House #${widget.houseNumber}',
                  style: const TextStyle(
                    fontSize: 12,
                    color: Color(0xFF9CA3AF),
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          // Members count
          if (totalMembers != null && totalMembers.isNotEmpty)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFFF0FDF4),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.group_rounded,
                    size: 14,
                    color: _green,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    '$totalMembers members',
                    style: const TextStyle(
                      fontSize: 12,
                      color: _green,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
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
        toolbarHeight: 68,
        backgroundColor: _green,
        elevation: 0,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.only(
            bottomLeft: Radius.circular(18),
            bottomRight: Radius.circular(18),
          ),
        ),
        title: const Row(
          children: [
            Icon(Icons.mosque_rounded, color: Colors.white, size: 20),
            SizedBox(width: 8),
            Text(
              'Ramapuram Mahall',
              style: TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        actions: [
          if (app_session.Session.instance.authorizedModules.length > 1)
            IconButton(
              icon: const Icon(
                Icons.dashboard_customize_rounded,
                color: Colors.white,
              ),
              tooltip: 'Switch Portal',
              onPressed: _showModuleSelectorDialog,
            ),
          IconButton(
            icon: const Icon(Icons.refresh_rounded, color: Colors.white),
            tooltip: 'Refresh',
            onPressed: _refreshAllData,
          ),
          IconButton(
            icon: const Icon(Icons.logout_rounded, color: Colors.white),
            tooltip: 'Logout',
            onPressed: () async {
              await app_session.Session.instance.clearSession();
              if (!context.mounted) return;
              Navigator.of(context).pushAndRemoveUntil(
                PageRouteBuilder(
                  pageBuilder: (_, __, ___) => const LoginPage(),
                  transitionDuration: Duration.zero,
                  reverseTransitionDuration: Duration.zero,
                ),
                (route) => false,
              );
            },
          ),
        ],
      ),
      body: _houseDetailsLoading
          ? const Center(child: CircularProgressIndicator(color: _green))
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: RefreshIndicator(
                  color: _green,
                  onRefresh: _refreshAllData,
                  child: SingleChildScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                    child: _houseDetails == null
                        ? _buildEmptyState()
                        : _buildFullView(),
                  ),
                ),
              ),
            ),
    );
  }

  // ── Empty state ───────────────────────────────────────────

  Widget _buildEmptyState() {
    return Column(
      children: [
        _guidanceBanner(),
        const SizedBox(height: 30),
        Container(
          width: 96,
          height: 96,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(28),
            color: const Color(0xFFE8F5E9),
          ),
          child: const Icon(Icons.home_work_outlined, size: 44, color: _green),
        ),
        const SizedBox(height: 24),
        const Text(
          'No House Details Yet',
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: Color(0xFF111827),
          ),
        ),
        const SizedBox(height: 6),
        const Text(
          'Fill in your house details to get started.',
          style: TextStyle(fontSize: 13, color: Color(0xFF9CA3AF)),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 32),
        SizedBox(
          width: double.infinity,
          height: 54,
          child: ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: _green,
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(30),
              ),
            ),
            onPressed: () async {
              await Navigator.of(context).push<bool>(
                MaterialPageRoute(
                  builder: (_) => HouseDetailsPage(
                    houseId: widget.houseId,
                    houseNumber: widget.houseNumber,
                    initialHouseStatus: _status,
                  ),
                ),
              );
              if (mounted) {
                await _refreshAllData();
              }
            },
            child: const Text(
              'Fill House Details',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
            ),
          ),
        ),
        const SizedBox(height: 16),
        _passwordRecoveryCard(),
      ],
    );
  }

  // ── Full view ─────────────────────────────────────────────

  Widget _buildFullView() {
    final d = _houseDetails!;
    final effectiveCount = _effectiveMemberCount;
    final hasValidCompleteness = _hasValidCompleteness;
    final normalizedStatus = _normalizeHouseholdStatus(_status) ?? 'draft';
    final progressSummary = hasValidCompleteness
        ? HouseholdProgressSummary.fromCompleteness(_completeness)
        : const HouseholdProgressSummary.unverified();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Hero summary card
        _heroCard(d),

        // Friendly guidance banner (only if incomplete/draft)
        _guidanceBanner(),

        if (!_completenessLoading)
          HouseholdPopulationProgressCard(
            summary: progressSummary,
            householdStatus: normalizedStatus,
            onAddHead:
                progressSummary.isVerified &&
                    !progressSummary.hasHeadMember &&
                    progressSummary.legacyHeaMemberCount == 0 &&
                    !(_completeness?['missing_fields'] is List &&
                        (_completeness!['missing_fields'] as List).any(
                          (item) =>
                              item?.toString().trim() == 'legacy_head_relation',
                        )) &&
                    normalizedStatus == 'draft'
                ? () => unawaited(_openAddHeadMember())
                : null,
            margin: const EdgeInsets.only(bottom: 16),
          ),

        // Basic Information
        _infoCard('BASIC INFORMATION', [
          _infoRow('Head Name', d['head_name']?.toString()),
          _infoRow('Father Name', d['father_name']?.toString()),
          _infoRow(
            'Father Alive',
            d['father_alive'] == null
                ? null
                : (d['father_alive'] == true ? 'Yes' : 'No'),
          ),
          _infoRow('House Name', d['house_name']?.toString()),
          _infoRow('Ward Number', d['mahall_ward_number']?.toString()),
          _infoRow('Locality', d['locality']?.toString()),
          _infoRow('Phone', d['phone_number']?.toString()),
          _infoRow('WhatsApp Number', d['whatsapp_number']?.toString()),
          _infoRow(
            'Expected Household Members',
            d['expected_member_count']?.toString(),
          ),
          _infoRow('Total Members', effectiveCount?.toString()),
        ]),

        // House Information
        _infoCard('HOUSE INFORMATION', [
          _infoRow('House Type', d['house_type']?.toString()),
          _infoRow('Card Type', d['ration_card_type']?.toString()),
        ]),

        const SizedBox(height: 8),

        // ── Edit House Details ── (outlined)
        _actionBtn(
          label: 'Edit House Details',
          icon: Icons.edit_rounded,
          bg: Colors.white,
          fg: _green,
          border: _green,
          onPressed: () async {
            await Navigator.of(context).push<bool>(
              MaterialPageRoute(
                builder: (_) => HouseDetailsPage(
                  houseId: widget.houseId,
                  houseNumber: widget.houseNumber,
                  existingData: _houseDetails,
                  initialHouseStatus: _status,
                ),
              ),
            );
            if (mounted) {
              await _refreshAllData();
            }
          },
        ),

        const SizedBox(height: 10),

        // ── View / Manage Members ── (solid green)
        _actionBtn(
          label: 'View / Manage Members',
          icon: Icons.group_rounded,
          bg: _green,
          fg: Colors.white,
          border: _green,
          badge: effectiveCount?.toString(),
          onPressed: () async {
            await Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => MembersListPage(
                  houseId: widget.houseId,
                  initialHouseStatus: _status,
                  initialHouseDetails: _houseDetails,
                ),
              ),
            );
            if (mounted) {
              await _refreshAllData();
            }
          },
        ),

        const SizedBox(height: 14),
        _passwordRecoveryCard(),
      ],
    );
  }

  Widget _actionBtn({
    required String label,
    required IconData icon,
    required Color bg,
    required Color fg,
    required Color border,
    String? badge,
    bool loading = false,
    VoidCallback? onPressed,
  }) {
    return SizedBox(
      width: double.infinity,
      height: 54,
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          backgroundColor: bg,
          foregroundColor: fg,
          side: BorderSide(color: border, width: 1.5),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(30),
          ),
          elevation: 0,
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (loading)
              SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2, color: fg),
              )
            else
              Icon(icon, size: 17, color: fg),
            const SizedBox(width: 8),
            Text(
              label,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: fg,
              ),
            ),
            if (badge != null && badge.isNotEmpty) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: fg.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  badge,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: fg,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SecurityQuestionsDialog extends StatefulWidget {
  final bool hasExistingQuestions;
  final Future<void> Function(String answer1, String answer2) onSave;

  const _SecurityQuestionsDialog({
    required this.hasExistingQuestions,
    required this.onSave,
  });

  @override
  State<_SecurityQuestionsDialog> createState() =>
      _SecurityQuestionsDialogState();
}

class _SecurityQuestionsDialogState extends State<_SecurityQuestionsDialog> {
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
      key: const ValueKey('home_security_questions_dialog'),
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
              key: const ValueKey('home_sq_answer_1_field'),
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
              key: const ValueKey('home_sq_answer_2_field'),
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
          key: const ValueKey('home_sq_save_button'),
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
