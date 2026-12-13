import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'health_conditions_section.dart';
import 'household_head_transfer_dialog.dart';

class StaffMemberSaveConflictException implements Exception {
  const StaffMemberSaveConflictException(this.message, {this.appCode});

  final String message;
  final String? appCode;

  @override
  String toString() => message;
}

typedef StaffMemberSaveHandler =
    Future<Map<String, dynamic>> Function(Map<String, dynamic> payload);

typedef StaffMemberReloadHandler =
    Future<Map<String, dynamic>?> Function(String houseId, String memberId);

typedef StaffMemberCurrentTimeProvider = DateTime Function();

class StaffMemberEditPage extends StatefulWidget {
  final String houseId;
  final String mahallHouseNumber;
  final String householdStatus;
  final Map<String, dynamic> initialMember;
  final StaffMemberSaveHandler? onSave;
  final StaffMemberReloadHandler? onReloadLatest;

  static StaffMemberCurrentTimeProvider? testCurrentTimeProvider;

  const StaffMemberEditPage({
    super.key,
    required this.houseId,
    required this.mahallHouseNumber,
    required this.householdStatus,
    required this.initialMember,
    this.onSave,
    this.onReloadLatest,
  });

  @override
  State<StaffMemberEditPage> createState() => _StaffMemberEditPageState();
}

class _StaffMemberEditPageState extends State<StaffMemberEditPage> {
  static const _green = Color(0xFF2E7D32);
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

  static const _editableFieldKeys = <String>[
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

  final _fullNameController = TextEditingController();
  final _dobController = TextEditingController();
  final _ageController = TextEditingController();
  String? _selectedRelationOption;
  final _otherRelationController = TextEditingController();
  String? _selectedEducationOption;
  final _educationDetailsController = TextEditingController();
  String? _educationStatus;
  String? _loadedRawEducation;
  String? _selectedOccupationOption;
  final _occupationDetailsController = TextEditingController();
  String? _loadedRawOccupation;
  final _madrasaController = TextEditingController();
  final _remarksController = TextEditingController();

  String? _gender;
  DateTime? _dateOfBirth;
  static const List<String> _unmarriedAfter30Options = [
    'Yes',
    'No',
    'Not Applicable',
  ];

  static bool _isUnmarriedAfter30Eligible(String? maritalStatus) =>
      const {'single', 'divorced', 'widowed'}.contains(
        maritalStatus?.trim().toLowerCase(),
      );

  static String? _normalizeUnmarriedAfter30(String? raw) {
    if (raw == null) return null;
    for (final option in _unmarriedAfter30Options) {
      if (option.toLowerCase() == raw.toLowerCase()) {
        return option;
      }
    }
    return null;
  }

  String? _maritalStatus;
  String? _unmarriedAfter30;
  bool? _isOrphanUnder18;
  String? _bloodGroup;
  bool? _interestedInBloodDonation;
  bool? _wantsCompetitiveExamTraining;
  late HealthConditionsController _healthController;

  late Map<String, dynamic> _baselineValues;
  int? _rowVersion;
  bool _saving = false;
  bool _reloading = false;
  bool _hasVersionConflict = false;
  String? _conflictMessage;
  bool _forceAllowPop = false;
  bool _handlingPop = false;
  Map<String, dynamic>? _reloadedMemberResult;

  String get _memberId => widget.initialMember['id']?.toString().trim() ?? '';

  bool get _isDraft => widget.householdStatus.trim().toLowerCase() == 'draft';

  @override
  void initState() {
    super.initState();
    _healthController = HealthConditionsController(
      existingMember: widget.initialMember,
    );
    _applySnapshot(widget.initialMember, replaceHealthController: false);
    for (final controller in [
      _fullNameController,
      _ageController,
      _otherRelationController,
      _educationDetailsController,
      _occupationDetailsController,
      _madrasaController,
      _remarksController,
    ]) {
      controller.addListener(_onFormChanged);
    }
    _attachHealthListeners(_healthController);
  }

  @override
  void dispose() {
    _detachHealthListeners(_healthController);
    _healthController.dispose();
    _fullNameController.dispose();
    _dobController.dispose();
    _ageController.dispose();
    _otherRelationController.dispose();
    _educationDetailsController.dispose();
    _occupationDetailsController.dispose();
    _madrasaController.dispose();
    _remarksController.dispose();
    super.dispose();
  }

  void _attachHealthListeners(HealthConditionsController controller) {
    controller.addListener(_onFormChanged);
    controller.otherDetailsController.addListener(_onFormChanged);
  }

  void _detachHealthListeners(HealthConditionsController controller) {
    controller.removeListener(_onFormChanged);
    controller.otherDetailsController.removeListener(_onFormChanged);
  }

  void _onFormChanged() {
    if (mounted) setState(() {});
  }

  static String? _clean(dynamic value) {
    final s = value?.toString().trim() ?? '';
    return s.isEmpty ? null : s;
  }

  static bool? _parseTriState(dynamic value) {
    if (value is bool) return value;
    if (value is String) {
      final lower = value.trim().toLowerCase();
      if (lower == 'true') return true;
      if (lower == 'false') return false;
    }
    return null;
  }

  static int? _parseRowVersion(dynamic value) {
    if (value is int && value >= 1) return value;
    if (value is num && value.toInt() >= 1) return value.toInt();
    final parsed = int.tryParse(value?.toString() ?? '');
    return parsed != null && parsed >= 1 ? parsed : null;
  }

  static bool _isHeadRelation(String? value) =>
      value != null && value.trim().toLowerCase() == 'head';

  DateTime _kolkataToday() {
    final now = StaffMemberEditPage.testCurrentTimeProvider != null
        ? StaffMemberEditPage.testCurrentTimeProvider!()
        : DateTime.now().toUtc().add(const Duration(hours: 5, minutes: 30));
    return DateTime(now.year, now.month, now.day);
  }

  static String _formatDisplayDate(DateTime d) {
    return '${d.day.toString().padLeft(2, '0')}/'
        '${d.month.toString().padLeft(2, '0')}/'
        '${d.year.toString().padLeft(4, '0')}';
  }

  static String _toIsoDate(DateTime d) {
    return '${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  static int _calculateAge(DateTime dob, DateTime today) {
    int age = today.year - dob.year;
    if (today.month < dob.month ||
        (today.month == dob.month && today.day < dob.day)) {
      age--;
    }
    return age;
  }

  void _applySnapshot(
    Map<String, dynamic> member, {
    bool replaceHealthController = true,
  }) {
    _rowVersion = _parseRowVersion(member['row_version']) ?? _rowVersion;
    _fullNameController.text = _clean(member['full_name']) ?? '';

    final g = _clean(member['gender']);
    _gender = g != null && _genders.contains(g) ? g : null;

    DateTime? parsedDob;
    final rawDob = _clean(member['date_of_birth']);
    if (rawDob != null) {
      final dateOnly = rawDob.length >= 10 ? rawDob.substring(0, 10) : rawDob;
      final candidate = DateTime.tryParse(dateOnly);
      if (candidate != null) {
        parsedDob = DateTime(candidate.year, candidate.month, candidate.day);
      }
    }
    _dateOfBirth = parsedDob;
    _dobController.text =
        parsedDob != null ? _formatDisplayDate(parsedDob) : '';

    if (parsedDob != null) {
      final derivedAge = _calculateAge(parsedDob, _kolkataToday());
      _ageController.text = derivedAge >= 0 ? derivedAge.toString() : '';
    } else if (member['age'] != null) {
      final rawAge = int.tryParse(member['age'].toString().trim());
      _ageController.text = rawAge != null ? rawAge.toString() : '';
    } else {
      _ageController.text = '';
    }

    final mappedRelation = resolveMemberRelationDropdownState(
      member['relation'],
    );
    _selectedRelationOption = mappedRelation.selectedOption;
    _otherRelationController.text = mappedRelation.customOtherText;

    final ms = _clean(member['marital_status']);
    _maritalStatus = ms != null && _maritalOptions.contains(ms) ? ms : null;
    _unmarriedAfter30 = _isUnmarriedAfter30Eligible(_maritalStatus)
        ? _normalizeUnmarriedAfter30(_clean(member['unmarried_after_30']))
        : null;

    _loadedRawEducation = _clean(member['education']);
    final mappedEdu = resolveMemberEducationState(
      member['education'],
      member['education_details'],
    );
    _selectedEducationOption = mappedEdu.selectedOption;
    _educationDetailsController.text = mappedEdu.detailsText;
    _educationStatus = doesEducationSupportDetails(_selectedEducationOption)
        ? resolveMemberEducationStatusValue(member['education_status'])
        : null;
    _loadedRawOccupation = _clean(member['occupation']);
    final mappedOcc = resolveMemberOccupationState(
      occupation: member['occupation'],
      occupationDetails: member['occupation_details'],
    );
    if (doesEducationSupportDetails(_selectedEducationOption) &&
        isOccupationHiddenForEducationStatus(_educationStatus)) {
      _selectedOccupationOption = null;
      _occupationDetailsController.clear();
    } else {
      _selectedOccupationOption = mappedOcc.selectedOption;
      _occupationDetailsController.text = mappedOcc.detailsText;
    }
    _madrasaController.text = _clean(member['madrasa_education']) ?? '';

    if (replaceHealthController) {
      final oldController = _healthController;
      _detachHealthListeners(oldController);
      _healthController = HealthConditionsController(existingMember: member);
      _attachHealthListeners(_healthController);
      oldController.dispose();
    }

    _isOrphanUnder18 = _parseTriState(member['is_orphan_under_18']);
    final bg = _clean(member['blood_group']);
    _bloodGroup = bg != null && _bloodGroups.contains(bg) ? bg : null;
    _interestedInBloodDonation = _parseTriState(
      member['interested_in_blood_donation'],
    );
    _wantsCompetitiveExamTraining = _parseTriState(
      member['wants_competitive_exam_training'],
    );
    _remarksController.text = _clean(member['remarks']) ?? '';

    _baselineValues = _captureCurrentValues();
  }

  Map<String, dynamic> _captureCurrentValues() {
    final String? resolvedRelation = _selectedRelationOption == 'Other'
        ? _clean(_otherRelationController.text)
        : _clean(_selectedRelationOption);

    final String? resolvedEducation = _clean(_selectedEducationOption);
    final String? resolvedEducationDetails =
        doesEducationSupportDetails(_selectedEducationOption)
        ? _clean(_educationDetailsController.text)
        : null;
    final String? resolvedEducationStatus =
        doesEducationSupportDetails(_selectedEducationOption)
        ? _educationStatus
        : null;
    final bool hideOccupation =
        doesEducationSupportDetails(_selectedEducationOption) &&
        isOccupationHiddenForEducationStatus(resolvedEducationStatus);
    final String? resolvedOccupation = hideOccupation
        ? null
        : _clean(_selectedOccupationOption);
    final String? resolvedOccupationDetails =
        (!hideOccupation &&
                doesOccupationSupportDetails(_selectedOccupationOption))
        ? _clean(_occupationDetailsController.text)
        : null;

    int? resolvedAge;
    if (_dateOfBirth != null) {
      resolvedAge = _calculateAge(_dateOfBirth!, _kolkataToday());
    } else {
      final ageStr = _ageController.text.trim();
      resolvedAge = ageStr.isEmpty ? null : int.tryParse(ageStr);
    }

    final healthPayload = _healthController.toPayload();
    final hasOtherHealth = _parseTriState(
      healthPayload['has_other_health_condition'],
    );

    return <String, dynamic>{
      'full_name': _clean(_fullNameController.text),
      'gender': _gender,
      'date_of_birth': _dateOfBirth != null ? _toIsoDate(_dateOfBirth!) : null,
      'age': resolvedAge,
      'relation': resolvedRelation,
      'marital_status': _maritalStatus,
      'unmarried_after_30': _isUnmarriedAfter30Eligible(_maritalStatus)
          ? _unmarriedAfter30
          : null,
      'education': resolvedEducation,
      'education_details': resolvedEducationDetails,
      'education_status': resolvedEducationStatus,
      'occupation': resolvedOccupation,
      'occupation_details': resolvedOccupationDetails,
      'madrasa_education': _clean(_madrasaController.text),
      for (final spec in healthConditionSpecs)
        spec.key: _parseTriState(healthPayload[spec.key]),
      'other_health_condition_details': hasOtherHealth == true
          ? _clean(healthPayload['other_health_condition_details'])
          : null,
      'is_orphan_under_18': _isOrphanUnder18,
      'blood_group': _bloodGroup,
      'interested_in_blood_donation': _interestedInBloodDonation,
      'wants_competitive_exam_training': _wantsCompetitiveExamTraining,
      'remarks': _clean(_remarksController.text),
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

  bool get _hasRelationUiSelectionDifference {
    final baselineOption =
        resolveMemberRelationDropdownState(
          _baselineValues['relation'],
        ).selectedOption;
    return _selectedRelationOption != baselineOption;
  }

  bool get _hasEducationUiSelectionDifference {
    final baselineOption =
        resolveMemberEducationState(
          _baselineValues['education'],
          _baselineValues['education_details'],
        ).selectedOption;
    return _selectedEducationOption != baselineOption;
  }

  bool get _hasOccupationUiSelectionDifference {
    if (doesEducationSupportDetails(_selectedEducationOption) &&
        isOccupationHiddenForEducationStatus(_educationStatus)) {
      return false;
    }
    final baselineOption = resolveMemberOccupationState(
      occupation: _baselineValues['occupation'],
      occupationDetails: _baselineValues['occupation_details'],
    ).selectedOption;
    return _selectedOccupationOption != baselineOption;
  }

  bool get _hasUnsavedChanges =>
      _computeChangedFields().isNotEmpty ||
      _hasRelationUiSelectionDifference ||
      _hasEducationUiSelectionDifference ||
      _hasOccupationUiSelectionDifference;

  Future<void> _pickDateOfBirth() async {
    if (_saving || _reloading) return;
    final today = _kolkataToday();
    final initial = _dateOfBirth ?? DateTime(today.year - 20, today.month, today.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: initial.isAfter(today) ? today : initial,
      firstDate: DateTime(today.year - 130, 1, 1),
      lastDate: today,
      helpText: 'Select Date of Birth',
      cancelText: 'Cancel',
      confirmText: 'Select',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _dateOfBirth = DateTime(picked.year, picked.month, picked.day);
      _dobController.text = _formatDisplayDate(_dateOfBirth!);
      _ageController.text = _calculateAge(_dateOfBirth!, today).toString();
    });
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

  Future<void> _handleCancelOrBack() async {
    if (_saving || _reloading || _handlingPop) return;
    _handlingPop = true;

    try {
      if (!_hasUnsavedChanges) {
        await _safePop(_reloadedMemberResult);
        return;
      }

      final discard = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          title: const Text(
            'Discard Changes?',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
          content: const Text(
            'You have unsaved member changes. Discard them and return?',
            style: TextStyle(fontSize: 14, color: Color(0xFF4B5563)),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Keep Editing'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: _green,
                foregroundColor: Colors.white,
                elevation: 0,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Discard'),
            ),
          ],
        ),
      );

      if (!mounted) return;
      if (discard == true) {
        await _safePop(_reloadedMemberResult);
      }
    } finally {
      _handlingPop = false;
    }
  }

  Future<Map<String, dynamic>> _invokeDefaultSave(
    Map<String, dynamic> payload,
  ) async {
    final response = await Supabase.instance.client.functions.invoke(
      'manage-committee-members',
      body: {'action': 'update_member', ...payload},
    );
    if (response.data is Map<String, dynamic>) {
      return response.data as Map<String, dynamic>;
    }
    if (response.data is Map) {
      return Map<String, dynamic>.from(response.data as Map);
    }
    throw Exception('Unexpected response when updating member');
  }

  Future<Map<String, dynamic>?> _invokeDefaultReload(
    String houseId,
    String memberId,
  ) async {
    final response = await Supabase.instance.client.functions.invoke(
      'manage-committee-members',
      body: {
        'action': 'get_member',
        'member_id': memberId,
      },
    );
    final data = response.data is Map
        ? Map<String, dynamic>.from(response.data as Map)
        : <String, dynamic>{};
    final member = data['member'];
    if (member is Map<String, dynamic>) return member;
    if (member is Map) return Map<String, dynamic>.from(member);
    return null;
  }

  static String _cleanErrorMessage(Object error) {
    if (error is StaffMemberSaveConflictException) return error.message;
    if (error is FunctionException) {
      final details = error.details;
      if (details is Map && details['error'] is String) {
        return details['error'] as String;
      }
      return 'Unable to update member details right now. Please try again.';
    }
    return error
        .toString()
        .replaceFirst('Exception: ', '')
        .replaceFirst('Bad state: ', '');
  }

  Future<void> _reloadLatest() async {
    if (_saving || _reloading) return;
    if (_memberId.isEmpty) return;

    setState(() => _reloading = true);
    try {
      final latest = widget.onReloadLatest != null
          ? await widget.onReloadLatest!(widget.houseId, _memberId)
          : await _invokeDefaultReload(widget.houseId, _memberId);
      if (!mounted) return;
      if (latest == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not find this member record anymore.'),
            backgroundColor: Color(0xFFDC2626),
          ),
        );
        return;
      }
      setState(() {
        _applySnapshot(latest);
        _reloadedMemberResult = Map<String, dynamic>.from(latest);
        _hasVersionConflict = false;
        _conflictMessage = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Reloaded latest member data. Review your edits and save again.',
          ),
          backgroundColor: Color(0xFF2E7D32),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_cleanErrorMessage(e)),
          backgroundColor: const Color(0xFFDC2626),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _reloading = false);
      }
    }
  }

  Future<void> _saveChanges() async {
    if (_saving || _reloading) return;
    if (!_formKey.currentState!.validate()) return;

    final changed = _computeChangedFields();
    if (changed.isEmpty) {
      await _safePop(_reloadedMemberResult);
      return;
    }

    if (_rowVersion == null || _rowVersion! < 1 || _memberId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Member version metadata is unavailable. Please go back and refresh.',
          ),
          backgroundColor: Color(0xFFDC2626),
        ),
      );
      return;
    }

    setState(() {
      _saving = true;
      _hasVersionConflict = false;
      _conflictMessage = null;
    });

    try {
      final payload = <String, dynamic>{
        'house_id': widget.houseId,
        'member_id': _memberId,
        'expected_row_version': _rowVersion!,
        'updates': changed,
      };
      final result = widget.onSave != null
          ? await widget.onSave!(payload)
          : await _invokeDefaultSave(payload);
      if (!mounted) return;
      await _safePop(result);
    } on StaffMemberSaveConflictException catch (e) {
      if (!mounted) return;
      setState(() {
        _hasVersionConflict = true;
        _conflictMessage = e.message;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.message),
          backgroundColor: const Color(0xFFB45309),
        ),
      );
    } on FunctionException catch (e) {
      if (!mounted) return;
      final details = e.details;
      final isConflict =
          e.status == 409 && details is Map && details['conflict'] == true;
      final msg = details is Map && details['error'] is String
          ? details['error'] as String
          : 'Unable to save member details. Please try again.';
      if (isConflict) {
        setState(() {
          _hasVersionConflict = true;
          _conflictMessage = msg;
        });
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(msg),
          backgroundColor: isConflict
              ? const Color(0xFFB45309)
              : const Color(0xFFDC2626),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      final rawMsg = _cleanErrorMessage(e);
      final isVersionOrHeadConflict =
          rawMsg.toLowerCase().contains('modified elsewhere') ||
          rawMsg.toLowerCase().contains('already designated') ||
          rawMsg.toLowerCase().contains('legacy incomplete head') ||
          rawMsg.toLowerCase().contains('ward or locality conflicts');
      if (isVersionOrHeadConflict) {
        setState(() {
          _hasVersionConflict = true;
          _conflictMessage = rawMsg;
        });
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(rawMsg),
          backgroundColor: isVersionOrHeadConflict
              ? const Color(0xFFB45309)
              : const Color(0xFFDC2626),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  Widget _fieldLabel(String label, {bool required = false}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: RichText(
        text: TextSpan(
          text: label,
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: Color(0xFF374151),
          ),
          children: required
              ? const [
                  TextSpan(
                    text: ' *',
                    style: TextStyle(color: Color(0xFFDC2626)),
                  ),
                ]
              : const [],
        ),
      ),
    );
  }

  Widget _textField({
    required Key fieldKey,
    required TextEditingController controller,
    required String label,
    required IconData icon,
    String? hint,
    String? helperText,
    bool required = false,
    bool readOnly = false,
    VoidCallback? onTap,
    Widget? suffixIcon,
    int maxLines = 1,
    TextInputType? keyboardType,
    List<TextInputFormatter>? inputFormatters,
    String? Function(String?)? validator,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _fieldLabel(label, required: required),
          TextFormField(
            key: fieldKey,
            controller: controller,
            enabled: !_saving && !_reloading,
            readOnly: readOnly,
            onTap: onTap,
            maxLines: maxLines,
            keyboardType: keyboardType,
            inputFormatters: inputFormatters,
            style: const TextStyle(fontSize: 14, color: Color(0xFF111827)),
            decoration: InputDecoration(
              hintText: hint,
              helperText: helperText,
              helperMaxLines: 3,
              errorMaxLines: 3,
              prefixIcon: Icon(icon, color: _green, size: 18),
              suffixIcon: suffixIcon,
              filled: true,
              fillColor: const Color(0xFFF9FAFB),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 14,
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
            validator: validator,
          ),
        ],
      ),
    );
  }

  Widget _dropdownField({
    required Key fieldKey,
    required String label,
    required IconData icon,
    required String? value,
    required List<String> items,
    required ValueChanged<String?> onChanged,
    bool required = false,
    String? hint,
    String? helperText,
    Widget? suffixIcon,
    String? Function(String?)? validator,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _fieldLabel(label, required: required),
          DropdownButtonFormField<String>(
            key: fieldKey,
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
                      color: Color(0xFF9CA3AF),
                      fontSize: 13,
                    ),
                  )
                : null,
            decoration: InputDecoration(
              helperText: helperText,
              helperMaxLines: 3,
              prefixIcon: Icon(icon, color: _green, size: 18),
              filled: true,
              fillColor: const Color(0xFFF9FAFB),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 14,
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
                .map((e) => DropdownMenuItem(value: e, child: Text(e)))
                .toList(),
            onChanged: (_saving || _reloading) ? null : onChanged,
            validator: validator,
          ),
        ],
      ),
    );
  }

  Widget _sectionCard({
    required String title,
    required IconData icon,
    required List<Widget> children,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0A000000),
            blurRadius: 14,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: const Color(0xFFE8F5E9),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(icon, size: 15, color: _green),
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
          const Divider(height: 22, color: Color(0xFFF3F4F6)),
          ...children,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final baselineWasHead = _isHeadRelation(
      _baselineValues['relation']?.toString(),
    );

    return PopScope(
      canPop: _forceAllowPop || (!_saving && !_reloading && !_hasUnsavedChanges),
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        _handleCancelOrBack();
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
            key: const ValueKey('staff_member_edit_back_button'),
            icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
            onPressed: (_saving || _reloading) ? null : _handleCancelOrBack,
          ),
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Edit Member',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                  fontSize: 18,
                ),
              ),
              Text(
                'House #${widget.mahallHouseNumber}',
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
            ],
          ),
          actions: [
            TextButton(
              key: const ValueKey('staff_member_edit_cancel_button'),
              onPressed: (_saving || _reloading) ? null : _handleCancelOrBack,
              child: const Text(
                'Cancel',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        body: Form(
          key: _formKey,
          child: Column(
            children: [
              if (_hasVersionConflict)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                  child: Container(
                    key: const ValueKey('staff_member_conflict_banner'),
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
                              size: 18,
                            ),
                            SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Update Conflict Detected',
                                style: TextStyle(
                                  color: Color(0xFF92400E),
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13.5,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          _conflictMessage ??
                              'This member record changed elsewhere. Reload the latest data before saving.',
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: Color(0xFF92400E),
                            height: 1.35,
                          ),
                        ),
                        const SizedBox(height: 10),
                        OutlinedButton.icon(
                          key: const ValueKey(
                            'staff_member_reload_latest_button',
                          ),
                          onPressed: (_saving || _reloading)
                              ? null
                              : _reloadLatest,
                          icon: _reloading
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.refresh_rounded, size: 16),
                          label: Text(
                            _reloading ? 'Reloading...' : 'Reload latest',
                          ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFF92400E),
                            side: const BorderSide(color: Color(0xFFF59E0B)),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 18, 16, 100),
                  children: [

              _sectionCard(
                title: 'BASIC DETAILS',
                icon: Icons.person_outline_rounded,
                children: [
                  _textField(
                    fieldKey: const ValueKey('staff_member_edit_full_name'),
                    controller: _fullNameController,
                    label: 'Full Name',
                    icon: Icons.person_outline_rounded,
                    required: !_isDraft,
                    hint: 'Enter full name',
                    validator: (val) {
                      final cleaned = _clean(val);
                      if (cleaned != null && cleaned.length > 150) {
                        return 'Full name must not exceed 150 characters';
                      }
                      if (!_isDraft && cleaned == null) {
                        return 'Full name is required for Pending or Approved households';
                      }
                      return null;
                    },
                  ),
                  _dropdownField(
                    fieldKey: const ValueKey('staff_member_edit_gender'),
                    label: 'Gender',
                    icon: Icons.wc_rounded,
                    value: _gender,
                    items: _genders,
                    required: !_isDraft,
                    hint: 'Select gender',
                    suffixIcon: (_isDraft && _gender != null)
                        ? IconButton(
                            key: const ValueKey('staff_member_edit_gender_clear'),
                            icon: const Icon(
                              Icons.clear_rounded,
                              size: 18,
                              color: Color(0xFF6B7280),
                            ),
                            tooltip: 'Clear Gender',
                            onPressed: (_saving || _reloading)
                                ? null
                                : () => setState(() => _gender = null),
                          )
                        : null,
                    onChanged: (v) => setState(() => _gender = v),
                    validator: (v) {
                      if (!_isDraft && (v == null || v.isEmpty)) {
                        return 'Gender is required for Pending or Approved households';
                      }
                      return null;
                    },
                  ),
                  _textField(
                    fieldKey: const ValueKey('staff_member_edit_dob'),
                    controller: _dobController,
                    label: 'Date of Birth',
                    icon: Icons.calendar_today_rounded,
                    readOnly: true,
                    onTap: _pickDateOfBirth,
                    hint: 'DD/MM/YYYY',
                    suffixIcon: _dateOfBirth != null
                        ? IconButton(
                            key: const ValueKey('staff_member_edit_dob_clear'),
                            icon: const Icon(
                              Icons.clear_rounded,
                              size: 18,
                              color: Color(0xFF6B7280),
                            ),
                            tooltip: 'Clear Date of Birth',
                            onPressed: (_saving || _reloading)
                                ? null
                                : () {
                                    setState(() {
                                      _dateOfBirth = null;
                                      _dobController.clear();
                                    });
                                  },
                          )
                        : null,
                  ),
                  _textField(
                    fieldKey: const ValueKey('staff_member_edit_age'),
                    controller: _ageController,
                    label: 'Age',
                    icon: Icons.cake_outlined,
                    readOnly: _dateOfBirth != null,
                    hint: _dateOfBirth != null
                        ? 'Calculated from Date of Birth'
                        : 'Enter age (0–130)',
                    keyboardType: TextInputType.number,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(3),
                    ],
                    validator: (val) {
                      if (_dateOfBirth != null) {
                        final calc = _calculateAge(
                          _dateOfBirth!,
                          _kolkataToday(),
                        );
                        if (calc < 0 || calc > 130) {
                          return 'Age derived from Date of Birth must be 0–130';
                        }
                        return null;
                      }
                      final trimmed = val?.trim() ?? '';
                      if (trimmed.isEmpty) return null;
                      final parsed = int.tryParse(trimmed);
                      if (parsed == null || parsed < 0 || parsed > 130) {
                        return 'Age must be a whole number from 0 to 130';
                      }
                      return null;
                    },
                  ),
                  _dropdownField(
                    fieldKey: const ValueKey(
                      'staff_member_edit_relation_dropdown',
                    ),
                    label: 'Relation to Head',
                    icon: Icons.family_restroom_rounded,
                    value: _selectedRelationOption,
                    items: memberRelationDropdownOptions,
                    hint: 'Select relationship',
                    helperText: baselineWasHead
                        ? 'Currently Household Head. Change relationship (e.g. Father or Other) to step down without deleting this member.'
                        : (_selectedRelationOption == 'Head'
                              ? 'Promotes directly if no other active Head exists; if another Head exists, change or transfer that Head first.'
                              : 'Select Head for the Household Head, or select their family relationship.'),
                    suffixIcon: (_isDraft && _selectedRelationOption != null)
                        ? IconButton(
                            key: const ValueKey(
                              'staff_member_edit_relation_clear',
                            ),
                            icon: const Icon(
                              Icons.clear_rounded,
                              size: 18,
                              color: Color(0xFF6B7280),
                            ),
                            tooltip: 'Clear Relation',
                            onPressed: (_saving || _reloading)
                                ? null
                                : () {
                                    setState(() {
                                      _selectedRelationOption = null;
                                      _otherRelationController.clear();
                                    });
                                  },
                          )
                        : null,
                    onChanged: (v) {
                      setState(() {
                        _selectedRelationOption = v;
                        if (v != 'Other') {
                          _otherRelationController.clear();
                        }
                      });
                    },
                  ),
                  if (_selectedRelationOption == 'Other')
                    _textField(
                      fieldKey: const ValueKey(
                        'staff_member_edit_relation_other',
                      ),
                      controller: _otherRelationController,
                      label: 'Specify Relationship',
                      icon: Icons.edit_note_rounded,
                      required: true,
                      hint: 'e.g. Grandfather, Nephew, Late...',
                      validator: validateCustomMemberRelation,
                    ),
                ],
              ),

              _sectionCard(
                title: 'PERSONAL DETAILS',
                icon: Icons.badge_outlined,
                children: [
                  _dropdownField(
                    fieldKey: const ValueKey('staff_member_edit_marital_status'),
                    label: 'Marital Status',
                    icon: Icons.favorite_border_rounded,
                    value: _maritalStatus,
                    items: _maritalOptions,
                    hint: 'Select marital status',
                    suffixIcon: _maritalStatus != null
                        ? IconButton(
                            key: const ValueKey(
                              'staff_member_edit_marital_clear',
                            ),
                            icon: const Icon(
                              Icons.clear_rounded,
                              size: 18,
                              color: Color(0xFF6B7280),
                            ),
                            tooltip: 'Clear Marital Status',
                            onPressed: (_saving || _reloading)
                                ? null
                                : () => setState(() {
                                    _maritalStatus = null;
                                    _unmarriedAfter30 = null;
                                  }),
                          )
                        : null,
                    onChanged: (v) => setState(() {
                      _maritalStatus = v;
                      if (!_isUnmarriedAfter30Eligible(v)) {
                        _unmarriedAfter30 = null;
                      }
                    }),
                  ),
                  if (_isUnmarriedAfter30Eligible(_maritalStatus))
                    _dropdownField(
                      fieldKey: const ValueKey(
                        'staff_member_edit_unmarried_after_30_dropdown',
                      ),
                      label: 'Are you unmarried after 30 years of age?',
                      icon: Icons.help_outline_rounded,
                      value: _unmarriedAfter30,
                      items: _unmarriedAfter30Options,
                      hint: 'Select Yes, No, or Not Applicable',
                      suffixIcon: _unmarriedAfter30 != null
                          ? IconButton(
                              key: const ValueKey(
                                'staff_member_edit_unmarried_after_30_clear',
                              ),
                              icon: const Icon(
                                Icons.clear_rounded,
                                size: 18,
                                color: Color(0xFF6B7280),
                              ),
                              tooltip:
                                  'Clear Unmarried After 30 Years of Age',
                              onPressed: (_saving || _reloading)
                                  ? null
                                  : () => setState(
                                      () => _unmarriedAfter30 = null,
                                    ),
                            )
                          : null,
                      onChanged: (v) =>
                          setState(() => _unmarriedAfter30 = v),
                    ),
                  _dropdownField(
                    fieldKey: const ValueKey(
                      'staff_member_edit_education_dropdown',
                    ),
                    label: 'Educational Qualification',
                    icon: Icons.school_outlined,
                    value: _selectedEducationOption,
                    items: memberEducationDropdownOptions,
                    hint: 'Select educational qualification',
                    suffixIcon: _selectedEducationOption != null
                        ? IconButton(
                            key: const ValueKey(
                              'staff_member_edit_education_clear',
                            ),
                            icon: const Icon(
                              Icons.clear_rounded,
                              size: 18,
                              color: Color(0xFF6B7280),
                            ),
                            tooltip: 'Clear Educational Qualification',
                            onPressed: (_saving || _reloading)
                                ? null
                                : () => setState(() {
                                    _selectedEducationOption = null;
                                    _educationDetailsController.clear();
                                    _educationStatus = null;
                                  }),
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
                    },
                  ),
                  if (doesEducationSupportDetails(_selectedEducationOption))
                    _textField(
                      fieldKey: const ValueKey(
                        'staff_member_edit_education_details',
                      ),
                      controller: _educationDetailsController,
                      label:
                          isEducationDetailsRequired(_selectedEducationOption)
                          ? 'Specify Educational Qualification / Course'
                          : 'Specify Class / Course',
                      icon: Icons.edit_note_rounded,
                      required: isEducationDetailsRequired(
                        _selectedEducationOption,
                      ),
                      hint: educationDetailsHintText(_selectedEducationOption),
                      inputFormatters: [
                        LengthLimitingTextInputFormatter(100),
                      ],
                      validator: (v) => validateMemberEducationDetails(
                        v,
                        selectedEducation: _selectedEducationOption,
                      ),
                    ),
                  if (doesEducationSupportDetails(_selectedEducationOption))
                    _dropdownField(
                      fieldKey: const ValueKey(
                        'staff_member_edit_education_status_dropdown',
                      ),
                      label: 'Education Status',
                      icon: Icons.school_rounded,
                      value: _educationStatus,
                      items: memberEducationStatusOptions,
                      hint: 'Select education status',
                      suffixIcon: _educationStatus != null
                          ? IconButton(
                              key: const ValueKey(
                                'staff_member_edit_education_status_clear',
                              ),
                              icon: const Icon(
                                Icons.clear_rounded,
                                size: 18,
                                color: Color(0xFF6B7280),
                              ),
                              tooltip: 'Clear Education Status',
                              onPressed: (_saving || _reloading)
                                  ? null
                                  : () => setState(
                                      () => _educationStatus = null,
                                    ),
                            )
                          : null,
                      onChanged: (v) => setState(() {
                        _educationStatus = v;
                        if (isOccupationHiddenForEducationStatus(v)) {
                          _selectedOccupationOption = null;
                          _occupationDetailsController.clear();
                        }
                      }),
                    ),
                  if (!doesEducationSupportDetails(_selectedEducationOption) ||
                      !isOccupationHiddenForEducationStatus(_educationStatus)) ...[
                    _dropdownField(
                      fieldKey: const ValueKey(
                        'staff_member_edit_occupation_dropdown',
                      ),
                      label: 'Occupation',
                      icon: Icons.work_outline_rounded,
                      value: _selectedOccupationOption,
                      items: memberOccupationDropdownOptions,
                      hint: 'Select occupation',
                      suffixIcon: _selectedOccupationOption != null
                          ? IconButton(
                              key: const ValueKey(
                                'staff_member_edit_occupation_clear',
                              ),
                              icon: const Icon(
                                Icons.clear_rounded,
                                size: 18,
                                color: Color(0xFF6B7280),
                              ),
                              tooltip: 'Clear Occupation',
                              onPressed: (_saving || _reloading)
                                  ? null
                                  : () => setState(() {
                                      _selectedOccupationOption = null;
                                      _occupationDetailsController.clear();
                                    }),
                            )
                          : null,
                      onChanged: (v) {
                        setState(() {
                          _selectedOccupationOption = v;
                          if (v == null || v == 'NIL') {
                            _occupationDetailsController.clear();
                          }
                        });
                      },
                    ),
                    if (doesOccupationSupportDetails(_selectedOccupationOption))
                      _textField(
                        fieldKey: const ValueKey(
                          'staff_member_edit_occupation_details',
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
                        inputFormatters: [
                          LengthLimitingTextInputFormatter(100),
                        ],
                        validator: (v) => validateMemberOccupationDetails(
                          v,
                          selectedOccupation: _selectedOccupationOption,
                        ),
                      ),
                  ],
                  _textField(
                    fieldKey: const ValueKey(
                      'staff_member_edit_madrasa_education',
                    ),
                    controller: _madrasaController,
                    label: 'Madrasa Educational Qualification',
                    icon: Icons.menu_book_rounded,
                    hint: 'e.g. 7th class, 10th class, None',
                  ),
                  _dropdownField(
                    fieldKey: const ValueKey(
                      'staff_member_edit_wants_competitive_exam_training_dropdown',
                    ),
                    label:
                        'Do you want training for competitive examinations?',
                    icon: Icons.workspace_premium_outlined,
                    value: _wantsCompetitiveExamTraining == null
                        ? null
                        : (_wantsCompetitiveExamTraining! ? 'Yes' : 'No'),
                    items: const ['Yes', 'No'],
                    hint: 'PSC, Entrance, and other competitive examinations',
                    suffixIcon: _wantsCompetitiveExamTraining != null
                        ? IconButton(
                            key: const ValueKey(
                              'staff_member_edit_wants_competitive_exam_training_clear',
                            ),
                            icon: const Icon(
                              Icons.clear_rounded,
                              size: 18,
                              color: Color(0xFF6B7280),
                            ),
                            tooltip: 'Clear Competitive Examination Training',
                            onPressed: (_saving || _reloading)
                                ? null
                                : () => setState(
                                    () => _wantsCompetitiveExamTraining = null,
                                  ),
                          )
                        : null,
                    onChanged: (v) => setState(() {
                      _wantsCompetitiveExamTraining = v == null
                          ? null
                          : (v == 'Yes');
                    }),
                  ),
                ],
              ),

              AbsorbPointer(
                absorbing: _saving || _reloading,
                child: Opacity(
                  opacity: (_saving || _reloading) ? 0.65 : 1.0,
                  child: HealthConditionsSection(controller: _healthController),
                ),
              ),

              _sectionCard(
                title: 'ADDITIONAL INFORMATION',
                icon: Icons.info_outline_rounded,
                children: [
                  AbsorbPointer(
                    absorbing: _saving || _reloading,
                    child: Opacity(
                      opacity: (_saving || _reloading) ? 0.65 : 1.0,
                      child: TriStateBooleanField(
                        fieldKey: 'staff_member_edit_is_orphan_under_18',
                        label: 'Orphan (under 18 years old)',
                        value: _isOrphanUnder18,
                        onSelectChoice: (choice) {
                          setState(() {
                            _isOrphanUnder18 =
                                _isOrphanUnder18 == choice ? null : choice;
                          });
                        },
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  _dropdownField(
                    fieldKey: const ValueKey('staff_member_edit_blood_group'),
                    label: 'Blood Group',
                    icon: Icons.bloodtype_outlined,
                    value: _bloodGroup,
                    items: _bloodGroups,
                    hint: 'Select blood group',
                    suffixIcon: _bloodGroup != null
                        ? IconButton(
                            key: const ValueKey(
                              'staff_member_edit_blood_group_clear',
                            ),
                            icon: const Icon(
                              Icons.clear_rounded,
                              size: 18,
                              color: Color(0xFF6B7280),
                            ),
                            tooltip: 'Clear Blood Group',
                            onPressed: (_saving || _reloading)
                                ? null
                                : () => setState(() => _bloodGroup = null),
                          )
                        : null,
                    onChanged: (v) => setState(() => _bloodGroup = v),
                  ),
                  AbsorbPointer(
                    absorbing: _saving || _reloading,
                    child: Opacity(
                      opacity: (_saving || _reloading) ? 0.65 : 1.0,
                      child: TriStateBooleanField(
                        fieldKey:
                            'staff_member_edit_interested_in_blood_donation',
                        label: 'Interested in donating blood?',
                        value: _interestedInBloodDonation,
                        onSelectChoice: (choice) {
                          setState(() {
                            _interestedInBloodDonation =
                                _interestedInBloodDonation == choice
                                ? null
                                : choice;
                          });
                        },
                      ),
                    ),
                  ),
                ],
              ),

              _sectionCard(
                title: 'REMARKS',
                icon: Icons.notes_rounded,
                children: [
                  _textField(
                    fieldKey: const ValueKey('staff_member_edit_remarks'),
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
            ],
          ),
        ),
        bottomNavigationBar: SafeArea(
          child: Container(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
            decoration: const BoxDecoration(
              color: Colors.white,
              border: Border(top: BorderSide(color: Color(0xFFE5E7EB))),
            ),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    key: const ValueKey('staff_member_edit_bottom_cancel'),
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
                  child: ElevatedButton.icon(
                    key: const ValueKey('staff_member_edit_save_button'),
                    onPressed: (_saving || _reloading || !_hasUnsavedChanges)
                        ? null
                        : _saveChanges,
                    icon: _saving
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.save_rounded, size: 18),
                    label: Text(_saving ? 'Saving...' : 'Save Changes'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _green,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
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
