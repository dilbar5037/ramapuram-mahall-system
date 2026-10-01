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
  final _nameController     = TextEditingController();
  final _ageController      = TextEditingController();
  final _relationController = TextEditingController();
  String? _gender;

  // ── Personal ──────────────────────────────────────────────
  String? _maritalStatus;
  final _educationController  = TextEditingController();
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
  static const _genders        = ['Male', 'Female', 'Other'];
  static const _maritalOptions = ['Single', 'Married', 'Divorced', 'Widowed'];

  @override
  void initState() {
    super.initState();
    final m = widget.existingMember;
    if (m != null) {
      _nameController.text     = m['full_name']?.toString() ?? '';
      _ageController.text      = m['age'] != null ? m['age'].toString() : '';
      _relationController.text = m['relation']?.toString() ?? '';

      _gender        = _valid(m['gender'],         _genders);
      _maritalStatus = _valid(m['marital_status'], _maritalOptions);

      _madrasaController.text = m['madrasa_education']?.toString() ?? '';

      _educationController.text  = m['education']?.toString()  ?? '';
      _occupationController.text = m['occupation']?.toString() ?? '';
      _diseaseController.text    = m['disease']?.toString()    ?? '';
      _incomeController.text     = m['income']?.toString()     ?? '';
      _remarksController.text    = m['remarks']?.toString()    ?? '';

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

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _submitting = true);

    final ageText = _ageController.text.trim();
    final age = ageText.isNotEmpty ? int.tryParse(ageText) : null;

    final payload = <String, dynamic>{
      'house_id':          widget.houseId,
      'full_name':         _nameController.text.trim(),
      'gender':            _gender,
      'age':               age,
      'relation':          _relationController.text.trim().isNotEmpty
                             ? _relationController.text.trim() : null,
      'marital_status':    _maritalStatus,
      'education':         _educationController.text.trim().isNotEmpty
                             ? _educationController.text.trim() : null,
      'occupation':        _occupationController.text.trim().isNotEmpty
                             ? _occupationController.text.trim() : null,
      'madrasa_education': _madrasaController.text.trim().isNotEmpty
                             ? _madrasaController.text.trim() : null,
      'disease':           _diseaseController.text.trim().isNotEmpty
                             ? _diseaseController.text.trim() : null,
      'handicapped':       _handicapped,
      'income':            _incomeController.text.trim().isNotEmpty
                             ? _incomeController.text.trim() : null,
      'remarks':           _remarksController.text.trim().isNotEmpty
                             ? _remarksController.text.trim() : null,
    };

    try {
      if (_isEditMode) {
        debugPrint('MemberFormPage: updating member id=${widget.existingMember!['id']}');
        await Supabase.instance.client
            .from('members')
            .update(payload)
            .eq('id', widget.existingMember!['id']);
      } else {
        debugPrint('MemberFormPage: inserting new member for house_id=${widget.houseId}');
        await Supabase.instance.client.from('members').insert(payload);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_isEditMode
            ? 'Member updated successfully'
            : 'Member added successfully'),
      ));
      Navigator.of(context).pop(true);
    } catch (e) {
      debugPrint('MemberFormPage submit error: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error: $e')),
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  // ── Helper widgets ────────────────────────────────────────

  Widget _sectionTitle(String title) => Padding(
        padding: const EdgeInsets.only(top: 24, bottom: 10),
        child: Text(
          title,
          style: const TextStyle(
            fontWeight: FontWeight.bold,
            fontSize: 14,
            color: Colors.deepPurple,
            letterSpacing: 0.3,
          ),
        ),
      );

  Widget _field({
    required TextEditingController controller,
    required String label,
    TextInputType keyboardType = TextInputType.text,
    List<TextInputFormatter>? formatters,
    int maxLines = 1,
    bool required = false,
    String? hint,
    TextCapitalization? textCapitalization,
  }) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: TextFormField(
          controller: controller,
          keyboardType: keyboardType,
          inputFormatters: formatters,
          maxLines: maxLines,
          textCapitalization: textCapitalization ??
              (keyboardType == TextInputType.text
                  ? TextCapitalization.words
                  : TextCapitalization.none),
          decoration: InputDecoration(
            labelText: required ? '$label *' : label,
            hintText: hint,
            border: const OutlineInputBorder(),
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          ),
          validator: required
              ? (v) => (v == null || v.trim().isEmpty) ? 'Required' : null
              : null,
        ),
      );

  Widget _dropdown({
    required String label,
    required List<String> items,
    required String? value,
    required void Function(String?) onChanged,
    bool required = false,
  }) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: DropdownButtonFormField<String>(
          value: value,
          decoration: InputDecoration(
            labelText: required ? '$label *' : label,
            border: const OutlineInputBorder(),
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          ),
          items: items
              .map((e) => DropdownMenuItem(value: e, child: Text(e)))
              .toList(),
          onChanged: onChanged,
          validator: required
              ? (v) => (v == null || v.isEmpty) ? 'Required' : null
              : null,
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        title: Text(_isEditMode ? 'Edit Member' : 'Add Member'),
      ),
      body: Center(
        child: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
            child: Form(
              key: _formKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // ── Basic ──────────────────────────────────────────
                  _sectionTitle('1. Basic Details'),
                  _field(
                    controller: _nameController,
                    label: 'Full Name',
                    required: true,
                  ),
                  _dropdown(
                    label: 'Gender',
                    items: _genders,
                    value: _gender,
                    onChanged: (v) => setState(() => _gender = v),
                    required: true,
                  ),
                  _field(
                    controller: _ageController,
                    label: 'Age',
                    keyboardType: TextInputType.number,
                    formatters: [FilteringTextInputFormatter.digitsOnly],
                    hint: 'Years',
                  ),
                  _field(
                    controller: _relationController,
                    label: 'Relation to Head',
                    hint: 'e.g. Son, Daughter, Wife',
                  ),

                  // ── Personal ───────────────────────────────────────
                  _sectionTitle('2. Personal Details'),
                  _dropdown(
                    label: 'Marital Status',
                    items: _maritalOptions,
                    value: _maritalStatus,
                    onChanged: (v) => setState(() => _maritalStatus = v),
                  ),
                  _field(
                    controller: _educationController,
                    label: 'Education',
                    hint: 'e.g. SSLC, Plus Two, Degree',
                  ),
                  _field(
                    controller: _occupationController,
                    label: 'Occupation',
                    hint: 'e.g. Farmer, Teacher, Student',
                  ),

                  // ── Religious ──────────────────────────────────────
                  _sectionTitle('3. Religious Details'),
                  _field(
                    controller: _madrasaController,
                    label: 'Madrasa Education',
                    hint: 'e.g. 7th class, 10th, none',
                    textCapitalization: TextCapitalization.words,
                  ),

                  // ── Health ─────────────────────────────────────────
                  _sectionTitle('4. Health Details'),
                  _field(
                    controller: _diseaseController,
                    label: 'Disease / Illness',
                    hint: 'Leave blank if healthy',
                  ),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Has Physical Handicap'),
                      value: _handicapped,
                      activeColor: Colors.deepPurple,
                      onChanged: (v) =>
                          setState(() => _handicapped = v ?? false),
                    ),
                  ),

                  // ── Financial ──────────────────────────────────────
                  _sectionTitle('5. Financial Details'),
                  _field(
                    controller: _incomeController,
                    label: 'Monthly Income (₹)',
                    keyboardType: TextInputType.number,
                    formatters: [FilteringTextInputFormatter.digitsOnly],
                  ),

                  // ── Other ──────────────────────────────────────────
                  _sectionTitle('6. Other'),
                  _field(
                    controller: _remarksController,
                    label: 'Remarks',
                    maxLines: 3,
                    hint: 'Any additional notes',
                  ),

                  const SizedBox(height: 24),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      textStyle: const TextStyle(fontSize: 15),
                    ),
                    onPressed: _submitting ? null : _submit,
                    child: _submitting
                        ? const SizedBox(
                            height: 20,
                            width: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text(_isEditMode ? 'Update Member' : 'Save Member'),
                  ),
                  const SizedBox(height: 24),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
