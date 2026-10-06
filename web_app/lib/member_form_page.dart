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

  const MemberFormPage({
    super.key,
    required this.houseId,
    this.existingMember,
  });

  @override
  State<MemberFormPage> createState() => _MemberFormPageState();
}

class _MemberFormPageState extends State<MemberFormPage> {
  final _formKey = GlobalKey<FormState>();

  // ── Basic ─────────────────────────────────────────────────
  final _nameController = TextEditingController();
  final _ageController = TextEditingController();
  final _relationController = TextEditingController();
  String? _gender;

  // ── Personal ──────────────────────────────────────────────
  String? _maritalStatus;
  final _educationController = TextEditingController();
  final _occupationController = TextEditingController();

  // ── Religious ─────────────────────────────────────────────
  final _madrasaController = TextEditingController();

  // ── Health ───────────────────────────────────────────────
  final _diseaseController = TextEditingController();
  bool _handicapped = false;

  // ── Financial ────────────────────────────────────────────
  final _incomeController = TextEditingController();

  // ── Other ─────────────────────────────────────────────────
  final _remarksController = TextEditingController();

  bool _submitting = false;
  bool get _isEditMode => widget.existingMember != null;

  // ── Dropdown options ──────────────────────────────────────
  static const _genders = ['Male', 'Female', 'Other'];
  static const _maritalOptions = ['Single', 'Married', 'Divorced', 'Widowed'];

  static const _green = Color(0xFF2E7D32);

  @override
  void initState() {
    super.initState();
    final m = widget.existingMember;
    if (m != null) {
      _nameController.text = m['full_name']?.toString() ?? '';
      _ageController.text = m['age'] != null ? m['age'].toString() : '';
      _relationController.text = m['relation']?.toString() ?? '';

      _gender = _valid(m['gender'], _genders);
      _maritalStatus = _valid(m['marital_status'], _maritalOptions);

      _madrasaController.text = m['madrasa_education']?.toString() ?? '';
      _educationController.text = m['education']?.toString() ?? '';
      _occupationController.text = m['occupation']?.toString() ?? '';
      _diseaseController.text = m['disease']?.toString() ?? '';
      _incomeController.text = m['income']?.toString() ?? '';
      _remarksController.text = m['remarks']?.toString() ?? '';

      _handicapped = m['handicapped'] == true;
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
    _ageController.dispose();
    _relationController.dispose();
    _educationController.dispose();
    _occupationController.dispose();
    _madrasaController.dispose();
    _diseaseController.dispose();
    _incomeController.dispose();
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
      'handicapped': _handicapped,
      'income': _incomeController.text.trim().isNotEmpty
          ? _incomeController.text.trim()
          : null,
      'remarks': _remarksController.text.trim().isNotEmpty
          ? _remarksController.text.trim()
          : null,
    };

    try {
      if (_isEditMode) {
        debugPrint(
            'MemberFormPage: updating member id=${widget.existingMember!['id']}');
        await Supabase.instance.client
            .from('members')
            .update(payload)
            .eq('id', widget.existingMember!['id']);
      } else {
        debugPrint(
            'MemberFormPage: inserting new member for house_id=${widget.houseId}');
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

  Widget _sectionCard({
    required String title,
    required List<Widget> children,
  }) {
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
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _fieldLabel(label, required: required),
          TextFormField(
            controller: controller,
            keyboardType: keyboardType,
            inputFormatters: formatters,
            maxLines: maxLines,
            textCapitalization: textCapitalization ??
                (keyboardType == TextInputType.text
                    ? TextCapitalization.words
                    : TextCapitalization.none),
            style: const TextStyle(fontSize: 14, color: Color(0xFF111827)),
            decoration: InputDecoration(
              hintText: hint,
              hintStyle: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 13),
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
              errorBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: Color(0xFFEF4444)),
              ),
            ),
            validator: required
                ? (v) => (v == null || v.trim().isEmpty) ? 'Required' : null
                : null,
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
            initialValue: value,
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
                        controller: _ageController,
                        label: 'Age',
                        icon: Icons.cake_outlined,
                        keyboardType: TextInputType.number,
                        formatters: [FilteringTextInputFormatter.digitsOnly],
                        hint: 'Years',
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
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF9FAFB),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: const Color(0xFFE5E7EB)),
                        ),
                        child: CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text(
                            'Has Physical Handicap',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF374151),
                            ),
                          ),
                          value: _handicapped,
                          activeColor: _green,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(4),
                          ),
                          onChanged: (v) =>
                              setState(() => _handicapped = v ?? false),
                        ),
                      ),
                    ],
                  ),

                  // ── Section 4: Financial & Remarks ─────────────────
                  _sectionCard(
                    title: 'FINANCIAL & REMARKS',
                    children: [
                      _field(
                        controller: _incomeController,
                        label: 'Monthly Income (₹)',
                        icon: Icons.currency_rupee_rounded,
                        keyboardType: TextInputType.number,
                        formatters: [FilteringTextInputFormatter.digitsOnly],
                        hint: 'e.g. 15000',
                      ),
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
