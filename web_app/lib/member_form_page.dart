import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// A single page that handles both ADD and EDIT for a member.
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

  /// Visible for testing: mock hook for current time in age calculations.
  @visibleForTesting
  static DateTime Function()? testCurrentTimeProvider;

  const MemberFormPage({super.key, required this.houseId, this.existingMember});

  @override
  State<MemberFormPage> createState() => _MemberFormPageState();
}

class _MemberFormPageState extends State<MemberFormPage> {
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
  final _diseaseController = TextEditingController();

  // ── Other ─────────────────────────────────────────────────
  final _remarksController = TextEditingController();

  bool _submitting = false;
  bool get _isEditMode => widget.existingMember != null;

  // ── Dropdown options ──────────────────────────────────────
  static const _genders = ['Male', 'Female', 'Other'];
  static const _maritalOptions = ['Single', 'Married', 'Divorced', 'Widowed'];

  static const _green = Color(0xFF2E7D32);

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
    if (picked != null) {
      setState(() {
        _dateOfBirth = DateTime(picked.year, picked.month, picked.day);
        _dobController.text = _formatDate(_dateOfBirth!);
        final age = _calculateAge(_dateOfBirth!, today);
        _ageController.text = age.toString();
      });
    }
  }

  void _clearDateOfBirth() {
    setState(() {
      _dateOfBirth = null;
      _dobController.clear();
      _ageController.clear();
    });
  }

  @override
  void initState() {
    super.initState();
    final m = widget.existingMember;
    if (m != null) {
      _nameController.text = m['full_name']?.toString() ?? '';
      _relationController.text = m['relation']?.toString() ?? '';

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

      _madrasaController.text = m['madrasa_education']?.toString() ?? '';
      _educationController.text = m['education']?.toString() ?? '';
      _occupationController.text = m['occupation']?.toString() ?? '';
      _diseaseController.text = m['disease']?.toString() ?? '';
      _remarksController.text = m['remarks']?.toString() ?? '';
    }
  }

  String? _valid(dynamic value, List<String> opts) {
    if (value == null) return null;
    final s = value.toString();
    return opts.contains(s) ? s : null;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _dobController.dispose();
    _ageController.dispose();
    _relationController.dispose();
    _educationController.dispose();
    _occupationController.dispose();
    _madrasaController.dispose();
    _diseaseController.dispose();
    _remarksController.dispose();
    super.dispose();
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

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _submitting = true);

    final ageText = _ageController.text.trim();
    final age = ageText.isNotEmpty ? int.tryParse(ageText) : null;

    final payload = <String, dynamic>{
      'house_id': widget.houseId,
      'full_name': _nameController.text.trim(),
      'gender': _gender,
      'date_of_birth': _dateOfBirth != null ? _toIsoDate(_dateOfBirth!) : null,
      'age': age,
      'relation': _relationController.text.trim().isNotEmpty
          ? _relationController.text.trim()
          : null,
      'marital_status': _maritalStatus,
      'education': _educationController.text.trim().isNotEmpty
          ? _educationController.text.trim()
          : null,
      'occupation': _occupationController.text.trim().isNotEmpty
          ? _occupationController.text.trim()
          : null,
      'madrasa_education': _madrasaController.text.trim().isNotEmpty
          ? _madrasaController.text.trim()
          : null,
      'disease': _diseaseController.text.trim().isNotEmpty
          ? _diseaseController.text.trim()
          : null,
      'remarks': _remarksController.text.trim().isNotEmpty
          ? _remarksController.text.trim()
          : null,
    };

    try {
      if (MemberFormPage.testSaveHandler != null) {
        await MemberFormPage.testSaveHandler!(payload, isEdit: _isEditMode);
      } else if (_isEditMode) {
        debugPrint(
          'MemberFormPage: updating member id=${widget.existingMember!['id']}',
        );
        await Supabase.instance.client
            .from('members')
            .update(payload)
            .eq('id', widget.existingMember!['id']);
      } else {
        debugPrint(
          'MemberFormPage: inserting new member for house_id=${widget.houseId}',
        );
        await Supabase.instance.client.from('members').insert(payload);
      }
      if (!mounted) return;
      _showSnack(
        _isEditMode
            ? 'Member updated successfully'
            : 'Member added successfully',
        isError: false,
      );
      Navigator.of(context).pop(true);
    } catch (e) {
      debugPrint('MemberFormPage submit error: $e');
      if (!mounted) return;
      _showSnack('Error saving member: $e', isError: true);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  // ── Helper UI Widgets ──────────────────────────────────────

  Widget _sectionCard({required String title, required List<Widget> children}) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0A000000),
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: Color(0xFF9CA3AF),
                letterSpacing: 1.0,
              ),
            ),
            const SizedBox(height: 16),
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
      padding: const EdgeInsets.only(bottom: 16),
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
                color: Color(0xFF9CA3AF),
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
                horizontal: 14,
                vertical: 14,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: _green, width: 1.8),
              ),
              errorBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: Color(0xFFEF4444)),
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
    required String label,
    required IconData icon,
    required List<String> items,
    required String? value,
    required void Function(String?) onChanged,
    bool required = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _fieldLabel(label, required: required),
          DropdownButtonFormField<String>(
            value: value,
            style: const TextStyle(fontSize: 14, color: Color(0xFF111827)),
            decoration: InputDecoration(
              prefixIcon: Icon(icon, color: _green, size: 18),
              filled: true,
              fillColor: const Color(0xFFF9FAFB),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 14,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: _green, width: 1.8),
              ),
            ),
            items: items
                .map((e) => DropdownMenuItem(value: e, child: Text(e)))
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF9FAFB),
      appBar: AppBar(
        backgroundColor: _green,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(
          _isEditMode ? 'Edit Member' : 'Add Member',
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
                        onChanged: (v) => setState(() => _gender = v),
                        required: true,
                      ),
                      _field(
                        controller: _dobController,
                        label: 'Date of Birth (Optional)',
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
                      _field(
                        controller: _relationController,
                        label: 'Relation to Head',
                        icon: Icons.family_restroom_rounded,
                        hint: 'e.g. Son, Daughter, Wife, Mother',
                      ),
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
                        onChanged: (v) => setState(() => _maritalStatus = v),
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

                  // ── Section 3: Health & Special Needs ──────────────
                  _sectionCard(
                    title: 'HEALTH & SPECIAL NEEDS',
                    children: [
                      _field(
                        controller: _diseaseController,
                        label: 'Disease / Chronic Illness',
                        icon: Icons.medical_services_outlined,
                        hint: 'Leave blank if healthy',
                      ),
                    ],
                  ),

                  // ── Section 4: Remarks ────────────────────────────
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

                  const SizedBox(height: 8),

                  // ── Submit Button ──────────────────────────────────
                  SizedBox(
                    height: 50,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _green,
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: _submitting ? null : _submit,
                      child: _submitting
                          ? const SizedBox(
                              height: 20,
                              width: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : Text(
                              _isEditMode ? 'Update Member' : 'Save Member',
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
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
}
