import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

enum _AutosaveFeedbackState { idle, pending, saving, saved, error, conflict }

class HouseDetailsPage extends StatefulWidget {
  final String houseId;
  final String houseNumber;

  /// Pass existing data to pre-fill the form in edit mode.
  final Map<String, dynamic>? existingData;

  /// Visible for testing: mock hook for database save.
  @visibleForTesting
  static Future<void> Function(
    Map<String, dynamic> payload, {
    required bool isEdit,
  })?
  testSaveHandler;

  /// Visible for testing: version-aware save hook returning the persisted row
  /// metadata (`id`, `row_version`, `mahall_ward_number`, `locality`), or `null`
  /// on an update to simulate a `row_version` conflict.
  @visibleForTesting
  static Future<Map<String, dynamic>?> Function(
    Map<String, dynamic> payload, {
    required bool isEdit,
    String? recordId,
    int? expectedRowVersion,
  })?
  testVersionedSaveHandler;

  /// Visible for testing: mock hook for loading the latest `house_details` row
  /// (used for unique `house_id` insert recovery and conflict reload).
  @visibleForTesting
  static Future<Map<String, dynamic>?> Function(String houseId)?
  testFetchLatestDetailsHandler;

  /// Visible for testing: mock hook for loading initial parent house defaults.
  @visibleForTesting
  static Future<Map<String, dynamic>?> Function(String houseId)?
  testLoadHouseDefaultsHandler;

  /// Visible for testing: mock hook for loading initial completeness/status.
  @visibleForTesting
  static Future<Map<String, dynamic>?> Function(String houseId)?
  testFetchCompletionStatusHandler;

  final String? initialHouseStatus;

  const HouseDetailsPage({
    super.key,
    required this.houseId,
    required this.houseNumber,
    this.existingData,
    this.initialHouseStatus,
  });

  @override
  State<HouseDetailsPage> createState() => _HouseDetailsPageState();
}

class _HouseDetailsPageState extends State<HouseDetailsPage> {
  static const Duration _autosaveDebounceDuration = Duration(milliseconds: 700);
  static const String _detailsSelectColumns =
      'id, house_id, mahall_house_number, head_name, father_name, '
      'father_alive, house_name, mahall_ward_number, locality, '
      'phone_number, whatsapp_number, house_type, '
      'ration_card_type, expected_member_count, row_version, updated_at';
  static const List<String> _mutableFieldKeys = [
    'head_name',
    'father_name',
    'father_alive',
    'house_name',
    'mahall_ward_number',
    'locality',
    'phone_number',
    'whatsapp_number',
    'house_type',
    'ration_card_type',
    'expected_member_count',
  ];

  final _formKey = GlobalKey<FormState>();

  // ── Controllers ────────────────────────────────────────────
  final _headNameController = TextEditingController();
  final _fatherNameController = TextEditingController();
  final _houseNameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _whatsAppNumberController = TextEditingController();
  final _expectedMemberCountController = TextEditingController();

  // ── Dropdown state ─────────────────────────────────────────
  String? _houseType;
  String? _wardNumber;
  String? _locality;
  String? _officialWard;
  String? _officialLocality;
  String? _rationCardType;
  bool? _fatherAlive;

  static const _fatherAliveOptions = ['Yes', 'No'];

  // ── Autosave & concurrency state ───────────────────────────
  String? _recordId;
  int? _rowVersion;
  Map<String, dynamic> _lastSyncedValues = {};
  final List<Map<String, dynamic>> _attemptedInsertSnapshots = [];
  final Set<String> _userEditedFields = <String>{};

  Timer? _debounceTimer;
  Future<void>? _activeWriteFuture;
  bool _needsAnotherWritePass = false;
  bool _suppressControllerListeners = false;
  bool _hasSavedInSession = false;
  bool _reloading = false;
  bool _navigatingBack = false;
  bool _forceAllowPop = false;

  _AutosaveFeedbackState _feedbackState = _AutosaveFeedbackState.idle;
  String? _errorDetail;
  String _householdStatus = 'draft';
  Map<String, dynamic>? _completeness;
  String? _validationWarning;

  bool get _isEditMode => widget.existingData != null;
  bool get _isWriting => _activeWriteFuture != null || _reloading;
  bool get _hasVersionConflict =>
      _feedbackState == _AutosaveFeedbackState.conflict;

  // ── Dropdown options ───────────────────────────────────────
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

  @override
  void initState() {
    super.initState();
    if (widget.initialHouseStatus != null &&
        widget.initialHouseStatus!.trim().isNotEmpty) {
      _householdStatus = widget.initialHouseStatus!.trim();
    }
    final d = widget.existingData;
    if (d != null) {
      _applyRecordToForm(d);
    } else {
      _lastSyncedValues = _captureCurrentValues();
    }
    unawaited(_loadParentHouseDefaults());
    unawaited(_loadCompletionStatus());

    _headNameController.addListener(
      () => _onTextFieldChanged('head_name'),
    );
    _fatherNameController.addListener(
      () => _onTextFieldChanged('father_name'),
    );
    _houseNameController.addListener(
      () => _onTextFieldChanged('house_name'),
    );
    _phoneController.addListener(
      () => _onTextFieldChanged('phone_number'),
    );
    _whatsAppNumberController.addListener(
      () => _onTextFieldChanged('whatsapp_number'),
    );
    _expectedMemberCountController.addListener(
      () => _onTextFieldChanged('expected_member_count'),
    );
  }

  void _applyRecordToForm(Map<String, dynamic> d) {
    _suppressControllerListeners = true;
    try {
      _recordId = _cleanText(d['id']);
      _rowVersion = _parseRowVersion(d['row_version']);
      _headNameController.text = d['head_name']?.toString() ?? '';
      _fatherNameController.text = d['father_name']?.toString() ?? '';
      _houseNameController.text = d['house_name']?.toString() ?? '';
      _wardNumber = _valid(d['mahall_ward_number'], _wardNumbers);
      _locality = _cleanText(d['locality']);
      _phoneController.text = d['phone_number']?.toString() ?? '';
      _whatsAppNumberController.text = d['whatsapp_number']?.toString() ?? '';
      final expectedCount = _parsePositiveInt(d['expected_member_count']);
      _expectedMemberCountController.text = expectedCount?.toString() ?? '';

      _houseType = _valid(d['house_type'], _houseTypes);
      _rationCardType = _valid(d['ration_card_type'], _rationCardTypes);

      final fa = d['father_alive'];
      if (fa == true) {
        _fatherAlive = true;
      } else if (fa == false) {
        _fatherAlive = false;
      } else {
        _fatherAlive = null;
      }

      _lastSyncedValues = _captureCurrentValues();
      _attemptedInsertSnapshots.clear();
      _userEditedFields.clear();
      _errorDetail = null;
      _validationWarning = null;
      _feedbackState = _AutosaveFeedbackState.idle;
    } finally {
      _suppressControllerListeners = false;
    }
  }

  Future<void> _loadCompletionStatus() async {
    try {
      final Map<String, dynamic>? comp;
      if (HouseDetailsPage.testFetchCompletionStatusHandler != null) {
        comp = await HouseDetailsPage.testFetchCompletionStatusHandler!(
          widget.houseId,
        );
      } else if (HouseDetailsPage.testSaveHandler != null ||
          HouseDetailsPage.testVersionedSaveHandler != null) {
        comp = null;
      } else {
        final raw = await Supabase.instance.client.rpc(
          'get_household_completion_status',
          params: {'p_house_id': widget.houseId},
        );
        comp = raw is Map ? Map<String, dynamic>.from(raw) : null;
      }
      if (comp == null || !mounted) return;
      _applyCompletionPayload(comp);
    } catch (_) {}
  }

  void _applyCompletionPayload(Map<String, dynamic> raw) {
    final nextStatus = _cleanText(raw['household_status'] ?? raw['status']);
    final nextCompleteness = raw['completeness'] is Map
        ? Map<String, dynamic>.from(raw['completeness'] as Map)
        : (raw.containsKey('all_members_entered')
              ? Map<String, dynamic>.from(raw)
              : null);
    if (!mounted) {
      if (nextStatus != null) _householdStatus = nextStatus;
      if (nextCompleteness != null) _completeness = nextCompleteness;
      return;
    }
    setState(() {
      if (nextStatus != null) {
        _householdStatus = nextStatus;
      }
      if (nextCompleteness != null) {
        _completeness = nextCompleteness;
      }
    });
  }

  Future<void> _loadParentHouseDefaults() async {
    try {
      final Map<String, dynamic>? res;
      if (HouseDetailsPage.testLoadHouseDefaultsHandler != null) {
        res = await HouseDetailsPage.testLoadHouseDefaultsHandler!(
          widget.houseId,
        );
      } else if (HouseDetailsPage.testSaveHandler != null ||
          HouseDetailsPage.testVersionedSaveHandler != null) {
        return;
      } else {
        res = await Supabase.instance.client
            .from('houses')
            .select('mahall_ward_number, locality')
            .eq('id', widget.houseId)
            .maybeSingle();
      }
      if (res == null || !mounted) return;

      final loadedWard = _cleanText(res['mahall_ward_number']);
      final loadedLocality = _cleanText(res['locality']);
      final normalizedOfficialWard = loadedWard != null
          ? (_valid(loadedWard, _wardNumbers) ?? loadedWard)
          : null;

      setState(() {
        if (normalizedOfficialWard != null) {
          _officialWard = normalizedOfficialWard;
        }
        if (loadedLocality != null) {
          _officialLocality = loadedLocality;
        }

        if (_recordId == null) {
          if (normalizedOfficialWard != null) {
            _wardNumber = normalizedOfficialWard;
            _lastSyncedValues['mahall_ward_number'] = normalizedOfficialWard;
          }
          if (loadedLocality != null) {
            _locality = loadedLocality;
            _lastSyncedValues['locality'] = loadedLocality;
          }
        }
      });
    } catch (_) {}
  }

  String? _cleanText(dynamic value) {
    if (value == null) return null;
    final s = value.toString().trim();
    return s.isEmpty ? null : s;
  }

  int? _parseRowVersion(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }

  static const int _maxExpectedMemberCount = 2147483647;

  int? _parsePositiveInt(dynamic value) {
    if (value is int) {
      return value >= 1 && value <= _maxExpectedMemberCount ? value : null;
    }
    if (value is num) {
      if (value != value.truncateToDouble()) return null;
      final asInt = value.toInt();
      return asInt >= 1 && asInt <= _maxExpectedMemberCount ? asInt : null;
    }
    if (value is String) {
      final trimmed = value.trim();
      if (trimmed.isEmpty) return null;
      final parsed = int.tryParse(trimmed);
      return (parsed != null &&
              parsed >= 1 &&
              parsed <= _maxExpectedMemberCount)
          ? parsed
          : null;
    }
    return null;
  }

  String? _computeValidationWarning() {
    final rawCount = _expectedMemberCountController.text.trim();
    final isSubmittedOrApproved =
        _householdStatus == 'pending' || _householdStatus == 'approved';
    if (isSubmittedOrApproved &&
        rawCount.isEmpty &&
        _parsePositiveInt(_lastSyncedValues['expected_member_count']) != null) {
      return 'Expected Number of Members cannot be left blank once in Pending review or Approved.';
    }
    if (rawCount.isNotEmpty && _parsePositiveInt(rawCount) == null) {
      final parsedRaw = int.tryParse(rawCount);
      if (parsedRaw != null && parsedRaw > _maxExpectedMemberCount) {
        return 'Expected member count cannot exceed $_maxExpectedMemberCount.';
      }
      return 'Expected member count must be 1 or more (including the head).';
    }
    if (_completeness?['has_head_member'] == true &&
        _cleanText(_headNameController.text) == null) {
      return 'Head Name cannot be left blank while a Household Head member is registered.';
    }
    if (isSubmittedOrApproved) {
      if (_cleanText(_headNameController.text) == null) {
        return 'Head Name cannot be left blank once in Pending review or Approved.';
      }
      if (_cleanText(_houseNameController.text) == null) {
        return 'House Name cannot be left blank once in Pending review or Approved.';
      }
      final phone = _cleanText(_phoneController.text);
      if (phone == null || !RegExp(r'^[6-9]\d{9}$').hasMatch(phone)) {
        return 'Enter a valid 10-digit Indian mobile number for Household Contact Phone.';
      }
    }
    return null;
  }

  Map<String, dynamic> _captureCurrentValues() {
    return <String, dynamic>{
      'head_name': _cleanText(_headNameController.text),
      'father_name': _cleanText(_fatherNameController.text),
      'father_alive': _fatherAlive,
      'house_name': _cleanText(_houseNameController.text),
      'mahall_ward_number': _wardNumber,
      'locality': _locality,
      'phone_number': _cleanText(_phoneController.text),
      'whatsapp_number': _cleanText(_whatsAppNumberController.text),
      'house_type': _houseType,
      'ration_card_type': _rationCardType,
      'expected_member_count': _parsePositiveInt(
        _expectedMemberCountController.text,
      ),
    };
  }

  Map<String, dynamic> _computeChangedFields([Map<String, dynamic>? snapshot]) {
    final current = snapshot ?? _captureCurrentValues();
    final changes = <String, dynamic>{};
    for (final key in _mutableFieldKeys) {
      if (current[key] != _lastSyncedValues[key]) {
        changes[key] = current[key];
      }
    }
    return changes;
  }

  bool _hasUnsavedChanges() =>
      _computeChangedFields().isNotEmpty ||
      _computeValidationWarning() != null;

  bool get _canPopImmediately =>
      _forceAllowPop ||
      (!_isWriting &&
          !_hasUnsavedChanges() &&
          (_debounceTimer == null || !_debounceTimer!.isActive) &&
          _feedbackState != _AutosaveFeedbackState.error &&
          _feedbackState != _AutosaveFeedbackState.conflict);

  /// Returns [value] only if it exists in [opts], otherwise null.
  String? _valid(dynamic value, List<String> opts) {
    if (value == null) return null;
    final s = value.toString();
    return opts.contains(s) ? s : null;
  }

  List<String> _localitiesFor(String? ward) =>
      _localitiesByWard[ward] ?? const [];

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _headNameController.dispose();
    _fatherNameController.dispose();
    _houseNameController.dispose();
    _phoneController.dispose();
    _whatsAppNumberController.dispose();
    _expectedMemberCountController.dispose();
    super.dispose();
  }

  void _onTextFieldChanged(String fieldKey) {
    if (_suppressControllerListeners) return;
    _userEditedFields.add(fieldKey);
    if (_hasVersionConflict) return;

    _scheduleDebouncedAutosave();
  }

  void _onDropdownChanged() {
    if (_hasVersionConflict) return;
    _debounceTimer?.cancel();
    final warning = _computeValidationWarning();
    if (warning != null) {
      if (mounted) {
        setState(() {
          _validationWarning = warning;
        });
      }
      return;
    }
    if (mounted && _validationWarning != null) {
      setState(() => _validationWarning = null);
    }
    if (!_hasUnsavedChanges()) {
      if (!_isWriting && mounted) {
        setState(() {
          _errorDetail = null;
          _feedbackState = _hasSavedInSession
              ? _AutosaveFeedbackState.saved
              : _AutosaveFeedbackState.idle;
        });
      }
      return;
    }
    unawaited(_enqueueWrite(rethrowError: false));
  }

  void _scheduleDebouncedAutosave() {
    _debounceTimer?.cancel();
    final warning = _computeValidationWarning();
    if (warning != null) {
      if (mounted) {
        setState(() {
          _errorDetail = null;
          _validationWarning = warning;
          if (!_isWriting) {
            _feedbackState = _AutosaveFeedbackState.pending;
          }
        });
      }
      return;
    }
    if (!_hasUnsavedChanges()) {
      if (!_isWriting && mounted) {
        setState(() {
          _errorDetail = null;
          _validationWarning = null;
          _feedbackState = _hasSavedInSession
              ? _AutosaveFeedbackState.saved
              : _AutosaveFeedbackState.idle;
        });
      }
      return;
    }
    if (mounted) {
      setState(() {
        _errorDetail = null;
        _validationWarning = null;
        if (!_isWriting) {
          _feedbackState = _AutosaveFeedbackState.pending;
        }
      });
    }
    _debounceTimer = Timer(_autosaveDebounceDuration, () {
      if (!mounted || _hasVersionConflict) return;
      if (_computeValidationWarning() != null) return;
      if (_hasUnsavedChanges()) {
        unawaited(_enqueueWrite(rethrowError: false));
      }
    });
  }

  Future<void> _enqueueWrite({required bool rethrowError}) async {
    _needsAnotherWritePass = true;
    if (_activeWriteFuture != null) {
      await _activeWriteFuture;
      if (_needsAnotherWritePass &&
          mounted &&
          !_hasVersionConflict &&
          _hasUnsavedChanges()) {
        return _enqueueWrite(rethrowError: rethrowError);
      }
      return;
    }

    final completer = Completer<void>();
    _activeWriteFuture = completer.future;

    try {
      while (_needsAnotherWritePass &&
          mounted &&
          !_hasVersionConflict &&
          _computeValidationWarning() == null) {
        _needsAnotherWritePass = false;
        final snapshot = _captureCurrentValues();
        final changed = _computeChangedFields(snapshot);
        if (changed.isEmpty) break;

        if (mounted) {
          setState(() {
            _errorDetail = null;
                  _feedbackState = _AutosaveFeedbackState.saving;
          });
        }

        await _persistSnapshot(snapshot: snapshot, changed: changed);
      }

      if (mounted && !_hasVersionConflict && !_hasUnsavedChanges()) {
        setState(() {
          _errorDetail = null;
          if (_hasSavedInSession) {
            _feedbackState = _AutosaveFeedbackState.saved;
          } else {
            _feedbackState = _AutosaveFeedbackState.idle;
          }
        });
      }
    } on _VersionConflictException {
      _needsAnotherWritePass = false;
      if (mounted) {
        setState(() {
          _errorDetail = null;
          _feedbackState = _AutosaveFeedbackState.conflict;
        });
      }
      if (rethrowError) rethrow;
    } catch (error) {
      _needsAnotherWritePass = false;
      if (mounted) {
        setState(() {
          _errorDetail = _friendlySaveError(error);
          _feedbackState = _AutosaveFeedbackState.error;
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
    required Map<String, dynamic> snapshot,
    required Map<String, dynamic> changed,
  }) async {
    if (widget.houseNumber.trim().isEmpty) {
      throw StateError('Official Mahall house number is required.');
    }

    final isUpdate = _recordId != null;

    if (!isUpdate) {
      final insertPayload = <String, dynamic>{
        'house_id': widget.houseId,
        'mahall_house_number': widget.houseNumber,
      };
      final snapshotForInsert = <String, dynamic>{};
      for (final key in _mutableFieldKeys) {
        final value = snapshot[key];
        final isDirty = value != _lastSyncedValues[key];
        final matchesOfficialDefault =
            (key == 'mahall_ward_number' &&
                _officialWard != null &&
                value == _officialWard) ||
            (key == 'locality' &&
                _officialLocality != null &&
                value == _officialLocality);
        if ((value != null || isDirty) && !matchesOfficialDefault) {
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
        if (_isOfficialWardOrLocalityRejection(error)) {
          _revertRejectedWardOrLocality();
          unawaited(_loadParentHouseDefaults());
          rethrow;
        }
        if (error.code == '23505' && _isPhoneUniqueConstraintError(error)) {
          rethrow;
        }
        if (error.code == '23505') {
          await _recoverOrFlagUniqueHouseConflict(snapshotForInsert);
          return;
        }
        rethrow;
      }

      _applySavedMetadata(savedRow, snapshotForInsert);
      return;
    }

    // Ensure row_version is known before conditional update in live Supabase mode.
    if (_rowVersion == null &&
        HouseDetailsPage.testVersionedSaveHandler == null &&
        HouseDetailsPage.testSaveHandler == null) {
      final existing = await _fetchLatestDetailsRow();
      if (existing == null) {
        throw const _VersionConflictException();
      }
      if (_rowHasDifferentValues(existing, _lastSyncedValues)) {
        throw const _VersionConflictException();
      }
      _rowVersion = _parseRowVersion(existing['row_version']) ?? 1;
    }

    final updatePayload = <String, dynamic>{...changed};
    final Map<String, dynamic>? updatedRow;
    try {
      updatedRow = await _executeUpdate(updatePayload);
    } on PostgrestException catch (error) {
      if (_isOfficialWardOrLocalityRejection(error)) {
        _revertRejectedWardOrLocality();
        unawaited(_loadParentHouseDefaults());
      }
      rethrow;
    }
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
    if (HouseDetailsPage.testVersionedSaveHandler != null) {
      final res = await HouseDetailsPage.testVersionedSaveHandler!(
        payload,
        isEdit: false,
        recordId: null,
        expectedRowVersion: null,
      );
      if (res == null) {
        throw StateError('Insert mock did not return created record metadata.');
      }
      return res;
    }

    if (HouseDetailsPage.testSaveHandler != null) {
      await HouseDetailsPage.testSaveHandler!(payload, isEdit: false);
      return <String, dynamic>{
        'id': 'mock-hd-${widget.houseId}',
        'row_version': 1,
      };
    }

    final updates = Map<String, dynamic>.from(payload)
      ..remove('house_id')
      ..remove('mahall_house_number');

    try {
      final raw = await Supabase.instance.client.rpc(
        'autosave_house_details',
        params: {
          'p_house_id': widget.houseId,
          'p_expected_row_version': null,
          'p_updates': updates,
        },
      );
      final rpcMap = raw is Map
          ? Map<String, dynamic>.from(raw)
          : <String, dynamic>{};
      _applyCompletionPayload(rpcMap);
      final details = rpcMap['details'] is Map
          ? Map<String, dynamic>.from(rpcMap['details'] as Map)
          : rpcMap;
      return details;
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
    if (HouseDetailsPage.testVersionedSaveHandler != null) {
      return await HouseDetailsPage.testVersionedSaveHandler!(
        payload,
        isEdit: true,
        recordId: _recordId,
        expectedRowVersion: _rowVersion,
      );
    }

    if (HouseDetailsPage.testSaveHandler != null) {
      await HouseDetailsPage.testSaveHandler!(payload, isEdit: true);
      return <String, dynamic>{
        'id': _recordId,
        'row_version': (_rowVersion ?? 0) + 1,
      };
    }

    final expectedVersion = _rowVersion;
    if (expectedVersion == null) {
      throw const _VersionConflictException();
    }

    try {
      final raw = await Supabase.instance.client.rpc(
        'autosave_house_details',
        params: {
          'p_house_id': widget.houseId,
          'p_expected_row_version': expectedVersion,
          'p_updates': payload,
        },
      );
      final rpcMap = raw is Map
          ? Map<String, dynamic>.from(raw)
          : <String, dynamic>{};
      _applyCompletionPayload(rpcMap);
      final details = rpcMap['details'] is Map
          ? Map<String, dynamic>.from(rpcMap['details'] as Map)
          : rpcMap;
      return details.isNotEmpty ? details : null;
    } on PostgrestException catch (error) {
      if (error.code == '40001') {
        return null;
      }
      rethrow;
    }
  }

  Future<Map<String, dynamic>?> _fetchLatestDetailsRow() async {
    if (HouseDetailsPage.testFetchLatestDetailsHandler != null) {
      return await HouseDetailsPage.testFetchLatestDetailsHandler!(
        widget.houseId,
      );
    }
    final data = await Supabase.instance.client
        .from('house_details')
        .select(_detailsSelectColumns)
        .eq('house_id', widget.houseId)
        .maybeSingle();
    return data != null ? Map<String, dynamic>.from(data) : null;
  }

  Future<void> _recoverOrFlagUniqueHouseConflict(
    Map<String, dynamic> attemptedSnapshot,
  ) async {
    final existing = await _fetchLatestDetailsRow();
    if (existing == null) {
      throw const _VersionConflictException();
    }

    final serverVersion = _parseRowVersion(existing['row_version']) ?? 1;

    // Recover seamlessly only when we recognize one of our own prior insert attempts
    // whose response was lost (preserving server ward/locality sync if unchanged).
    Map<String, dynamic>? matchedAttempt;
    for (int i = _attemptedInsertSnapshots.length - 1; i >= 0; i--) {
      final candidate = _attemptedInsertSnapshots[i];
      if (!_rowHasDifferentValues(
        existing,
        candidate,
        allowServerSyncedWardLocality: true,
      )) {
        matchedAttempt = candidate;
        break;
      }
    }

    if (serverVersion == 1 && matchedAttempt != null) {
      _applySavedMetadata(existing, matchedAttempt);
      _attemptedInsertSnapshots.clear();

      final current = _captureCurrentValues();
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

    // Another device already created/updated the household record: never overwrite.
    throw const _VersionConflictException();
  }

  void _applySavedMetadata(
    Map<String, dynamic> savedRow,
    Map<String, dynamic> syncedSnapshot,
  ) {
    final savedId = _cleanText(savedRow['id']);
    if (savedId != null) {
      _recordId = savedId;
    }
    final nextVersion = _parseRowVersion(savedRow['row_version']);
    if (nextVersion != null) {
      _rowVersion = nextVersion;
    }
    _attemptedInsertSnapshots.clear();

    final nextSynced = Map<String, dynamic>.from(syncedSnapshot);
    if (savedRow.containsKey('mahall_ward_number')) {
      final serverWard = _valid(savedRow['mahall_ward_number'], _wardNumbers);
      if (serverWard != null) {
        nextSynced['mahall_ward_number'] = serverWard;
        if (_wardNumber == syncedSnapshot['mahall_ward_number'] && mounted) {
          setState(() => _wardNumber = serverWard);
        }
      }
    }
    if (savedRow.containsKey('locality')) {
      final serverLocality = _cleanText(savedRow['locality']);
      if (serverLocality != null) {
        nextSynced['locality'] = serverLocality;
        if (_locality == syncedSnapshot['locality'] && mounted) {
          setState(() => _locality = serverLocality);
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
    bool allowServerSyncedWardLocality = false,
  }) {
    for (final key in _mutableFieldKeys) {
      final rowValue = switch (key) {
        'father_alive' =>
          row[key] == true ? true : (row[key] == false ? false : null),
        'house_type' => _valid(row[key], _houseTypes),
        'ration_card_type' => _valid(row[key], _rationCardTypes),
        'mahall_ward_number' => _valid(row[key], _wardNumbers),
        'expected_member_count' => _parsePositiveInt(row[key]),
        _ => _cleanText(row[key]),
      };
      if (allowServerSyncedWardLocality &&
          (key == 'mahall_ward_number' || key == 'locality') &&
          baseline[key] == null) {
        continue;
      }
      if (rowValue != baseline[key]) return true;
    }
    return false;
  }

  bool _isPhoneUniqueConstraintError(PostgrestException error) {
    final combined =
        '${error.message} ${error.details ?? ''} ${error.hint ?? ''}'
            .toLowerCase();
    return combined.contains('unique_phone_number') ||
        combined.contains('phone_number');
  }

  bool _isOfficialWardOrLocalityRejection(PostgrestException error) {
    final msg = error.message.toLowerCase();
    return (error.code == 'P0004' &&
            (msg.contains('official house locality') ||
                msg.contains('official house ward'))) ||
        (error.code == 'P0001' &&
            (msg.contains('official house locality') ||
                msg.contains('official house ward') ||
                msg.contains('submitted locality') ||
                msg.contains('submitted ward')));
  }

  void _revertRejectedWardOrLocality() {
    if (!mounted) {
      _wardNumber = _lastSyncedValues['mahall_ward_number'] as String?;
      _locality = _lastSyncedValues['locality'] as String?;
      return;
    }
    setState(() {
      _wardNumber = _lastSyncedValues['mahall_ward_number'] as String?;
      _locality = _lastSyncedValues['locality'] as String?;
    });
  }

  String _friendlySaveError(Object error) {
    if (error is PostgrestException) {
      final msg = error.message.trim();
      final lower = msg.toLowerCase();
      if (error.code == '23505' && _isPhoneUniqueConstraintError(error)) {
        return 'This contact phone number is already registered with another household.';
      }
      if (error.code == 'P0004') {
        if (lower.contains('official house locality')) {
          return 'Official house locality cannot be changed. Other household details can still be edited.';
        }
        if (lower.contains('official house ward')) {
          return 'Official house ward cannot be changed. Other household details can still be edited.';
        }
        if (lower.contains('stored household ward or locality conflicts')) {
          return 'Stored household ward or locality conflicts with the official house record. Contact a Committee Member to align it.';
        }
        if (lower.contains('cannot be edited in its current status')) {
          return 'Household details cannot be edited in the current household status.';
        }
        return 'Could not save household details due to an official record restriction.';
      }
      if (error.code == 'P0001') {
        if (lower.contains('official house locality') ||
            lower.contains('submitted locality')) {
          return 'Official house locality cannot be changed. Other household details can still be edited.';
        }
        if (lower.contains('official house ward') ||
            lower.contains('submitted ward')) {
          return 'Official house ward cannot be changed. Other household details can still be edited.';
        }
      }
      if (error.code == '22023') {
        if (lower.contains('selected locality is not valid')) {
          return 'Selected locality is not valid for the selected ward.';
        }
        if (lower.contains('existing locality does not belong')) {
          return 'Existing locality does not belong to the selected ward.';
        }
        if (lower.contains('clear locality before clearing ward')) {
          return 'Clear locality before clearing ward number.';
        }
        if (msg.isNotEmpty) {
          return msg;
        }
      }
      if (error.code == '42501') {
        return 'You do not have permission to edit these household details.';
      }
      return 'Unable to save household details right now. Please try again.';
    }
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
      final latest = await _fetchLatestDetailsRow();
      if (!mounted) return;

      if (latest != null) {
        setState(() {
          _applyRecordToForm(latest);
          _feedbackState = _AutosaveFeedbackState.saved;
          _hasSavedInSession = true;
        });
      } else {
        setState(() {
          _recordId = null;
          _rowVersion = null;
          _lastSyncedValues = _captureCurrentValues();
          _attemptedInsertSnapshots.clear();
          _feedbackState = _AutosaveFeedbackState.idle;
        });
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _errorDetail = _friendlySaveError(error);
        _feedbackState = _AutosaveFeedbackState.error;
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

      if (_isWriting) {
        await _activeWriteFuture;
      }

      if (mounted &&
          !_hasVersionConflict &&
          _computeValidationWarning() == null &&
          _hasUnsavedChanges()) {
        await _enqueueWrite(rethrowError: false);
      }

      if (!mounted) return;

      final activeWarning = _computeValidationWarning();
      if (_hasVersionConflict ||
          _feedbackState == _AutosaveFeedbackState.error ||
          activeWarning != null ||
          _hasUnsavedChanges()) {
        final isConflict = _hasVersionConflict;
        final discardAndLeave = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            title: Text(
              isConflict ? 'Version Conflict' : 'Unsaved Changes',
            ),
            content: Text(
              isConflict
                  ? 'Record changed elsewhere; reload to avoid overwriting newer information.\n\n'
                        'Stay on this page to reload the latest details, or leave and discard your conflicting local edits.'
                  : activeWarning != null
                  ? '$activeWarning\n\nStay to fix and save this value, or leave and discard your unsaved edits.'
                  : 'Could not save your latest changes (${_errorDetail ?? 'connection problem'}).\n\n'
                        'Stay to retry saving, or leave and discard your unsaved edits.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: const Text(
                  'Leave Without Saving',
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
                child: Text(isConflict ? 'Stay & Reload' : 'Stay & Retry'),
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

  Widget _sectionCard({required String title, required List<Widget> children}) {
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
    bool readOnly = false,
    bool enabled = true,
    String? hint,
    String? helperText,
    String? Function(String?)? extraValidator,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _fieldLabel(label, required: required),
          TextFormField(
            controller: controller,
            keyboardType: keyboardType,
            inputFormatters: formatters,
            maxLines: maxLines,
            readOnly: readOnly,
            enabled: enabled,
            textCapitalization: keyboardType == TextInputType.text
                ? TextCapitalization.words
                : TextCapitalization.none,
            style: TextStyle(
              fontSize: 14,
              color: enabled ? const Color(0xFF111827) : const Color(0xFF6B7280),
            ),
            decoration: InputDecoration(
              hintText: hint,
              helperText: helperText,
              helperMaxLines: 3,
              hintStyle: const TextStyle(
                color: Color(0xFFBBBBBB),
                fontSize: 13,
              ),
              prefixIcon: Icon(icon, color: _green, size: 18),
              filled: true,
              fillColor: enabled
                  ? const Color(0xFFF9FAFB)
                  : const Color(0xFFF3F4F6),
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
            validator: (v) {
              if (required && (v == null || v.trim().isEmpty)) {
                return 'Required';
              }
              if (extraValidator != null) return extraValidator(v);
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
    required void Function(String?)? onChanged,
    bool required = false,
    String? helperText,
  }) {
    final enabled = onChanged != null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _fieldLabel(label, required: required),
          DropdownButtonFormField<String>(
            key: ValueKey('house_details_dropdown_$label'),
            initialValue: value,
            style: TextStyle(
              fontSize: 14,
              color: enabled ? const Color(0xFF111827) : const Color(0xFF6B7280),
            ),
            dropdownColor: Colors.white,
            borderRadius: BorderRadius.circular(16),
            menuMaxHeight: 320,
            icon: Icon(
              Icons.keyboard_arrow_down_rounded,
              color: enabled ? const Color(0xFF9CA3AF) : const Color(0xFFD1D5DB),
            ),
            decoration: InputDecoration(
              prefixIcon: Icon(icon, color: _green, size: 18),
              filled: true,
              fillColor: enabled
                  ? const Color(0xFFF9FAFB)
                  : const Color(0xFFF3F4F6),
              helperText: helperText,
              helperMaxLines: 3,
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
            items: items.map((e) => DropdownMenuItem(
              value: e,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Text(e),
              ),
            )).toList(),
            onChanged: onChanged,
            validator: required
                ? (v) => (v == null || v.isEmpty) ? 'Required' : null
                : null,
          ),
        ],
      ),
    );
  }

  String _householdCompletionLabel() {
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

    final hasValidationWarning =
        _validationWarning != null && _validationWarning!.isNotEmpty;

    if (hasValidationWarning &&
        _feedbackState != _AutosaveFeedbackState.error &&
        _feedbackState != _AutosaveFeedbackState.conflict) {
      bgColor = const Color(0xFFFFFBEB);
      borderColor = const Color(0xFFFDE68A);
      textColor = const Color(0xFFB45309);
      icon = Icons.info_outline_rounded;
      title = 'Waiting for valid value';
    } else {
      switch (_feedbackState) {
        case _AutosaveFeedbackState.idle:
          bgColor = const Color(0xFFF3F4F6);
          borderColor = const Color(0xFFE5E7EB);
          textColor = const Color(0xFF4B5563);
          icon = Icons.cloud_queue_outlined;
          title = 'Changes save automatically';
        case _AutosaveFeedbackState.pending:
        case _AutosaveFeedbackState.saving:
          bgColor = const Color(0xFFF0FDF4);
          borderColor = const Color(0xFFBBF7D0);
          textColor = _green;
          icon = Icons.sync_rounded;
          title = 'Saving…';
        case _AutosaveFeedbackState.saved:
          bgColor = const Color(0xFFE8F5E9);
          borderColor = const Color(0xFFA5D6A7);
          textColor = _green;
          icon = Icons.cloud_done_outlined;
          title = 'Saved';
        case _AutosaveFeedbackState.error:
          bgColor = const Color(0xFFFEF2F2);
          borderColor = const Color(0xFFFECACA);
          textColor = const Color(0xFFB91C1C);
          icon = Icons.cloud_off_rounded;
          title = 'Save failed — retry';
        case _AutosaveFeedbackState.conflict:
          bgColor = const Color(0xFFFFFBEB);
          borderColor = const Color(0xFFFDE68A);
          textColor = const Color(0xFFB45309);
          icon = Icons.warning_amber_rounded;
          title =
              'Record changed elsewhere; reload to avoid overwriting newer information.';
      }
    }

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
      key: const ValueKey('house_details_autosave_status'),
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
          if ((_feedbackState == _AutosaveFeedbackState.saving &&
                  !hasValidationWarning) ||
              _reloading)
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
                      if (allMembersEntered && _householdStatus == 'draft')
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
                if (hasValidationWarning)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(
                      _validationWarning!,
                      style: TextStyle(
                        fontSize: 12,
                        color: textColor.withValues(alpha: 0.95),
                      ),
                    ),
                  )
                else if (_feedbackState == _AutosaveFeedbackState.error &&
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
              ],
            ),
          ),
          if (_feedbackState == _AutosaveFeedbackState.error)
            TextButton(
              onPressed: _isWriting
                  ? null
                  : () => unawaited(_enqueueWrite(rethrowError: false)),
              child: const Text('Retry'),
            )
          else if (_feedbackState == _AutosaveFeedbackState.conflict)
            TextButton(
              onPressed: _reloading ? null : _reloadLatestFromServer,
              child: const Text('Reload'),
            ),
        ],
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
                    // ── House badge header ──
                    Container(
                      margin: const EdgeInsets.only(bottom: 12),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 14,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFE8F5E9),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.home_rounded,
                            color: _green,
                            size: 20,
                          ),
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

                    _buildSaveStatusBanner(),

                    // ── Section 1: Basic Info ──────────────────────────
                    _sectionCard(
                      title: 'BASIC INFORMATION',
                      children: [
                        _field(
                          controller: _headNameController,
                          label: 'Head Name',
                          icon: Icons.person_outline_rounded,
                          required: true,
                          hint: 'Family head name',
                          helperText: _completeness?['has_head_member'] == true
                              ? 'Edits rename the current Household Head member only. To make a different member Household Head, use Change Household Head in Family Members.'
                              : 'Must match the Full Name on your Household Head member record. This edits the name text only and does not transfer Head designation.',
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
                          onChanged: (v) {
                            setState(() {
                              _userEditedFields.add('father_alive');
                              if (v == 'Yes') {
                                _fatherAlive = true;
                              } else if (v == 'No') {
                                _fatherAlive = false;
                              } else {
                                _fatherAlive = null;
                              }
                            });
                            _onDropdownChanged();
                          },
                        ),
                        _field(
                          controller: _houseNameController,
                          label: 'House Name',
                          icon: Icons.house_outlined,
                          required: true,
                          hint: 'House name',
                        ),
                        Builder(
                          builder: (context) {
                            final wardLocked = _officialWard != null;
                            final displayWard = _wardNumber ?? _officialWard;
                            final wardItems = (displayWard != null &&
                                    !_wardNumbers.contains(displayWard))
                                ? <String>[displayWard, ..._wardNumbers]
                                : _wardNumbers;
                            final wardMismatch = _officialWard != null &&
                                _wardNumber != null &&
                                _wardNumber != _officialWard;
                            return _dropdown(
                              label: 'Mahall Ward Number',
                              icon: Icons.map_outlined,
                              items: wardItems,
                              value: displayWard,
                              helperText: wardMismatch
                                  ? 'Stored ward (Ward $_wardNumber) differs from official house ward (Ward $_officialWard). Contact a Committee Member to align it.'
                                  : (wardLocked
                                        ? 'Locked to official assigned house ward (Ward $_officialWard).'
                                        : null),
                              onChanged: wardLocked
                                  ? null
                                  : (v) {
                                      setState(() {
                                        _userEditedFields.add(
                                          'mahall_ward_number',
                                        );
                                        _wardNumber = v;
                                        if (!_localitiesFor(v)
                                            .contains(_locality)) {
                                          _userEditedFields.add('locality');
                                          _locality = null;
                                        }
                                      });
                                      _onDropdownChanged();
                                    },
                            );
                          },
                        ),
                        Builder(
                          builder: (context) {
                            final localityLocked = _officialLocality != null;
                            final displayWard = _wardNumber ?? _officialWard;
                            final wardLocalities = _localitiesFor(displayWard);
                            final displayLocality =
                                _locality ?? _officialLocality;
                            final effectiveLocalityValue = localityLocked
                                ? displayLocality
                                : (wardLocalities.contains(_locality)
                                      ? _locality
                                      : null);
                            final localityItems = (localityLocked &&
                                    effectiveLocalityValue != null &&
                                    !wardLocalities.contains(
                                      effectiveLocalityValue,
                                    ))
                                ? <String>[
                                    effectiveLocalityValue,
                                    ...wardLocalities,
                                  ]
                                : wardLocalities;
                            final localityMismatch =
                                _officialLocality != null &&
                                _locality != null &&
                                _locality != _officialLocality;
                            return _dropdown(
                              label: 'Locality',
                              icon: Icons.place_outlined,
                              items: localityItems,
                              value: effectiveLocalityValue,
                              helperText: localityMismatch
                                  ? 'Stored locality "$_locality" differs from official house locality "$_officialLocality". Contact a Committee Member to align it.'
                                  : (localityLocked
                                        ? 'Locked to official assigned house locality ($_officialLocality).'
                                        : (_locality != null &&
                                                  !wardLocalities.contains(
                                                    _locality,
                                                  )
                                              ? 'Existing locality "$_locality" is not listed for Ward ${displayWard ?? '—'}; select a locality to replace it.'
                                              : null)),
                              onChanged: localityLocked
                                  ? null
                                  : (v) {
                                      setState(() {
                                        _userEditedFields.add('locality');
                                        _locality = v;
                                      });
                                      _onDropdownChanged();
                                    },
                            );
                          },
                        ),
                        _field(
                          controller: _phoneController,
                          label: 'Household Contact Phone',
                          icon: Icons.phone_outlined,
                          keyboardType: TextInputType.phone,
                          formatters: [FilteringTextInputFormatter.digitsOnly],
                          required: true,
                          hint: '10-digit mobile number',
                          extraValidator: (v) {
                            final trimmed = v?.trim() ?? '';
                            if (!RegExp(r'^[6-9]\d{9}$').hasMatch(trimmed)) {
                              return 'Enter a valid 10-digit Indian mobile number';
                            }
                            return null;
                          },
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

                    // ── Section 2: House Info ──────────────────────────
                    _sectionCard(
                      title: 'HOUSE INFORMATION',
                      children: [
                        _field(
                          controller: _expectedMemberCountController,
                          label: 'Expected Number of Members',
                          icon: Icons.groups_outlined,
                          keyboardType: TextInputType.number,
                          formatters: [FilteringTextInputFormatter.digitsOnly],
                          required: true,
                          hint: 'Total members including household head (min 1)',
                          helperText: (_householdStatus == 'pending' ||
                                  _householdStatus == 'approved')
                              ? 'Total members in this household (including the head). Updating this does not change existing member records or your household status.'
                              : 'Count everyone in this household, including the head. Your household automatically moves to Pending review once all details and members are entered.',
                          extraValidator: (v) {
                            final trimmed = v?.trim() ?? '';
                            if (trimmed.isEmpty) {
                              final isSubmittedOrApproved =
                                  _householdStatus == 'pending' ||
                                  _householdStatus == 'approved';
                              if (isSubmittedOrApproved &&
                                  _parsePositiveInt(
                                        _lastSyncedValues[
                                            'expected_member_count'],
                                      ) !=
                                      null) {
                                return 'Enter 1 or more (cannot be left blank once submitted or approved)';
                              }
                              return null;
                            }
                            final parsed = int.tryParse(trimmed);
                            if (parsed == null || parsed < 1) {
                              return 'Enter 1 or more (including household head)';
                            }
                            if (parsed > _maxExpectedMemberCount) {
                              return 'Cannot exceed $_maxExpectedMemberCount';
                            }
                            return null;
                          },
                        ),
                        _dropdown(
                          label: 'House Type',
                          icon: Icons.house_rounded,
                          items: _houseTypes,
                          value: _houseType,
                          onChanged: (v) {
                            setState(() {
                              _userEditedFields.add('house_type');
                              _houseType = v;
                            });
                            _onDropdownChanged();
                          },
                        ),
                        _dropdown(
                          label: 'Ration Card Type',
                          icon: Icons.category_outlined,
                          items: _rationCardTypes,
                          value: _rationCardType,
                          onChanged: (v) {
                            setState(() {
                              _userEditedFields.add('ration_card_type');
                              _rationCardType = v;
                            });
                            _onDropdownChanged();
                          },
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
}

class _VersionConflictException implements Exception {
  const _VersionConflictException();
}
