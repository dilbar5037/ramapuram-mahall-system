import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'household_head_transfer_dialog.dart';
import 'household_population_progress_card.dart';
import 'member_form_page.dart';

/// Lists all members for a given house.
/// Supports Add, Edit, and Delete with confirmation dialog,
/// and live automatic household completion status.
class MembersListPage extends StatefulWidget {
  final String houseId;
  final String? initialHouseStatus;
  final Map<String, dynamic>? initialHouseDetails;

  /// Visible for testing: mock hook for fetching members.
  @visibleForTesting
  static Future<List<Map<String, dynamic>>> Function(String houseId)?
  testFetchMembersHandler;

  /// Visible for testing: mock hook for fetching house status.
  @visibleForTesting
  static Future<String?> Function(String houseId)? testFetchStatusHandler;

  /// Visible for testing: mock hook for fetching house details.
  @visibleForTesting
  static Future<Map<String, dynamic>?> Function(String houseId)?
  testFetchHouseDetailsHandler;

  /// Visible for testing: deprecated submission hook retained for test teardown compatibility.
  @visibleForTesting
  static Future<Map<String, dynamic>> Function(String houseId)?
  testSubmitHandler;

  /// Visible for testing: mock hook for deleting a member via safe RPC.
  @visibleForTesting
  static Future<Map<String, dynamic>> Function(
    String houseId,
    String memberId,
    int? expectedRowVersion,
  )?
  testDeleteMemberHandler;

  /// Visible for testing: mock hook for fetching household completion status.
  @visibleForTesting
  static Future<Map<String, dynamic>?> Function(String houseId)?
  testFetchCompletionHandler;

  /// Visible for testing: mock hook for designating/transferring Household Head atomically.
  @visibleForTesting
  static Future<Map<String, dynamic>> Function({
    required String houseId,
    required String? previousHeadMemberId,
    required String newHeadMemberId,
    required String? previousHeadNewRelation,
    required int? expectedPreviousHeadRowVersion,
    required int expectedNewHeadRowVersion,
    int? expectedDetailsRowVersion,
    String? transferReason,
  })?
  testTransferHeadHandler;

  /// Visible for testing: mock hook for current time in age calculations.
  @visibleForTesting
  static DateTime Function()? testCurrentTimeProvider;

  const MembersListPage({
    super.key,
    required this.houseId,
    this.initialHouseStatus,
    this.initialHouseDetails,
  });

  @override
  State<MembersListPage> createState() => _MembersListPageState();
}

class _MembersListPageState extends State<MembersListPage> {
  List<Map<String, dynamic>> _members = [];
  bool _loading = true;
  bool _deleting = false;
  bool _transferringHead = false;
  bool _showPostTransferRelationReminder = false;

  String? _houseStatus;
  String? _verifiedHouseStatus;
  Map<String, dynamic>? _houseDetails;
  Map<String, dynamic>? _completeness;

  static const _green = Color(0xFF2E7D32);

  @override
  void initState() {
    super.initState();
    _houseStatus = widget.initialHouseStatus;
    _houseDetails = widget.initialHouseDetails;
    _loadAll();
  }

  Future<void> _loadAll() async {
    await Future.wait([_fetchMembers(), _fetchHouseInfo()]);
  }

  static String? _normalizeHouseholdStatus(dynamic value) {
    final status = value?.toString().trim().toLowerCase();
    if (status == 'draft' || status == 'pending' || status == 'approved') {
      return status;
    }
    return null;
  }

  Future<void> _fetchHouseInfo() async {
    _verifiedHouseStatus = null;
    try {
      final dynamic rawStatus;
      if (MembersListPage.testFetchStatusHandler != null) {
        rawStatus = await MembersListPage.testFetchStatusHandler!(
          widget.houseId,
        );
      } else {
        final data = await Supabase.instance.client
            .from('houses')
            .select('status')
            .eq('id', widget.houseId)
            .maybeSingle();
        rawStatus = data?['status'];
      }
      if (!mounted) return;
      final rawTrimmed = rawStatus?.toString().trim().toLowerCase() ?? '';
      final status = _normalizeHouseholdStatus(rawStatus);
      setState(() {
        _verifiedHouseStatus = status;
        _houseStatus = status ?? (rawTrimmed.isNotEmpty ? rawTrimmed : null);
      });
    } catch (e) {
      debugPrint('MembersListPage fetchHouseStatus error: $e');
      if (mounted) {
        setState(() {
          _verifiedHouseStatus = null;
          _houseStatus = null;
        });
      }
    }

    try {
      if (MembersListPage.testFetchHouseDetailsHandler != null) {
        final details = await MembersListPage.testFetchHouseDetailsHandler!(
          widget.houseId,
        );
        if (!mounted) return;
        setState(() => _houseDetails = details);
      } else {
        final data = await Supabase.instance.client
            .from('house_details')
            .select()
            .eq('house_id', widget.houseId)
            .limit(1);
        final list = data as List;
        if (!mounted) return;
        setState(() {
          _houseDetails = list.isNotEmpty
              ? Map<String, dynamic>.from(list.first as Map)
              : null;
        });
      }
    } catch (e) {
      debugPrint('MembersListPage fetchHouseDetails error: $e');
    }

    try {
      Map<String, dynamic>? comp;
      if (MembersListPage.testFetchCompletionHandler != null) {
        comp = await MembersListPage.testFetchCompletionHandler!(
          widget.houseId,
        );
      } else if (MembersListPage.testFetchMembersHandler == null &&
          MembersListPage.testFetchStatusHandler == null &&
          MembersListPage.testFetchHouseDetailsHandler == null) {
        final raw = await Supabase.instance.client.rpc(
          'get_household_completion_status',
          params: {'p_house_id': widget.houseId},
        );
        comp = raw is Map ? Map<String, dynamic>.from(raw) : null;
      }
      if (comp != null && mounted) {
        final compCompleteness = comp['completeness'] is Map
            ? Map<String, dynamic>.from(comp['completeness'] as Map)
            : Map<String, dynamic>.from(comp);
        final rawCompStatus =
            comp['household_status'] ??
            comp['status'] ??
            compCompleteness['household_status'] ??
            compCompleteness['status'];
        final rawCompTrimmed =
            rawCompStatus?.toString().trim().toLowerCase() ?? '';
        final rpcStatus = _normalizeHouseholdStatus(rawCompStatus);
        setState(() {
          _completeness = compCompleteness;
          if (rpcStatus != null) {
            _houseStatus = rpcStatus;
            _verifiedHouseStatus = rpcStatus;
          } else if (rawCompTrimmed.isNotEmpty) {
            _houseStatus = rawCompTrimmed;
            _verifiedHouseStatus = null;
          }
        });
      }
    } catch (e) {
      debugPrint('MembersListPage fetchCompletionStatus error: $e');
      if (mounted) {
        setState(() => _completeness = null);
      }
    }
  }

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

  int? _parseRowVersion(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }

  String? get _normalizedStatus => _normalizeHouseholdStatus(_houseStatus);
  String get _cardStatus => _normalizedStatus ?? 'unverified';
  bool get _isDraft => _verifiedHouseStatus == 'draft';

  bool _hasMemberCoreFields(Map<String, dynamic> m) {
    final name = m['full_name']?.toString().trim() ?? '';
    final gender = m['gender']?.toString().trim() ?? '';
    return name.isNotEmpty &&
        (gender == 'Male' || gender == 'Female' || gender == 'Other');
  }

  bool _isMemberComplete(Map<String, dynamic> m) =>
      _hasMemberCoreFields(m) && !isLegacyHeaMemberRecord(m);

  static bool _isHeadMemberMap(Map<String, dynamic> m) =>
      (m['relation']?.toString().trim().toLowerCase() ?? '') == 'head';

  bool get _hasLocalHeadRow => _members.any(_isHeadMemberMap);

  HouseholdProgressSummary get _progressSummary =>
      HouseholdProgressSummary.fromCompleteness(_completeness);

  bool get _hasHeadMember => _progressSummary.isVerified
      ? _progressSummary.hasHeadMember
      : _hasLocalHeadRow;

  String? get _houseDetailsHeadName {
    final fromComp =
        _completeness?['house_details_head_name']?.toString().trim() ?? '';
    if (fromComp.isNotEmpty) return fromComp;
    final fromDetails = _houseDetails?['head_name']?.toString().trim() ?? '';
    if (fromDetails.isNotEmpty) return fromDetails;
    return null;
  }

  List<Map<String, dynamic>> get _orderedMembers => [
    ..._members.where(_isHeadMemberMap),
    ..._members.where((m) => !_isHeadMemberMap(m)),
  ];

  int get _incompleteMemberCount {
    final localIncomplete = _members
        .where((m) => !_isMemberComplete(m))
        .length;
    final rawServerIncomplete = _completeness?['incomplete_member_count'];
    final serverIncomplete = (rawServerIncomplete as num?)?.toInt() ?? 0;
    return serverIncomplete > localIncomplete
        ? serverIncomplete
        : localIncomplete;
  }

  int get _legacyHeaMemberCount {
    final localHea = _members.where(isLegacyHeaMemberRecord).length;
    final serverHea = _progressSummary.legacyHeaMemberCount;
    return serverHea > localHea ? serverHea : localHea;
  }

  bool get _hasLegacyHeadMissingField =>
      _completeness?['missing_fields'] is List &&
      (_completeness!['missing_fields'] as List).any(
        (item) => item?.toString().trim() == 'legacy_head_relation',
      );

  int? get _expectedMemberCount => _progressSummary.isVerified
      ? _progressSummary.expectedCount
      : _parsePositiveInt(_houseDetails?['expected_member_count']);

  bool get _membersValid {
    if (_progressSummary.isVerified) {
      return _progressSummary.membersValid && _incompleteMemberCount == 0;
    }
    if (_members.isEmpty) return false;
    if (_incompleteMemberCount > 0) return false;
    return _completeness?['members_valid'] == true;
  }

  bool get _allMembersEntered =>
      _progressSummary.isVerified &&
      _progressSummary.allMembersEntered &&
      _progressSummary.membersValid &&
      _progressSummary.hasHeadMember &&
      _progressSummary.headMemberValid &&
      _progressSummary.headNameMatches &&
      _incompleteMemberCount == 0;

  Future<void> _navigateToMemberForm({
    Map<String, dynamic>? member,
    bool isAddingHead = false,
  }) async {
    final existingHeadName = _singleHeadMember?['full_name']?.toString().trim() ??
        (_hasHeadMember ? _houseDetailsHeadName : null);
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => MemberFormPage(
          houseId: widget.houseId,
          existingMember: member,
          initialHouseStatus: _verifiedHouseStatus,
          isAddingHead: isAddingHead,
          initialHeadName: _houseDetailsHeadName,
          initialHouseHasHead: _hasHeadMember,
          existingHeadName: existingHeadName,
        ),
      ),
    );
    if (mounted) {
      await _loadAll();
    }
  }

  Future<void> _fetchMembers() async {
    setState(() => _loading = true);
    try {
      if (MembersListPage.testFetchMembersHandler != null) {
        final data = await MembersListPage.testFetchMembersHandler!(
          widget.houseId,
        );
        if (!mounted) return;
        setState(() => _members = List<Map<String, dynamic>>.from(data));
      } else {
        final data = await Supabase.instance.client
            .from('members')
            .select()
            .eq('house_id', widget.houseId)
            .order('created_at', ascending: true);
        if (!mounted) return;
        setState(() => _members = List<Map<String, dynamic>>.from(data));
      }
      debugPrint('MembersListPage: loaded ${_members.length} members');
    } catch (e) {
      debugPrint('MembersListPage fetch error: $e');
      if (!mounted) return;
      _showSnack('Error loading members: $e', isError: true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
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

  Future<void> _deleteMember(Map<String, dynamic> member) async {
    if (_deleting) return;
    final isHead = _isHeadMemberMap(member);
    if (!isHead && !_isDraft && _members.length <= 1) {
      _showSnack(
        _verifiedHouseStatus == null
            ? 'Household status could not be verified. Refresh before deleting the last family member.'
            : 'A household in Pending review or Approved must keep at least one registered family member.',
        isError: true,
      );
      return;
    }

    final rawName = member['full_name']?.toString().trim() ?? '';
    final name = rawName.isNotEmpty
        ? rawName
        : (isHead ? 'this Household Head' : 'this incomplete member');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: const Color(0xFFFEF2F2),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(
                Icons.warning_amber_rounded,
                color: Color(0xFFD32F2F),
                size: 20,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                isHead ? 'Delete Household Head?' : 'Delete Member',
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF111827),
                ),
              ),
            ),
          ],
        ),
        content: Text(
          isHead
              ? 'Deleting "$name" permanently removes the Household Head record everywhere until a new Household Head is added or assigned. Do you want to continue?'
              : 'Are you sure you want to delete "$name"?',
          style: const TextStyle(fontSize: 14, color: Color(0xFF4B5563)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            style: TextButton.styleFrom(
              foregroundColor: const Color(0xFF6B7280),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(30),
              ),
            ),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFD32F2F),
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(30),
              ),
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _deleting = true);
    try {
      final memberId = member['id']?.toString() ?? '';
      final expectedVersion = _parseRowVersion(member['row_version']);
      final Map<String, dynamic> rpcMap;
      if (MembersListPage.testDeleteMemberHandler != null) {
        rpcMap = await MembersListPage.testDeleteMemberHandler!(
          widget.houseId,
          memberId,
          expectedVersion,
        );
      } else {
        final raw = await Supabase.instance.client.rpc(
          'delete_member_safely',
          params: {
            'p_house_id': widget.houseId,
            'p_member_id': memberId,
            'p_expected_row_version': expectedVersion,
          },
        );
        rpcMap = raw is Map
            ? Map<String, dynamic>.from(raw)
            : <String, dynamic>{};
      }
      if (!mounted) return;
      final nextStatus = rpcMap['household_status']?.toString().trim();
      final nextComp = rpcMap['completeness'] is Map
          ? Map<String, dynamic>.from(rpcMap['completeness'] as Map)
          : null;
      setState(() {
        if (nextStatus != null && nextStatus.isNotEmpty) {
          _houseStatus = nextStatus;
        }
        if (nextComp != null) {
          _completeness = nextComp;
        }
      });
      _showSnack('Member deleted successfully', isError: false);
      await _loadAll();
    } on PostgrestException catch (e) {
      debugPrint('Delete member rpc error: ${e.code}');
      if (!mounted) return;
      _showSnack(e.message, isError: true);
    } catch (e) {
      debugPrint('Delete member error: $e');
      if (!mounted) return;
      _showSnack(
        'Error deleting member: ${e.toString().replaceFirst('Exception: ', '')}',
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  HouseholdHeadAnalysis get _headAnalysis =>
      analyzeHouseholdHeadRecords(_members);

  Map<String, dynamic>? get _singleHeadMember => _headAnalysis.singleHead;

  Map<String, dynamic>? get _singleLegacyHeaMember =>
      _headAnalysis.singleLegacyHea;

  bool get _hasAmbiguousHeadRecords => _headAnalysis.isAmbiguous;

  bool get _isTransferEligibleStatus =>
      !_loading &&
      const {'draft', 'pending', 'approved'}.contains(_verifiedHouseStatus);

  bool get _canTransferHouseholdHead =>
      _isTransferEligibleStatus &&
      !_hasAmbiguousHeadRecords &&
      _singleHeadMember != null &&
      _members.any((m) => !_isHeadMemberMap(m));

  bool get _canSetFirstHouseholdHead =>
      _isTransferEligibleStatus &&
      (_headAnalysis.state == HouseholdHeadRecordState.headless ||
          _headAnalysis.state == HouseholdHeadRecordState.singleLegacyHea) &&
      _members.any(
        (m) =>
            !_isHeadMemberMap(m) &&
            successorEligibilityIssue(m, currentHeadId: '') == null,
      );

  Future<int?> _resolveDetailsVersionForHeadAction() async {
    if (_houseDetails == null) return null;
    final detailsVersion = parseHeadTransferPositiveRowVersion(
      _houseDetails!['row_version'],
    );
    if (detailsVersion != null) return detailsVersion;
    await _loadAll();
    if (!mounted) return null;
    _showSnack(
      'Household details version metadata was refreshed. Please try again.',
      isError: true,
    );
    return -1;
  }

  Future<void> _executeResidentHeadAction({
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
    try {
      final Map<String, dynamic> rpcMap;
      if (MembersListPage.testTransferHeadHandler != null) {
        rpcMap = await MembersListPage.testTransferHeadHandler!(
          houseId: widget.houseId,
          previousHeadMemberId: prevHeadId,
          newHeadMemberId: newHeadId,
          previousHeadNewRelation: prevHeadNewRelation,
          expectedPreviousHeadRowVersion: prevHeadVersion,
          expectedNewHeadRowVersion: newHeadVersion,
          expectedDetailsRowVersion: detailsVersion,
          transferReason: transferReason,
        );
      } else {
        final raw = await Supabase.instance.client.rpc(
          'transfer_household_head',
          params: {
            'p_house_id': widget.houseId,
            'p_previous_head_member_id': prevHeadId,
            'p_new_head_member_id': newHeadId,
            'p_previous_head_new_relation': prevHeadNewRelation,
            'p_expected_previous_head_row_version': prevHeadVersion,
            'p_expected_new_head_row_version': newHeadVersion,
            'p_expected_details_row_version': detailsVersion,
            'p_transfer_reason': transferReason,
          },
        );
        rpcMap = raw is Map
            ? Map<String, dynamic>.from(raw)
            : <String, dynamic>{};
      }

      final rpcErrText = rpcMap['error']?.toString().trim();
      if (rpcMap['success'] == false ||
          (rpcErrText != null && rpcErrText.isNotEmpty)) {
        throw Exception(
          rpcErrText != null && rpcErrText.isNotEmpty
              ? rpcErrText
              : 'Could not change Household Head.',
        );
      }

      if (!mounted) return;
      await _loadAll();
      if (!mounted) return;
      setState(() {
        _showPostTransferRelationReminder = showRelationReminder;
      });
      _showSnack(
        'Household Head updated to $newHeadName',
        isError: false,
      );
    } catch (e) {
      if (isResidentTransferVersionConflict(e)) {
        try {
          await _loadAll();
        } catch (_) {}
      }
      if (!mounted) return;
      _showSnack(safeResidentTransferErrorMessage(e), isError: true);
    } finally {
      if (mounted) setState(() => _transferringHead = false);
    }
  }

  Future<void> _setFirstHouseholdHead() async {
    if (_loading || _deleting || _transferringHead) return;
    if (!_isTransferEligibleStatus) {
      _showSnack(
        'Household status could not be verified. Refresh and try again.',
        isError: true,
      );
      return;
    }

    final analysis = _headAnalysis;
    if (analysis.isAmbiguous) {
      final String message;
      switch (analysis.state) {
        case HouseholdHeadRecordState.multipleHeads:
          message =
              'Multiple Household Head records exist for this household. Resolve them before changing Household Head.';
        case HouseholdHeadRecordState.headWithLegacyHea:
          message =
              'This household already has a Household Head alongside incomplete "hea" member relationship(s). Update the "hea" member relationship in Edit Member before changing Household Head.';
        case HouseholdHeadRecordState.ambiguousLegacyHea:
        case HouseholdHeadRecordState.singleLegacyHea:
        case HouseholdHeadRecordState.singleHead:
        case HouseholdHeadRecordState.headless:
          message =
              'Multiple members have incomplete "hea" relationships. Update the extra member relationships in Edit Member first.';
      }
      _showSnack(message, isError: true);
      return;
    }

    final detailsVersion = await _resolveDetailsVersionForHeadAction();
    if (detailsVersion == -1 || !mounted) return;

    final singleHea = analysis.singleLegacyHea;
    final firstInput = await showFirstHouseholdHeadDialog(
      context: context,
      members: _members,
      preselectedMember: null,
      detailsHeadName: _houseDetailsHeadName,
      isNormalizingLegacyHea: singleHea != null,
    );
    if (firstInput == null || !mounted) return;

    final targetId = firstInput.newHeadMemberId;
    final targetMember = _members.firstWhere(
      (m) => (m['id']?.toString().trim() ?? '') == targetId,
      orElse: () => const <String, dynamic>{},
    );
    final targetVersion = parseHeadTransferPositiveRowVersion(
      targetMember['row_version'],
    );
    if (targetVersion == null) {
      await _loadAll();
      if (!mounted) return;
      _showSnack(
        'Member version metadata was refreshed. Please try again.',
        isError: true,
      );
      return;
    }
    final singleHeaId = singleHea?['id']?.toString().trim() ?? '';

    if (singleHea != null && singleHeaId.isNotEmpty && singleHeaId != targetId) {
      final priorVersion = parseHeadTransferPositiveRowVersion(
        singleHea['row_version'],
      );
      if (priorVersion == null) {
        await _loadAll();
        if (!mounted) return;
        _showSnack(
          'Member version metadata was refreshed. Please try again.',
          isError: true,
        );
        return;
      }

      final transferInput = await showHouseholdHeadTransferDialog(
        context: context,
        currentHead: singleHea,
        members: _members,
        preselectedNewHeadMemberId: targetId,
        isLegacyHeaReplacement: true,
      );
      if (transferInput == null || !mounted) return;

      final hasOtherFamilyMembers = _members.any((m) {
        final id = m['id']?.toString().trim();
        return id != null && id != singleHeaId && id != targetId;
      });

      await _executeResidentHeadAction(
        prevHeadId: singleHeaId,
        prevHeadVersion: priorVersion,
        prevHeadNewRelation: transferInput.previousHeadNewRelation,
        newHeadId: targetId,
        newHeadVersion: targetVersion,
        newHeadName: transferInput.newHeadFullName,
        detailsVersion: detailsVersion,
        transferReason: transferInput.transferReason,
        showRelationReminder: hasOtherFamilyMembers,
      );
      return;
    }

    await _executeResidentHeadAction(
      prevHeadId: null,
      prevHeadVersion: null,
      prevHeadNewRelation: null,
      newHeadId: targetId,
      newHeadVersion: targetVersion,
      newHeadName: firstInput.newHeadFullName,
      detailsVersion: detailsVersion,
      transferReason: firstInput.transferReason,
      showRelationReminder: false,
    );
  }

  Future<void> _transferHouseholdHead() async {
    if (_loading || _deleting || _transferringHead) return;
    final currentHead = _singleHeadMember;
    if (currentHead == null) return;

    final prevHeadId = currentHead['id']?.toString().trim() ?? '';
    final prevHeadVersion = parseHeadTransferPositiveRowVersion(
      currentHead['row_version'],
    );
    if (prevHeadId.isEmpty) {
      _showSnack(
        'Household Head metadata is incomplete. Refresh and try again.',
        isError: true,
      );
      return;
    }
    if (prevHeadVersion == null) {
      await _loadAll();
      if (!mounted) return;
      _showSnack(
        'Member version metadata was refreshed. Please try changing Household Head again.',
        isError: true,
      );
      return;
    }

    final detailsVersion = await _resolveDetailsVersionForHeadAction();
    if (detailsVersion == -1 || !mounted) return;

    final input = await showHouseholdHeadTransferDialog(
      context: context,
      currentHead: currentHead,
      members: _members,
    );
    if (input == null || !mounted) return;

    Map<String, dynamic>? selectedNewHead;
    for (final m in _members) {
      if (m['id']?.toString().trim() == input.newHeadMemberId) {
        selectedNewHead = m;
        break;
      }
    }
    final newHeadVersion = parseHeadTransferPositiveRowVersion(
      selectedNewHead?['row_version'],
    );
    if (selectedNewHead == null || newHeadVersion == null) {
      await _loadAll();
      if (!mounted) return;
      _showSnack(
        'Selected member metadata changed. Latest records loaded — please try again.',
        isError: true,
      );
      return;
    }

    final hasOtherFamilyMembers = _members.any((m) {
      final id = m['id']?.toString().trim();
      return id != null && id != prevHeadId && id != input.newHeadMemberId;
    });

    await _executeResidentHeadAction(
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

  int? _resolveMemberAge(Map<String, dynamic> m) {
    final rawDob = m['date_of_birth'];
    if (rawDob != null && rawDob.toString().trim().isNotEmpty) {
      final parsed = DateTime.tryParse(rawDob.toString().trim());
      if (parsed != null) {
        final now = MembersListPage.testCurrentTimeProvider != null
            ? MembersListPage.testCurrentTimeProvider!()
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

  /// Returns a formatted list of badges/tags for the member
  List<String> _memberTags(Map<String, dynamic> m) {
    final tags = <String>[];
    if (m['relation'] != null && (m['relation'] as String).trim().isNotEmpty) {
      tags.add(m['relation'].toString().trim());
    }
    final age = _resolveMemberAge(m);
    if (age != null) {
      tags.add('$age yrs');
    }
    if (m['gender'] != null && (m['gender'] as String).trim().isNotEmpty) {
      tags.add(m['gender'].toString().trim());
    }
    if (m['occupation'] != null &&
        (m['occupation'] as String).trim().isNotEmpty) {
      tags.add(m['occupation'].toString().trim());
    }
    return tags;
  }

  IconData _genderIcon(String? gender) {
    switch (gender) {
      case 'Female':
        return Icons.female_rounded;
      case 'Male':
        return Icons.male_rounded;
      default:
        return Icons.person_rounded;
    }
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
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: const Text(
          'Family Member List',
          style: TextStyle(
            color: Colors.white,
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded, color: Colors.white),
            tooltip: 'Refresh',
            onPressed: _loadAll,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: _green))
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: _contentMaxWidth),
                child: _members.isEmpty
                    ? _buildEmptyState()
                    : _buildMembersList(),
              ),
            ),
      bottomNavigationBar: _buildBottomBar(),
    );
  }

  static const double _contentMaxWidth = 480;

  Widget _buildCompletionStatusCard() {
    final status = _cardStatus;
    final expected = _expectedMemberCount;
    final allMembersEntered = _allMembersEntered;

    late final Color bgColor;
    late final Color borderColor;
    late final Color accentColor;
    late final IconData icon;
    late final String headline;
    late final String subline;

    final legacyHeaCount = _legacyHeaMemberCount;
    final hasUnresolvedLegacyHea =
        legacyHeaCount > 0 || _hasLegacyHeadMissingField;
    final otherIncompleteCount = (_incompleteMemberCount - legacyHeaCount).clamp(
      0,
      _incompleteMemberCount,
    );

    if (status == 'approved') {
      bgColor = const Color(0xFFF0FDF4);
      borderColor = const Color(0xFFBBF7D0);
      accentColor = _green;
      icon = Icons.verified_outlined;
      headline = 'Approved';
      subline =
          'Your household registration is approved. Any updates you make save automatically.';
    } else if (status == 'pending') {
      bgColor = const Color(0xFFF0FDF4);
      borderColor = const Color(0xFFBBF7D0);
      accentColor = _green;
      icon = Icons.check_circle_outline_rounded;
      headline = 'Pending review';
      if (hasUnresolvedLegacyHea) {
        if (legacyHeaCount > 0 && otherIncompleteCount > 0) {
          subline =
              '$legacyHeaCount member${legacyHeaCount == 1 ? '' : 's'} ${legacyHeaCount == 1 ? 'has' : 'have'} an incomplete "hea" relationship and $otherIncompleteCount other member${otherIncompleteCount == 1 ? '' : 's'} missing Full Name or Gender — tap Edit on the member card to complete them.';
        } else if (legacyHeaCount > 0) {
          subline =
              '$legacyHeaCount member${legacyHeaCount == 1 ? '' : 's'} ${legacyHeaCount == 1 ? 'has' : 'have'} an incomplete "hea" relationship — tap Edit to fix or use Set Household Head.';
        } else {
          subline =
              'One or more members have an incomplete "hea" relationship — tap Edit to fix or use Set Household Head.';
        }
      } else if (_incompleteMemberCount > 0 ||
          (_members.isNotEmpty && !_membersValid)) {
        subline =
            '$_incompleteMemberCount member${_incompleteMemberCount == 1 ? '' : 's'} missing Full Name or Gender — tap Edit on the member card to complete them.';
      } else if (allMembersEntered) {
        subline =
            'All household members entered. Your household is waiting for committee review.';
      } else {
        subline = 'Your household is waiting for committee review.';
      }
    } else if (status == 'draft') {
      bgColor = const Color(0xFFFFFBEB);
      borderColor = const Color(0xFFFDE68A);
      accentColor = const Color(0xFFB45309);
      icon = Icons.info_outline_rounded;
      if (hasUnresolvedLegacyHea) {
        headline = 'Incomplete — missing information';
        final countNote = expected != null && _members.length != expected
            ? ' (${_members.length} of $expected expected members currently entered.)'
            : '';
        if (legacyHeaCount > 0 && otherIncompleteCount > 0) {
          subline =
              '$legacyHeaCount member${legacyHeaCount == 1 ? '' : 's'} ${legacyHeaCount == 1 ? 'has' : 'have'} an incomplete "hea" relationship and $otherIncompleteCount other member${otherIncompleteCount == 1 ? ' needs' : 's need'} Full Name and Gender — tap Edit on the highlighted card to continue.$countNote';
        } else if (legacyHeaCount > 0) {
          subline =
              '$legacyHeaCount member${legacyHeaCount == 1 ? '' : 's'} ${legacyHeaCount == 1 ? 'has' : 'have'} an incomplete "hea" relationship — tap Edit to update their relationship or use Set Household Head.$countNote';
        } else {
          subline =
              'Update the incomplete "hea" member relationship in Edit Member or use Set Household Head.$countNote';
        }
      } else if (_incompleteMemberCount > 0) {
        headline = 'Incomplete — missing information';
        final countNote = expected != null && _members.length != expected
            ? ' (${_members.length} of $expected expected members currently entered.)'
            : '';
        subline =
            'Complete Full Name and Gender for $_incompleteMemberCount incomplete member${_incompleteMemberCount == 1 ? '' : 's'} — tap Edit on the highlighted card to continue.$countNote';
      } else if (!_progressSummary.isVerified) {
        headline = 'Incomplete — missing information';
        subline = !_hasLocalHeadRow
            ? 'Add the Household Head record and refresh to verify household completion status.'
            : 'Member completion status could not be verified yet. Refresh to sync live verification status.';
      } else if (!_progressSummary.hasHeadMember) {
        headline = 'Incomplete — missing information';
        subline = _members.isEmpty
            ? 'Add the Household Head record first so the family member count includes everyone.'
            : 'Household Head record missing — tap "Add Household Head" below to register the head as a member.';
      } else if (!_progressSummary.headMemberValid ||
          !_progressSummary.headNameMatches) {
        headline = 'Incomplete — missing information';
        subline =
            'Verify the Household Head member has Full Name and Gender matching House Details.';
      } else if (allMembersEntered) {
        headline = 'All household members entered';
        subline = _progressSummary.householdComplete
            ? 'Household verification complete — your household moves to Pending review automatically.'
            : 'Incomplete — missing information: complete remaining House Details so this household moves to Pending review automatically.';
      } else if (_members.isNotEmpty && !_membersValid) {
        headline = 'Incomplete — missing information';
        subline =
            'Check that every family member has a nonblank Full Name and Gender.';
      } else if (expected == null) {
        headline = 'Incomplete — missing information';
        subline =
            'Set Expected Number of Members in House Details so we know when everyone has been added.';
      } else if (_members.length < expected) {
        final remaining = expected - _members.length;
        headline = 'Incomplete — missing information';
        subline =
            '${_members.length} of $expected expected members entered (including Head). Add $remaining more member${remaining == 1 ? '' : 's'} to complete this step.';
      } else {
        headline = 'Incomplete — missing information';
        subline =
            '${_members.length} members entered (expected $expected, including Head). Update Expected Number of Members or adjust members so they match.';
      }
    } else {
      final rawUnknown = (_houseStatus ?? '').trim();
      bgColor = const Color(0xFFF3F4F6);
      borderColor = const Color(0xFFE5E7EB);
      accentColor = const Color(0xFF475569);
      icon = Icons.help_outline_rounded;
      headline = rawUnknown.isEmpty
          ? 'Verification unavailable'
          : 'Status unavailable ($rawUnknown)';
      subline =
          'Household status could not be verified. Refresh to confirm your current household status before making changes.';
    }

    return Container(
      key: const ValueKey('members_list_completion_banner'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: borderColor, width: 1.2),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: accentColor, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  headline,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: accentColor,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subline,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: accentColor.withValues(alpha: 0.9),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget? _buildBottomBar() {
    if (_members.isEmpty) return null;

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, -3),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _contentMaxWidth),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildCompletionStatusCard(),
                  const SizedBox(height: 10),
                  if (!_hasHeadMember &&
                      _singleLegacyHeaMember == null &&
                      !_hasAmbiguousHeadRecords &&
                      _legacyHeaMemberCount == 0 &&
                      !_hasLegacyHeadMissingField &&
                      (_isDraft || _isTransferEligibleStatus)) ...[
                    Row(
                      children: [
                        Expanded(
                          child: SizedBox(
                            height: 48,
                            child: ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: _green,
                                foregroundColor: Colors.white,
                                elevation: 0,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(30),
                                ),
                              ),
                              onPressed: () => unawaited(
                                _navigateToMemberForm(isAddingHead: true),
                              ),
                              icon: const Icon(
                                Icons.person_add_alt_1_rounded,
                                size: 18,
                              ),
                              label: const Text(
                                'Add Household Head',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: SizedBox(
                            height: 48,
                            child: OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: _green,
                                backgroundColor: const Color(0xFFF0FDF4),
                                side: const BorderSide(
                                  color: _green,
                                  width: 1.5,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(30),
                                ),
                              ),
                              onPressed: () => unawaited(
                                _navigateToMemberForm(),
                              ),
                              icon: const Icon(
                                Icons.person_add_rounded,
                                size: 18,
                              ),
                              label: const Text(
                                'Add Member',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ] else
                    SizedBox(
                      width: double.infinity,
                      height: 50,
                      child: Tooltip(
                        message: 'Add Member',
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: _green,
                            backgroundColor: const Color(0xFFF0FDF4),
                            side: const BorderSide(color: _green, width: 1.5),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 12,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(30),
                            ),
                          ),
                          onPressed: () => unawaited(_navigateToMemberForm()),
                          icon: const Icon(Icons.person_add_rounded, size: 18),
                          label: const Text(
                            'Add Member',
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w600,
                            ),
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

  Widget _buildEmptyState() {
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 48),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 96,
            height: 96,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(28),
              color: const Color(0xFFE8F5E9),
            ),
            child: const Icon(Icons.group_outlined, size: 44, color: _green),
          ),
          const SizedBox(height: 22),
          const Text(
            'No Members Added',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: Color(0xFF111827),
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'Add all residents living in this household to complete the census.',
            style: TextStyle(fontSize: 13, color: Color(0xFF6B7280)),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 20),
          HouseholdPopulationProgressCard(
            summary: _progressSummary,
            householdStatus: _cardStatus,
          ),
          const SizedBox(height: 12),
          _buildCompletionStatusCard(),
          const SizedBox(height: 24),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 10,
            runSpacing: 10,
            children: [
              if (!_hasHeadMember)
                SizedBox(
                  height: 50,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _green,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(horizontal: 22),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(30),
                      ),
                    ),
                    onPressed: () =>
                        unawaited(_navigateToMemberForm(isAddingHead: true)),
                    icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
                    label: const Text(
                      'Add Household Head',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              SizedBox(
                height: 50,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _green,
                    side: const BorderSide(color: _green, width: 1.5),
                    padding: const EdgeInsets.symmetric(horizontal: 22),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(30),
                    ),
                  ),
                  onPressed: () => unawaited(_navigateToMemberForm()),
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text(
                    'Add Family Members',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildMembersList() {
    final ordered = _orderedMembers;
    return RefreshIndicator(
      color: _green,
      onRefresh: _loadAll,
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
        itemCount: ordered.length + 1,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (context, index) {
          if (index == 0) {
            final expected = _expectedMemberCount;
            final countLabel = expected != null
                ? '${_members.length} / $expected Member${expected == 1 ? '' : 's'} Entered'
                : '${_members.length} Member${_members.length == 1 ? '' : 's'} Registered';
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                HouseholdPopulationProgressCard(
                  summary: _progressSummary,
                  householdStatus: _cardStatus,
                ),
                const SizedBox(height: 10),
                Padding(
                  padding: const EdgeInsets.only(bottom: 4, left: 4),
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
                            Icons.people_alt_rounded,
                            size: 16,
                            color: _green,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            countLabel,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF4B5563),
                            ),
                          ),
                        ],
                      ),
                      if (_canTransferHouseholdHead)
                        OutlinedButton.icon(
                          key: const ValueKey('resident_change_head_button'),
                          onPressed: _deleting || _transferringHead
                              ? null
                              : _transferHouseholdHead,
                          icon: _transferringHead
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: _green,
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
                            foregroundColor: _green,
                            side: const BorderSide(color: _green, width: 1.2),
                            backgroundColor: Colors.white,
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
                      else if (_canSetFirstHouseholdHead)
                        OutlinedButton.icon(
                          key: const ValueKey('resident_set_first_head_button'),
                          onPressed: _deleting || _transferringHead
                              ? null
                              : _setFirstHouseholdHead,
                          icon: _transferringHead
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: _green,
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
                            foregroundColor: _green,
                            side: const BorderSide(color: _green, width: 1.2),
                            backgroundColor: Colors.white,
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
                if (_hasAmbiguousHeadRecords ||
                    _singleLegacyHeaMember != null) ...[
                  const SizedBox(height: 8),
                  Container(
                    key: const ValueKey('legacy_head_notice_banner'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFFBEB),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xFFFDE68A)),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(
                          Icons.warning_amber_rounded,
                          size: 18,
                          color: Color(0xFFB45309),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _hasAmbiguousHeadRecords
                                ? switch (_headAnalysis.state) {
                                    HouseholdHeadRecordState.multipleHeads =>
                                      'Multiple members are marked as Household Head. Update extra member relationships via Edit Member.',
                                    HouseholdHeadRecordState
                                        .headWithLegacyHea =>
                                      'This household has a Household Head alongside incomplete "hea" member relationship(s). Update the incomplete "hea" member relationships via Edit Member before changing Household Head.',
                                    HouseholdHeadRecordState
                                            .ambiguousLegacyHea ||
                                        HouseholdHeadRecordState
                                            .singleLegacyHea ||
                                        HouseholdHeadRecordState.singleHead ||
                                        HouseholdHeadRecordState.headless =>
                                      'Multiple members have incomplete "hea" relationships. Update extra member relationships via Edit Member before setting the Household Head.',
                                  }
                                : 'Member "${_singleLegacyHeaMember!['full_name']?.toString().trim().isNotEmpty == true ? _singleLegacyHeaMember!['full_name'] : 'Unnamed Member'}" has an incomplete "hea" relationship. Use "Set Household Head" above to resolve or choose another family member.',
                            style: const TextStyle(
                              fontSize: 12,
                              height: 1.35,
                              color: Color(0xFF92400E),
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (_showPostTransferRelationReminder) ...[
                  const SizedBox(height: 8),
                  buildPostTransferRelationReviewBanner(
                    message:
                        'Household Head updated. Review other family members\' Relation to Head using Edit Member if their relationship changed.',
                    onDismiss: () {
                      setState(() => _showPostTransferRelationReminder = false);
                    },
                  ),
                ],
              ],
            );
          }

          final m = ordered[index - 1];
          final isHead = _isHeadMemberMap(m);
          final tags = _memberTags(m);
          final isFemale = m['gender'] == 'Female';
          final isComplete = _isMemberComplete(m);
          final isLegacyHea = isLegacyHeaMemberRecord(m);
          final hasCoreFields = _hasMemberCoreFields(m);
          final rawName = m['full_name']?.toString().trim() ?? '';
          final displayName = rawName.isNotEmpty ? rawName : 'Unnamed Member';

          return Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: isComplete
                    ? const Color(0xFFE5E7EB)
                    : const Color(0xFFFDE68A),
              ),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x0A000000),
                  blurRadius: 14,
                  offset: Offset(0, 3),
                ),
              ],
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  // Avatar
                  Container(
                    width: 46,
                    height: 46,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      color: !isComplete
                          ? const Color(0xFFFEF3C7)
                          : (isFemale
                                ? const Color(0xFFFCE7F3)
                                : const Color(0xFFE8F5E9)),
                    ),
                    child: Icon(
                      _genderIcon(m['gender']?.toString()),
                      color: !isComplete
                          ? const Color(0xFFB45309)
                          : (isFemale ? const Color(0xFFDB2777) : _green),
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 14),

                  // Name & Info tags
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            Text(
                              displayName,
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF111827),
                              ),
                            ),
                            if (isHead)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFE8F5E9),
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(
                                    color: _green.withValues(alpha: 0.4),
                                  ),
                                ),
                                child: const Text(
                                  'Household Head',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: _green,
                                  ),
                                ),
                              ),
                            if (!isComplete)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFFEF3C7),
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(
                                    color: const Color(0xFFF59E0B),
                                  ),
                                ),
                                child: const Text(
                                  'Incomplete',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: Color(0xFFB45309),
                                  ),
                                ),
                              ),
                          ],
                        ),
                        if (!isComplete) ...[
                          const SizedBox(height: 4),
                          Text(
                            isLegacyHea
                                ? (hasCoreFields
                                      ? 'Incomplete "hea" relationship — tap Edit to fix or use Set Household Head'
                                      : 'Incomplete "hea" relationship & Full Name/Gender missing — tap Edit to complete')
                                : 'Full name or gender missing — tap Edit to complete',
                            style: const TextStyle(
                              fontSize: 11,
                              color: Color(0xFFB45309),
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                        if (tags.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: tags.map((t) {
                              return Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 9,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFF3F4F6),
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                child: Text(
                                  t,
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w500,
                                    color: Color(0xFF4B5563),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ],
                      ],
                    ),
                  ),

                  // Action Buttons
                  Container(
                    decoration: BoxDecoration(
                      color: const Color(0xFFF0FDF4),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: IconButton(
                      icon: const Icon(Icons.edit_outlined, size: 19),
                      color: _green,
                      tooltip: 'Edit Member',
                      splashRadius: 20,
                      onPressed: _deleting || _transferringHead
                          ? null
                          : () => _navigateToMemberForm(member: m),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    decoration: BoxDecoration(
                      color: const Color(0xFFFEF2F2),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: IconButton(
                      key: ValueKey('delete_member_button_${m['id']}'),
                      icon: const Icon(
                        Icons.delete_outline_rounded,
                        size: 19,
                      ),
                      color: const Color(0xFFEF4444),
                      tooltip: 'Delete Member',
                      splashRadius: 20,
                      onPressed: _deleting || _transferringHead
                          ? null
                          : () => _deleteMember(m),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
