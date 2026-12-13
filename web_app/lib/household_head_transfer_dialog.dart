import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Validated parameters collected from the user before calling the atomic
/// Household Head designation/transfer RPC or Edge Function action.
class HouseholdHeadTransferInput {
  const HouseholdHeadTransferInput({
    required this.newHeadMemberId,
    required this.newHeadFullName,
    this.previousHeadMemberId,
    this.previousHeadNewRelation,
    this.transferReason,
  });

  final String newHeadMemberId;
  final String newHeadFullName;
  final String? previousHeadMemberId;
  final String? previousHeadNewRelation;
  final String? transferReason;
}

enum HouseholdHeadRecordState {
  headless,
  singleHead,
  singleLegacyHea,
  ambiguousLegacyHea,
  headWithLegacyHea,
  multipleHeads,
}

class HouseholdHeadAnalysis {
  const HouseholdHeadAnalysis({
    required this.state,
    required this.canonicalHeads,
    required this.legacyHeaMembers,
  });

  final HouseholdHeadRecordState state;
  final List<Map<String, dynamic>> canonicalHeads;
  final List<Map<String, dynamic>> legacyHeaMembers;

  Map<String, dynamic>? get singleHead =>
      state == HouseholdHeadRecordState.singleHead ? canonicalHeads.first : null;

  Map<String, dynamic>? get singleLegacyHea =>
      canonicalHeads.isEmpty && legacyHeaMembers.length == 1
          ? legacyHeaMembers.first
          : null;

  bool get isAmbiguous =>
      state == HouseholdHeadRecordState.multipleHeads ||
      state == HouseholdHeadRecordState.ambiguousLegacyHea ||
      state == HouseholdHeadRecordState.headWithLegacyHea;
}

bool isLegacyHeaMemberRecord(Map<String, dynamic> member) =>
    (member['relation']?.toString().trim().toLowerCase() ?? '') == 'hea';

HouseholdHeadAnalysis analyzeHouseholdHeadRecords(
  List<Map<String, dynamic>> members,
) {
  final canonicalHeads = <Map<String, dynamic>>[];
  final legacyHeaMembers = <Map<String, dynamic>>[];
  for (final member in members) {
    if (isHeadMemberRecord(member)) {
      canonicalHeads.add(member);
    } else if (isLegacyHeaMemberRecord(member)) {
      legacyHeaMembers.add(member);
    }
  }
  final HouseholdHeadRecordState state;
  if (canonicalHeads.length > 1) {
    state = HouseholdHeadRecordState.multipleHeads;
  } else if (canonicalHeads.length == 1 && legacyHeaMembers.isNotEmpty) {
    state = HouseholdHeadRecordState.headWithLegacyHea;
  } else if (canonicalHeads.length == 1) {
    state = HouseholdHeadRecordState.singleHead;
  } else if (legacyHeaMembers.length > 1) {
    state = HouseholdHeadRecordState.ambiguousLegacyHea;
  } else if (legacyHeaMembers.length == 1) {
    state = HouseholdHeadRecordState.singleLegacyHea;
  } else {
    state = HouseholdHeadRecordState.headless;
  }
  return HouseholdHeadAnalysis(
    state: state,
    canonicalHeads: canonicalHeads,
    legacyHeaMembers: legacyHeaMembers,
  );
}

const List<String> headTransferRelationOptions = [
  'Father',
  'Mother',
  'Spouse',
  'Son',
  'Daughter',
  'Brother',
  'Sister',
  'Other',
];

const List<String> memberRelationDropdownOptions = [
  'Head',
  'Father',
  'Mother',
  'Spouse',
  'Son',
  'Daughter',
  'Brother',
  'Sister',
  'Other',
];

/// Maps any stored member relation string to its preset dropdown option and
/// conditional `'Other'` text case-insensitively. Unknown/legacy values (such
/// as `'Grandfather'`, `'Late'`, or `'hea'`) preserve cleanly under `'Other'`.
({String? selectedOption, String customOtherText})
resolveMemberRelationDropdownState(dynamic rawRelation) {
  final trimmed = rawRelation?.toString().trim() ?? '';
  if (trimmed.isEmpty) {
    return (selectedOption: null, customOtherText: '');
  }
  final lower = trimmed.toLowerCase();
  for (final option in memberRelationDropdownOptions) {
    if (option != 'Other' && option.toLowerCase() == lower) {
      return (selectedOption: option, customOtherText: '');
    }
  }
  return (selectedOption: 'Other', customOtherText: trimmed);
}

/// Validates the custom `'Specify Relationship *'` field when `'Other'` is
/// selected in member forms.
String? validateCustomMemberRelation(String? rawRelation) {
  final trimmed = rawRelation?.trim() ?? '';
  if (trimmed.isEmpty) {
    return 'Please specify the relationship.';
  }
  if (trimmed.length > 80) {
    return 'Relationship must not exceed 80 characters.';
  }
  final lower = trimmed.toLowerCase();
  if (lower == 'head') {
    return 'Select "Head" from the Relation to Head dropdown above instead.';
  }
  if (lower == 'hea') {
    return 'Relationship cannot be incomplete "hea". Enter a full family relationship.';
  }
  return null;
}

const List<String> memberEducationDropdownOptions = [
  'KG',
  'LP',
  'UP',
  'HS',
  'HSS',
  'Diploma',
  'Degree',
  'PG',
  'Others',
  'NIL',
];

const List<String> memberEducationStatusOptions = [
  'Currently Studying',
  'Completed / Passed Out',
];

bool isEducationStatusEligible(String? rawEducation) {
  final trimmed = rawEducation?.trim() ?? '';
  return trimmed.isNotEmpty && trimmed.toLowerCase() != 'nil';
}

bool doesEducationSupportDetails(String? selectedEducation) {
  final trimmed = selectedEducation?.trim() ?? '';
  return trimmed.isNotEmpty && trimmed.toLowerCase() != 'nil';
}

bool isEducationDetailsRequired(String? selectedEducation) =>
    (selectedEducation?.trim().toLowerCase() ?? '') == 'others';

String educationDetailsHintText(String? selectedEducation) {
  switch (selectedEducation?.trim().toLowerCase()) {
    case 'kg':
      return 'e.g. PreKG, LKG, UKG';
    case 'lp':
      return 'e.g. Class 1, 2, 3, 4';
    case 'up':
      return 'e.g. Class 5, 6, 7';
    case 'hs':
      return 'e.g. Class 8, 9, 10';
    case 'hss':
      return 'e.g. Plus One, Plus Two (Science/Commerce)';
    case 'diploma':
      return 'e.g. Polytechnic, ITI';
    case 'degree':
      return 'e.g. BBA, BCom, BCA, BSc';
    case 'pg':
      return 'e.g. MBA, MCom, MCA, MSc';
    case 'others':
      return 'e.g. SSLC, B.Tech, ITI';
    default:
      return 'Specify class or course';
  }
}

/// Maps any stored `(education, education_details)` pair into the preset
/// dropdown option and specification text box. Legacy free-text `education`
/// values (e.g. `'SSLC'`, `'B.Com'`, `'B.Tech'`) with blank `education_details`
/// map cleanly into `('Others', legacyEducation)`.
({String? selectedOption, String detailsText}) resolveMemberEducationState(
  dynamic rawEducation, [
  dynamic rawEducationDetails,
]) {
  final eduTrimmed = rawEducation?.toString().trim() ?? '';
  final detailsTrimmed = rawEducationDetails?.toString().trim() ?? '';
  if (eduTrimmed.isEmpty) {
    return (selectedOption: null, detailsText: '');
  }
  final lower = eduTrimmed.toLowerCase();
  for (final option in memberEducationDropdownOptions) {
    if (option.toLowerCase() == lower) {
      if (option == 'NIL') {
        return (selectedOption: 'NIL', detailsText: '');
      }
      return (selectedOption: option, detailsText: detailsTrimmed);
    }
  }
  return (
    selectedOption: 'Others',
    detailsText: detailsTrimmed.isNotEmpty ? detailsTrimmed : eduTrimmed,
  );
}

/// Maps any stored member education string to its preset dropdown option and
/// conditional `'Other'`/`'Others'` text case-insensitively. Legacy free-text
/// values (such as `'B.Tech'`, `'B.Com'`, `'SSLC'`) preserve cleanly under
/// `'Others'`.
({String? selectedOption, String customOtherText})
resolveMemberEducationDropdownState(dynamic rawEducation) {
  final state = resolveMemberEducationState(rawEducation, null);
  return (
    selectedOption: state.selectedOption,
    customOtherText: state.selectedOption == 'Others' ? state.detailsText : '',
  );
}

String? resolveMemberEducationStatusValue(dynamic rawStatus) {
  final trimmed = rawStatus?.toString().trim() ?? '';
  if (trimmed.isEmpty) return null;
  final lower = trimmed.toLowerCase();
  for (final option in memberEducationStatusOptions) {
    if (option.toLowerCase() == lower) {
      return option;
    }
  }
  return null;
}

/// Validates the `'Specify Education / Course *'` or `'Specify Class / Course'`
/// field when `'Education'` is non-NIL.
String? validateMemberEducationDetails(
  String? rawDetails, {
  required String? selectedEducation,
}) {
  final trimmed = rawDetails?.trim() ?? '';
  if (isEducationDetailsRequired(selectedEducation)) {
    if (trimmed.isEmpty) {
      return 'Please specify education or course.';
    }
    if (trimmed.toLowerCase() == 'nil') {
      return 'Select "NIL" from the Education dropdown above instead.';
    }
  }
  if (trimmed.length > 100) {
    return 'Class or course must not exceed 100 characters.';
  }
  return null;
}

/// Validates the custom `'Specify Education *'` field when `'Others'` is
/// selected in member forms.
String? validateCustomMemberEducation(String? rawEducation) =>
    validateMemberEducationDetails(rawEducation, selectedEducation: 'Others');

const List<String> memberOccupationDropdownOptions = [
  'Coolie',
  'Abroad',
  'Government',
  'Semi-Government',
  'Business',
  'Private',
  'Others',
  'NIL',
];

bool isOccupationHiddenForEducationStatus(String? status) =>
    (status?.trim().toLowerCase() ?? '') == 'currently studying';

bool doesOccupationSupportDetails(String? option) {
  final trimmed = option?.trim() ?? '';
  return trimmed.isNotEmpty && trimmed.toLowerCase() != 'nil';
}

bool isOccupationDetailsRequired(String? option) =>
    (option?.trim().toLowerCase() ?? '') == 'others';

String occupationDetailsHintText(String? option) {
  switch (option?.trim().toLowerCase()) {
    case 'coolie':
      return 'e.g. Construction, Masonry, Daily Wage';
    case 'abroad':
      return 'e.g. Driver in UAE, Technician in Saudi';
    case 'government':
      return 'e.g. Clerk, Teacher, Police';
    case 'semi-government':
      return 'e.g. KSEB, KSRTC, Aided School, Co-op Bank';
    case 'business':
      return 'e.g. Grocery Shop, Textiles, Contracting';
    case 'private':
      return 'e.g. Accountant, Software Engineer, Sales';
    case 'others':
      return 'e.g. Farmer, Homemaker, Retired';
    default:
      return 'Specify job or occupation';
  }
}

/// Maps any stored `(occupation, occupation_details)` pair into the preset
/// dropdown option and specification text box. Legacy free-text `occupation`
/// values (e.g. `'Teacher'`, `'Farmer'`, `'Retired'`) with blank
/// `occupation_details` map cleanly into `('Others', legacyOccupation)`.
({String? selectedOption, String detailsText}) resolveMemberOccupationState({
  dynamic occupation,
  dynamic occupationDetails,
}) {
  final occTrimmed = occupation?.toString().trim() ?? '';
  final detailsTrimmed = occupationDetails?.toString().trim() ?? '';
  if (occTrimmed.isEmpty) {
    return (selectedOption: null, detailsText: '');
  }
  final lower = occTrimmed.toLowerCase();
  for (final option in memberOccupationDropdownOptions) {
    if (option.toLowerCase() == lower) {
      if (option == 'NIL') {
        return (selectedOption: 'NIL', detailsText: '');
      }
      return (selectedOption: option, detailsText: detailsTrimmed);
    }
  }
  return (
    selectedOption: 'Others',
    detailsText: detailsTrimmed.isNotEmpty ? detailsTrimmed : occTrimmed,
  );
}

/// Validates `'Specify Occupation *'` or `'Specify Job / Occupation'` when
/// `'Occupation'` is visible and non-NIL.
String? validateMemberOccupationDetails(
  String? rawDetails, {
  required String? selectedOccupation,
}) {
  final trimmed = rawDetails?.trim() ?? '';
  if (isOccupationDetailsRequired(selectedOccupation)) {
    if (trimmed.isEmpty) {
      return 'Please specify occupation.';
    }
    if (trimmed.toLowerCase() == 'nil') {
      return 'Select "NIL" from the Occupation dropdown above instead.';
    }
  }
  if (trimmed.length > 100) {
    return 'Job or occupation details must not exceed 100 characters.';
  }
  return null;
}

const Set<String> _validHeadTransferGenders = {'Male', 'Female', 'Other'};

int? parseHeadTransferPositiveRowVersion(dynamic value) {
  if (value is int) return value >= 1 ? value : null;
  if (value is num) {
    if (value != value.truncateToDouble()) return null;
    final asInt = value.toInt();
    return asInt >= 1 ? asInt : null;
  }
  if (value is String) {
    final parsed = int.tryParse(value.trim());
    return (parsed != null && parsed >= 1) ? parsed : null;
  }
  return null;
}

bool isHeadMemberRecord(Map<String, dynamic> member) =>
    (member['relation']?.toString().trim().toLowerCase() ?? '') == 'head';

/// Validates whether a non-Head household member satisfies existing Head
/// completeness rules (non-blank name, valid gender, and positive row_version).
String? successorEligibilityIssue(
  Map<String, dynamic> member, {
  required String currentHeadId,
}) {
  final id = member['id']?.toString().trim() ?? '';
  if (id.isEmpty) {
    return 'Save this member record before selecting as Head.';
  }
  if (id == currentHeadId || isHeadMemberRecord(member)) {
    return 'Already designated as Household Head.';
  }
  final name = member['full_name']?.toString().trim() ?? '';
  if (name.isEmpty) {
    return 'Add Full Name before selecting as Household Head.';
  }
  if (name.length > 150) {
    return 'Full Name must not exceed 150 characters.';
  }
  final gender = member['gender']?.toString().trim() ?? '';
  if (!_validHeadTransferGenders.contains(gender)) {
    return 'Set Gender (Male, Female, or Other) before selecting as Household Head.';
  }
  if (parseHeadTransferPositiveRowVersion(member['row_version']) == null) {
    return 'Refresh member version metadata before selecting.';
  }
  return null;
}

String? validatePreviousHeadNewRelation(String? rawRelation) {
  final trimmed = rawRelation?.trim() ?? '';
  if (trimmed.isEmpty) {
    return 'Select or enter a relationship for the outgoing Head.';
  }
  if (trimmed.length > 80) {
    return 'Relationship must not exceed 80 characters.';
  }
  if (trimmed.toLowerCase() == 'head') {
    return 'Relationship cannot be Head.';
  }
  if (trimmed.toLowerCase() == 'hea') {
    return 'Relationship cannot be incomplete "hea". Enter a full family relationship.';
  }
  return null;
}

bool isHeadTransferWardConflictMessage(String lower) =>
    lower.contains('stored household ward') ||
    lower.contains('official house ward') ||
    lower.contains('submitted ward');

bool isHeadTransferLocalityConflictMessage(String lower) =>
    lower.contains('stored household locality') ||
    lower.contains('official house locality') ||
    lower.contains('submitted locality');

String safeResidentTransferErrorMessage(Object error) {
  if (error is PostgrestException) {
    final code = error.code?.trim().toUpperCase() ?? '';
    final lower = error.message.toLowerCase();
    if (code == '40001') {
      return 'Household or member records changed elsewhere. Latest household details have been refreshed — please try again.';
    }
    if (code == '40P01') {
      return 'Temporary database contention occurred. Please try again.';
    }
    if (code == '42501') {
      return 'Only the registered owner of this household can change the Household Head.';
    }
    if (code == 'P0002') {
      return 'Selected household or member record was not found. Refreshed latest data.';
    }
    if (code == '23505') {
      if (lower.contains('already exists')) {
        return 'A Household Head already exists for this household. Refreshed latest household details — please try again.';
      }
      return 'Multiple Household Head records exist for this household. Please contact staff.';
    }
    if (code == '23514') {
      return 'Household Head change could not satisfy household completeness rules. Verify member and House Details and try again.';
    }
    if (code == 'P0004' || code == 'P0001') {
      if (lower.contains('has both a household head') ||
          lower.contains('both a household head and unresolved')) {
        return 'This household has both a Household Head and unresolved incomplete "hea" relationship(s). Update the "hea" member relationship in Edit Member before changing Household Head.';
      }
      if (lower.contains('ambiguous') || lower.contains('multiple members have')) {
        return 'Multiple members have incomplete "hea" relationships in this household. Update those members in Edit Member before setting the Household Head.';
      }
      if (lower.contains('legacy incomplete head ("hea")')) {
        return 'An existing member has an incomplete "hea" relationship. Choose their new family relationship or set that member directly as Household Head.';
      }
      if (isHeadTransferWardConflictMessage(lower)) {
        return 'Stored household ward conflicts with the official house assignment. Reconcile House Details before changing Household Head.';
      }
      if (isHeadTransferLocalityConflictMessage(lower)) {
        return 'Stored household locality conflicts with the official house assignment. Reconcile House Details before changing Household Head.';
      }
      if (lower.contains('date of birth') ||
          lower.contains('invalid age') ||
          lower.contains('age must be')) {
        return 'The current Household Head or selected successor has an invalid age or date of birth. Update that member via Edit Member before changing Household Head.';
      }
      if (lower.contains('status and approval') ||
          lower.contains('inconsistent')) {
        return 'Household status and approval state are inconsistent. Refresh or contact staff before changing Household Head.';
      }
      if (lower.contains('exactly one household details')) {
        return 'Multiple household details records exist for this household. Please contact staff before changing Household Head.';
      }
      if (lower.contains('gender')) {
        return 'Selected successor must have a valid gender (Male, Female, or Other).';
      }
      if (lower.contains('full name')) {
        return 'Selected successor must have a Full Name before becoming Household Head.';
      }
      if (lower.contains('no current household head')) {
        return 'No current Household Head record exists for this household.';
      }
      if (lower.contains('current household status') ||
          lower.contains('not allowed')) {
        return 'Household Head change is only allowed for Incomplete, Pending review, or Approved households.';
      }
      if (code == 'P0004') {
        return 'Household Head transfer could not be completed in the current household state.';
      }
      return 'Could not change Household Head. Please try again.';
    }
    if (code == '22023') {
      if (lower.contains('relationship cannot be head')) {
        return 'Previous Household Head relationship cannot be Head.';
      }
      if (lower.contains('incomplete value "hea"') ||
          lower.contains('incomplete relationship "hea"') ||
          (lower.contains('"hea"') && lower.contains('relationship'))) {
        return 'Previous Household Head relationship cannot be incomplete value "hea". Enter a full family relationship.';
      }
      if (lower.contains('different member') ||
          lower.contains('already the current')) {
        return 'Select a different household member to become the new Household Head.';
      }
      return 'Please check the selected member and relationship details.';
    }
    return 'Could not change Household Head. Please try again.';
  }
  final raw = error.toString().replaceFirst('Exception: ', '').toLowerCase();
  if (raw.contains('changed elsewhere') ||
      raw.contains('concurrent') ||
      raw.contains('modified by someone else')) {
    return 'Household or member records changed elsewhere. Latest household details have been refreshed — please try again.';
  }
  return 'Could not change Household Head. Please try again.';
}

bool isResidentTransferVersionConflict(Object error) {
  if (error is PostgrestException) {
    final code = error.code?.trim().toUpperCase() ?? '';
    if (code == '40001' ||
        code == 'P0002' ||
        code == '23505' ||
        code == '23514') {
      return true;
    }
    final lower = error.message.toLowerCase();
    if (code == 'P0004') {
      return isHeadTransferWardConflictMessage(lower) ||
          isHeadTransferLocalityConflictMessage(lower) ||
          lower.contains('has both a household head') ||
          lower.contains('both a household head and unresolved') ||
          lower.contains('ambiguous') ||
          lower.contains('multiple members have') ||
          lower.contains('legacy incomplete head') ||
          lower.contains('status and approval') ||
          lower.contains('inconsistent') ||
          lower.contains('current household status') ||
          lower.contains('not allowed') ||
          lower.contains('no current household head') ||
          lower.contains('exactly one household details') ||
          lower.contains('gender') ||
          lower.contains('full name');
    }
    if (code == 'P0001') {
      return isHeadTransferWardConflictMessage(lower) ||
          isHeadTransferLocalityConflictMessage(lower);
    }
    return false;
  }
  final lower = error.toString().toLowerCase();
  return lower.contains('40001') ||
      lower.contains('changed elsewhere') ||
      lower.contains('concurrent') ||
      lower.contains('modified by someone else');
}

/// Non-blocking reminder shown after a successful transfer when other ordinary
/// household members exist whose stored relations may still reflect the former Head.
Widget buildPostTransferRelationReviewBanner({
  required VoidCallback onDismiss,
  required String message,
}) {
  return Container(
    key: const ValueKey('post_transfer_relation_review_banner'),
    margin: const EdgeInsets.only(bottom: 12),
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    decoration: BoxDecoration(
      color: const Color(0xFFFFFBEB),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: const Color(0xFFFDE68A), width: 1.2),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(
          Icons.info_outline_rounded,
          color: Color(0xFFB45309),
          size: 19,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            message,
            style: const TextStyle(
              fontSize: 12.5,
              height: 1.35,
              fontWeight: FontWeight.w500,
              color: Color(0xFF92400E),
            ),
          ),
        ),
        TextButton(
          key: const ValueKey('dismiss_relation_review_banner_button'),
          onPressed: onDismiss,
          style: TextButton.styleFrom(
            foregroundColor: const Color(0xFF92400E),
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 8),
          ),
          child: const Text('Dismiss'),
        ),
      ],
    ),
  );
}

Future<HouseholdHeadTransferInput?> showFirstHouseholdHeadDialog({
  required BuildContext context,
  required List<Map<String, dynamic>> members,
  Map<String, dynamic>? preselectedMember,
  String? detailsHeadName,
  bool isNormalizingLegacyHea = false,
}) {
  return showDialog<HouseholdHeadTransferInput>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => _FirstHouseholdHeadDialog(
      members: members,
      preselectedMember: preselectedMember,
      detailsHeadName: detailsHeadName,
      isNormalizingLegacyHea: isNormalizingLegacyHea,
    ),
  );
}

class _FirstHouseholdHeadDialog extends StatefulWidget {
  const _FirstHouseholdHeadDialog({
    required this.members,
    this.preselectedMember,
    this.detailsHeadName,
    this.isNormalizingLegacyHea = false,
  });

  final List<Map<String, dynamic>> members;
  final Map<String, dynamic>? preselectedMember;
  final String? detailsHeadName;
  final bool isNormalizingLegacyHea;

  @override
  State<_FirstHouseholdHeadDialog> createState() =>
      _FirstHouseholdHeadDialogState();
}

class _FirstHouseholdHeadDialogState extends State<_FirstHouseholdHeadDialog> {
  static const _green = Color(0xFF2E7D32);

  final _reasonController = TextEditingController();
  String? _selectedMemberId;
  String? _selectionError;

  @override
  void initState() {
    super.initState();
    final pre = widget.preselectedMember?['id']?.toString().trim() ?? '';
    if (pre.isNotEmpty) {
      _selectedMemberId = pre;
    }
  }

  @override
  void dispose() {
    _reasonController.dispose();
    super.dispose();
  }

  Map<String, dynamic>? get _selectedMember {
    final targetId = _selectedMemberId;
    if (targetId == null) return null;
    for (final m in widget.members) {
      if ((m['id']?.toString().trim() ?? '') == targetId) return m;
    }
    return widget.preselectedMember;
  }

  void _confirm() {
    final selected = _selectedMember;
    final issue = selected == null
        ? 'Select a household member to set as Household Head.'
        : successorEligibilityIssue(selected, currentHeadId: '');
    if (issue != null || selected == null) {
      setState(() => _selectionError = issue);
      return;
    }
    final name = selected['full_name']?.toString().trim() ?? '';
    final reason = _reasonController.text.trim();
    Navigator.of(context).pop(
      HouseholdHeadTransferInput(
        newHeadMemberId: selected['id'].toString().trim(),
        newHeadFullName: name,
        previousHeadMemberId: null,
        previousHeadNewRelation: null,
        transferReason: reason.isEmpty ? null : reason,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final preselected = widget.preselectedMember;
    final selected = _selectedMember;
    final selectedName = selected?['full_name']?.toString().trim() ?? '';
    final cleanDetailsHead = widget.detailsHeadName?.trim() ?? '';
    final differsFromDetails = cleanDetailsHead.isNotEmpty &&
        selectedName.isNotEmpty &&
        cleanDetailsHead.toLowerCase() != selectedName.toLowerCase();

    return AlertDialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Text(
        preselected != null
            ? 'Set $selectedName as Household Head?'
            : 'Set Household Head',
      ),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (preselected == null) ...[
                const Text(
                  'Select a family member to designate as Household Head *',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF111827),
                  ),
                ),
                const SizedBox(height: 8),
                ...widget.members.map((member) {
                  final id = member['id']?.toString().trim() ?? '';
                  final issue = successorEligibilityIssue(
                    member,
                    currentHeadId: '',
                  );
                  final eligible = issue == null;
                  final name = member['full_name']?.toString().trim() ?? '';
                  final displayName = name.isNotEmpty ? name : 'Unnamed Member';
                  final isSelected = eligible && _selectedMemberId == id;
                  return Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    decoration: BoxDecoration(
                      color: isSelected
                          ? const Color(0xFFF0FDF4)
                          : (eligible ? Colors.white : const Color(0xFFF9FAFB)),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: isSelected
                            ? _green
                            : const Color(0xFFE5E7EB),
                        width: isSelected ? 1.4 : 1,
                      ),
                    ),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: eligible
                          ? () => setState(() {
                              _selectedMemberId = id;
                              _selectionError = null;
                            })
                          : null,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              isSelected
                                  ? Icons.radio_button_checked_rounded
                                  : Icons.radio_button_off_rounded,
                              size: 20,
                              color: isSelected
                                  ? _green
                                  : const Color(0xFF6B7280),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    displayName,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      color: eligible
                                          ? const Color(0xFF111827)
                                          : const Color(0xFF9CA3AF),
                                    ),
                                  ),
                                  if (issue != null)
                                    Text(
                                      issue,
                                      style: const TextStyle(
                                        fontSize: 11.5,
                                        color: Color(0xFFB45309),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }),
                if (_selectionError != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    _selectionError!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFFC62828),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                const SizedBox(height: 10),
              ],
              if (widget.isNormalizingLegacyHea)
                Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE8F5E9),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Text(
                    'Updates this member\'s incomplete "hea" relationship to Household Head.',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: Color(0xFF1B5E20),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              Text(
                '• Updates ${selectedName.isEmpty ? 'this member' : selectedName}\'s existing record to Household Head without creating a duplicate member.\n'
                '• Synchronizes House Details Head Name${differsFromDetails ? ' (replacing "$cleanDetailsHead")' : ''}.\n'
                '• Preserves the expected member count.',
                style: const TextStyle(
                  fontSize: 13,
                  height: 1.4,
                  color: Color(0xFF374151),
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                key: const ValueKey('first_head_reason_field'),
                controller: _reasonController,
                maxLength: 300,
                maxLines: 2,
                minLines: 1,
                decoration: const InputDecoration(
                  labelText: 'Note / Reason (Optional)',
                  hintText: 'e.g. Initial Household Head setup',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(null),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('first_head_confirm_button'),
          style: FilledButton.styleFrom(
            backgroundColor: _green,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(30),
            ),
          ),
          onPressed: _confirm,
          child: const Text('Set as Household Head'),
        ),
      ],
    );
  }
}

Future<HouseholdHeadTransferInput?> showHouseholdHeadTransferDialog({
  required BuildContext context,
  required Map<String, dynamic> currentHead,
  required List<Map<String, dynamic>> members,
  String? preselectedNewHeadMemberId,
  bool isLegacyHeaReplacement = false,
}) {
  return showDialog<HouseholdHeadTransferInput>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => _HouseholdHeadTransferDialog(
      currentHead: currentHead,
      members: members,
      preselectedNewHeadMemberId: preselectedNewHeadMemberId,
      isLegacyHeaReplacement: isLegacyHeaReplacement,
    ),
  );
}

class _HouseholdHeadTransferDialog extends StatefulWidget {
  const _HouseholdHeadTransferDialog({
    required this.currentHead,
    required this.members,
    this.preselectedNewHeadMemberId,
    this.isLegacyHeaReplacement = false,
  });

  final Map<String, dynamic> currentHead;
  final List<Map<String, dynamic>> members;
  final String? preselectedNewHeadMemberId;
  final bool isLegacyHeaReplacement;

  @override
  State<_HouseholdHeadTransferDialog> createState() =>
      _HouseholdHeadTransferDialogState();
}

class _HouseholdHeadTransferDialogState
    extends State<_HouseholdHeadTransferDialog> {
  static const _green = Color(0xFF2E7D32);

  final _formKey = GlobalKey<FormState>();
  final _customRelationController = TextEditingController();
  final _reasonController = TextEditingController();

  String? _selectedNewHeadId;
  String? _selectedRelationOption;
  String? _candidateValidationError;

  String get _currentHeadId => widget.currentHead['id']?.toString().trim() ?? '';

  String get _currentHeadName {
    final name = widget.currentHead['full_name']?.toString().trim() ?? '';
    return name.isNotEmpty ? name : 'Current Household Head';
  }

  List<Map<String, dynamic>> get _candidateMembers => widget.members
      .where((m) => (m['id']?.toString().trim() ?? '') != _currentHeadId)
      .toList();

  @override
  void initState() {
    super.initState();
    final preselected = widget.preselectedNewHeadMemberId?.trim() ?? '';
    if (preselected.isNotEmpty) {
      _selectedNewHeadId = preselected;
    }
  }

  @override
  void dispose() {
    _customRelationController.dispose();
    _reasonController.dispose();
    super.dispose();
  }

  String? get _resolvedRelation {
    if (_selectedRelationOption == null) return null;
    if (_selectedRelationOption == 'Other') {
      final custom = _customRelationController.text.trim();
      return custom.isEmpty ? null : custom;
    }
    return _selectedRelationOption;
  }

  Map<String, dynamic>? get _selectedCandidate {
    final targetId = _selectedNewHeadId;
    if (targetId == null) return null;
    for (final m in _candidateMembers) {
      if (m['id']?.toString().trim() == targetId) return m;
    }
    return null;
  }

  Future<void> _onContinue() async {
    final selected = _selectedCandidate;
    final candidateIssue = selected == null
        ? 'Select a household member to become Household Head.'
        : successorEligibilityIssue(selected, currentHeadId: _currentHeadId);

    setState(() {
      _candidateValidationError = candidateIssue;
    });

    final formValid = _formKey.currentState?.validate() ?? false;
    if (candidateIssue != null || !formValid || selected == null) {
      return;
    }

    final resolvedRel = _resolvedRelation;
    final relError = validatePreviousHeadNewRelation(resolvedRel);
    if (relError != null || resolvedRel == null) {
      return;
    }

    final newHeadName = selected['full_name']?.toString().trim() ?? '';
    final reasonText = _reasonController.text.trim();

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (confirmCtx) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Confirm Household Head Change'),
        content: Text(
          'Make $newHeadName the Household Head?\n\n'
          '• $_currentHeadName will remain in this household with relationship "$resolvedRel" and will not be deleted.\n'
          '• The expected member count will stay unchanged.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(confirmCtx).pop(false),
            child: const Text('Back'),
          ),
          FilledButton(
            key: const ValueKey('transfer_head_confirm_button'),
            style: FilledButton.styleFrom(
              backgroundColor: _green,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(30),
              ),
            ),
            onPressed: () => Navigator.of(confirmCtx).pop(true),
            child: const Text('Confirm Change'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    Navigator.of(context).pop(
      HouseholdHeadTransferInput(
        newHeadMemberId: selected['id'].toString().trim(),
        newHeadFullName: newHeadName,
        previousHeadMemberId: _currentHeadId,
        previousHeadNewRelation: resolvedRel,
        transferReason: reasonText.isEmpty ? null : reasonText,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final candidates = _candidateMembers;
    final hasAnyEligibleCandidate = candidates.any(
      (m) =>
          successorEligibilityIssue(m, currentHeadId: _currentHeadId) == null,
    );

    return AlertDialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: const Text('Change Household Head'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  key: const ValueKey('transfer_head_current_head_box'),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE8F5E9),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.person_outline_rounded,
                        size: 20,
                        color: _green,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.isLegacyHeaReplacement
                                  ? 'Incomplete Legacy Head ("hea") Record'
                                  : 'Current Household Head',
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: _green,
                              ),
                            ),
                            Text(
                              _currentHeadName,
                              style: const TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF1B5E20),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                const Text(
                  'Select New Household Head *',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF111827),
                  ),
                ),
                const SizedBox(height: 6),
                if (candidates.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      'Add another family member to this household before changing the Household Head.',
                      style: TextStyle(fontSize: 13, color: Color(0xFF6B7280)),
                    ),
                  )
                else
                  ...candidates.map((member) {
                    final memberId = member['id']?.toString().trim() ?? '';
                    final issue = successorEligibilityIssue(
                      member,
                      currentHeadId: _currentHeadId,
                    );
                    final eligible = issue == null;
                    final rawName =
                        member['full_name']?.toString().trim() ?? '';
                    final displayName =
                        rawName.isNotEmpty ? rawName : 'Unnamed Member';
                    final gender = member['gender']?.toString().trim() ?? '';
                    final relation =
                        member['relation']?.toString().trim() ?? '';
                    final selected =
                        eligible && _selectedNewHeadId == memberId;

                    final metaParts = <String>[
                      if (gender.isNotEmpty) gender,
                      if (relation.isNotEmpty) relation,
                    ].join(' • ');

                    return Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      decoration: BoxDecoration(
                        color: selected
                            ? const Color(0xFFF0FDF4)
                            : (!eligible
                                  ? const Color(0xFFF9FAFB)
                                  : Colors.white),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: selected
                              ? _green
                              : const Color(0xFFE5E7EB),
                          width: selected ? 1.4 : 1,
                        ),
                      ),
                      child: InkWell(
                        key: ValueKey('transfer_head_candidate_$memberId'),
                        borderRadius: BorderRadius.circular(12),
                        onTap: eligible
                            ? () {
                                setState(() {
                                  _selectedNewHeadId = memberId;
                                  _candidateValidationError = null;
                                });
                              }
                            : null,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          child: Row(
                            children: [
                              Icon(
                                selected
                                    ? Icons.radio_button_checked
                                    : Icons.radio_button_unchecked,
                                size: 20,
                                color: !eligible
                                    ? const Color(0xFFD1D5DB)
                                    : (selected
                                          ? _green
                                          : const Color(0xFF6B7280)),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      displayName,
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: eligible
                                            ? const Color(0xFF111827)
                                            : const Color(0xFF9CA3AF),
                                      ),
                                    ),
                                    if (metaParts.isNotEmpty)
                                      Text(
                                        metaParts,
                                        style: const TextStyle(
                                          fontSize: 12,
                                          color: Color(0xFF6B7280),
                                        ),
                                      ),
                                    if (issue != null)
                                      Text(
                                        issue,
                                        style: const TextStyle(
                                          fontSize: 11.5,
                                          color: Color(0xFFB45309),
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
                    );
                  }),
                if (_candidateValidationError != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    _candidateValidationError!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFFC62828),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  key: const ValueKey('transfer_head_relation_dropdown'),
                  initialValue: _selectedRelationOption,
                  decoration: InputDecoration(
                    labelText: "Relationship of $_currentHeadName to new Head *",
                    helperText:
                        '$_currentHeadName stays in the household with this relationship.',
                    helperMaxLines: 2,
                    border: const OutlineInputBorder(),
                  ),
                  items: headTransferRelationOptions
                      .map(
                        (option) => DropdownMenuItem<String>(
                          value: option,
                          child: Text(option),
                        ),
                      )
                      .toList(),
                  onChanged: hasAnyEligibleCandidate
                      ? (v) {
                          setState(() {
                            _selectedRelationOption = v;
                          });
                        }
                      : null,
                  validator: (v) {
                    if (v == null || v.trim().isEmpty) {
                      return 'Select a relationship for $_currentHeadName.';
                    }
                    return null;
                  },
                ),
                if (_selectedRelationOption == 'Other') ...[
                  const SizedBox(height: 12),
                  TextFormField(
                    key: const ValueKey('transfer_head_custom_relation_field'),
                    controller: _customRelationController,
                    maxLength: 80,
                    decoration: InputDecoration(
                      labelText:
                          'Specify relationship for $_currentHeadName *',
                      hintText: 'e.g. Wife, Husband, Grandfather, Uncle',
                      border: const OutlineInputBorder(),
                    ),
                    validator: (v) {
                      if (_selectedRelationOption != 'Other') return null;
                      return validatePreviousHeadNewRelation(v);
                    },
                  ),
                ],
                const SizedBox(height: 12),
                TextFormField(
                  key: const ValueKey('transfer_head_reason_field'),
                  controller: _reasonController,
                  maxLength: 300,
                  maxLines: 2,
                  minLines: 1,
                  decoration: const InputDecoration(
                    labelText: 'Reason for transfer (Optional)',
                    hintText:
                        'e.g. Head passed away, unable to manage, correction',
                    border: OutlineInputBorder(),
                  ),
                  validator: (v) {
                    if (v != null && v.trim().length > 300) {
                      return 'Reason must not exceed 300 characters.';
                    }
                    return null;
                  },
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(null),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('transfer_head_continue_button'),
          style: FilledButton.styleFrom(
            backgroundColor: _green,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(30),
            ),
          ),
          onPressed: hasAnyEligibleCandidate ? _onContinue : null,
          child: const Text('Continue'),
        ),
      ],
    );
  }
}
