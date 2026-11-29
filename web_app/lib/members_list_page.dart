import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'member_form_page.dart';

/// Lists all members for a given house.
/// Supports Add, Edit, and Delete with confirmation dialog,
/// and final household submission.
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

  /// Visible for testing: mock hook for submitting household.
  @visibleForTesting
  static Future<Map<String, dynamic>> Function(String houseId)?
  testSubmitHandler;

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
  bool _submitting = false;

  String? _houseStatus;
  Map<String, dynamic>? _houseDetails;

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

  Future<void> _fetchHouseInfo() async {
    try {
      if (MembersListPage.testFetchStatusHandler != null) {
        final status = await MembersListPage.testFetchStatusHandler!(
          widget.houseId,
        );
        if (!mounted) return;
        setState(() => _houseStatus = status ?? 'draft');
      } else {
        final data = await Supabase.instance.client
            .from('houses')
            .select('status')
            .eq('id', widget.houseId)
            .maybeSingle();
        if (!mounted) return;
        setState(() => _houseStatus = data?['status']?.toString() ?? 'draft');
      }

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
      debugPrint('MembersListPage fetchHouseInfo error: $e');
    }
  }

  bool get _isDraft => (_houseStatus?.toLowerCase() ?? 'draft') == 'draft';

  bool _isMemberComplete(Map<String, dynamic> m) {
    final name = m['full_name']?.toString().trim() ?? '';
    final gender = m['gender']?.toString().trim() ?? '';
    return name.isNotEmpty && gender.isNotEmpty;
  }

  bool get _hasIncompleteMembers => _members.any((m) => !_isMemberComplete(m));

  bool get _isDetailsComplete {
    if (_houseDetails == null) return false;
    final head = _houseDetails!['head_name']?.toString().trim() ?? '';
    final house = _houseDetails!['house_name']?.toString().trim() ?? '';
    final phone = _houseDetails!['phone_number']?.toString().trim() ?? '';
    return head.isNotEmpty && house.isNotEmpty && phone.isNotEmpty;
  }

  bool get _canSubmit =>
      _isDraft &&
      _isDetailsComplete &&
      _members.isNotEmpty &&
      !_hasIncompleteMembers;

  Future<void> _submitHousehold() async {
    if (_submitting) return;

    // 1. Validate house details existence & completeness
    if (_houseDetails == null) {
      _showSnack(
        'Please complete and save your House Details before submitting.',
        isError: true,
      );
      return;
    }

    final headName = _houseDetails!['head_name']?.toString().trim() ?? '';
    final houseName = _houseDetails!['house_name']?.toString().trim() ?? '';
    final phone = _houseDetails!['phone_number']?.toString().trim() ?? '';

    if (headName.isEmpty || houseName.isEmpty || phone.isEmpty) {
      _showSnack(
        'House name, head of family name, and contact phone are required before submitting.',
        isError: true,
      );
      return;
    }

    // 2. Validate at least 1 complete family member
    if (_members.isEmpty) {
      _showSnack(
        'Please add at least one family member before submitting.',
        isError: true,
      );
      return;
    }

    if (_hasIncompleteMembers) {
      _showSnack(
        'Please complete Full Name and Gender for all family members before submitting.',
        isError: true,
      );
      return;
    }

    // 3. Confirmation dialog
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        titlePadding: const EdgeInsets.fromLTRB(22, 22, 22, 8),
        contentPadding: const EdgeInsets.fromLTRB(22, 6, 22, 18),
        actionsPadding: const EdgeInsets.fromLTRB(22, 0, 22, 18),
        title: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: const Color(0xFFE8F5E9),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(
                Icons.check_circle_outline_rounded,
                color: _green,
                size: 21,
              ),
            ),
            const SizedBox(width: 12),
            const Expanded(
              child: Text(
                'Submit Household Details?',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF111827),
                ),
              ),
            ),
          ],
        ),
        content: const Text(
          'Have you added all the members of your household? Once submitted, your information will be sent to the Mahall Committee.\n\n'
          'Are you ready to submit?',
          style: TextStyle(
            fontSize: 13.5,
            color: Color(0xFF4B5563),
            height: 1.45,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            style: TextButton.styleFrom(
              foregroundColor: const Color(0xFF6B7280),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(30),
              ),
            ),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: _green,
              foregroundColor: Colors.white,
              elevation: 0,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 11),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(30),
              ),
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text(
              'Submit Now',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    setState(() => _submitting = true);
    try {
      dynamic res;
      if (MembersListPage.testSubmitHandler != null) {
        res = await MembersListPage.testSubmitHandler!(widget.houseId);
      } else {
        res = await Supabase.instance.client.rpc(
          'submit_household_for_approval',
          params: {'p_house_id': widget.houseId},
        );
      }

      final isSuccess = res is Map && res['success'] == true;
      if (!isSuccess) {
        final errMsg = (res is Map && res['message'] is String)
            ? res['message'] as String
            : 'Submission was not accepted by the server. Please check your details and try again.';
        if (!mounted) return;
        _showSnack(errMsg, isError: true);
        return;
      }

      if (!mounted) return;
      setState(() {
        _houseStatus = 'pending';
      });
      _showSnack(
        'Your household details have been submitted successfully. Thank you!',
        isError: false,
      );
      await _fetchHouseInfo();
    } catch (e) {
      debugPrint('MembersListPage submit error: $e');
      if (!mounted) return;
      _showSnack(
        'Submission failed: ${e.toString().replaceFirst('Exception: ', '').replaceFirst('PostgrestException: ', '')}',
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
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
    final rawName = member['full_name']?.toString().trim() ?? '';
    final name = rawName.isNotEmpty ? rawName : 'this incomplete member';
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
            const Expanded(
              child: Text(
                'Delete Member',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF111827),
                ),
              ),
            ),
          ],
        ),
        content: Text(
          'Are you sure you want to delete "$name"?',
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
    try {
      await Supabase.instance.client
          .from('members')
          .delete()
          .eq('id', member['id']);
      if (!mounted) return;
      _showSnack('Member deleted successfully', isError: false);
      _fetchMembers();
    } catch (e) {
      debugPrint('Delete member error: $e');
      if (!mounted) return;
      _showSnack('Error deleting member: $e', isError: true);
    }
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
            if (_canSubmit) ...[
              SizedBox(
                width: double.infinity,
                height: 52,
                child: Tooltip(
                  message: 'Finish & Submit',
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _green,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(30),
                      ),
                    ),
                    onPressed: _submitting ? null : _submitHousehold,
                    icon: _submitting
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
                            size: 20,
                          ),
                    label: Text(
                      _submitting ? 'Submitting…' : 'Finish & Submit',
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
            ] else if (_isDraft && _hasIncompleteMembers) ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  vertical: 12,
                  horizontal: 14,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFFBEB),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: const Color(0xFFFDE68A),
                    width: 1.2,
                  ),
                ),
                child: const Row(
                  children: [
                    Icon(
                      Icons.info_outline_rounded,
                      color: Color(0xFFB45309),
                      size: 18,
                    ),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Complete Full Name and Gender for all incomplete members before Finish & Submit.',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFFB45309),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
            ] else if (!_isDraft) ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  vertical: 12,
                  horizontal: 14,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFF0FDF4),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: const Color(0xFFBBF7D0),
                    width: 1.2,
                  ),
                ),
                child: const Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.check_circle_outline_rounded,
                      color: _green,
                      size: 18,
                    ),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Your household details have been submitted successfully. Thank you!',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: _green,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
            ],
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
                  onPressed: () async {
                    final added = await Navigator.of(context).push<bool>(
                      MaterialPageRoute(
                        builder: (_) => MemberFormPage(houseId: widget.houseId),
                      ),
                    );
                    if (added == true) _loadAll();
                  },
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
          const SizedBox(height: 28),
          SizedBox(
            height: 52,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: _green,
                foregroundColor: Colors.white,
                elevation: 0,
                padding: const EdgeInsets.symmetric(horizontal: 24),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(30),
                ),
              ),
              onPressed: () async {
                final added = await Navigator.of(context).push<bool>(
                  MaterialPageRoute(
                    builder: (_) => MemberFormPage(houseId: widget.houseId),
                  ),
                );
                if (added == true) _loadAll();
              },
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text(
                'Add Family Members',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMembersList() {
    return RefreshIndicator(
      color: _green,
      onRefresh: _loadAll,
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
        itemCount: _members.length + 1,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (context, index) {
          if (index == 0) {
            // Count summary header
            return Padding(
              padding: const EdgeInsets.only(bottom: 4, left: 4),
              child: Row(
                children: [
                  const Icon(Icons.people_alt_rounded, size: 16, color: _green),
                  const SizedBox(width: 6),
                  Text(
                    '${_members.length} Member${_members.length == 1 ? '' : 's'} Registered',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF4B5563),
                    ),
                  ),
                ],
              ),
            );
          }

          final m = _members[index - 1];
          final tags = _memberTags(m);
          final isFemale = m['gender'] == 'Female';
          final isComplete = _isMemberComplete(m);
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
                          const Text(
                            'Full name or gender missing — tap Edit to complete',
                            style: TextStyle(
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
                      onPressed: () async {
                        final updated = await Navigator.of(context).push<bool>(
                          MaterialPageRoute(
                            builder: (_) => MemberFormPage(
                              houseId: widget.houseId,
                              existingMember: m,
                            ),
                          ),
                        );
                        if (updated == true) _fetchMembers();
                      },
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    decoration: BoxDecoration(
                      color: const Color(0xFFFEF2F2),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: IconButton(
                      icon: const Icon(Icons.delete_outline_rounded, size: 19),
                      color: const Color(0xFFEF4444),
                      tooltip: 'Delete Member',
                      splashRadius: 20,
                      onPressed: () => _deleteMember(m),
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
