import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class StaffHouseholdSaveConflictException implements Exception {
  const StaffHouseholdSaveConflictException(this.message);

  final String message;

  @override
  String toString() => message;
}

class StaffHouseholdDetailsEditPage extends StatefulWidget {
  const StaffHouseholdDetailsEditPage({
    super.key,
    required this.houseId,
    required this.household,
    required this.details,
    required this.onSave,
    required this.onReload,
  });

  final String houseId;
  final Map<String, dynamic> household;
  final Map<String, dynamic> details;
  final Future<Map<String, dynamic>> Function({
    required int expectedRowVersion,
    required Map<String, dynamic> updates,
  })
  onSave;
  final Future<Map<String, dynamic>> Function() onReload;

  @override
  State<StaffHouseholdDetailsEditPage> createState() =>
      _StaffHouseholdDetailsEditPageState();
}

class _StaffHouseholdDetailsEditPageState
    extends State<StaffHouseholdDetailsEditPage> {
  static const _green = Color(0xFF2E7D32);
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
  static const _fatherAliveOptions = ['Yes', 'No'];

  static const _editableFieldKeys = [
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
  final _headNameController = TextEditingController();
  final _fatherNameController = TextEditingController();
  final _houseNameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _whatsAppNumberController = TextEditingController();
  final _expectedMemberCountController = TextEditingController();

  late Map<String, dynamic> _household;
  late Map<String, dynamic> _details;
  late Map<String, dynamic> _baselineValues;

  bool? _fatherAlive;
  String? _wardNumber;
  String? _locality;
  String? _houseType;
  String? _rationCardType;
  int? _rowVersion;

  bool _saving = false;
  bool _reloading = false;
  bool _hasConflict = false;
  bool _forceAllowPop = false;
  bool _reconcileOfficialMismatch = false;
  String? _errorMessage;
  String? _wardMismatchMessage;
  String? _localityMismatchMessage;

  @override
  void initState() {
    super.initState();
    for (final c in [
      _headNameController,
      _fatherNameController,
      _houseNameController,
      _phoneController,
      _whatsAppNumberController,
      _expectedMemberCountController,
    ]) {
      c.addListener(_onTextFieldChanged);
    }
    _applySnapshot(widget.household, widget.details);
  }

  @override
  void dispose() {
    for (final c in [
      _headNameController,
      _fatherNameController,
      _houseNameController,
      _phoneController,
      _whatsAppNumberController,
      _expectedMemberCountController,
    ]) {
      c.removeListener(_onTextFieldChanged);
      c.dispose();
    }
    super.dispose();
  }

  void _onTextFieldChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  String? _cleanText(dynamic value) {
    if (value == null) return null;
    final trimmed = value.toString().trim();
    return trimmed.isEmpty ? null : trimmed;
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

  String? _validOption(dynamic value, List<String> allowed) {
    final cleaned = _cleanText(value);
    if (cleaned != null && allowed.contains(cleaned)) {
      return cleaned;
    }
    return null;
  }

  bool? _parseBool(dynamic value) {
    if (value is bool) return value;
    if (value is String) {
      final lower = value.trim().toLowerCase();
      if (lower == 'true') return true;
      if (lower == 'false') return false;
    }
    return null;
  }

  List<String> _localitiesFor(String? ward) {
    if (ward == null) return const [];
    return _localitiesByWard[ward] ?? const [];
  }

  String? get _lockedOfficialWard =>
      _cleanText(_household['mahall_ward_number']);

  String? get _lockedOfficialLocality => _cleanText(_household['locality']);

  String get _householdStatus =>
      (_cleanText(_household['status']) ?? '').toLowerCase();

  bool get _isDraftHousehold => _householdStatus == 'draft';

  bool get _requiresCoreFields => !_isDraftHousehold;

  bool get _hasOfficialDetailsMismatch =>
      _wardMismatchMessage != null || _localityMismatchMessage != null;

  void _applySnapshot(
    Map<String, dynamic> household,
    Map<String, dynamic> details,
  ) {
    _household = Map<String, dynamic>.from(household);
    _details = Map<String, dynamic>.from(details);

    _headNameController.text = _cleanText(_details['head_name']) ?? '';
    _fatherNameController.text = _cleanText(_details['father_name']) ?? '';
    _houseNameController.text = _cleanText(_details['house_name']) ?? '';
    _phoneController.text = _cleanText(_details['phone_number']) ?? '';
    _whatsAppNumberController.text =
        _cleanText(_details['whatsapp_number']) ?? '';
    _expectedMemberCountController.text =
        _parsePositiveInt(_details['expected_member_count'])?.toString() ?? '';

    _fatherAlive = _parseBool(_details['father_alive']);

    final officialWard = _cleanText(_household['mahall_ward_number']);
    final detailsWard = _cleanText(_details['mahall_ward_number']);
    final officialLocality = _cleanText(_household['locality']);
    final detailsLocality = _cleanText(_details['locality']);

    _wardMismatchMessage = (officialWard != null &&
            detailsWard != null &&
            officialWard != detailsWard)
        ? 'Official house ward is Ward $officialWard, while stored household details currently store Ward $detailsWard.'
        : null;
    _localityMismatchMessage = (officialLocality != null &&
            detailsLocality != null &&
            officialLocality != detailsLocality)
        ? 'Official house locality is "$officialLocality", while stored household details currently store "$detailsLocality".'
        : null;
    _reconcileOfficialMismatch = false;

    // Prefer non-NULL official houses assignment; use house_details only when NULL.
    _wardNumber = officialWard ?? _validOption(detailsWard, _wardNumbers);
    _locality = officialLocality ?? detailsLocality;

    _houseType = _validOption(_details['house_type'], _houseTypes);
    _rationCardType = _validOption(
      _details['ration_card_type'],
      _rationCardTypes,
    );
    _rowVersion = _parseRowVersion(_details['row_version']);
    _baselineValues = _captureCurrentValues();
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

  Map<String, dynamic> _computeChangedFields() {
    final current = _captureCurrentValues();
    final changes = <String, dynamic>{};
    for (final key in _editableFieldKeys) {
      if (current[key] != _baselineValues[key]) {
        changes[key] = current[key];
      }
    }
    if (_reconcileOfficialMismatch) {
      if (_wardMismatchMessage != null && _lockedOfficialWard != null) {
        changes['mahall_ward_number'] = _lockedOfficialWard;
      }
      if (_localityMismatchMessage != null &&
          _lockedOfficialLocality != null) {
        changes['locality'] = _lockedOfficialLocality;
      }
    }
    return changes;
  }

  bool get _hasUnsavedChanges => _computeChangedFields().isNotEmpty;

  String get _displayHouseNumber {
    final houseNum =
        _cleanText(_household['mahall_house_number']) ??
        _cleanText(_details['mahall_house_number']);
    return houseNum ?? '—';
  }

  Future<bool> _confirmDiscardChanges() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Discard unsaved changes?'),
        content: const Text(
          'You have unsaved changes to this household\'s details. Discard them and go back?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Keep editing'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: TextButton.styleFrom(
              foregroundColor: const Color(0xFFB91C1C),
            ),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  Future<void> _handleCancelOrBack() async {
    if (_saving || _reloading) return;
    if (_hasUnsavedChanges) {
      final discard = await _confirmDiscardChanges();
      if (!discard || !mounted) return;
    }
    setState(() => _forceAllowPop = true);
    if (mounted) {
      Navigator.of(context).pop(false);
    }
  }

  Future<void> _reloadLatest() async {
    if (_saving || _reloading) return;
    setState(() {
      _reloading = true;
      _errorMessage = null;
    });
    try {
      final response = await widget.onReload();
      final nextHouse = response['household'] is Map
          ? Map<String, dynamic>.from(response['household'] as Map)
          : _household;
      final nextDetailsRaw = response['details'];
      if (nextDetailsRaw is! Map) {
        throw Exception('Household details record could not be loaded.');
      }
      final nextDetails = Map<String, dynamic>.from(nextDetailsRaw);
      if (!mounted) return;
      setState(() {
        _hasConflict = false;
        _errorMessage = null;
        _applySnapshot(nextHouse, nextDetails);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Loaded the latest household details.'),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _errorMessage = error.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) {
        setState(() => _reloading = false);
      }
    }
  }

  Future<void> _saveChanges() async {
    if (_saving || _reloading) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;

    final expectedVersion = _rowVersion;
    if (expectedVersion == null || expectedVersion < 1) {
      setState(() {
        _hasConflict = true;
        _errorMessage =
            'Missing concurrency version for this household record. Reload the latest details before saving.';
      });
      return;
    }

    if (_hasOfficialDetailsMismatch && !_reconcileOfficialMismatch) {
      setState(() {
        _errorMessage =
            'Resolve the official ward/locality mismatch by confirming alignment with the official house values above before saving.';
      });
      return;
    }

    final changes = _computeChangedFields();
    if (changes.isEmpty) {
      setState(() => _forceAllowPop = true);
      if (mounted) {
        Navigator.of(context).pop(false);
      }
      return;
    }

    setState(() {
      _saving = true;
      _errorMessage = null;
      _hasConflict = false;
    });

    try {
      await widget.onSave(
        expectedRowVersion: expectedVersion,
        updates: changes,
      );
      if (!mounted) return;
      setState(() => _forceAllowPop = true);
      Navigator.of(context).pop(true);
    } on StaffHouseholdSaveConflictException catch (error) {
      if (!mounted) return;
      setState(() {
        _hasConflict = true;
        _errorMessage = error.message;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _errorMessage = error.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final wardLocked = _lockedOfficialWard != null;
    final localityLocked = _lockedOfficialLocality != null;
    final availableLocalities = _localitiesFor(_wardNumber);
    final localityHasUnlistedValue =
        _locality != null && !availableLocalities.contains(_locality);

    return PopScope<bool>(
      canPop: _forceAllowPop || (!_hasUnsavedChanges && !_saving && !_reloading),
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        await _handleCancelOrBack();
      },
      child: Scaffold(
        backgroundColor: const Color(0xFFF7F9F8),
        appBar: AppBar(
          title: const Text('Edit household details'),
          backgroundColor: _green,
          foregroundColor: Colors.white,
          elevation: 0,
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      margin: const EdgeInsets.only(bottom: 14),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 14,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFE8F5E9),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: const Color(0xFFC8E6C9)),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.home_rounded,
                            color: _green,
                            size: 22,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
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
                                const SizedBox(height: 2),
                                Text(
                                  '#$_displayHouseNumber',
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.bold,
                                    color: _green,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                const Text(
                                  'Official house number, household login account, and approval status cannot be modified here.',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Color(0xFF374151),
                                  ),
                                ),
                                if (_isDraftHousehold) ...[
                                  const SizedBox(height: 4),
                                  const Text(
                                    'Draft household: you can save partial edits without completing every required field.',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w500,
                                      color: _green,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),

                    if (_hasOfficialDetailsMismatch)
                      Container(
                        key: const ValueKey(
                          'staff_house_ward_locality_mismatch_banner',
                        ),
                        margin: const EdgeInsets.only(bottom: 14),
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFFBEB),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: const Color(0xFFFDE68A)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Row(
                              children: [
                                Icon(
                                  Icons.warning_amber_rounded,
                                  color: Color(0xFFB45309),
                                  size: 20,
                                ),
                                SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Official house ward/locality mismatch detected',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                      color: Color(0xFF92400E),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            if (_wardMismatchMessage != null)
                              Text(
                                _wardMismatchMessage!,
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  color: Color(0xFF92400E),
                                ),
                              ),
                            if (_localityMismatchMessage != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Text(
                                  _localityMismatchMessage!,
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    color: Color(0xFF92400E),
                                  ),
                                ),
                              ),
                            const SizedBox(height: 6),
                            const Text(
                              'The official house assignment is authoritative and locked below.',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: Color(0xFF78350F),
                              ),
                            ),
                            Material(
                              color: Colors.transparent,
                              child: CheckboxListTile(
                                key: const ValueKey(
                                  'staff_house_reconcile_mismatch_checkbox',
                                ),
                                value: _reconcileOfficialMismatch,
                                onChanged: (_saving || _reloading)
                                    ? null
                                    : (checked) {
                                        setState(() {
                                          _reconcileOfficialMismatch =
                                              checked == true;
                                          if (_reconcileOfficialMismatch) {
                                            _errorMessage = null;
                                          }
                                        });
                                      },
                                contentPadding: EdgeInsets.zero,
                                dense: true,
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                title: const Text(
                                  'Align stored household details with official house assignment on save',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: Color(0xFF92400E),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),

                    if (_errorMessage != null)
                      Container(
                        key: ValueKey(
                          _hasConflict
                              ? 'staff_house_edit_conflict_banner'
                              : 'staff_house_edit_error_banner',
                        ),
                        margin: const EdgeInsets.only(bottom: 16),
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: _hasConflict
                              ? const Color(0xFFFFFBEB)
                              : const Color(0xFFFEF2F2),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: _hasConflict
                                ? const Color(0xFFFDE68A)
                                : const Color(0xFFFECACA),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(
                                  _hasConflict
                                      ? Icons.warning_amber_rounded
                                      : Icons.error_outline_rounded,
                                  color: _hasConflict
                                      ? const Color(0xFFB45309)
                                      : const Color(0xFFB91C1C),
                                  size: 20,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    _errorMessage!,
                                    style: TextStyle(
                                      color: _hasConflict
                                          ? const Color(0xFF92400E)
                                          : const Color(0xFF991B1B),
                                      fontSize: 13,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            if (_hasConflict) ...[
                              const SizedBox(height: 10),
                              Align(
                                alignment: Alignment.centerRight,
                                child: OutlinedButton.icon(
                                  onPressed: _reloading ? null : _reloadLatest,
                                  icon: _reloading
                                      ? const SizedBox(
                                          width: 14,
                                          height: 14,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Icon(Icons.refresh, size: 16),
                                  label: Text(
                                    _reloading
                                        ? 'Reloading...'
                                        : 'Reload latest',
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),

                    _sectionCard(
                      title: 'BASIC INFORMATION',
                      children: [
                        _textField(
                          controller: _headNameController,
                          label: 'Head Name',
                          icon: Icons.person_outline_rounded,
                          required: _requiresCoreFields,
                          hint: 'Family head name',
                          helperText:
                              'Edits rename the current Household Head only. To assign Headship to another family member, use Change Household Head on Household Details.',
                        ),
                        _textField(
                          controller: _fatherNameController,
                          label: 'Father Name',
                          icon: Icons.supervisor_account_outlined,
                          hint: 'Father of head',
                        ),
                        _dropdownField(
                          label: 'Father Alive',
                          icon: Icons.favorite_border_rounded,
                          items: _fatherAliveOptions,
                          value: _fatherAlive == null
                              ? null
                              : (_fatherAlive! ? 'Yes' : 'No'),
                          onChanged: (v) {
                            setState(() {
                              if (v == 'Yes') {
                                _fatherAlive = true;
                              } else if (v == 'No') {
                                _fatherAlive = false;
                              } else {
                                _fatherAlive = null;
                              }
                            });
                          },
                        ),
                        _textField(
                          controller: _houseNameController,
                          label: 'House Name',
                          icon: Icons.house_outlined,
                          required: _requiresCoreFields,
                          hint: 'House name',
                        ),
                        _dropdownField(
                          label: 'Mahall Ward Number',
                          icon: Icons.map_outlined,
                          items: wardLocked &&
                                  _wardNumber != null &&
                                  !_wardNumbers.contains(_wardNumber)
                              ? [_wardNumber!, ..._wardNumbers]
                              : _wardNumbers,
                          value: _wardNumber,
                          enabled: !wardLocked,
                          helperText: wardLocked
                              ? 'Locked to official assigned house ward ($_lockedOfficialWard).'
                              : null,
                          onChanged: (v) {
                            setState(() {
                              _wardNumber = v;
                              if (!_localitiesFor(v).contains(_locality)) {
                                _locality = null;
                              }
                            });
                          },
                        ),
                        _dropdownField(
                          label: 'Locality',
                          icon: Icons.place_outlined,
                          items: localityLocked &&
                                  _locality != null &&
                                  !availableLocalities.contains(_locality)
                              ? [_locality!]
                              : availableLocalities,
                          value: (localityLocked ||
                                  availableLocalities.contains(_locality))
                              ? _locality
                              : null,
                          enabled: !localityLocked,
                          helperText: localityLocked
                              ? 'Locked to official assigned house locality ($_lockedOfficialLocality).'
                              : localityHasUnlistedValue
                              ? 'Existing locality "$_locality" is not listed for Ward ${_wardNumber ?? '—'}; select a locality to replace it.'
                              : null,
                          onChanged: (v) {
                            setState(() => _locality = v);
                          },
                        ),
                        _textField(
                          controller: _phoneController,
                          label: 'Household Contact Phone',
                          icon: Icons.phone_outlined,
                          keyboardType: TextInputType.phone,
                          formatters: [FilteringTextInputFormatter.digitsOnly],
                          required: _requiresCoreFields,
                          hint: '10-digit mobile number',
                          extraValidator: (v) {
                            final trimmed = v?.trim() ?? '';
                            if (trimmed.isEmpty) {
                              return null;
                            }
                            if (!RegExp(r'^[6-9]\d{9}$').hasMatch(trimmed)) {
                              return 'Enter a valid 10-digit Indian mobile number';
                            }
                            return null;
                          },
                        ),
                        _textField(
                          controller: _whatsAppNumberController,
                          label: 'WhatsApp Number',
                          icon: Icons.phone_android_outlined,
                          keyboardType: TextInputType.phone,
                          formatters: [FilteringTextInputFormatter.digitsOnly],
                          hint: 'WhatsApp number',
                          extraValidator: (v) {
                            final trimmed = v?.trim() ?? '';
                            if (trimmed.isNotEmpty &&
                                !RegExp(r'^\d{7,15}$').hasMatch(trimmed)) {
                              return 'Enter 7 to 15 digits or leave blank';
                            }
                            return null;
                          },
                        ),
                      ],
                    ),

                    _sectionCard(
                      title: 'HOUSE INFORMATION',
                      children: [
                        _textField(
                          controller: _expectedMemberCountController,
                          label: 'Expected Number of Members',
                          icon: Icons.groups_outlined,
                          keyboardType: TextInputType.number,
                          formatters: [FilteringTextInputFormatter.digitsOnly],
                          required: !_isDraftHousehold &&
                              _parsePositiveInt(
                                    _baselineValues['expected_member_count'],
                                  ) !=
                                  null,
                          hint: 'Total members including household head (min 1)',
                          helperText: _isDraftHousehold
                              ? 'Count everyone living in this household, including the head (min 1). Draft households move to Pending review automatically once all details and members are entered.'
                              : (_parsePositiveInt(
                                          _baselineValues[
                                              'expected_member_count'],
                                        ) !=
                                        null
                                    ? 'Total members living in this household (min 1). Updating this does not change existing member records or household approval status.'
                                    : 'Legacy ${_householdStatus == 'pending' ? 'pending' : 'approved'} household without expected count. Enter a count (min 1) here or use Reconcile Expected Count on the household detail screen.'),
                          extraValidator: (v) {
                            final trimmed = v?.trim() ?? '';
                            if (trimmed.isEmpty) {
                              if (!_isDraftHousehold &&
                                  _parsePositiveInt(
                                        _baselineValues[
                                            'expected_member_count'],
                                      ) !=
                                      null) {
                                return 'Expected Number of Members is required once submitted or approved';
                              }
                              return null;
                            }
                            final parsed = int.tryParse(trimmed);
                            if (parsed == null || parsed < 1) {
                              return 'Enter 1 or more (including the household head)';
                            }
                            if (parsed > _maxExpectedMemberCount) {
                              return 'Cannot exceed $_maxExpectedMemberCount';
                            }
                            return null;
                          },
                        ),
                        _dropdownField(
                          label: 'House Type',
                          icon: Icons.house_rounded,
                          items: _houseTypes,
                          value: _houseType,
                          onChanged: (v) => setState(() => _houseType = v),
                        ),
                        _dropdownField(
                          label: 'Ration Card Type',
                          icon: Icons.category_outlined,
                          items: _rationCardTypes,
                          value: _rationCardType,
                          onChanged: (v) => setState(() => _rationCardType = v),
                        ),
                      ],
                    ),

                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: (_saving || _reloading)
                                ? null
                                : _handleCancelOrBack,
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            child: const Text('Cancel'),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          flex: 2,
                          child: FilledButton.icon(
                            onPressed: (_saving || _reloading)
                                ? null
                                : _saveChanges,
                            style: FilledButton.styleFrom(
                              backgroundColor: _green,
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            icon: _saving
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(Icons.save_outlined, size: 18),
                            label: Text(_saving ? 'Saving...' : 'Save'),
                          ),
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

  Widget _sectionCard({
    required String title,
    required List<Widget> children,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.6,
              color: Color(0xFF4B5563),
            ),
          ),
          const SizedBox(height: 14),
          ...children,
        ],
      ),
    );
  }

  Widget _textField({
    required TextEditingController controller,
    required String label,
    required IconData icon,
    bool required = false,
    bool readOnly = false,
    bool enabled = true,
    String? hint,
    String? helperText,
    TextInputType? keyboardType,
    List<TextInputFormatter>? formatters,
    String? Function(String?)? extraValidator,
  }) {
    final effectiveEnabled = enabled && !_saving && !_reloading;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            required ? '$label *' : label,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: Color(0xFF374151),
            ),
          ),
          const SizedBox(height: 6),
          TextFormField(
            controller: controller,
            enabled: effectiveEnabled,
            readOnly: readOnly,
            keyboardType: keyboardType,
            inputFormatters: formatters,
            decoration: InputDecoration(
              hintText: hint,
              helperText: helperText,
              helperMaxLines: 3,
              prefixIcon: Icon(icon, size: 20, color: const Color(0xFF6B7280)),
              filled: true,
              fillColor: effectiveEnabled
                  ? const Color(0xFFF9FAFB)
                  : const Color(0xFFF3F4F6),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 14,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: Color(0xFFD1D5DB)),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: Color(0xFFD1D5DB)),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: _green, width: 1.5),
              ),
            ),
            validator: (value) {
              if (required && (value == null || value.trim().isEmpty)) {
                return '$label is required';
              }
              if (extraValidator != null) {
                return extraValidator(value);
              }
              return null;
            },
          ),
        ],
      ),
    );
  }

  Widget _dropdownField({
    required String label,
    required IconData icon,
    required List<String> items,
    required String? value,
    required void Function(String?) onChanged,
    bool enabled = true,
    String? helperText,
  }) {
    final effectiveEnabled = enabled && !_saving && !_reloading;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: Color(0xFF374151),
            ),
          ),
          const SizedBox(height: 6),
          DropdownButtonFormField<String?>(
            initialValue: (value != null && items.contains(value))
                ? value
                : null,
            isExpanded: true,
            decoration: InputDecoration(
              helperText: helperText,
              helperMaxLines: 3,
              prefixIcon: Icon(icon, size: 20, color: const Color(0xFF6B7280)),
              filled: true,
              fillColor: effectiveEnabled
                  ? const Color(0xFFF9FAFB)
                  : const Color(0xFFF3F4F6),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 12,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: Color(0xFFD1D5DB)),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: Color(0xFFD1D5DB)),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: _green, width: 1.5),
              ),
            ),
            items: [
              const DropdownMenuItem<String?>(
                value: null,
                child: Text(
                  'Not specified',
                  style: TextStyle(color: Color(0xFF6B7280)),
                ),
              ),
              ...items.map(
                (item) => DropdownMenuItem<String?>(
                  value: item,
                  child: Text(item),
                ),
              ),
            ],
            onChanged: effectiveEnabled ? onChanged : null,
          ),
        ],
      ),
    );
  }
}
