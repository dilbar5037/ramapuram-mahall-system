import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'health_conditions_section.dart';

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

  final String? initialHouseStatus;
  final bool isAddingHead;
  final String? initialHeadName;
  final bool? initialHouseHasHead;

  const MemberFormPage({
    super.key,
    required this.houseId,
    this.existingMember,
    this.initialHouseStatus,
    this.isAddingHead = false,
    this.initialHeadName,
    this.initialHouseHasHead,
  });

  @override
  State<MemberFormPage> createState() => _MemberFormPageState();
}

class _MemberFormPageState extends State<MemberFormPage> {
  static const Duration _autosaveDebounceDuration = Duration(milliseconds: 700);
  static const String _memberSelectColumns =
      'id, house_id, full_name, gender, date_of_birth, age, relation, '
      'marital_status, education, occupation, madrasa_education, disease, '
      'is_bedridden, has_cancer, has_kidney_disease, has_serious_illness, '
      'has_disability_over_40_percent, has_other_health_condition, '
      'other_health_condition_details, is_orphan_under_18, blood_group, '
      'interested_in_blood_donation, remarks, row_version, updated_at';

  static const List<String> _mutableFieldKeys = [
    'full_name',
    'gender',
    'date_of_birth',
    'age',
    'relation',
    'marital_status',
    'education',
    'occupation',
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
    'remarks',
  ];

  final _formKey = GlobalKey<FormState>();

  // ── Basic ─────────────────────────────────────────────────
  final _nameController = TextEditingController();
  final _dobController = TextEditingController();
  final _ageController = TextEditingController();
  final _relationController = TextEditingController();
  String? _gender;
  DateTime? _dateOfBirth;

  // ── Personal ──────────────────────────────────────────────
  String? _maritalStatus;
  final _educationController = TextEditingController();
  final _occupationController = TextEditingController();

  // ── Religious ─────────────────────────────────────────────
  final _madrasaController = TextEditingController();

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

  bool get _hasUnconfirmedStatusHeadEntry =>
      !_isHouseholdStatusConfirmed &&
      (_isEditingExistingNonHeadMember || !_persistedOnServer) &&
      _isHeadRelation(_relationController.text);

  bool get _hasInvalidPostSubmitHeadConversion =>
      _isHouseholdStatusConfirmed &&
      _isEditingExistingNonHeadMember &&
      _isSubmittedOrApproved &&
      _isHeadRelation(_relationController.text);

  bool get _hasInvalidDraftRelationHeadConversion =>
      _isHouseholdStatusConfirmed &&
      _isEditingExistingNonHeadMember &&
      !_isSubmittedOrApproved &&
      _persistedRelation != null &&
      _isHeadRelation(_relationController.text);

  bool get _hasInvalidHeadEntry =>
      _hasUnconfirmedStatusHeadEntry ||
      _hasInvalidPostSubmitHeadConversion ||
      _hasInvalidDraftRelationHeadConversion;

  String? _headEntryHintMessage() {
    if (_hasUnconfirmedStatusHeadEntry) {
      final action = _isEditMode
          ? 'Changing an existing member to Head'
          : 'Adding a Household Head member';
      return _isHouseholdStatusLoading
          ? 'Verifying household status. $action must wait until status is confirmed.'
          : 'Could not verify household status. $action is blocked until status is confirmed.';
    }
    if (_hasInvalidPostSubmitHeadConversion) {
      return 'Existing member relationship cannot be changed to Head after submission. Keep or enter their relationship (e.g. Wife, Son, Daughter).';
    }
    if (_hasInvalidDraftRelationHeadConversion) {
      return 'Existing member relationship ($_persistedRelation) cannot be converted to Household Head. Keep or update their family relationship.';
    }
    return null;
  }

  bool get _isSelectedAsHead =>
      !_hasInvalidHeadEntry &&
      (_isExistingHeadRecord || _isHeadRelation(_relationController.text));

  bool get _hasDuplicateHeadSelection =>
      !_hasInvalidHeadEntry &&
      !_isExistingHeadRecord &&
      _anotherMemberIsHead &&
      _isHeadRelation(_relationController.text);

  bool get _hasMissingRequiredHeadName =>
      _isSelectedAsHead &&
      _cleanText(_nameController.text) == null &&
      (_persistedOnServer || _houseHeadName != null);

  // ── Dropdown options ──────────────────────────────────────
  static const _genders = ['Male', 'Female', 'Other'];
  static const _maritalOptions = ['Single', 'Married', 'Divorced', 'Widowed'];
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
    _houseHasHead = widget.initialHouseHasHead;
    _houseHeadName = _cleanText(widget.initialHeadName);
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
      if (_isExistingHeadRecord && _relationController.text != 'Head') {
        _relationController.text = 'Head';
        _lastSyncedValues['relation'] = 'Head';
      }
    } else {
      _memberId = _generateUuidV4();
      _persistedOnServer = false;
      _rowVersion = null;
      if (widget.isAddingHead) {
        _relationController.text = 'Head';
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
      if (nextHouseHeadName != null) {
        _houseHeadName = nextHouseHeadName;
      }
    });
    if (!wasConfirmed &&
        _isHouseholdStatusConfirmed &&
        !_hasVersionConflict &&
        _hasValidUnsavedChanges()) {
      _scheduleDebouncedAutosave();
    }
  }

  void _attachListeners() {
    _nameController.addListener(_onDebouncedTextFieldChanged);
    _ageController.addListener(_onAgeTextChanged);
    _relationController.addListener(_onDebouncedTextFieldChanged);
    _educationController.addListener(_onDebouncedTextFieldChanged);
    _occupationController.addListener(_onDebouncedTextFieldChanged);
    _madrasaController.addListener(_onDebouncedTextFieldChanged);
    _remarksController.addListener(_onDebouncedTextFieldChanged);
    _healthController.addListener(_onHealthControllerChanged);
    _healthController.otherDetailsController.addListener(
      _onDebouncedTextFieldChanged,
    );
  }

  void _applyMemberDataToControllers(Map<String, dynamic> m) {
    _suppressTextListeners = true;
    try {
      _nameController.text = m['full_name']?.toString() ?? '';
      _relationController.text = m['relation']?.toString() ?? '';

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
      _isOrphanUnder18 = _parseTriState(m['is_orphan_under_18']);
      _bloodGroup = _valid(m['blood_group'], _bloodGroups);
      _interestedInBloodDonation = _parseTriState(
        m['interested_in_blood_donation'],
      );

      _madrasaController.text = m['madrasa_education']?.toString() ?? '';
      _educationController.text = m['education']?.toString() ?? '';
      _occupationController.text = m['occupation']?.toString() ?? '';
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
      'relation': _cleanText(_relationController.text),
      'marital_status': _maritalStatus,
      'education': _cleanText(_educationController.text),
      'occupation': _cleanText(_occupationController.text),
      'madrasa_education': _cleanText(_madrasaController.text),
      for (final spec in healthConditionSpecs)
        spec.key: _parseTriState(healthPayload[spec.key]),
      'other_health_condition_details': _cleanText(
        healthPayload['other_health_condition_details'],
      ),
      'is_orphan_under_18': _isOrphanUnder18,
      'blood_group': _bloodGroup,
      'interested_in_blood_donation': _interestedInBloodDonation,
      'remarks': _cleanText(_remarksController.text),
    };
  }

  /// Returns a save-safe snapshot: holds back an incomplete `has_other_health_condition`
  /// boolean + description pair, out-of-range manual age, or missing required
  /// core fields (`full_name`, `gender`) on submitted/approved households so valid
  /// changes continue autosaving without violating database integrity.
  Map<String, dynamic> _buildSaveableSnapshot([Map<String, dynamic>? raw]) {
    final current = Map<String, dynamic>.from(raw ?? _captureRawValues());

    final persistedAsHead =
        _persistedOnServer &&
        _isHeadRelation(_cleanText(_lastSyncedValues['relation']));
    final relText = _cleanText(current['relation']);

    if (_isExistingHeadRecord || persistedAsHead) {
      current['relation'] = 'Head';
    } else if (_isHeadRelation(relText)) {
      if (_hasInvalidHeadEntry || _anotherMemberIsHead) {
        if (!_persistedOnServer) {
          return Map<String, dynamic>.from(_lastSyncedValues);
        }
        current['relation'] = _lastSyncedValues['relation'];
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
    return changes;
  }

  bool _hasValidUnsavedChanges() => _computeChangedFields().isNotEmpty;

  bool get _canPopImmediately =>
      _forceAllowPop ||
      (!_isWriting &&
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
    _relationController.dispose();
    _educationController.dispose();
    _occupationController.dispose();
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

  Future<void> _enqueueWrite({required bool rethrowError}) async {
    _debounceTimer?.cancel();
    _needsAnotherWritePass = true;
    if (_activeWriteFuture != null) {
      await _activeWriteFuture;
      if (_activeWriteFuture == null &&
          _needsAnotherWritePass &&
          mounted &&
          !_hasVersionConflict &&
          _hasValidUnsavedChanges()) {
        return _enqueueWrite(rethrowError: rethrowError);
      }
      return;
    }

    final completer = Completer<void>();
    _activeWriteFuture = completer.future;

    try {
      while (_needsAnotherWritePass && mounted && !_hasVersionConflict) {
        _needsAnotherWritePass = false;
        final saveable = _buildSaveableSnapshot();
        final changed = _computeChangedFields(saveable);
        if (changed.isEmpty) break;

        if (mounted) {
          setState(() {
            _errorDetail = null;
              _feedbackState = _MemberAutosaveState.saving;
          });
        }

        await _persistSnapshot(saveable: saveable, changed: changed);
      }

      if (mounted && !_hasVersionConflict && !_hasValidUnsavedChanges()) {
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

  Future<void> _persistSnapshot({
    required Map<String, dynamic> saveable,
    required Map<String, dynamic> changed,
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
        savedRow = await _executeInsert(insertPayload);
      } on PostgrestException catch (error) {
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
        MemberFormPage.testSaveHandler == null) {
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
    Map<String, dynamic> payload,
  ) async {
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

    debugPrint(
      'MemberFormPage: inserting new member id=$_memberId house_id=${widget.houseId}',
    );
    try {
      final raw = await Supabase.instance.client.rpc(
        'autosave_member',
        params: {
          'p_house_id': widget.houseId,
          'p_member_id': _memberId,
          'p_is_update': false,
          'p_expected_row_version': null,
          'p_payload': rpcPayload,
        },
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

    _lastSyncedValues = nextSynced;
    _hasSavedInSession = true;
    if (savedRow.containsKey('household_status') ||
        savedRow.containsKey('completeness')) {
      _applyCompletionPayload(savedRow);
    }
  }

  bool _rowHasDifferentValues(
    Map<String, dynamic> row,
    Map<String, dynamic> baseline, {
    bool allowTriggerAgeWhenDobSet = false,
  }) {
    for (final key in _mutableFieldKeys) {
      if (allowTriggerAgeWhenDobSet && key == 'age') {
        continue;
      }
      final rowValue = switch (key) {
        'age' => _parseAgeValue(row[key]),
        'gender' => _valid(row[key], _genders),
        'marital_status' => _valid(row[key], _maritalOptions),
        'blood_group' => _valid(row[key], _bloodGroups),
        'is_bedridden' ||
        'has_cancer' ||
        'has_kidney_disease' ||
        'has_serious_illness' ||
        'has_disability_over_40_percent' ||
        'has_other_health_condition' ||
        'is_orphan_under_18' ||
        'interested_in_blood_donation' => _parseTriState(row[key]),
        _ => _cleanText(row[key]),
      };
      if (rowValue != baseline[key]) return true;
    }
    return false;
  }

  String _friendlySaveError(Object error) {
    return error
        .toString()
        .replaceFirst('Exception: ', '')
        .replaceFirst('Bad state: ', '');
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
          }
          _applyMemberDataToControllers(latest);
          if (_isExistingHeadRecord && _relationController.text != 'Head') {
            _suppressTextListeners = true;
            try {
              _relationController.text = 'Head';
              _lastSyncedValues['relation'] = 'Head';
            } finally {
              _suppressTextListeners = false;
            }
          }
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
        final isInvalidHeadEntry =
            !isConflict &&
            _feedbackState != _MemberAutosaveState.error &&
            !isDeferredHealth &&
            !isInvalidAge &&
            _hasInvalidHeadEntry;
        final isDuplicateHead =
            !isConflict &&
            _feedbackState != _MemberAutosaveState.error &&
            !isDeferredHealth &&
            !isInvalidAge &&
            !isInvalidHeadEntry &&
            _hasDuplicateHeadSelection;
        final isMissingHeadName =
            !isConflict &&
            _feedbackState != _MemberAutosaveState.error &&
            !isDeferredHealth &&
            !isInvalidAge &&
            !isInvalidHeadEntry &&
            !isDuplicateHead &&
            _hasMissingRequiredHeadName;
        final isMissingPostSubmitCore =
            !isConflict &&
            _feedbackState != _MemberAutosaveState.error &&
            !isDeferredHealth &&
            !isInvalidAge &&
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
        } else if (isInvalidHeadEntry) {
          dialogTitle = _isEditMode
              ? 'Cannot Change Relation to Head'
              : 'Cannot Add Household Head';
          dialogBody = _hasUnconfirmedStatusHeadEntry
              ? '${_headEntryHintMessage()}\n\nStay on this form or leave without saving that entry?'
              : (_hasInvalidPostSubmitHeadConversion
                    ? 'Existing member relationship cannot be changed to Head after submission.\n\n'
                          'Stay to restore or update their relationship (such as Wife, Son, or Daughter), or leave without saving that entry?'
                    : 'An existing member with relationship "${_persistedRelation ?? ''}" cannot be converted to Household Head.\n\n'
                          'Stay to keep or update their relationship, or leave without saving that entry?');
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

    final hasUnsavedHeadEntry =
        _hasInvalidHeadEntry || _hasDuplicateHeadSelection;

    switch (_feedbackState) {
      case _MemberAutosaveState.idle:
        if (hasUnsavedHeadEntry) {
          bgColor = const Color(0xFFFFFBEB);
          borderColor = const Color(0xFFFDE68A);
          textColor = const Color(0xFFB45309);
          icon = Icons.warning_amber_rounded;
          title = 'Head relationship not saved';
        } else {
          bgColor = const Color(0xFFF3F4F6);
          borderColor = const Color(0xFFE5E7EB);
          textColor = const Color(0xFF4B5563);
          icon = Icons.cloud_queue_outlined;
          title = 'Changes save automatically';
        }
      case _MemberAutosaveState.pending:
      case _MemberAutosaveState.saving:
        bgColor = const Color(0xFFF0FDF4);
        borderColor = const Color(0xFFBBF7D0);
        textColor = _green;
        icon = Icons.sync_rounded;
        title = 'Saving…';
      case _MemberAutosaveState.saved:
        if (hasUnsavedHeadEntry) {
          bgColor = const Color(0xFFFFFBEB);
          borderColor = const Color(0xFFFDE68A);
          textColor = const Color(0xFFB45309);
          icon = Icons.warning_amber_rounded;
          title = 'Other changes saved — Head relationship not saved';
        } else {
          bgColor = const Color(0xFFE8F5E9);
          borderColor = const Color(0xFFA5D6A7);
          textColor = _green;
          icon = Icons.cloud_done_outlined;
          title = 'Saved';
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
              : (headConversionHint ??
                    (_hasDuplicateHeadSelection
                          ? 'This household already has a Household Head. Choose another relation (e.g. Wife, Son, Daughter).'
                          : (_hasMissingRequiredHeadName
                                ? 'Household Head Full Name is required.'
                                : (_hasMissingRequiredPostSubmitCore
                                      ? (_persistedOnServer
                                            ? 'Full Name and Gender are required once in Pending review or Approved.'
                                            : 'Enter both Full Name and Gender to add this member to a Pending review or Approved household.')
                                      : null)))));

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
      padding: const EdgeInsets.only(bottom: 18),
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
            menuMaxHeight: 320,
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
                            setState(() => _maritalStatus = v);
                            _onSelectionChanged();
                          },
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
    final persistedAsHead =
        _persistedOnServer &&
        _isHeadRelation(_cleanText(_lastSyncedValues['relation']));
    if (_isExistingHeadRecord || persistedAsHead) {
      return Container(
        key: const ValueKey('member_head_locked_card'),
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFFE8F5E9),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: _green.withValues(alpha: 0.35)),
        ),
        child: const Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.verified_user_rounded, size: 18, color: _green),
            SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Relation to Head: Head (Locked)',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: _green,
                    ),
                  ),
                  SizedBox(height: 3),
                  Text(
                    'This person is the registered Household Head. Updating Full Name automatically synchronizes Household Details.',
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.35,
                      color: Color(0xFF1B5E20),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _relationController,
      builder: (context, relValue, _) {
        final invalidHeadEntry = _hasInvalidHeadEntry;
        final duplicateHead =
            !invalidHeadEntry && _hasDuplicateHeadSelection;
        final hasRelationError = invalidHeadEntry || duplicateHead;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _field(
              controller: _relationController,
              label: 'Relation to Head',
              icon: Icons.family_restroom_rounded,
              hint: 'Head, Wife, Son, Daughter, Brother, Nephew, Uncle...',
              helperText: hasRelationError
                  ? null
                  : 'Enter Head for the household head. For other members, enter their actual relationship to the household head.',
              validator: (_) {
                if (_hasUnconfirmedStatusHeadEntry) {
                  return _isHouseholdStatusLoading
                      ? 'Household status must finish loading before saving a Household Head.'
                      : 'Household status could not be verified before saving a Household Head.';
                }
                if (_hasInvalidPostSubmitHeadConversion) {
                  return 'Existing member relationship cannot be changed to Head after submission.';
                }
                if (_hasInvalidDraftRelationHeadConversion) {
                  return 'Existing member relationship cannot be converted to Household Head.';
                }
                if (duplicateHead) {
                  return 'Only one Household Head is allowed per household.';
                }
                return null;
              },
            ),
            if (hasRelationError)
              Container(
                key: ValueKey(
                  invalidHeadEntry
                      ? 'invalid_head_conversion_error_banner'
                      : 'duplicate_head_error_banner',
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
                        _headEntryHintMessage() ??
                            'This household already has a Household Head. Change Relation to Head (e.g. Wife, Son, Daughter) before saving.',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFFC62828),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

class _VersionConflictException implements Exception {
  const _VersionConflictException();
}
