import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'health_conditions_section.dart';
import 'household_head_transfer_dialog.dart';

enum _MemberAutosaveState { idle, pending, saving, saved, error, conflict }

enum _HouseStatusLoadState { loading, confirmed, failed }

/// A single page that handles both ADD and EDIT for a member,
/// with stable-UUID draft creation, debounced/immediate autosave,
/// and optimistic-concurrency `row_version` protection.
///
/// Usage:
///   Add:  MemberFormPage(houseId: '...')
///   Edit: MemberFormPage(houseId: '...', existingMember: memberMap)
class MemberFormPage extends StatefulWidget {
  final String houseId;

  /// Provide the existing member map to switch to edit mode.
  final Map<String, dynamic>? existingMember;

  /// Visible for testing: mock hook for database save.
  @visibleForTesting
  static Future<void> Function(
    Map<String, dynamic> payload, {
    required bool isEdit,
  })?
  testSaveHandler;

  /// Visible for testing: version-aware save hook returning persisted metadata
  /// (`id`, `row_version`, `age`), or `null` on update to simulate a conflict.
  @visibleForTesting
  static Future<Map<String, dynamic>?> Function(
    Map<String, dynamic> payload, {
    required bool isEdit,
    String? recordId,
    int? expectedRowVersion,
  })?
  testVersionedSaveHandler;

  /// Visible for testing: raw `autosave_member` RPC hook exposing exact params
  /// including `p_replace_existing_head`.
  @visibleForTesting
  static Future<Map<String, dynamic>?> Function(
    String functionName,
    Map<String, dynamic> params,
  )?
  testAutosaveRpcHandler;

  /// Visible for testing: mock hook to fetch the latest member row by ID/house.
  @visibleForTesting
  static Future<Map<String, dynamic>?> Function(
    String memberId,
    String houseId,
  )?
  testFetchLatestMemberHandler;

  /// Visible for testing: deterministic UUID provider for new member sessions.
  @visibleForTesting
  static String Function()? testUuidGenerator;

  /// Visible for testing: mock hook for current time in age calculations.
  @visibleForTesting
  static DateTime Function()? testCurrentTimeProvider;

  /// Visible for testing: mock hook for loading initial household status/completeness.
  @visibleForTesting
  static Future<Map<String, dynamic>?> Function(String houseId)?
  testFetchHouseCompletionHandler;

  /// Visible for testing: mock hook for fetching transfer context
  /// (`current_head`, `details_row_version`, optional `member_row_version`).
  @visibleForTesting
  static Future<Map<String, dynamic>?> Function(
    String houseId,
    String memberId,
  )?
  testFetchTransferContextHandler;

  /// Visible for testing: mock hook for resident `transfer_household_head` RPC.
  @visibleForTesting
  static Future<Map<String, dynamic>> Function({
    required String houseId,
    required String? previousHeadMemberId,
    required String newHeadMemberId,
    required String? previousHeadNewRelation,
    required int? expectedPreviousHeadRowVersion,
    required int expectedNewHeadRowVersion,
    required int? expectedDetailsRowVersion,
    String? transferReason,
  })?
  testTransferHeadHandler;

  final String? initialHouseStatus;
  final bool isAddingHead;
  final String? initialHeadName;
  final bool? initialHouseHasHead;
  final String? existingHeadName;

  const MemberFormPage({
    super.key,
    required this.houseId,
    this.existingMember,
    this.initialHouseStatus,
    this.isAddingHead = false,
    this.initialHeadName,
    this.initialHouseHasHead,
    this.existingHeadName,
  });

  @override
  State<MemberFormPage> createState() => _MemberFormPageState();
}

class _MemberFormPageState extends State<MemberFormPage> {
  static const Duration _autosaveDebounceDuration = Duration(milliseconds: 700);
  static const String _memberSelectColumns =
      'id, house_id, full_name, gender, date_of_birth, age, relation, '
      'marital_status, unmarried_after_30, education, education_details, education_status, occupation, occupation_details, madrasa_education, disease, '
      'is_bedridden, has_cancer, has_kidney_disease, has_serious_illness, '
      'has_disability_over_40_percent, has_other_health_condition, '
      'other_health_condition_details, is_orphan_under_18, blood_group, '
      'interested_in_blood_donation, wants_competitive_exam_training, '
      'remarks, row_version, updated_at';

  static const List<String> _mutableFieldKeys = [
    'full_name',
    'gender',
    'date_of_birth',
    'age',
    'relation',
    'marital_status',
    'unmarried_after_30',
    'education',
    'education_details',
    'education_status',
    'occupation',
    'occupation_details',
    'madrasa_education',
    'is_bedridden',
    'has_cancer',
    'has_kidney_disease',
    'has_serious_illness',
    'has_disability_over_40_percent',
    'has_other_health_condition',
    'other_health_condition_details',
    'is_orphan_under_18',
    'blood_group',
    'interested_in_blood_donation',
    'wants_competitive_exam_training',
    'remarks',
  ];

  final _formKey = GlobalKey<FormState>();

  // ── Basic ─────────────────────────────────────────────────
  final _nameController = TextEditingController();
  final _dobController = TextEditingController();
  final _ageController = TextEditingController();
  String? _selectedRelationOption;
  final _otherRelationController = TextEditingController();
  String? _gender;
  DateTime? _dateOfBirth;

  // ── Personal ──────────────────────────────────────────────
  String? _maritalStatus;
  String? _unmarriedAfter30;
  String? _selectedEducationOption;
  final _educationDetailsController = TextEditingController();
  String? _educationStatus;
  String? _loadedRawEducation;
  String? _selectedOccupationOption;
  final _occupationDetailsController = TextEditingController();
  String? _loadedRawOccupation;

  // ── Religious & Training ───────────────────────────────────
  final _madrasaController = TextEditingController();
  bool? _wantsCompetitiveExamTraining;

  // ── Health ───────────────────────────────────────────────
  late HealthConditionsController _healthController;

  // ── Additional Information ────────────────────────────────
  bool? _isOrphanUnder18;
  String? _bloodGroup;
  bool? _interestedInBloodDonation;

  // ── Other ─────────────────────────────────────────────────
  final _remarksController = TextEditingController();

  // ── Autosave & Concurrency State ──────────────────────────
  late String _memberId;
  bool _persistedOnServer = false;
  int? _rowVersion;
  Map<String, dynamic> _lastSyncedValues = {};
  final List<Map<String, dynamic>> _attemptedInsertSnapshots = [];

  Timer? _debounceTimer;
  Future<void>? _activeWriteFuture;
  bool _needsAnotherWritePass = false;
  bool _suppressTextListeners = false;
  bool _hasSavedInSession = false;
  bool _reloading = false;
  bool _savingExplicitly = false;
  bool _transferringHead = false;
  bool _navigatingBack = false;
  bool _forceAllowPop = false;

  _MemberAutosaveState _feedbackState = _MemberAutosaveState.idle;
  String? _errorDetail;
  String _householdStatus = 'draft';
  _HouseStatusLoadState _houseStatusLoadState = _HouseStatusLoadState.loading;
  Map<String, dynamic>? _completeness;
  bool _isExistingHeadRecord = false;
  bool? _houseHasHead;
  String? _headMemberId;
  String? _houseHeadName;
  int _legacyHeaCount = 0;
  String? _legacyHeaMemberId;

  static String? _normalizeHouseholdStatus(dynamic value) {
    final s = value?.toString().trim().toLowerCase();
    if (s == 'draft' || s == 'pending' || s == 'approved') {
      return s;
    }
    return null;
  }

  bool get _isEditMode => widget.existingMember != null;
  bool get _isWriting => _activeWriteFuture != null || _reloading;
  bool get _hasVersionConflict =>
      _feedbackState == _MemberAutosaveState.conflict;
  bool get _isHouseholdStatusConfirmed =>
      _houseStatusLoadState == _HouseStatusLoadState.confirmed;
  bool get _isHouseholdStatusLoading =>
      _houseStatusLoadState == _HouseStatusLoadState.loading;
  bool get _isSubmittedOrApproved =>
      _isHouseholdStatusConfirmed &&
      (_householdStatus == 'pending' || _householdStatus == 'approved');

  static bool _isHeadRelation(String? value) =>
      value != null && value.trim().toLowerCase() == 'head';

  static bool _isLegacyHeaRelation(String? value) =>
      value != null && value.trim().toLowerCase() == 'hea';

  bool get _anotherMemberIsHead {
    if (_isExistingHeadRecord) return false;
    if (_persistedOnServer &&
        _isHeadRelation(_cleanText(_lastSyncedValues['relation']))) {
      return false;
    }
    if (_headMemberId != null && _headMemberId == _memberId) {
      return false;
    }
    return _houseHasHead == true;
  }

  String? get _persistedRelation =>
      _persistedOnServer ? _cleanText(_lastSyncedValues['relation']) : null;

  bool get _isEditingExistingNonHeadMember =>
      _persistedOnServer &&
      !_isExistingHeadRecord &&
      !_isHeadRelation(_persistedRelation);

  bool get _hasOtherCanonicalHead {
    if (_anotherMemberIsHead) return true;
    final headCount = (_completeness?['head_member_count'] as num?)?.toInt() ?? 0;
    return headCount >= 1 && !_isExistingHeadRecord;
  }

  String? get _knownExistingHeadName =>
      _cleanText(widget.existingHeadName) ??
      ((_houseHasHead == true || _hasOtherCanonicalHead)
          ? (_cleanText(widget.initialHeadName) ?? _houseHeadName)
          : null);

  bool get _hasExistingHeadForNewMember =>
      !_persistedOnServer &&
      !_isEditingExistingNonHeadMember &&
      !_hasInvalidHeadEntry &&
      (_hasOtherCanonicalHead || _cleanText(widget.existingHeadName) != null) &&
      _legacyHeaCount == 0 &&
      _isHeadRelation(_effectiveRelationValue);

  bool get _hasHeadWithLegacyHeaState {
    final headCount = (_completeness?['head_member_count'] as num?)?.toInt();
    final hasCanonicalHead =
        (headCount != null && headCount >= 1) || _anotherMemberIsHead;
    return hasCanonicalHead && _legacyHeaCount > 0;
  }

  bool get _hasAmbiguousHeadState {
    final headCount = (_completeness?['head_member_count'] as num?)?.toInt();
    if (headCount != null && headCount > 1) return true;
    if (_hasHeadWithLegacyHeaState) return true;
    if (!_anotherMemberIsHead && _legacyHeaCount > 1) return true;
    return false;
  }

  bool get _isPersistedLegacyHea => _isLegacyHeaRelation(_persistedRelation);

  String? get _effectiveRelationValue {
    if (_selectedRelationOption == 'Other') {
      return _cleanText(_otherRelationController.text);
    }
    return _cleanText(_selectedRelationOption);
  }

  bool get _hasIncompleteOtherRelationSelection =>
      _selectedRelationOption == 'Other' &&
      _cleanText(_otherRelationController.text) == null;

  bool get _hasHeadInOtherRelationSelection =>
      _selectedRelationOption == 'Other' &&
      _isHeadRelation(_cleanText(_otherRelationController.text));

  bool get _hasInvalidOtherRelationText =>
      _selectedRelationOption == 'Other' &&
      !(_isPersistedLegacyHea &&
          _isLegacyHeaRelation(_otherRelationController.text)) &&
      validateCustomMemberRelation(_otherRelationController.text) != null;

  String? get _effectiveEducationValue => _cleanText(_selectedEducationOption);

  String? get _effectiveEducationDetailsValue =>
      doesEducationSupportDetails(_selectedEducationOption)
      ? _cleanText(_educationDetailsController.text)
      : null;

  bool get _hasIncompleteOtherEducationSelection =>
      isEducationDetailsRequired(_selectedEducationOption) &&
      _cleanText(_educationDetailsController.text) == null;

  bool get _hasInvalidOtherEducationText =>
      doesEducationSupportDetails(_selectedEducationOption) &&
      validateMemberEducationDetails(
            _educationDetailsController.text,
            selectedEducation: _selectedEducationOption,
          ) !=
          null;

  bool get _isOccupationHidden =>
      doesEducationSupportDetails(_selectedEducationOption) &&
      isOccupationHiddenForEducationStatus(_educationStatus);

  String? get _effectiveOccupationValue =>
      _isOccupationHidden ? null : _cleanText(_selectedOccupationOption);

  String? get _effectiveOccupationDetailsValue =>
      (!_isOccupationHidden &&
              doesOccupationSupportDetails(_selectedOccupationOption))
          ? _cleanText(_occupationDetailsController.text)
          : null;

  bool get _hasIncompleteOtherOccupationSelection =>
      !_isOccupationHidden &&
      isOccupationDetailsRequired(_selectedOccupationOption) &&
      _cleanText(_occupationDetailsController.text) == null;

  bool get _hasInvalidOtherOccupationText =>
      !_isOccupationHidden &&
      doesOccupationSupportDetails(_selectedOccupationOption) &&
      validateMemberOccupationDetails(
            _occupationDetailsController.text,
            selectedOccupation: _selectedOccupationOption,
          ) !=
          null;

  bool get _hasNewLegacyHeaEntry =>
      !_isPersistedLegacyHea &&
      _isLegacyHeaRelation(_effectiveRelationValue);

  bool get _isDirectHeadlessPromotionAllowed =>
      _isHouseholdStatusConfirmed &&
      const {'draft', 'pending', 'approved'}.contains(_householdStatus) &&
      !_hasOtherCanonicalHead &&
      !(_isPersistedLegacyHea ? _legacyHeaCount > 1 : _legacyHeaCount > 0) &&
      !_hasAmbiguousHeadState &&
      _isEditingExistingNonHeadMember;

  bool get _canSetThisMemberAsHead =>
      _isHouseholdStatusConfirmed &&
      const {'draft', 'pending', 'approved'}.contains(_householdStatus) &&
      _isEditingExistingNonHeadMember &&
      !_hasAmbiguousHeadState;

  bool get _isPendingHeadTransfer =>
      _canSetThisMemberAsHead &&
      !_isDirectHeadlessPromotionAllowed &&
      _isHeadRelation(_effectiveRelationValue);

  bool get _hasUnconfirmedStatusHeadEntry =>
      !_isHouseholdStatusConfirmed &&
      (_isEditingExistingNonHeadMember || !_persistedOnServer) &&
      _isHeadRelation(_effectiveRelationValue);

  bool get _hasAmbiguousExistingHeadEntry =>
      _isHouseholdStatusConfirmed &&
      _hasAmbiguousHeadState &&
      _isHeadRelation(_effectiveRelationValue);

  bool get _hasInvalidHeadEntry =>
      _hasUnconfirmedStatusHeadEntry || _hasAmbiguousExistingHeadEntry;

  String? _headEntryHintMessage() {
    if (_hasUnconfirmedStatusHeadEntry) {
      final action = _isEditMode
          ? 'Changing an existing member to Head'
          : 'Adding a Household Head member';
      return _isHouseholdStatusLoading
          ? 'Verifying household status. $action must wait until status is confirmed.'
          : 'Could not verify household status. $action is blocked until status is confirmed.';
    }
    if (_hasAmbiguousExistingHeadEntry) {
      final headCount = (_completeness?['head_member_count'] as num?)?.toInt() ?? 0;
      if (headCount > 1) {
        return 'Multiple members are marked as Household Head. Update extra member relationships before changing Household Head.';
      }
      if (_hasHeadWithLegacyHeaState) {
        return 'This household has both a Household Head and incomplete "hea" member relationship(s). Update the "hea" member relationship(s) before changing Household Head.';
      }
      return 'Multiple members have incomplete "hea" relationships. Update the extra member relationships before setting the Household Head.';
    }
    return null;
  }

  bool get _isSelectedAsHead =>
      !_hasInvalidHeadEntry &&
      !_isPendingHeadTransfer &&
      _isHeadRelation(_effectiveRelationValue);

  bool get _hasDuplicateHeadSelection =>
      !_hasInvalidHeadEntry &&
      !_isExistingHeadRecord &&
      !_isEditingExistingNonHeadMember &&
      _legacyHeaCount > 0 &&
      _isHeadRelation(_effectiveRelationValue);

  bool get _hasMissingRequiredHeadName =>
      _isSelectedAsHead &&
      _cleanText(_nameController.text) == null &&
      (_persistedOnServer || _houseHeadName != null);

  // ── Dropdown options ──────────────────────────────────────
  static const _genders = ['Male', 'Female', 'Other'];
  static const _maritalOptions = ['Single', 'Married', 'Divorced', 'Widowed'];
  static const _unmarriedAfter30Options = ['Yes', 'No', 'Not Applicable'];

  static bool _isUnmarriedAfter30Eligible(String? maritalStatus) =>
      const {'single', 'divorced', 'widowed'}.contains(
        maritalStatus?.trim().toLowerCase(),
      );

  static String? _normalizeUnmarriedAfter30(dynamic raw) {
    final s = raw?.toString().trim();
    if (s == null || s.isEmpty) return null;
    for (final option in _unmarriedAfter30Options) {
      if (option.toLowerCase() == s.toLowerCase()) {
        return option;
      }
    }
    return null;
  }
  static const _bloodGroups = [
    'A+',
    'A-',
    'B+',
    'B-',
    'AB+',
    'AB-',
    'O+',
    'O-',
  ];

  static const _green = Color(0xFF2E7D32);

  static String _generateUuidV4() {
    if (MemberFormPage.testUuidGenerator != null) {
      return MemberFormPage.testUuidGenerator!();
    }
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40; // RFC 4122 version 4
    bytes[8] = (bytes[8] & 0x3f) | 0x80; // RFC 4122 variant
    String hex(int value) => value.toRadixString(16).padLeft(2, '0');
    final h = [for (final b in bytes) hex(b)].join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-'
        '${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20, 32)}';
  }

  DateTime _kolkataNow() {
    if (MemberFormPage.testCurrentTimeProvider != null) {
      return MemberFormPage.testCurrentTimeProvider!();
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
    if (picked != null && mounted) {
      _suppressTextListeners = true;
      try {
        setState(() {
          _dateOfBirth = DateTime(picked.year, picked.month, picked.day);
          _dobController.text = _formatDate(_dateOfBirth!);
          final age = _calculateAge(_dateOfBirth!, today);
          _ageController.text = age.toString();
        });
      } finally {
        _suppressTextListeners = false;
      }
      _onSelectionChanged();
    }
  }

  void _clearDateOfBirth() {
    _suppressTextListeners = true;
    try {
      setState(() {
        _dateOfBirth = null;
        _dobController.clear();
        _ageController.clear();
      });
    } finally {
      _suppressTextListeners = false;
    }
    _onSelectionChanged();
  }

  @override
  void initState() {
    super.initState();
    final normalizedInitialStatus = _normalizeHouseholdStatus(
      widget.initialHouseStatus,
    );
    _householdStatus = normalizedInitialStatus ?? 'draft';
    _houseStatusLoadState = _HouseStatusLoadState.loading;
    _houseHasHead =
        widget.initialHouseHasHead ??
        (_cleanText(widget.existingHeadName) != null ? true : null);
    _houseHeadName =
        _cleanText(widget.initialHeadName) ??
        _cleanText(widget.existingHeadName);
    final m = widget.existingMember;
    _healthController = HealthConditionsController(existingMember: m);
    if (m != null) {
      final existingId = _cleanText(m['id']);
      _memberId = existingId ?? _generateUuidV4();
      _persistedOnServer = existingId != null;
      _rowVersion = _parseRowVersion(m['row_version']);
      _isExistingHeadRecord = _isHeadRelation(_cleanText(m['relation']));
      if (_isExistingHeadRecord) {
        _houseHasHead = true;
        _headMemberId = _memberId;
      }
      _applyMemberDataToControllers(m);
    } else {
      _memberId = _generateUuidV4();
      _persistedOnServer = false;
      _rowVersion = null;
      if (widget.isAddingHead) {
        _selectedRelationOption = 'Head';
        _otherRelationController.clear();
        if (_houseHeadName != null) {
          _nameController.text = _houseHeadName!;
        }
      }
      _lastSyncedValues = _captureRawValues();
    }

    _attachListeners();
    unawaited(_loadHouseCompletionStatus());
  }

  Future<void> _loadHouseCompletionStatus() async {
    try {
      final Map<String, dynamic>? raw;
      if (MemberFormPage.testFetchHouseCompletionHandler != null) {
        raw = await MemberFormPage.testFetchHouseCompletionHandler!(
          widget.houseId,
        );
      } else if (MemberFormPage.testAutosaveRpcHandler != null) {
        final hasHead =
            widget.initialHouseHasHead ??
            (_cleanText(widget.existingHeadName) != null);
        raw = {
          'household_status':
              _normalizeHouseholdStatus(widget.initialHouseStatus) ?? 'draft',
          'completeness': {
            'has_head_member': hasHead,
            'head_member_count': hasHead ? 1 : 0,
            if (_cleanText(widget.existingHeadName) != null)
              'head_member_name': _cleanText(widget.existingHeadName),
          },
        };
      } else if (MemberFormPage.testSaveHandler != null ||
          MemberFormPage.testVersionedSaveHandler != null) {
        raw = null;
      } else {
        final res = await Supabase.instance.client.rpc(
          'get_household_completion_status',
          params: {'p_house_id': widget.houseId},
        );
        raw = res is Map ? Map<String, dynamic>.from(res) : null;
      }
      if (!mounted) return;
      if (raw == null) {
        if (!_isHouseholdStatusConfirmed) {
          setState(() {
            _houseStatusLoadState = _HouseStatusLoadState.failed;
          });
        }
        return;
      }
      _applyCompletionPayload(raw, isAuthoritativeStatusLookup: true);
    } catch (_) {
      if (!mounted || _isHouseholdStatusConfirmed) return;
      setState(() {
        _houseStatusLoadState = _HouseStatusLoadState.failed;
      });
    }
  }

  void _applyCompletionPayload(
    Map<String, dynamic> raw, {
    bool isAuthoritativeStatusLookup = false,
  }) {
    final nextCompleteness = raw['completeness'] is Map
        ? Map<String, dynamic>.from(raw['completeness'] as Map)
        : (raw.containsKey('all_members_entered')
              ? Map<String, dynamic>.from(raw)
              : null);
    final nextStatus = _normalizeHouseholdStatus(
      raw['household_status'] ??
          raw['status'] ??
          nextCompleteness?['household_status'] ??
          nextCompleteness?['status'],
    );
    final compMap = nextCompleteness ?? raw;
    final bool? nextHasHead = compMap['has_head_member'] is bool
        ? compMap['has_head_member'] as bool
        : (compMap['head_member_count'] is int
              ? (compMap['head_member_count'] as int) == 1
              : null);
    final nextHeadMemberId = _cleanText(compMap['head_member_id']);
    final nextLegacyHeaCount = compMap['legacy_hea_member_count'] is int
        ? compMap['legacy_hea_member_count'] as int
        : (compMap['legacy_hea_member_count'] is num
              ? (compMap['legacy_hea_member_count'] as num).toInt()
              : null);
    final nextLegacyHeaMemberId = _cleanText(compMap['legacy_hea_member_id']);
    final nextHouseHeadName = _cleanText(
      compMap['house_details_head_name'] ?? compMap['head_member_name'],
    );
    final wasConfirmed = _isHouseholdStatusConfirmed;
    final nextLoadState = isAuthoritativeStatusLookup
        ? (nextStatus != null
              ? _HouseStatusLoadState.confirmed
              : _HouseStatusLoadState.failed)
        : (wasConfirmed
              ? _HouseStatusLoadState.confirmed
              : _houseStatusLoadState);

    if (!mounted) {
      if (nextStatus != null) _householdStatus = nextStatus;
      _houseStatusLoadState = nextLoadState;
      if (nextCompleteness != null) _completeness = nextCompleteness;
      if (nextHasHead != null) _houseHasHead = nextHasHead;
      if (nextHeadMemberId != null) _headMemberId = nextHeadMemberId;
      if (nextLegacyHeaCount != null) {
        _legacyHeaCount = nextLegacyHeaCount;
        _legacyHeaMemberId = nextLegacyHeaMemberId;
      }
      if (nextHouseHeadName != null) _houseHeadName = nextHouseHeadName;
      return;
    }
    setState(() {
      if (nextStatus != null) {
        _householdStatus = nextStatus;
      }
      _houseStatusLoadState = nextLoadState;
      if (nextCompleteness != null) {
        _completeness = nextCompleteness;
      }
      if (nextHasHead != null) {
        _houseHasHead = nextHasHead;
      }
      if (nextHeadMemberId != null) {
        _headMemberId = nextHeadMemberId;
      }
      if (nextLegacyHeaCount != null) {
        _legacyHeaCount = nextLegacyHeaCount;
        _legacyHeaMemberId = nextLegacyHeaMemberId;
      }
      if (nextHouseHeadName != null) {
        _houseHeadName = nextHouseHeadName;
      }
    });
    if (!wasConfirmed && _isHouseholdStatusConfirmed && !_hasVersionConflict) {
      if (_isPendingHeadTransfer) {
        if (mounted) {
          setState(() {
            _errorDetail = null;
          });
        }
      } else if (_hasValidUnsavedChanges()) {
        _scheduleDebouncedAutosave();
      }
    }
  }

  void _attachListeners() {
    _nameController.addListener(_onDebouncedTextFieldChanged);
    _ageController.addListener(_onAgeTextChanged);
    _otherRelationController.addListener(_onDebouncedTextFieldChanged);
    _educationDetailsController.addListener(_onDebouncedTextFieldChanged);
    _occupationDetailsController.addListener(_onDebouncedTextFieldChanged);
    _madrasaController.addListener(_onDebouncedTextFieldChanged);
    _remarksController.addListener(_onDebouncedTextFieldChanged);
    _healthController.addListener(_onHealthControllerChanged);
    _healthController.otherDetailsController.addListener(
      _onDebouncedTextFieldChanged,
    );
  }

  void _setRelationState(dynamic rawRelation) {
    final mapped = resolveMemberRelationDropdownState(rawRelation);
    _selectedRelationOption = mapped.selectedOption;
    _otherRelationController.text = mapped.customOtherText;
  }

  void _applyMemberDataToControllers(Map<String, dynamic> m) {
    _suppressTextListeners = true;
    try {
      _nameController.text = m['full_name']?.toString() ?? '';
      _setRelationState(m['relation']);

      _dateOfBirth = null;
      _dobController.clear();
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
      _unmarriedAfter30 = _isUnmarriedAfter30Eligible(_maritalStatus)
          ? _normalizeUnmarriedAfter30(m['unmarried_after_30'])
          : null;
      _isOrphanUnder18 = _parseTriState(m['is_orphan_under_18']);
      _bloodGroup = _valid(m['blood_group'], _bloodGroups);
      _interestedInBloodDonation = _parseTriState(
        m['interested_in_blood_donation'],
      );
      _wantsCompetitiveExamTraining = _parseTriState(
        m['wants_competitive_exam_training'],
      );

      _madrasaController.text = m['madrasa_education']?.toString() ?? '';
      _loadedRawEducation = _cleanText(m['education']);
      final mappedEdu = resolveMemberEducationState(
        m['education'],
        m['education_details'],
      );
      _selectedEducationOption = mappedEdu.selectedOption;
      _educationDetailsController.text = mappedEdu.detailsText;
      _educationStatus = doesEducationSupportDetails(_selectedEducationOption)
          ? resolveMemberEducationStatusValue(m['education_status'])
          : null;
      _loadedRawOccupation = _cleanText(m['occupation']);
      final mappedOcc = resolveMemberOccupationState(
        occupation: m['occupation'],
        occupationDetails: m['occupation_details'],
      );
      if (doesEducationSupportDetails(_selectedEducationOption) &&
          isOccupationHiddenForEducationStatus(_educationStatus)) {
        _selectedOccupationOption = null;
        _occupationDetailsController.clear();
      } else {
        _selectedOccupationOption = mappedOcc.selectedOption;
        _occupationDetailsController.text = mappedOcc.detailsText;
      }
      _remarksController.text = m['remarks']?.toString() ?? '';

      _lastSyncedValues = _captureRawValues();
      _attemptedInsertSnapshots.clear();
      _errorDetail = null;
      _feedbackState = _MemberAutosaveState.idle;
    } finally {
      _suppressTextListeners = false;
    }
  }

  String? _cleanText(dynamic value) {
    if (value == null) return null;
    final s = value.toString().trim();
    return s.isEmpty ? null : s;
  }

  bool? _parseTriState(dynamic value) {
    if (value is bool) return value;
    return null;
  }

  int? _parseRowVersion(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }

  int? _parseAgeValue(dynamic value) {
    if (value == null) return null;
    if (value is int) return (value >= 0 && value <= 130) ? value : null;
    if (value is num && value == value.toInt()) {
      final i = value.toInt();
      return (i >= 0 && i <= 130) ? i : null;
    }
    final parsed = int.tryParse(value.toString().trim());
    if (parsed == null || parsed < 0 || parsed > 130) return null;
    return parsed;
  }

  String? _valid(dynamic value, List<String> opts) {
    if (value == null) return null;
    final s = value.toString().trim();
    return opts.contains(s) ? s : null;
  }

  bool get _hasIncompleteOtherHealthSelection =>
      _healthController.isOtherSelected &&
      _cleanText(_healthController.otherDetailsController.text) == null;

  bool get _hasInvalidManualAge {
    if (_dateOfBirth != null) return false;
    final trimmed = _ageController.text.trim();
    if (trimmed.isEmpty) return false;
    return _parseAgeValue(trimmed) == null;
  }

  bool get _hasMissingRequiredPostSubmitCore {
    if (!_isSubmittedOrApproved) return false;
    if (!_persistedOnServer &&
        _cleanText(_nameController.text) == null &&
        _gender == null &&
        _captureRawValues().entries.every((e) => e.value == _lastSyncedValues[e.key])) {
      return false;
    }
    return _cleanText(_nameController.text) == null || !_genders.contains(_gender);
  }

  bool get _hasDeferredValidationPending =>
      _hasIncompleteOtherHealthSelection ||
      _hasInvalidManualAge ||
      _hasIncompleteOtherRelationSelection ||
      _hasHeadInOtherRelationSelection ||
      _hasInvalidOtherRelationText ||
      _hasIncompleteOtherEducationSelection ||
      _hasInvalidOtherEducationText ||
      _hasIncompleteOtherOccupationSelection ||
      _hasInvalidOtherOccupationText ||
      _hasNewLegacyHeaEntry ||
      _isPendingHeadTransfer ||
      _hasInvalidHeadEntry ||
      _hasDuplicateHeadSelection ||
      _hasMissingRequiredHeadName ||
      _hasMissingRequiredPostSubmitCore;

  Map<String, dynamic> _captureRawValues() {
    final healthPayload = _healthController.toPayload();
    final ageText = _ageController.text.trim();
    final parsedAge = ageText.isNotEmpty ? int.tryParse(ageText) : null;

    return <String, dynamic>{
      'full_name': _cleanText(_nameController.text),
      'gender': _gender,
      'date_of_birth': _dateOfBirth != null ? _toIsoDate(_dateOfBirth!) : null,
      'age': parsedAge,
      'relation': _effectiveRelationValue,
      'marital_status': _maritalStatus,
      'unmarried_after_30': _isUnmarriedAfter30Eligible(_maritalStatus)
          ? _unmarriedAfter30
          : null,
      'education': _effectiveEducationValue,
      'education_details': _effectiveEducationDetailsValue,
      'education_status':
          doesEducationSupportDetails(_selectedEducationOption)
          ? _educationStatus
          : null,
      'occupation': _effectiveOccupationValue,
      'occupation_details': _effectiveOccupationDetailsValue,
      'madrasa_education': _cleanText(_madrasaController.text),
      for (final spec in healthConditionSpecs)
        spec.key: _parseTriState(healthPayload[spec.key]),
      'other_health_condition_details': _cleanText(
        healthPayload['other_health_condition_details'],
      ),
      'is_orphan_under_18': _isOrphanUnder18,
      'blood_group': _bloodGroup,
      'interested_in_blood_donation': _interestedInBloodDonation,
      'wants_competitive_exam_training': _wantsCompetitiveExamTraining,
      'remarks': _cleanText(_remarksController.text),
    };
  }

  /// Returns a save-safe snapshot: holds back an incomplete `has_other_health_condition`
  /// boolean + description pair, out-of-range manual age, or unconfirmed Head changes.
  /// When Head transfer is pending on an existing member, holds all edits so non-relation
  /// edits are not silently saved without the Head change until the transfer is confirmed.
  Map<String, dynamic> _buildSaveableSnapshot({
    bool allowNonRelationFlushForTransfer = false,
    bool allowReplaceExistingHead = false,
  }) {
    final current = Map<String, dynamic>.from(_captureRawValues());

    final relText = _cleanText(current['relation']);

    if (_selectedRelationOption == 'Other' &&
        (_hasIncompleteOtherRelationSelection ||
            _hasHeadInOtherRelationSelection ||
            _hasNewLegacyHeaEntry ||
            _hasInvalidOtherRelationText)) {
      // Hold back incomplete, 'Head', 'hea', or >80-char custom 'Other' text while
      // letting persisted legacy 'hea' rows keep their unchanged relation on non-relation edits.
      current['relation'] = _lastSyncedValues['relation'];
    } else if (_hasNewLegacyHeaEntry) {
      current['relation'] = _lastSyncedValues['relation'];
    } else if (_isHeadRelation(relText)) {
      if (_isExistingHeadRecord) {
        current['relation'] = 'Head';
      } else if (_isEditingExistingNonHeadMember &&
          (_hasInvalidHeadEntry || _isPendingHeadTransfer)) {
        if (!allowNonRelationFlushForTransfer) {
          return Map<String, dynamic>.from(_lastSyncedValues);
        }
        current['relation'] = _lastSyncedValues['relation'];
      } else if (!_isEditingExistingNonHeadMember &&
          (_hasInvalidHeadEntry ||
              _legacyHeaCount > 0 ||
              ((_hasOtherCanonicalHead ||
                      _cleanText(widget.existingHeadName) != null) &&
                  !allowReplaceExistingHead))) {
        return Map<String, dynamic>.from(_lastSyncedValues);
      } else {
        current['relation'] = 'Head';
      }
    }

    if (_isHeadRelation(_cleanText(current['relation'])) &&
        _cleanText(current['full_name']) == null &&
        (_persistedOnServer || _houseHeadName != null)) {
      if (!_persistedOnServer) {
        return Map<String, dynamic>.from(_lastSyncedValues);
      }
      current['full_name'] = _lastSyncedValues['full_name'];
    }

    if (_isSubmittedOrApproved) {
      final hasValidName = _cleanText(current['full_name']) != null;
      final hasValidGender = _genders.contains(current['gender']);
      if (!_persistedOnServer && (!hasValidName || !hasValidGender)) {
        return Map<String, dynamic>.from(_lastSyncedValues);
      }
      if (!hasValidName) {
        current['full_name'] = _lastSyncedValues['full_name'];
      }
      if (!hasValidGender) {
        current['gender'] = _lastSyncedValues['gender'];
      }
    }

    if (current['has_other_health_condition'] == true &&
        _cleanText(current['other_health_condition_details']) == null) {
      current['has_other_health_condition'] =
          _lastSyncedValues['has_other_health_condition'];
      current['other_health_condition_details'] =
          _lastSyncedValues['other_health_condition_details'];
    }

    final rawAge = current['age'];
    if (_dateOfBirth == null &&
        _ageController.text.trim().isNotEmpty &&
        _parseAgeValue(rawAge) == null) {
      current['age'] = _lastSyncedValues['age'];
    }

    if (_hasIncompleteOtherEducationSelection || _hasInvalidOtherEducationText) {
      current['education'] = _lastSyncedValues['education'];
      current['education_details'] = _lastSyncedValues['education_details'];
      current['education_status'] = _lastSyncedValues['education_status'];
    } else if (!doesEducationSupportDetails(_effectiveEducationValue)) {
      current['education_details'] = null;
      current['education_status'] = null;
    }

    if (_hasIncompleteOtherOccupationSelection ||
        _hasInvalidOtherOccupationText) {
      current['occupation'] = _lastSyncedValues['occupation'];
      current['occupation_details'] = _lastSyncedValues['occupation_details'];
    } else if (_isOccupationHidden) {
      current['occupation'] = null;
      current['occupation_details'] = null;
    } else if (!doesOccupationSupportDetails(_effectiveOccupationValue)) {
      current['occupation_details'] = null;
    }

    return current;
  }

  Map<String, dynamic> _computeChangedFields([Map<String, dynamic>? snapshot]) {
    final effective = snapshot ?? _buildSaveableSnapshot();
    final changes = <String, dynamic>{};
    for (final key in _mutableFieldKeys) {
      if (effective[key] != _lastSyncedValues[key]) {
        changes[key] = effective[key];
      }
    }
    if ((changes.containsKey('education_details') ||
            changes.containsKey('education_status')) &&
        _selectedEducationOption == 'Others' &&
        (_loadedRawEducation?.toLowerCase() ?? '') != 'others') {
      changes['education'] = 'Others';
    }
    if (changes.containsKey('occupation_details') &&
        _selectedOccupationOption == 'Others' &&
        (_loadedRawOccupation?.toLowerCase() ?? '') != 'others') {
      changes['occupation'] = 'Others';
    }
    return changes;
  }

  bool _hasValidUnsavedChanges() => _computeChangedFields().isNotEmpty;

  bool get _canPopImmediately =>
      _forceAllowPop ||
      (!_isWriting &&
          !_transferringHead &&
          !_hasValidUnsavedChanges() &&
          !_hasDeferredValidationPending &&
          (_debounceTimer == null || !_debounceTimer!.isActive) &&
          _feedbackState != _MemberAutosaveState.error &&
          _feedbackState != _MemberAutosaveState.conflict);

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _healthController.removeListener(_onHealthControllerChanged);
    _healthController.otherDetailsController.removeListener(
      _onDebouncedTextFieldChanged,
    );
    _nameController.dispose();
    _dobController.dispose();
    _ageController.dispose();
    _otherRelationController.dispose();
    _educationDetailsController.dispose();
    _occupationDetailsController.dispose();
    _madrasaController.dispose();
    _healthController.dispose();
    _remarksController.dispose();
    super.dispose();
  }

  void _onAgeTextChanged() {
    if (_suppressTextListeners || _dateOfBirth != null) return;
    _onDebouncedTextFieldChanged();
  }

  void _onDebouncedTextFieldChanged() {
    if (_suppressTextListeners || _hasVersionConflict) return;
    _scheduleDebouncedAutosave();
  }

  void _onHealthControllerChanged() {
    if (_suppressTextListeners || _hasVersionConflict) return;
    _onSelectionChanged();
  }

  void _onSelectionChanged() {
    if (_hasVersionConflict) return;
    _debounceTimer?.cancel();

    final hasValidDelta = _hasValidUnsavedChanges();
    if (!hasValidDelta) {
      if (!_isWriting && mounted) {
        setState(() {
          _errorDetail = null;
          _feedbackState = _hasSavedInSession
              ? _MemberAutosaveState.saved
              : _MemberAutosaveState.idle;
        });
      }
      return;
    }

    unawaited(_enqueueWrite(rethrowError: false));
  }

  void _scheduleDebouncedAutosave() {
    _debounceTimer?.cancel();
    if (!_hasValidUnsavedChanges()) {
      if (!_isWriting && mounted) {
        setState(() {
          _errorDetail = null;
          _feedbackState = _hasSavedInSession
              ? _MemberAutosaveState.saved
              : _MemberAutosaveState.idle;
        });
      }
      return;
    }

    if (mounted) {
      setState(() {
        _errorDetail = null;
        if (!_isWriting) {
          _feedbackState = _MemberAutosaveState.pending;
        }
      });
    }

    _debounceTimer = Timer(_autosaveDebounceDuration, () {
      if (!mounted || _hasVersionConflict) return;
      if (_hasValidUnsavedChanges()) {
        unawaited(_enqueueWrite(rethrowError: false));
      }
    });
  }

  Future<void> _enqueueWrite({
    required bool rethrowError,
    bool allowNonRelationFlushForTransfer = false,
    bool allowReplaceExistingHead = false,
  }) async {
    _debounceTimer?.cancel();
    _needsAnotherWritePass = true;
    if (_activeWriteFuture != null) {
      await _activeWriteFuture;
      if (_activeWriteFuture == null &&
          _needsAnotherWritePass &&
          mounted &&
          !_hasVersionConflict &&
          (allowNonRelationFlushForTransfer || allowReplaceExistingHead
              ? _computeChangedFields(
                  _buildSaveableSnapshot(
                    allowNonRelationFlushForTransfer:
                        allowNonRelationFlushForTransfer,
                    allowReplaceExistingHead: allowReplaceExistingHead,
                  ),
                ).isNotEmpty
              : _hasValidUnsavedChanges())) {
        return _enqueueWrite(
          rethrowError: rethrowError,
          allowNonRelationFlushForTransfer: allowNonRelationFlushForTransfer,
          allowReplaceExistingHead: allowReplaceExistingHead,
        );
      }
      return;
    }

    final completer = Completer<void>();
    _activeWriteFuture = completer.future;

    try {
      while (_needsAnotherWritePass && mounted && !_hasVersionConflict) {
        _needsAnotherWritePass = false;
        final saveable = _buildSaveableSnapshot(
          allowNonRelationFlushForTransfer: allowNonRelationFlushForTransfer,
          allowReplaceExistingHead: allowReplaceExistingHead,
        );
        final changed = _computeChangedFields(saveable);
        if (changed.isEmpty) break;

        if (mounted) {
          setState(() {
            _errorDetail = null;
            _feedbackState = _MemberAutosaveState.saving;
          });
        }

        await _persistSnapshot(
          saveable: saveable,
          changed: changed,
          replaceExistingHead: allowReplaceExistingHead,
        );
      }

      if (mounted &&
          !_hasVersionConflict &&
          !_hasValidUnsavedChanges() &&
          !_hasExistingHeadForNewMember) {
        setState(() {
          _errorDetail = null;
          _feedbackState = _hasSavedInSession
              ? _MemberAutosaveState.saved
              : _MemberAutosaveState.idle;
        });
      }
    } on _VersionConflictException {
      _needsAnotherWritePass = false;
      if (mounted) {
        setState(() {
          _errorDetail = null;
          _feedbackState = _MemberAutosaveState.conflict;
        });
      }
      if (rethrowError) rethrow;
    } on _HeadAlreadyExistsException {
      _needsAnotherWritePass = false;
      if (mounted) {
        setState(() {
          _houseHasHead = true;
          _errorDetail =
              'A Household Head already exists. Tap Save to confirm replacing the existing Head.';
          _feedbackState = _MemberAutosaveState.error;
        });
      }
      if (rethrowError) rethrow;
    } catch (error) {
      _needsAnotherWritePass = false;
      if (mounted) {
        setState(() {
          _errorDetail = _friendlySaveError(error);
          _feedbackState = _MemberAutosaveState.error;
        });
      }
      if (rethrowError) rethrow;
    } finally {
      _activeWriteFuture = null;
      if (!completer.isCompleted) {
        completer.complete();
      }
    }
  }

  static bool _isHeadAlreadyExistsPostgrestError(PostgrestException error) {
    final code = (error.code ?? '').trim().toUpperCase();
    final msgLower = error.message.toLowerCase();
    if (code == 'P0004' &&
        (msgLower.contains('head_already_exists') ||
            msgLower.contains('already has a household head') ||
            msgLower.contains('already has a designated household head'))) {
      return true;
    }
    if (code == '23505' && msgLower.contains('head')) {
      return true;
    }
    return false;
  }

  Future<void> _persistSnapshot({
    required Map<String, dynamic> saveable,
    required Map<String, dynamic> changed,
    bool replaceExistingHead = false,
  }) async {
    if (!_persistedOnServer) {
      final insertPayload = <String, dynamic>{
        'id': _memberId,
        'house_id': widget.houseId,
      };
      final snapshotForInsert = <String, dynamic>{};
      for (final key in _mutableFieldKeys) {
        final value = saveable[key];
        final isDirty = value != _lastSyncedValues[key];
        if (value != null || isDirty) {
          insertPayload[key] = value;
        }
        snapshotForInsert[key] = value;
      }

      _attemptedInsertSnapshots.add(
        Map<String, dynamic>.from(snapshotForInsert),
      );

      final Map<String, dynamic> savedRow;
      try {
        savedRow = await _executeInsert(
          insertPayload,
          replaceExistingHead: replaceExistingHead,
        );
      } on PostgrestException catch (error) {
        if (_isHeadAlreadyExistsPostgrestError(error)) {
          throw _HeadAlreadyExistsException(error.message);
        }
        if (error.code == '23505') {
          await _recoverOrFlagInsertConflict();
          return;
        }
        rethrow;
      }

      _persistedOnServer = true;
      _applySavedMetadata(savedRow, snapshotForInsert);
      return;
    }

    // Ensure row_version is known before conditional update in live Supabase mode.
    if (_rowVersion == null &&
        MemberFormPage.testVersionedSaveHandler == null &&
        MemberFormPage.testSaveHandler == null &&
        MemberFormPage.testAutosaveRpcHandler == null) {
      final existing = await _fetchLatestMemberRow();
      if (existing == null ||
          _rowHasDifferentValues(existing, _lastSyncedValues)) {
        throw const _VersionConflictException();
      }
      _rowVersion = _parseRowVersion(existing['row_version']) ?? 1;
    }

    final updatePayload = <String, dynamic>{...changed};
    final updatedRow = await _executeUpdate(updatePayload);
    if (updatedRow == null) {
      throw const _VersionConflictException();
    }

    final nextSynced = Map<String, dynamic>.from(_lastSyncedValues);
    for (final entry in changed.entries) {
      nextSynced[entry.key] = entry.value;
    }
    _applySavedMetadata(updatedRow, nextSynced);
  }

  Future<Map<String, dynamic>> _executeInsert(
    Map<String, dynamic> payload, {
    bool replaceExistingHead = false,
  }) async {
    if (MemberFormPage.testVersionedSaveHandler != null) {
      final res = await MemberFormPage.testVersionedSaveHandler!(
        payload,
        isEdit: false,
        recordId: _memberId,
        expectedRowVersion: null,
      );
      if (res == null) {
        throw StateError('Insert mock did not return created member metadata.');
      }
      return res;
    }

    if (MemberFormPage.testSaveHandler != null) {
      await MemberFormPage.testSaveHandler!(payload, isEdit: false);
      return <String, dynamic>{
        'id': _memberId,
        'row_version': 1,
        if (payload.containsKey('age')) 'age': payload['age'],
      };
    }

    final rpcPayload = Map<String, dynamic>.from(payload)
      ..remove('id')
      ..remove('house_id');

    final rpcParams = <String, dynamic>{
      'p_house_id': widget.houseId,
      'p_member_id': _memberId,
      'p_is_update': false,
      'p_expected_row_version': null,
      'p_payload': rpcPayload,
      'p_replace_existing_head': replaceExistingHead,
    };

    if (MemberFormPage.testAutosaveRpcHandler != null) {
      try {
        final raw = await MemberFormPage.testAutosaveRpcHandler!(
          'autosave_member',
          rpcParams,
        );
        final rpcMap = raw != null
            ? Map<String, dynamic>.from(raw)
            : <String, dynamic>{};
        _applyCompletionPayload(rpcMap);
        final member = rpcMap['member'] is Map
            ? Map<String, dynamic>.from(rpcMap['member'] as Map)
            : rpcMap;
        return member;
      } on PostgrestException catch (error) {
        if (error.code == '40001') {
          throw const _VersionConflictException();
        }
        rethrow;
      }
    }

    debugPrint(
      'MemberFormPage: inserting new member id=$_memberId house_id=${widget.houseId}',
    );
    try {
      final raw = await Supabase.instance.client.rpc(
        'autosave_member',
        params: rpcParams,
      );
      final rpcMap = raw is Map
          ? Map<String, dynamic>.from(raw)
          : <String, dynamic>{};
      _applyCompletionPayload(rpcMap);
      final member = rpcMap['member'] is Map
          ? Map<String, dynamic>.from(rpcMap['member'] as Map)
          : rpcMap;
      return member;
    } on PostgrestException catch (error) {
      if (error.code == '40001') {
        throw const _VersionConflictException();
      }
      rethrow;
    }
  }

  Future<Map<String, dynamic>?> _executeUpdate(
    Map<String, dynamic> payload,
  ) async {
    if (MemberFormPage.testVersionedSaveHandler != null) {
      return await MemberFormPage.testVersionedSaveHandler!(
        payload,
        isEdit: true,
        recordId: _memberId,
        expectedRowVersion: _rowVersion,
      );
    }

    if (MemberFormPage.testSaveHandler != null) {
      await MemberFormPage.testSaveHandler!(payload, isEdit: true);
      return <String, dynamic>{
        'id': _memberId,
        'row_version': (_rowVersion ?? 0) + 1,
        if (payload.containsKey('age')) 'age': payload['age'],
      };
    }

    final expectedVersion = _rowVersion;
    if (expectedVersion == null) {
      throw const _VersionConflictException();
    }

    debugPrint('MemberFormPage: updating member id=$_memberId');
    try {
      final raw = await Supabase.instance.client.rpc(
        'autosave_member',
        params: {
          'p_house_id': widget.houseId,
          'p_member_id': _memberId,
          'p_is_update': true,
          'p_expected_row_version': expectedVersion,
          'p_payload': payload,
        },
      );
      final rpcMap = raw is Map
          ? Map<String, dynamic>.from(raw)
          : <String, dynamic>{};
      _applyCompletionPayload(rpcMap);
      final member = rpcMap['member'] is Map
          ? Map<String, dynamic>.from(rpcMap['member'] as Map)
          : rpcMap;
      return member.isNotEmpty ? member : null;
    } on PostgrestException catch (error) {
      if (error.code == '40001') {
        return null;
      }
      rethrow;
    }
  }

  Future<Map<String, dynamic>?> _fetchLatestMemberRow() async {
    if (MemberFormPage.testFetchLatestMemberHandler != null) {
      return await MemberFormPage.testFetchLatestMemberHandler!(
        _memberId,
        widget.houseId,
      );
    }
    final data = await Supabase.instance.client
        .from('members')
        .select(_memberSelectColumns)
        .eq('id', _memberId)
        .eq('house_id', widget.houseId)
        .maybeSingle();
    return data != null ? Map<String, dynamic>.from(data) : null;
  }

  Future<void> _recoverOrFlagInsertConflict() async {
    final existing = await _fetchLatestMemberRow();
    if (existing == null) {
      throw const _VersionConflictException();
    }

    final serverVersion = _parseRowVersion(existing['row_version']) ?? 1;

    Map<String, dynamic>? matchedAttempt;
    for (int i = _attemptedInsertSnapshots.length - 1; i >= 0; i--) {
      final candidate = _attemptedInsertSnapshots[i];
      if (!_rowHasDifferentValues(
        existing,
        candidate,
        allowTriggerAgeWhenDobSet: candidate['date_of_birth'] != null,
      )) {
        matchedAttempt = candidate;
        break;
      }
    }

    if (serverVersion == 1 && matchedAttempt != null) {
      _persistedOnServer = true;
      _applySavedMetadata(existing, matchedAttempt);
      _attemptedInsertSnapshots.clear();

      final current = _buildSaveableSnapshot();
      final delta = _computeChangedFields(current);
      if (delta.isNotEmpty) {
        final updated = await _executeUpdate(delta);
        if (updated == null) {
          throw const _VersionConflictException();
        }
        final nextSynced = Map<String, dynamic>.from(_lastSyncedValues);
        for (final entry in delta.entries) {
          nextSynced[entry.key] = entry.value;
        }
        _applySavedMetadata(updated, nextSynced);
      }
      return;
    }

    throw const _VersionConflictException();
  }

  void _applySavedMetadata(
    Map<String, dynamic> savedRow,
    Map<String, dynamic> syncedSnapshot,
  ) {
    final savedId = _cleanText(savedRow['id']);
    if (savedId != null) {
      _memberId = savedId;
    }
    final nextVersion = _parseRowVersion(savedRow['row_version']);
    if (nextVersion != null) {
      _rowVersion = nextVersion;
    }
    _persistedOnServer = true;
    _attemptedInsertSnapshots.clear();

    final nextSynced = Map<String, dynamic>.from(syncedSnapshot);
    if (savedRow.containsKey('education') ||
        nextSynced.containsKey('education')) {
      _loadedRawEducation =
          _cleanText(savedRow['education']) ??
          _cleanText(nextSynced['education']);
    }
    if (savedRow.containsKey('age')) {
      final serverAge = _parseAgeValue(savedRow['age']);
      if (syncedSnapshot['date_of_birth'] != null && serverAge != null) {
        nextSynced['age'] = serverAge;
        final currentDobIso = _dateOfBirth != null
            ? _toIsoDate(_dateOfBirth!)
            : null;
        if (currentDobIso == syncedSnapshot['date_of_birth'] && mounted) {
          _suppressTextListeners = true;
          try {
            setState(() {
              _ageController.text = serverAge.toString();
            });
          } finally {
            _suppressTextListeners = false;
          }
        }
      }
    }

    final wasHead =
        _isExistingHeadRecord ||
        _isHeadRelation(_cleanText(_lastSyncedValues['relation']));
    final wasPersistedHea = _isLegacyHeaRelation(
      _cleanText(_lastSyncedValues['relation']),
    );
    _lastSyncedValues = nextSynced;
    final savedRelation = _cleanText(nextSynced['relation']);
    final savedAsHead = _isHeadRelation(savedRelation);
    final savedAsHea = _isLegacyHeaRelation(savedRelation);
    _isExistingHeadRecord = savedAsHead;
    if (savedAsHead) {
      _houseHasHead = true;
      _headMemberId = _memberId;
      _houseHeadName = _cleanText(nextSynced['full_name']) ?? _houseHeadName;
    } else if (wasHead || _headMemberId == _memberId) {
      _houseHasHead = false;
      _headMemberId = null;
      _houseHeadName = null;
    }
    _hasSavedInSession = true;
    if (savedRow.containsKey('household_status') ||
        savedRow.containsKey('completeness')) {
      _applyCompletionPayload(savedRow);
    }
    if (!savedRow.containsKey('completeness')) {
      final comp = Map<String, dynamic>.from(_completeness ?? const {});
      var changedComp = false;
      if (wasHead && !savedAsHead) {
        comp['has_head_member'] = false;
        comp['head_member_id'] = null;
        if ((comp['head_member_count'] as num?)?.toInt() == 1) {
          comp['head_member_count'] = 0;
        }
        changedComp = true;
      } else if (!wasHead && savedAsHead) {
        comp['has_head_member'] = true;
        comp['head_member_id'] = _memberId;
        comp['head_member_count'] = 1;
        changedComp = true;
      }
      if (wasPersistedHea && !savedAsHea && _legacyHeaCount > 0) {
        _legacyHeaCount -= 1;
        if (_legacyHeaMemberId == _memberId) {
          _legacyHeaMemberId = null;
        }
        comp['legacy_hea_member_count'] = _legacyHeaCount;
        changedComp = true;
      }
      if (changedComp) {
        _completeness = comp;
      }
    }
  }

  bool _rowHasDifferentValues(
    Map<String, dynamic> row,
    Map<String, dynamic> baseline, {
    bool allowTriggerAgeWhenDobSet = false,
  }) {
    final normalizedRowEdu = resolveMemberEducationState(
      row['education'],
      row['education_details'],
    );
    final normalizedRowEduStatus =
        doesEducationSupportDetails(normalizedRowEdu.selectedOption)
        ? resolveMemberEducationStatusValue(row['education_status'])
        : null;
    final hideRowOccupation =
        doesEducationSupportDetails(normalizedRowEdu.selectedOption) &&
        isOccupationHiddenForEducationStatus(normalizedRowEduStatus);
    final normalizedRowOcc = resolveMemberOccupationState(
      occupation: row['occupation'],
      occupationDetails: row['occupation_details'],
    );
    for (final key in _mutableFieldKeys) {
      if (allowTriggerAgeWhenDobSet && key == 'age') {
        continue;
      }
      final rowValue = switch (key) {
        'age' => _parseAgeValue(row[key]),
        'gender' => _valid(row[key], _genders),
        'marital_status' => _valid(row[key], _maritalOptions),
        'unmarried_after_30' =>
          _isUnmarriedAfter30Eligible(
                _valid(row['marital_status'], _maritalOptions),
              )
              ? _normalizeUnmarriedAfter30(row[key])
              : null,
        'education' => normalizedRowEdu.selectedOption,
        'education_details' => _cleanText(normalizedRowEdu.detailsText),
        'education_status' => normalizedRowEduStatus,
        'occupation' =>
          hideRowOccupation ? null : normalizedRowOcc.selectedOption,
        'occupation_details' =>
          (!hideRowOccupation &&
                  doesOccupationSupportDetails(normalizedRowOcc.selectedOption))
              ? _cleanText(normalizedRowOcc.detailsText)
              : null,
        'blood_group' => _valid(row[key], _bloodGroups),
        'is_bedridden' ||
        'has_cancer' ||
        'has_kidney_disease' ||
        'has_serious_illness' ||
        'has_disability_over_40_percent' ||
        'has_other_health_condition' ||
        'is_orphan_under_18' ||
        'interested_in_blood_donation' ||
        'wants_competitive_exam_training' => _parseTriState(row[key]),
        _ => _cleanText(row[key]),
      };
      if (rowValue != baseline[key]) return true;
    }
    return false;
  }

  String _friendlySaveError(Object error) {
    if (error is _HeadAlreadyExistsException) {
      return 'A Household Head already exists. Tap Save to confirm replacing the existing Head.';
    }
    if (error is PostgrestException) {
      if (_isHeadAlreadyExistsPostgrestError(error)) {
        return 'A Household Head already exists. Tap Save to confirm replacing the existing Head.';
      }
      final code = (error.code ?? '').trim().toUpperCase();
      final msgLower = error.message.toLowerCase();
      if (code == '23505') {
        return 'Another member is already registered as Household Head. Refresh and change or transfer the current Head first.';
      }
      if (code == 'P0004') {
        if (msgLower.contains('legacy incomplete head') ||
            msgLower.contains('("hea")')) {
          return 'Update or set the existing "hea" member record as Household Head before changing Head.';
        }
        if (msgLower.contains('stored household ward conflicts') ||
            msgLower.contains('stored household locality conflicts')) {
          return 'Household ward or locality conflicts with the official house assignment.';
        }
        return 'Could not save member because household state changed. Refresh and try again.';
      }
    }
    return error
        .toString()
        .replaceFirst('Exception: ', '')
        .replaceFirst('Bad state: ', '');
  }

  Future<bool> _confirmReplaceExistingHeadDialog() async {
    final headName = _knownExistingHeadName;
    final headDetail = headName != null ? ' ($headName)' : '';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Replace Household Head?'),
        content: Text(
          'A Household Head already exists$headDetail. '
          'Saving this member as Household Head will permanently delete the existing Head record. '
          'Do you want to continue?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFC62828),
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Replace Head'),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  Future<void> _handleExplicitSavePressed() async {
    if (_savingExplicitly || _transferringHead || _reloading) return;
    _debounceTimer?.cancel();

    final isValidForm = _formKey.currentState?.validate() ?? true;
    if (!isValidForm) {
      _showTransferSnack(
        'Please fix the highlighted fields before saving.',
        isError: true,
      );
      return;
    }

    if (_hasUnconfirmedStatusHeadEntry || _hasInvalidHeadEntry) {
      _showTransferSnack(
        _headEntryHintMessage() ?? 'Cannot save Household Head right now.',
        isError: true,
      );
      return;
    }

    if (_hasDuplicateHeadSelection) {
      _showTransferSnack(
        'Update or set the existing "hea" member record as Household Head first.',
        isError: true,
      );
      return;
    }

    if (!_persistedOnServer &&
        _isHeadRelation(_effectiveRelationValue) &&
        _cleanText(_nameController.text) == null) {
      _showTransferSnack('Household Head Full Name is required.', isError: true);
      return;
    }

    setState(() => _savingExplicitly = true);
    try {
      if (_hasExistingHeadForNewMember) {
        final confirmed = await _confirmReplaceExistingHeadDialog();
        if (!confirmed || !mounted) return;
        await _enqueueWrite(rethrowError: true, allowReplaceExistingHead: true);
        if (mounted &&
            _feedbackState != _MemberAutosaveState.error &&
            _feedbackState != _MemberAutosaveState.conflict) {
          _showTransferSnack('Household Head saved', isError: false);
        }
        return;
      }

      await _enqueueWrite(rethrowError: true, allowReplaceExistingHead: false);
      if (mounted &&
          _feedbackState != _MemberAutosaveState.error &&
          _feedbackState != _MemberAutosaveState.conflict) {
        _showTransferSnack('Member saved', isError: false);
      }
    } on _HeadAlreadyExistsException {
      if (!mounted) return;
      final confirmed = await _confirmReplaceExistingHeadDialog();
      if (!confirmed || !mounted) return;
      try {
        await _enqueueWrite(rethrowError: true, allowReplaceExistingHead: true);
        if (mounted &&
            _feedbackState != _MemberAutosaveState.error &&
            _feedbackState != _MemberAutosaveState.conflict) {
          _showTransferSnack('Household Head replaced', isError: false);
        }
      } catch (retryError) {
        if (mounted) {
          _showTransferSnack(_friendlySaveError(retryError), isError: true);
        }
      }
    } on _VersionConflictException {
      // Banner handles conflict reload prompt.
    } catch (error) {
      if (mounted) {
        _showTransferSnack(_friendlySaveError(error), isError: true);
      }
    } finally {
      if (mounted) {
        setState(() => _savingExplicitly = false);
      }
    }
  }

  Future<Map<String, dynamic>> _fetchTransferContext() async {
    if (MemberFormPage.testFetchTransferContextHandler != null) {
      final mocked = await MemberFormPage.testFetchTransferContextHandler!(
        widget.houseId,
        _memberId,
      );
      if (mocked != null) {
        return mocked;
      }
    }

    if (MemberFormPage.testTransferHeadHandler != null &&
        _anotherMemberIsHead &&
        _legacyHeaCount > 0) {
      return <String, dynamic>{
        'state': 'head_with_legacy_hea',
        'current_head': null,
        'legacy_hea_member': null,
        'details_head_name': _houseHeadName,
        'details_row_version': null,
        if (_rowVersion != null) 'member_row_version': _rowVersion,
      };
    }

    if (MemberFormPage.testTransferHeadHandler != null &&
        !_anotherMemberIsHead &&
        _legacyHeaCount <= 1) {
      final isSelfLegacyHea =
          _isPersistedLegacyHea &&
          (_legacyHeaMemberId == null || _legacyHeaMemberId == _memberId);
      if (_legacyHeaCount == 0 || isSelfLegacyHea) {
        return <String, dynamic>{
          'state': isSelfLegacyHea ? 'single_legacy_hea' : 'headless',
          'current_head': null,
          if (isSelfLegacyHea)
            'legacy_hea_member': {
              'id': _memberId,
              'full_name': _cleanText(_nameController.text),
              'gender': _gender,
              'relation': _persistedRelation,
              'row_version': _rowVersion,
            },
          'details_head_name': _houseHeadName,
          'details_row_version': null,
          if (_rowVersion != null) 'member_row_version': _rowVersion,
        };
      }
    }

    final client = Supabase.instance.client;
    final membersRows = await client
        .from('members')
        .select('id, full_name, gender, relation, row_version')
        .eq('house_id', widget.houseId);
    final members = (membersRows as List<dynamic>)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();

    final analysis = analyzeHouseholdHeadRecords(members);

    int? serverSelfVersion;
    for (final m in members) {
      if (m['id']?.toString().trim() == _memberId) {
        serverSelfVersion = _parseRowVersion(m['row_version']);
        break;
      }
    }

    final detailsRow = await client
        .from('house_details')
        .select('row_version, head_name')
        .eq('house_id', widget.houseId)
        .maybeSingle();

    final String stateStr;
    switch (analysis.state) {
      case HouseholdHeadRecordState.multipleHeads:
        stateStr = 'multiple_heads';
      case HouseholdHeadRecordState.headWithLegacyHea:
        stateStr = 'head_with_legacy_hea';
      case HouseholdHeadRecordState.ambiguousLegacyHea:
        stateStr = 'ambiguous_legacy_hea';
      case HouseholdHeadRecordState.singleLegacyHea:
        stateStr = 'single_legacy_hea';
      case HouseholdHeadRecordState.singleHead:
        stateStr = 'single_head';
      case HouseholdHeadRecordState.headless:
        stateStr = 'headless';
    }

    return <String, dynamic>{
      'state': stateStr,
      'current_head': analysis.singleHead,
      'legacy_hea_member': analysis.singleLegacyHea,
      'details_head_name': detailsRow?['head_name']?.toString().trim(),
      'details_row_version': detailsRow != null
          ? parseHeadTransferPositiveRowVersion(detailsRow['row_version'])
          : null,
      if (serverSelfVersion != null) 'member_row_version': serverSelfVersion,
    };
  }

  void _showTransferSnack(String message, {required bool isError}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? const Color(0xFFC62828) : _green,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _handleRelationOptionChanged(String? nextOption) {
    if (_hasVersionConflict || _transferringHead || _reloading) return;
    final prevOption = _selectedRelationOption;
    final prevOtherText = _otherRelationController.text;

    final shouldLaunchTransfer =
        nextOption == 'Head' &&
        _canSetThisMemberAsHead &&
        !_isDirectHeadlessPromotionAllowed;

    if (shouldLaunchTransfer) {
      _suppressTextListeners = true;
      try {
        setState(() {
          _selectedRelationOption = 'Head';
          _otherRelationController.clear();
          _errorDetail = null;
        });
      } finally {
        _suppressTextListeners = false;
      }
      _debounceTimer?.cancel();
      unawaited(() async {
        final outcome = await _transferHouseholdHeadForCurrentMember();
        if (!outcome.succeeded &&
            !outcome.reloadedFromConflict &&
            mounted &&
            !_isExistingHeadRecord) {
          _suppressTextListeners = true;
          try {
            setState(() {
              _selectedRelationOption = prevOption;
              _otherRelationController.text = prevOtherText;
            });
          } finally {
            _suppressTextListeners = false;
          }
          _onSelectionChanged();
        }
      }());
      return;
    }

    _suppressTextListeners = true;
    try {
      setState(() {
        _selectedRelationOption = nextOption;
        if (nextOption != 'Other') {
          _otherRelationController.clear();
        }
      });
    } finally {
      _suppressTextListeners = false;
    }
    if (nextOption == 'Other' &&
        _cleanText(_otherRelationController.text) == null) {
      _debounceTimer?.cancel();
      return;
    }
    _onSelectionChanged();
  }

  Future<({bool succeeded, bool reloadedFromConflict})>
  _transferHouseholdHeadForCurrentMember() async {
    if (_transferringHead || _reloading || !_canSetThisMemberAsHead) {
      return (succeeded: false, reloadedFromConflict: false);
    }

    _formKey.currentState?.validate();

    final fullName = _cleanText(_nameController.text);
    if (fullName == null) {
      _showTransferSnack(
        'Enter Full Name before setting Household Head.',
        isError: true,
      );
      return (succeeded: false, reloadedFromConflict: false);
    }
    if (fullName.length > 150) {
      _showTransferSnack(
        'Full Name must not exceed 150 characters.',
        isError: true,
      );
      return (succeeded: false, reloadedFromConflict: false);
    }
    if (!_genders.contains(_gender)) {
      _showTransferSnack(
        'Select Gender (Male, Female, or Other) before setting Household Head.',
        isError: true,
      );
      return (succeeded: false, reloadedFromConflict: false);
    }
    if (_hasInvalidManualAge) {
      _showTransferSnack(
        'Age must be a whole number from 0 to 130 before setting Household Head.',
        isError: true,
      );
      return (succeeded: false, reloadedFromConflict: false);
    }
    if (_hasIncompleteOtherHealthSelection) {
      _showTransferSnack(
        'Specify "Other health condition" details before setting Household Head.',
        isError: true,
      );
      return (succeeded: false, reloadedFromConflict: false);
    }
    if (_dateOfBirth != null) {
      final kolkataNow = _kolkataNow();
      final today = DateTime(kolkataNow.year, kolkataNow.month, kolkataNow.day);
      final age = _calculateAge(_dateOfBirth!, today);
      if (_dateOfBirth!.isAfter(today) || age < 0 || age > 130) {
        _showTransferSnack(
          'Date of birth must represent a valid age between 0 and 130.',
          isError: true,
        );
        return (succeeded: false, reloadedFromConflict: false);
      }
    }

    var didReloadFromConflict = false;
    setState(() => _transferringHead = true);
    try {
      _debounceTimer?.cancel();
      if (_activeWriteFuture != null) {
        await _activeWriteFuture;
      }
      if (!mounted) {
        return (succeeded: false, reloadedFromConflict: false);
      }
      if (_hasVersionConflict) {
        _showTransferSnack(
          'Record changed elsewhere. Reload latest household details and try again.',
          isError: true,
        );
        return (succeeded: false, reloadedFromConflict: false);
      }

      // Flush any modified non-relation personal fields cleanly before designating
      // or transferring so edits in this session (e.g. name, gender, occupation) save first.
      final nonRelationDelta = _computeChangedFields(
        _buildSaveableSnapshot(allowNonRelationFlushForTransfer: true),
      );
      if (nonRelationDelta.isNotEmpty) {
        try {
          await _enqueueWrite(
            rethrowError: true,
            allowNonRelationFlushForTransfer: true,
          );
        } on _VersionConflictException {
          _showTransferSnack(
            'Member record changed elsewhere. Latest details must be reloaded before setting Household Head.',
            isError: true,
          );
          return (succeeded: false, reloadedFromConflict: false);
        } catch (error) {
          if (error is PostgrestException && error.code == '40001') {
            _showTransferSnack(
              'Member record changed elsewhere. Latest details must be reloaded before setting Household Head.',
              isError: true,
            );
            return (succeeded: false, reloadedFromConflict: false);
          }
          _showTransferSnack(
            'Could not save member details before setting Household Head: ${_friendlySaveError(error)}',
            isError: true,
          );
          return (succeeded: false, reloadedFromConflict: false);
        }
      }

      if (!mounted) {
        return (succeeded: false, reloadedFromConflict: false);
      }
      final transferCtx = await _fetchTransferContext();
      if (!mounted) {
        return (succeeded: false, reloadedFromConflict: false);
      }

      final ctxState = transferCtx['state']?.toString();
      if (ctxState == 'multiple_heads') {
        _showTransferSnack(
          'Multiple Household Head records exist for this household. Update extra member relationships before continuing.',
          isError: true,
        );
        return (succeeded: false, reloadedFromConflict: false);
      }
      if (ctxState == 'head_with_legacy_hea') {
        _showTransferSnack(
          'This household has both a Household Head and incomplete "hea" member relationship(s). Update the "hea" member relationship(s) before changing Household Head.',
          isError: true,
        );
        return (succeeded: false, reloadedFromConflict: false);
      }
      if (ctxState == 'ambiguous_legacy_hea') {
        _showTransferSnack(
          'Multiple members have incomplete "hea" relationships. Update the extra member relationships before setting the Household Head.',
          isError: true,
        );
        return (succeeded: false, reloadedFromConflict: false);
      }

      final serverSelfVersion = parseHeadTransferPositiveRowVersion(
        transferCtx['member_row_version'],
      );
      if (_rowVersion == null && serverSelfVersion != null) {
        _rowVersion = serverSelfVersion;
      } else if (_rowVersion != null &&
          serverSelfVersion != null &&
          serverSelfVersion != _rowVersion) {
        throw const PostgrestException(
          message: 'Concurrent modification detected on target member.',
          code: '40001',
        );
      }

      final newHeadVersion = parseHeadTransferPositiveRowVersion(_rowVersion);
      if (newHeadVersion == null) {
        await _reloadLatestFromServer();
        unawaited(_loadHouseCompletionStatus());
        didReloadFromConflict = true;
        if (!mounted) {
          return (succeeded: false, reloadedFromConflict: true);
        }
        _showTransferSnack(
          'Member metadata changed. Latest details loaded — please try again.',
          isError: true,
        );
        return (succeeded: false, reloadedFromConflict: true);
      }

      final rawHead = transferCtx['current_head'];
      final currentHead = rawHead is Map
          ? Map<String, dynamic>.from(rawHead)
          : null;
      final rawLegacyHea = transferCtx['legacy_hea_member'];
      final legacyHeaMember = rawLegacyHea is Map
          ? Map<String, dynamic>.from(rawLegacyHea)
          : null;

      final currentHeadId = currentHead?['id']?.toString().trim() ?? '';
      final legacyHeaId = legacyHeaMember?['id']?.toString().trim() ?? '';

      final Map<String, dynamic>? priorMember =
          currentHead ??
          (legacyHeaMember != null && legacyHeaId != _memberId
              ? legacyHeaMember
              : null);

      final detailsVersion = transferCtx['details_row_version'] == null
          ? null
          : parseHeadTransferPositiveRowVersion(
              transferCtx['details_row_version'],
            );
      final detailsHeadName =
          _cleanText(transferCtx['details_head_name']) ?? _houseHeadName;

      final currentMemberSnapshot = <String, dynamic>{
        'id': _memberId,
        'full_name': fullName,
        'gender': _gender,
        'relation': _persistedRelation ?? 'Member',
        'row_version': newHeadVersion,
      };

      String? prevHeadId;
      int? prevHeadVersion;
      final HouseholdHeadTransferInput? input;

      if (priorMember == null) {
        // First-time Head designation (headless) OR normalizing this same member's 'hea'
        input = await showFirstHouseholdHeadDialog(
          context: context,
          members: [currentMemberSnapshot],
          preselectedMember: currentMemberSnapshot,
          detailsHeadName: detailsHeadName,
          isNormalizingLegacyHea: legacyHeaMember != null && legacyHeaId == _memberId,
        );
      } else {
        prevHeadId = priorMember['id']?.toString().trim() ?? '';
        prevHeadVersion = parseHeadTransferPositiveRowVersion(
          priorMember['row_version'],
        );
        if (prevHeadId.isEmpty ||
            prevHeadId == _memberId ||
            prevHeadVersion == null ||
            (currentHead != null && currentHeadId != prevHeadId)) {
          await _reloadLatestFromServer();
          unawaited(_loadHouseCompletionStatus());
          didReloadFromConflict = true;
          if (!mounted) {
            return (succeeded: false, reloadedFromConflict: true);
          }
          _showTransferSnack(
            'Household Head metadata changed. Latest details loaded — please try again.',
            isError: true,
          );
          return (succeeded: false, reloadedFromConflict: true);
        }
        input = await showHouseholdHeadTransferDialog(
          context: context,
          currentHead: priorMember,
          members: [priorMember, currentMemberSnapshot],
          preselectedNewHeadMemberId: _memberId,
          isLegacyHeaReplacement: currentHead == null && legacyHeaMember != null,
        );
      }

      if (input == null || !mounted) {
        return (succeeded: false, reloadedFromConflict: false);
      }

      final Map<String, dynamic> rpcMap;
      if (MemberFormPage.testTransferHeadHandler != null) {
        rpcMap = await MemberFormPage.testTransferHeadHandler!(
          houseId: widget.houseId,
          previousHeadMemberId: prevHeadId,
          newHeadMemberId: _memberId,
          previousHeadNewRelation: input.previousHeadNewRelation,
          expectedPreviousHeadRowVersion: prevHeadVersion,
          expectedNewHeadRowVersion: newHeadVersion,
          expectedDetailsRowVersion: detailsVersion,
          transferReason: input.transferReason,
        );
      } else {
        final raw = await Supabase.instance.client.rpc(
          'transfer_household_head',
          params: {
            'p_house_id': widget.houseId,
            'p_previous_head_member_id': prevHeadId,
            'p_new_head_member_id': _memberId,
            'p_previous_head_new_relation': input.previousHeadNewRelation,
            'p_expected_previous_head_row_version': prevHeadVersion,
            'p_expected_new_head_row_version': newHeadVersion,
            'p_expected_details_row_version': detailsVersion,
            'p_transfer_reason': input.transferReason,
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

      if (!mounted) {
        return (succeeded: true, reloadedFromConflict: false);
      }
      final nextVersion =
          parseHeadTransferPositiveRowVersion(
            rpcMap['new_head'] is Map
                ? (rpcMap['new_head'] as Map)['row_version']
                : rpcMap['new_head_row_version'],
          ) ??
          (newHeadVersion + 1);

      _suppressTextListeners = true;
      try {
        setState(() {
          _isExistingHeadRecord = true;
          _headMemberId = _memberId;
          _houseHasHead = true;
          _houseHeadName = fullName;
          _legacyHeaCount = 0;
          _legacyHeaMemberId = null;
          _rowVersion = nextVersion;
          _selectedRelationOption = 'Head';
          _otherRelationController.clear();
          _lastSyncedValues = _captureRawValues();
          _hasSavedInSession = true;
          _errorDetail = null;
          _feedbackState = _MemberAutosaveState.saved;
        });
      } finally {
        _suppressTextListeners = false;
      }

      if (rpcMap.containsKey('completeness') ||
          rpcMap.containsKey('household_status') ||
          rpcMap.containsKey('status')) {
        _applyCompletionPayload(rpcMap);
      } else {
        unawaited(_loadHouseCompletionStatus());
      }

      _showTransferSnack(
        'Household Head updated to ${input.newHeadFullName}',
        isError: false,
      );
      return (succeeded: true, reloadedFromConflict: false);
    } catch (error) {
      if (isResidentTransferVersionConflict(error)) {
        try {
          await _reloadLatestFromServer();
          unawaited(_loadHouseCompletionStatus());
          didReloadFromConflict = true;
        } catch (_) {}
      }
      if (mounted) {
        _showTransferSnack(
          safeResidentTransferErrorMessage(error),
          isError: true,
        );
      }
      return (succeeded: false, reloadedFromConflict: didReloadFromConflict);
    } finally {
      if (mounted) {
        setState(() {
          _transferringHead = false;
        });
      }
    }
  }

  Future<void> _reloadLatestFromServer() async {
    if (_reloading || _isWriting) return;
    _debounceTimer?.cancel();
    setState(() {
      _reloading = true;
      _errorDetail = null;
    });

    try {
      final latest = await _fetchLatestMemberRow();
      if (!mounted) return;

      if (latest != null) {
        final replacementHealth = HealthConditionsController(
          existingMember: latest,
        );
        replacementHealth.addListener(_onHealthControllerChanged);
        replacementHealth.otherDetailsController.addListener(
          _onDebouncedTextFieldChanged,
        );
        final oldHealth = _healthController;
        oldHealth.removeListener(_onHealthControllerChanged);
        oldHealth.otherDetailsController.removeListener(
          _onDebouncedTextFieldChanged,
        );

        setState(() {
          _healthController = replacementHealth;
          _persistedOnServer = true;
          _rowVersion = _parseRowVersion(latest['row_version']);
          _isExistingHeadRecord = _isHeadRelation(
            _cleanText(latest['relation']),
          );
          if (_isExistingHeadRecord) {
            _houseHasHead = true;
            _headMemberId = _memberId;
            _houseHeadName = _cleanText(latest['full_name']) ?? _houseHeadName;
          } else if (_headMemberId == _memberId) {
            _houseHasHead = false;
            _headMemberId = null;
            _houseHeadName = null;
          }
          _applyMemberDataToControllers(latest);
          _feedbackState = _MemberAutosaveState.saved;
          _hasSavedInSession = true;
        });
        oldHealth.dispose();
      } else {
        setState(() {
          _persistedOnServer = false;
          _rowVersion = null;
          _lastSyncedValues = _captureRawValues();
          _attemptedInsertSnapshots.clear();
          _feedbackState = _MemberAutosaveState.idle;
        });
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _errorDetail = _friendlySaveError(error);
        _feedbackState = _MemberAutosaveState.error;
      });
    } finally {
      if (mounted) {
        setState(() => _reloading = false);
      }
    }
  }

  Future<void> _safePop(dynamic result) async {
    if (!mounted) return;
    if (!_forceAllowPop) {
      setState(() => _forceAllowPop = true);
      await WidgetsBinding.instance.endOfFrame;
    }
    if (mounted) {
      Navigator.of(context).pop(result);
    }
  }

  Future<void> _handleBackNavigation() async {
    if (_navigatingBack) return;
    _navigatingBack = true;

    try {
      _debounceTimer?.cancel();

      final hadInFlightWrite = _isWriting;
      if (_isWriting) {
        await _activeWriteFuture;
      }

      if (mounted &&
          !_hasVersionConflict &&
          (!hadInFlightWrite ||
              _feedbackState != _MemberAutosaveState.error) &&
          _hasValidUnsavedChanges()) {
        await _enqueueWrite(rethrowError: false);
      }

      if (!mounted) return;

      if (_hasVersionConflict ||
          _feedbackState == _MemberAutosaveState.error ||
          _hasValidUnsavedChanges() ||
          _hasExistingHeadForNewMember ||
          _hasDeferredValidationPending) {
        final isConflict = _hasVersionConflict;
        final isDeferredHealth =
            !isConflict &&
            _feedbackState != _MemberAutosaveState.error &&
            _hasIncompleteOtherHealthSelection;
        final isInvalidAge =
            !isConflict &&
            _feedbackState != _MemberAutosaveState.error &&
            !isDeferredHealth &&
            _hasInvalidManualAge;
        final isNewLegacyHea =
            !isConflict &&
            _feedbackState != _MemberAutosaveState.error &&
            !isDeferredHealth &&
            !isInvalidAge &&
            _hasNewLegacyHeaEntry;
        final isIncompleteOtherRelation =
            !isConflict &&
            _feedbackState != _MemberAutosaveState.error &&
            !isDeferredHealth &&
            !isInvalidAge &&
            !isNewLegacyHea &&
            (_hasIncompleteOtherRelationSelection ||
                _hasHeadInOtherRelationSelection ||
                _hasInvalidOtherRelationText);
        final isIncompleteOtherEducation =
            !isConflict &&
            _feedbackState != _MemberAutosaveState.error &&
            !isDeferredHealth &&
            !isInvalidAge &&
            !isNewLegacyHea &&
            !isIncompleteOtherRelation &&
            (_hasIncompleteOtherEducationSelection ||
                _hasInvalidOtherEducationText);
        final isIncompleteOtherOccupation =
            !isConflict &&
            _feedbackState != _MemberAutosaveState.error &&
            !isDeferredHealth &&
            !isInvalidAge &&
            !isNewLegacyHea &&
            !isIncompleteOtherRelation &&
            !isIncompleteOtherEducation &&
            (_hasIncompleteOtherOccupationSelection ||
                _hasInvalidOtherOccupationText);
        final isPendingHeadTransfer =
            !isConflict &&
            _feedbackState != _MemberAutosaveState.error &&
            !isDeferredHealth &&
            !isInvalidAge &&
            !isNewLegacyHea &&
            !isIncompleteOtherRelation &&
            !isIncompleteOtherEducation &&
            !isIncompleteOtherOccupation &&
            _isPendingHeadTransfer;
        final isInvalidHeadEntry =
            !isConflict &&
            _feedbackState != _MemberAutosaveState.error &&
            !isDeferredHealth &&
            !isInvalidAge &&
            !isNewLegacyHea &&
            !isIncompleteOtherRelation &&
            !isIncompleteOtherEducation &&
            !isIncompleteOtherOccupation &&
            !isPendingHeadTransfer &&
            _hasInvalidHeadEntry;
        final isPendingHeadReplacement =
            !isConflict &&
            _feedbackState != _MemberAutosaveState.error &&
            !isDeferredHealth &&
            !isInvalidAge &&
            !isNewLegacyHea &&
            !isIncompleteOtherRelation &&
            !isIncompleteOtherEducation &&
            !isIncompleteOtherOccupation &&
            !isPendingHeadTransfer &&
            !isInvalidHeadEntry &&
            _hasExistingHeadForNewMember;
        final isDuplicateHead =
            !isConflict &&
            _feedbackState != _MemberAutosaveState.error &&
            !isDeferredHealth &&
            !isInvalidAge &&
            !isNewLegacyHea &&
            !isIncompleteOtherRelation &&
            !isIncompleteOtherEducation &&
            !isIncompleteOtherOccupation &&
            !isPendingHeadTransfer &&
            !isInvalidHeadEntry &&
            !isPendingHeadReplacement &&
            _hasDuplicateHeadSelection;
        final isMissingHeadName =
            !isConflict &&
            _feedbackState != _MemberAutosaveState.error &&
            !isDeferredHealth &&
            !isInvalidAge &&
            !isNewLegacyHea &&
            !isIncompleteOtherRelation &&
            !isIncompleteOtherEducation &&
            !isIncompleteOtherOccupation &&
            !isPendingHeadTransfer &&
            !isInvalidHeadEntry &&
            !isDuplicateHead &&
            _hasMissingRequiredHeadName;
        final isMissingPostSubmitCore =
            !isConflict &&
            _feedbackState != _MemberAutosaveState.error &&
            !isDeferredHealth &&
            !isInvalidAge &&
            !isNewLegacyHea &&
            !isIncompleteOtherRelation &&
            !isIncompleteOtherEducation &&
            !isIncompleteOtherOccupation &&
            !isPendingHeadTransfer &&
            !isInvalidHeadEntry &&
            !isDuplicateHead &&
            !isMissingHeadName &&
            _hasMissingRequiredPostSubmitCore;

        final String dialogTitle;
        final String dialogBody;
        final String stayLabel;

        if (isConflict) {
          dialogTitle = 'Version Conflict';
          dialogBody =
              'Record changed elsewhere; reload to avoid overwriting newer information.\n\n'
              'Stay on this form to reload the latest member details, or leave and discard your local conflicting edits.';
          stayLabel = 'Stay & Reload';
        } else if (isDeferredHealth) {
          dialogTitle = 'Incomplete Health Condition';
          dialogBody =
              'You selected "Other health condition: Yes" without entering a description, '
              'so that condition could not be saved yet. All other completed details remain saved.\n\n'
              'Stay to specify the condition or leave without saving that selection?';
          stayLabel = 'Stay & Edit';
        } else if (isInvalidAge) {
          dialogTitle = 'Invalid Age Entry';
          dialogBody =
              'Age must be a whole number from 0 to 130 to be saved.\n\n'
              'Stay to correct the age or leave without saving the invalid value?';
          stayLabel = 'Stay & Edit';
        } else if (isNewLegacyHea) {
          dialogTitle = 'Incomplete Relationship ("hea")';
          dialogBody =
              'Relationship "hea" is incomplete and was not saved. Select "Head" or enter the member\'s full family relationship.\n\n'
              'Stay to complete the relationship or leave without saving that entry?';
          stayLabel = 'Stay & Edit';
        } else if (isIncompleteOtherRelation) {
          dialogTitle = 'Specify Relationship';
          dialogBody = _hasHeadInOtherRelationSelection
              ? 'Select "Head" directly from Relation to Head instead of typing "Head" under Other.\n\n'
                    'Stay to update the relationship or leave without saving that entry?'
              : 'Enter the relationship details for "Other" so it can be saved.\n\n'
                    'Stay to specify the relationship or leave without saving that entry?';
          stayLabel = 'Stay & Edit';
        } else if (isIncompleteOtherEducation) {
          dialogTitle = isEducationDetailsRequired(_selectedEducationOption)
              ? 'Specify Educational Qualification / Course'
              : 'Specify Class / Course';
          final eduIssue = validateMemberEducationDetails(
            _educationDetailsController.text,
            selectedEducation: _selectedEducationOption,
          );
          dialogBody =
              '${eduIssue ?? 'Enter valid education or course details so it can be saved.'}\n\n'
              'Stay to update education or leave without saving that entry?';
          stayLabel = 'Stay & Edit';
        } else if (isIncompleteOtherOccupation) {
          dialogTitle = isOccupationDetailsRequired(_selectedOccupationOption)
              ? 'Specify Occupation'
              : 'Specify Job / Occupation';
          final occIssue = validateMemberOccupationDetails(
            _occupationDetailsController.text,
            selectedOccupation: _selectedOccupationOption,
          );
          dialogBody =
              '${occIssue ?? 'Enter valid job or occupation details so it can be saved.'}\n\n'
              'Stay to update occupation or leave without saving that entry?';
          stayLabel = 'Stay & Edit';
        } else if (isPendingHeadTransfer) {
          dialogTitle = 'Confirm Household Head Change';
          dialogBody =
              'Confirm the Household Head transfer to designate this member as Household Head and save your changes.\n\n'
              'Stay to update the relationship, or leave without applying these changes?';
          stayLabel = 'Stay & Confirm';
        } else if (isInvalidHeadEntry) {
          dialogTitle = _hasUnconfirmedStatusHeadEntry
              ? 'Household Status Verification Required'
              : 'Resolve Ambiguous Head Records';
          dialogBody = _hasUnconfirmedStatusHeadEntry
              ? '${_headEntryHintMessage()}\n\nStay on this form or leave without saving these changes?'
              : '${_headEntryHintMessage()}\n\nStay to update their relationship or leave without saving these changes?';
          stayLabel = 'Stay & Edit';
        } else if (isPendingHeadReplacement) {
          final existingHead = _knownExistingHeadName;
          final existingDetail = existingHead != null ? ' ($existingHead)' : '';
          dialogTitle = 'Confirm Household Head Replacement';
          dialogBody =
              'Saving this new member as Household Head will permanently delete the existing Head record$existingDetail. Tap Save to confirm replacement, or stay to choose a family relationship.\n\n'
              'Stay on this form or leave without saving these changes?';
          stayLabel = 'Stay & Edit';
        } else if (isDuplicateHead) {
          dialogTitle = 'Household Head Already Registered';
          dialogBody =
              'This household already has a Household Head record. Only one Household Head per household is allowed.\n\n'
              'Stay to choose another relation (such as Wife, Son, or Daughter) or leave without saving that selection?';
          stayLabel = 'Stay & Edit';
        } else if (isMissingHeadName) {
          dialogTitle = 'Household Head Name Required';
          dialogBody =
              'Please enter the Household Head\'s full name before saving.\n\n'
              'Stay to enter a name or leave without saving the blank change?';
          stayLabel = 'Stay & Edit';
        } else if (isMissingPostSubmitCore) {
          dialogTitle = 'Required Member Information';
          dialogBody = _persistedOnServer
              ? 'Full Name and Gender cannot be left blank once your household is in Pending review or Approved.\n\n'
                    'Stay to restore valid details or leave without saving that blank value?'
              : 'Enter both Full Name and Gender before adding a new member to a Pending review or Approved household.\n\n'
                    'Stay to complete these fields or leave and discard this entry?';
          stayLabel = 'Stay & Edit';
        } else {
          dialogTitle = 'Unsaved Changes';
          dialogBody =
              'Could not save your latest changes (${_errorDetail ?? 'connection problem'}).\n\n'
              'Stay to retry saving, or leave and discard your unsaved edits.';
          stayLabel = 'Stay & Retry';
        }

        final discardAndLeave = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            title: Text(dialogTitle),
            content: Text(dialogBody),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: const Text(
                  'Leave Anyway',
                  style: TextStyle(color: Color(0xFFD32F2F)),
                ),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _green,
                  foregroundColor: Colors.white,
                  elevation: 0,
                ),
                onPressed: () => Navigator.of(ctx).pop(false),
                child: Text(stayLabel),
              ),
            ],
          ),
        );

        if (!mounted) return;
        if (discardAndLeave == true) {
          await _safePop(_hasSavedInSession);
        }
        return;
      }

      await _safePop(_hasSavedInSession);
    } finally {
      _navigatingBack = false;
    }
  }

  // ── Helper UI Widgets ──────────────────────────────────────

  String _householdCompletionLabel() {
    if (_houseStatusLoadState == _HouseStatusLoadState.loading) {
      return 'Verifying household status…';
    }
    if (_houseStatusLoadState == _HouseStatusLoadState.failed) {
      return 'Household status unconfirmed';
    }
    switch (_householdStatus) {
      case 'approved':
        return 'Approved';
      case 'pending':
        return 'Pending review';
      default:
        return 'Incomplete — missing information';
    }
  }

  Widget _buildSaveStatusBanner() {
    late final Color bgColor;
    late final Color borderColor;
    late final Color textColor;
    late final IconData icon;
    late final String title;

    final hasBlockedHeadEntry =
        _hasNewLegacyHeaEntry ||
        _hasIncompleteOtherRelationSelection ||
        _hasHeadInOtherRelationSelection ||
        _hasInvalidOtherRelationText ||
        _hasInvalidHeadEntry ||
        _hasDuplicateHeadSelection;
    final pendingHeadTransfer = _isPendingHeadTransfer;
    final pendingHeadReplacement = _hasExistingHeadForNewMember;

    switch (_feedbackState) {
      case _MemberAutosaveState.idle:
      case _MemberAutosaveState.pending:
      case _MemberAutosaveState.saving:
      case _MemberAutosaveState.saved:
        if (_feedbackState == _MemberAutosaveState.saving) {
          bgColor = const Color(0xFFF0FDF4);
          borderColor = const Color(0xFFBBF7D0);
          textColor = _green;
          icon = Icons.sync_rounded;
          title = _transferringHead ? 'Transferring Household Head…' : 'Saving…';
        } else if (pendingHeadTransfer) {
          bgColor = const Color(0xFFFFFBEB);
          borderColor = const Color(0xFFFDE68A);
          textColor = const Color(0xFFB45309);
          icon = Icons.verified_user_outlined;
          title = 'Confirm Household Head change to save';
        } else if (pendingHeadReplacement) {
          bgColor = const Color(0xFFFFFBEB);
          borderColor = const Color(0xFFFDE68A);
          textColor = const Color(0xFFB45309);
          icon = Icons.warning_amber_rounded;
          title = 'Tap Save to confirm replacing Head';
        } else if (hasBlockedHeadEntry) {
          bgColor = const Color(0xFFFFFBEB);
          borderColor = const Color(0xFFFDE68A);
          textColor = const Color(0xFFB45309);
          icon = Icons.warning_amber_rounded;
          title = _hasNewLegacyHeaEntry || _hasIncompleteOtherRelationSelection
              ? 'Incomplete relationship not saved'
              : 'Head change not saved';
        } else if (_feedbackState == _MemberAutosaveState.pending) {
          bgColor = const Color(0xFFF0FDF4);
          borderColor = const Color(0xFFBBF7D0);
          textColor = _green;
          icon = Icons.sync_rounded;
          title = 'Saving…';
        } else if (_feedbackState == _MemberAutosaveState.saved) {
          bgColor = const Color(0xFFE8F5E9);
          borderColor = const Color(0xFFA5D6A7);
          textColor = _green;
          icon = Icons.cloud_done_outlined;
          title = 'Saved';
        } else {
          bgColor = const Color(0xFFF3F4F6);
          borderColor = const Color(0xFFE5E7EB);
          textColor = const Color(0xFF4B5563);
          icon = Icons.cloud_queue_outlined;
          title = 'Changes save automatically';
        }
      case _MemberAutosaveState.error:
        bgColor = const Color(0xFFFEF2F2);
        borderColor = const Color(0xFFFECACA);
        textColor = const Color(0xFFB91C1C);
        icon = Icons.cloud_off_rounded;
        title = 'Save failed — retry';
      case _MemberAutosaveState.conflict:
        bgColor = const Color(0xFFFFFBEB);
        borderColor = const Color(0xFFFDE68A);
        textColor = const Color(0xFFB45309);
        icon = Icons.warning_amber_rounded;
        title =
            'Record changed elsewhere; reload to avoid overwriting newer information.';
    }

    final headConversionHint = _headEntryHintMessage();
    final pendingHint = _hasIncompleteOtherHealthSelection
        ? 'Specify "Other health condition" details above to save that selection.'
        : (_hasInvalidManualAge
              ? 'Age must be 0–130 before that field can save.'
              : (_hasNewLegacyHeaEntry
                    ? 'Relationship "hea" is incomplete and cannot be saved. Select "Head" or enter a full family relationship.'
                    : (_hasIncompleteOtherRelationSelection
                          ? 'Specify the relationship above before saving.'
                          : (_hasHeadInOtherRelationSelection
                                ? 'Select "Head" directly from Relation to Head instead of typing "Head" under Other.'
                                : (_hasInvalidOtherRelationText
                                      ? 'Specify a valid relationship (max 80 characters) to save.'
                                      : (pendingHeadTransfer
                                            ? 'Select "Head" when ready to confirm the Household Head transfer, or choose a family relationship.'
                                            : (headConversionHint ??
                                                  (pendingHeadReplacement
                                                        ? 'Saving as Head will permanently delete the existing Head${_knownExistingHeadName != null ? ' (${_knownExistingHeadName!})' : ''}. Tap Save when ready.'
                                                        : (_hasDuplicateHeadSelection
                                                              ? (_anotherMemberIsHead
                                                                    ? 'This household already has a Household Head. Choose another relation (e.g. Wife, Son, Daughter).'
                                                                    : 'A member with incomplete "hea" relationship already exists. Update or set that member as Household Head instead.')
                                                              : (_hasMissingRequiredHeadName
                                                                    ? 'Household Head Full Name is required.'
                                                                    : (_hasMissingRequiredPostSubmitCore
                                                                          ? (_persistedOnServer
                                                                                ? 'Full Name and Gender are required once in Pending review or Approved.'
                                                                                : 'Enter both Full Name and Gender to add this member to a Pending review or Approved household.')
                                                                          : null)))))))))));

    final incompleteCount =
        (_completeness?['incomplete_member_count'] as num?)?.toInt() ?? 0;
    final allMembersEntered =
        _completeness?['all_members_entered'] == true &&
        _completeness?['members_valid'] == true &&
        _completeness?['has_head_member'] == true &&
        _completeness?['head_member_valid'] == true &&
        _completeness?['head_name_matches'] == true &&
        incompleteCount == 0;
    final completionLabel = _householdCompletionLabel();

    return Container(
      key: const ValueKey('member_form_autosave_status'),
      margin: const EdgeInsets.only(bottom: 20),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: borderColor),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (_feedbackState == _MemberAutosaveState.saving || _reloading)
            SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: textColor,
              ),
            )
          else
            Icon(icon, size: 18, color: textColor),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: textColor,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      Text(
                        completionLabel,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: textColor.withValues(alpha: 0.9),
                        ),
                      ),
                      if (allMembersEntered &&
                          _isHouseholdStatusConfirmed &&
                          _householdStatus == 'draft')
                        const Text(
                          '• All household members entered',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: _green,
                          ),
                        ),
                    ],
                  ),
                ),
                if (_feedbackState == _MemberAutosaveState.error &&
                    _errorDetail != null &&
                    _errorDetail!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      _errorDetail!,
                      style: TextStyle(
                        fontSize: 12,
                        color: textColor.withValues(alpha: 0.9),
                      ),
                    ),
                  ),
                if (_feedbackState != _MemberAutosaveState.conflict &&
                    pendingHint != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      pendingHint,
                      style: const TextStyle(
                        fontSize: 12,
                        color: Color(0xFFB45309),
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (_feedbackState == _MemberAutosaveState.error)
            TextButton(
              onPressed: _isWriting
                  ? null
                  : () => unawaited(_enqueueWrite(rethrowError: false)),
              child: const Text('Retry'),
            )
          else if (_feedbackState == _MemberAutosaveState.conflict)
            TextButton(
              onPressed: _reloading ? null : _reloadLatestFromServer,
              child: const Text('Reload'),
            ),
        ],
      ),
    );
  }

  Widget _sectionCard({required String title, required List<Widget> children}) {
    IconData sectionIcon;
    switch (title) {
      case 'BASIC DETAILS':
        sectionIcon = Icons.person_outline_rounded;
        break;
      case 'PERSONAL & EDUCATION':
        sectionIcon = Icons.school_outlined;
        break;
      case 'REMARKS':
        sectionIcon = Icons.notes_rounded;
        break;
      default:
        sectionIcon = Icons.info_outline_rounded;
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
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
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(5),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE8F5E9),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(sectionIcon, color: _green, size: 14),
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
            const Divider(height: 24, color: Color(0xFFF3F4F6)),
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
          Flexible(
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Color(0xFF374151),
              ),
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
    Key? fieldKey,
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
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _fieldLabel(label, required: required),
          TextFormField(
            key: fieldKey,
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
                color: Color(0xFFBBBBBB),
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
                horizontal: 16,
                vertical: 16,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(color: _green, width: 1.8),
              ),
              errorBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(color: Color(0xFFEF4444)),
              ),
              focusedErrorBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(color: Color(0xFFEF4444), width: 1.8),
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
    Key? fieldKey,
    required String label,
    required IconData icon,
    required List<String> items,
    required String? value,
    required void Function(String?) onChanged,
    String? hint,
    Widget? suffixIcon,
    bool required = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _fieldLabel(label, required: required),
          DropdownButtonFormField<String>(
            key: fieldKey ?? ValueKey('member_dropdown_$label'),
            value: value,
            isExpanded: true,
            style: const TextStyle(fontSize: 14, color: Color(0xFF111827)),
            dropdownColor: Colors.white,
            borderRadius: BorderRadius.circular(16),
            icon: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (suffixIcon != null) suffixIcon,
                const Icon(
                  Icons.keyboard_arrow_down_rounded,
                  color: Color(0xFF9CA3AF),
                ),
              ],
            ),
            hint: hint != null
                ? Text(
                    hint,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xFFBBBBBB),
                      fontSize: 13,
                    ),
                  )
                : null,
            decoration: InputDecoration(
              prefixIcon: Icon(icon, color: _green, size: 18),
              filled: true,
              fillColor: const Color(0xFFF9FAFB),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 16,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(color: _green, width: 1.8),
              ),
            ),
            items: items
                .map(
                  (e) => DropdownMenuItem(
                    value: e,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text(e),
                    ),
                  ),
                )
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

  Widget _buildAdditionalInformationCard() {
    return Container(
      margin: const EdgeInsets.only(bottom: 20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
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
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(5),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE8F5E9),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Icon(
                    Icons.info_outline_rounded,
                    size: 14,
                    color: _green,
                  ),
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'ADDITIONAL INFORMATION',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: _green,
                      letterSpacing: 1.0,
                    ),
                  ),
                ),
              ],
            ),
            const Divider(height: 24, color: Color(0xFFF3F4F6)),
            TriStateBooleanField(
              fieldKey: 'additional_is_orphan_under_18',
              label: 'Orphan (under 18 years old)',
              value: _isOrphanUnder18,
              onSelectChoice: (choice) {
                setState(() {
                  _isOrphanUnder18 =
                      _isOrphanUnder18 == choice ? null : choice;
                });
                _onSelectionChanged();
              },
            ),
            const SizedBox(height: 16),
            _dropdown(
              fieldKey: const ValueKey('additional_blood_group_dropdown'),
              label: 'Blood Group',
              icon: Icons.bloodtype_outlined,
              hint: 'Select blood group',
              items: _bloodGroups,
              value: _bloodGroup,
              suffixIcon: _bloodGroup != null
                  ? IconButton(
                      key: const ValueKey('additional_blood_group_clear'),
                      icon: const Icon(
                        Icons.clear_rounded,
                        size: 18,
                        color: Color(0xFF6B7280),
                      ),
                      tooltip: 'Clear Blood Group',
                      onPressed: () {
                        setState(() => _bloodGroup = null);
                        _onSelectionChanged();
                      },
                    )
                  : null,
              onChanged: (v) {
                setState(() => _bloodGroup = v);
                _onSelectionChanged();
              },
            ),
            TriStateBooleanField(
              fieldKey: 'additional_interested_in_blood_donation',
              label: 'Interested in donating blood?',
              value: _interestedInBloodDonation,
              onSelectChoice: (choice) {
                setState(() {
                  _interestedInBloodDonation =
                      _interestedInBloodDonation == choice ? null : choice;
                });
                _onSelectionChanged();
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _canPopImmediately,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        unawaited(_handleBackNavigation());
      },
      child: Scaffold(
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
            onPressed: _handleBackNavigation,
          ),
          title: Text(
            _isExistingHeadRecord
                ? 'Edit Household Head'
                : (_isEditMode
                      ? 'Edit Member'
                      : (widget.isAddingHead
                            ? 'Add Household Head'
                            : 'Add Member')),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
          actions: [
            if (!_persistedOnServer || _hasExistingHeadForNewMember)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: TextButton.icon(
                  key: const ValueKey('member_form_save_button'),
                  onPressed: _savingExplicitly || _transferringHead || _reloading
                      ? null
                      : _handleExplicitSavePressed,
                  icon: const Icon(
                    Icons.save_rounded,
                    color: Colors.white,
                    size: 18,
                  ),
                  label: const Text(
                    'Save',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
          ],
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 540),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildSaveStatusBanner(),

                    // ── Section 1: Basic Details ───────────────────────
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
                          onChanged: (v) {
                            setState(() => _gender = v);
                            _onSelectionChanged();
                          },
                          required: true,
                        ),
                        _field(
                          controller: _dobController,
                          label: 'Date of Birth',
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
                        _buildRelationSection(),
                      ],
                    ),

                    // ── Section 2: Personal & Education ───────────────
                    _sectionCard(
                      title: 'PERSONAL & EDUCATION',
                      children: [
                        _dropdown(
                          label: 'Marital Status',
                          icon: Icons.favorite_border_rounded,
                          items: _maritalOptions,
                          value: _maritalStatus,
                          onChanged: (v) {
                            setState(() {
                              _maritalStatus = v;
                              if (!_isUnmarriedAfter30Eligible(v)) {
                                _unmarriedAfter30 = null;
                              }
                            });
                            _onSelectionChanged();
                          },
                        ),
                        if (_isUnmarriedAfter30Eligible(_maritalStatus))
                          _dropdown(
                            fieldKey: const ValueKey(
                              'member_unmarried_after_30_dropdown',
                            ),
                            label: 'Are you unmarried after 30 years of age?',
                            icon: Icons.help_outline_rounded,
                            hint: 'Select Yes, No, or Not Applicable',
                            items: _unmarriedAfter30Options,
                            value: _unmarriedAfter30,
                            suffixIcon: _unmarriedAfter30 != null
                                ? IconButton(
                                    key: const ValueKey(
                                      'member_unmarried_after_30_clear',
                                    ),
                                    icon: const Icon(
                                      Icons.clear_rounded,
                                      size: 18,
                                      color: Color(0xFF6B7280),
                                    ),
                                    tooltip:
                                        'Clear Unmarried After 30 Years of Age',
                                    onPressed: () {
                                      setState(() => _unmarriedAfter30 = null);
                                      _onSelectionChanged();
                                    },
                                  )
                                : null,
                            onChanged: (v) {
                              setState(() => _unmarriedAfter30 = v);
                              _onSelectionChanged();
                            },
                          ),
                        _dropdown(
                          fieldKey: const ValueKey('member_education_dropdown'),
                          label: 'Educational Qualification',
                          icon: Icons.school_outlined,
                          items: memberEducationDropdownOptions,
                          value: _selectedEducationOption,
                          hint: 'Select educational qualification',
                          suffixIcon: _selectedEducationOption != null
                              ? IconButton(
                                  key: const ValueKey('member_education_clear'),
                                  icon: const Icon(
                                    Icons.clear_rounded,
                                    size: 18,
                                    color: Color(0xFF6B7280),
                                  ),
                                  tooltip: 'Clear Educational Qualification',
                                  onPressed: () {
                                    setState(() {
                                      _selectedEducationOption = null;
                                      _educationDetailsController.clear();
                                      _educationStatus = null;
                                    });
                                    _onSelectionChanged();
                                  },
                                )
                              : null,
                          onChanged: (v) {
                            setState(() {
                              _selectedEducationOption = v;
                              if (v == null || v == 'NIL') {
                                _educationDetailsController.clear();
                                _educationStatus = null;
                              }
                            });
                            _onSelectionChanged();
                          },
                        ),
                        if (doesEducationSupportDetails(
                          _selectedEducationOption,
                        ))
                          _field(
                            fieldKey: const ValueKey('member_education_details'),
                            controller: _educationDetailsController,
                            label:
                                isEducationDetailsRequired(
                                  _selectedEducationOption,
                                )
                                ? 'Specify Educational Qualification / Course'
                                : 'Specify Class / Course',
                            icon: Icons.edit_note_rounded,
                            required: isEducationDetailsRequired(
                              _selectedEducationOption,
                            ),
                            hint: educationDetailsHintText(
                              _selectedEducationOption,
                            ),
                            formatters: [
                              LengthLimitingTextInputFormatter(100),
                            ],
                            validator: (v) => validateMemberEducationDetails(
                              v,
                              selectedEducation: _selectedEducationOption,
                            ),
                          ),
                        if (doesEducationSupportDetails(
                          _selectedEducationOption,
                        ))
                          _dropdown(
                            fieldKey: const ValueKey(
                              'member_education_status_dropdown',
                            ),
                            label: 'Education Status',
                            icon: Icons.school_rounded,
                            items: memberEducationStatusOptions,
                            value: _educationStatus,
                            hint: 'Select education status',
                            suffixIcon: _educationStatus != null
                                ? IconButton(
                                    key: const ValueKey(
                                      'member_education_status_clear',
                                    ),
                                    icon: const Icon(
                                      Icons.clear_rounded,
                                      size: 18,
                                      color: Color(0xFF6B7280),
                                    ),
                                    tooltip: 'Clear Education Status',
                                    onPressed: () {
                                      setState(() => _educationStatus = null);
                                      _onSelectionChanged();
                                    },
                                  )
                                : null,
                            onChanged: (v) {
                              setState(() {
                                _educationStatus = v;
                                if (isOccupationHiddenForEducationStatus(v)) {
                                  _selectedOccupationOption = null;
                                  _occupationDetailsController.clear();
                                }
                              });
                              _onSelectionChanged();
                            },
                          ),
                        if (!_isOccupationHidden) ...[
                          _dropdown(
                            fieldKey: const ValueKey(
                              'member_occupation_dropdown',
                            ),
                            label: 'Occupation',
                            icon: Icons.work_outline_rounded,
                            items: memberOccupationDropdownOptions,
                            value: _selectedOccupationOption,
                            hint: 'Select occupation',
                            suffixIcon: _selectedOccupationOption != null
                                ? IconButton(
                                    key: const ValueKey(
                                      'member_occupation_clear',
                                    ),
                                    icon: const Icon(
                                      Icons.clear_rounded,
                                      size: 18,
                                      color: Color(0xFF6B7280),
                                    ),
                                    tooltip: 'Clear Occupation',
                                    onPressed: () {
                                      setState(() {
                                        _selectedOccupationOption = null;
                                        _occupationDetailsController.clear();
                                      });
                                      _onSelectionChanged();
                                    },
                                  )
                                : null,
                            onChanged: (v) {
                              setState(() {
                                _selectedOccupationOption = v;
                                if (v == null || v == 'NIL') {
                                  _occupationDetailsController.clear();
                                }
                              });
                              _onSelectionChanged();
                            },
                          ),
                          if (doesOccupationSupportDetails(
                            _selectedOccupationOption,
                          ))
                            _field(
                              fieldKey: const ValueKey(
                                'member_occupation_details',
                              ),
                              controller: _occupationDetailsController,
                              label: isOccupationDetailsRequired(
                                _selectedOccupationOption,
                              )
                                  ? 'Specify Occupation'
                                  : 'Specify Job / Occupation',
                              icon: Icons.edit_note_rounded,
                              required: isOccupationDetailsRequired(
                                _selectedOccupationOption,
                              ),
                              hint: occupationDetailsHintText(
                                _selectedOccupationOption,
                              ),
                              formatters: [
                                LengthLimitingTextInputFormatter(100),
                              ],
                              validator: (v) => validateMemberOccupationDetails(
                                v,
                                selectedOccupation: _selectedOccupationOption,
                              ),
                            ),
                        ],
                        _field(
                          controller: _madrasaController,
                          label: 'Madrasa Educational Qualification',
                          icon: Icons.menu_book_rounded,
                          hint: 'e.g. 7th class, 10th class, None',
                          textCapitalization: TextCapitalization.words,
                        ),
                        _dropdown(
                          fieldKey: const ValueKey(
                            'member_wants_competitive_exam_training_dropdown',
                          ),
                          label:
                              'Do you want training for competitive examinations?',
                          icon: Icons.workspace_premium_outlined,
                          hint:
                              'PSC, Entrance, and other competitive examinations',
                          items: const ['Yes', 'No'],
                          value: _wantsCompetitiveExamTraining == null
                              ? null
                              : (_wantsCompetitiveExamTraining! ? 'Yes' : 'No'),
                          suffixIcon: _wantsCompetitiveExamTraining != null
                              ? IconButton(
                                  key: const ValueKey(
                                    'member_wants_competitive_exam_training_clear',
                                  ),
                                  icon: const Icon(
                                    Icons.clear_rounded,
                                    size: 18,
                                    color: Color(0xFF6B7280),
                                  ),
                                  tooltip:
                                      'Clear Competitive Examination Training',
                                  onPressed: () {
                                    setState(
                                      () => _wantsCompetitiveExamTraining = null,
                                    );
                                    _onSelectionChanged();
                                  },
                                )
                              : null,
                          onChanged: (v) {
                            setState(() {
                              _wantsCompetitiveExamTraining = v == null
                                  ? null
                                  : (v == 'Yes');
                            });
                            _onSelectionChanged();
                          },
                        ),
                      ],
                    ),

                    // ── Section 3: Health Conditions & Special Needs ────
                    HealthConditionsSection(controller: _healthController),

                    // ── Section 4: Additional Information ──────────────
                    _buildAdditionalInformationCard(),

                    // ── Section 5: Remarks ────────────────────────────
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
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
  Widget _buildRelationSection() {
    final invalidNewLegacyHea = _hasNewLegacyHeaEntry;
    final invalidHeadEntry = _hasInvalidHeadEntry;
    final duplicateHead = !invalidHeadEntry && _hasDuplicateHeadSelection;
    final invalidOtherHead = _hasHeadInOtherRelationSelection;
    final hasRelationError =
        invalidNewLegacyHea ||
        invalidHeadEntry ||
        duplicateHead ||
        invalidOtherHead;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _dropdown(
          fieldKey: const ValueKey('member_relation_dropdown'),
          label: 'Relation to Head',
          icon: Icons.family_restroom_rounded,
          hint: 'Select relationship',
          items: memberRelationDropdownOptions,
          value: _selectedRelationOption,
          onChanged: _handleRelationOptionChanged,
        ),
        if (_selectedRelationOption == 'Other')
          _field(
            fieldKey: const ValueKey('member_relation_other_field'),
            controller: _otherRelationController,
            label: 'Specify Relationship',
            icon: Icons.edit_note_rounded,
            required: true,
            hint: 'e.g. Grandfather, Nephew, Late...',
            textCapitalization: TextCapitalization.words,
            validator: (val) => _isPersistedLegacyHea && _isLegacyHeaRelation(val)
                ? null
                : validateCustomMemberRelation(val),
          ),
        if (_isPersistedLegacyHea &&
            _isHouseholdStatusConfirmed &&
            !hasRelationError)
          Container(
            key: const ValueKey('legacy_hea_member_notice'),
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 8,
            ),
            decoration: BoxDecoration(
              color: const Color(0xFFFFFBEB),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFFDE68A)),
            ),
            child: Text(
              _canSetThisMemberAsHead
                  ? 'This member currently has an incomplete "hea" relationship. Select "Head" in Relation to Head to set them as Head, or specify their family relationship above.'
                  : 'This member currently has an incomplete "hea" relationship alongside an existing Household Head. Select or specify their actual family relationship above (for example, Father, Mother, Spouse, Son, or Daughter).',
              style: const TextStyle(
                fontSize: 12,
                color: Color(0xFF92400E),
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        if (_hasExistingHeadForNewMember && !hasRelationError)
          Container(
            key: const ValueKey('replace_existing_head_warning_banner'),
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: const Color(0xFFFFFBEB),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFFDE68A)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.only(top: 1),
                  child: Icon(
                    Icons.warning_amber_rounded,
                    size: 17,
                    color: Color(0xFFB45309),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'A Household Head already exists${_knownExistingHeadName != null ? ' (${_knownExistingHeadName!})' : ''}. Saving this member as Head will permanently delete the existing Head record. Tap Save when ready to confirm.',
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFF92400E),
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        if (hasRelationError)
          Container(
            key: ValueKey(
              invalidNewLegacyHea
                  ? 'invalid_legacy_hea_entry_banner'
                  : (invalidHeadEntry
                        ? 'invalid_head_conversion_error_banner'
                        : (invalidOtherHead
                              ? 'invalid_other_relation_head_banner'
                              : 'duplicate_head_error_banner')),
            ),
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: const Color(0xFFFFEBEE),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: const Color(0xFFC62828).withValues(alpha: 0.4),
              ),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.error_outline_rounded,
                  size: 17,
                  color: Color(0xFFC62828),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    invalidNewLegacyHea
                        ? 'Relationship cannot be incomplete "hea". Enter a full family relationship.'
                        : (invalidOtherHead
                              ? 'Select "Head" directly from the Relation to Head dropdown above instead.'
                              : (_headEntryHintMessage() ??
                                    'This household already has a Household Head. Choose another relation (e.g. Father, Mother, Spouse, Son, Daughter) before saving.')),
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFFC62828),
                    ),
                  ),
                ),
                if (_hasUnconfirmedStatusHeadEntry &&
                    _houseStatusLoadState == _HouseStatusLoadState.failed)
                  TextButton(
                    onPressed: _loadHouseCompletionStatus,
                    style: TextButton.styleFrom(
                      foregroundColor: const Color(0xFFC62828),
                      visualDensity: VisualDensity.compact,
                    ),
                    child: const Text('Retry'),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _VersionConflictException implements Exception {
  const _VersionConflictException();
}

class _HeadAlreadyExistsException implements Exception {
  final String message;
  const _HeadAlreadyExistsException(this.message);
}
