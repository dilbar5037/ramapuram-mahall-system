import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class HouseDetailsPage extends StatefulWidget {
  final String houseId;

  /// Pass existing data to pre-fill the form in edit mode.
  final Map<String, dynamic>? existingData;

  const HouseDetailsPage({
    super.key,
    required this.houseId,
    this.existingData,
  });

  @override
  State<HouseDetailsPage> createState() => _HouseDetailsPageState();
}

class _HouseDetailsPageState extends State<HouseDetailsPage> {
  final _formKey = GlobalKey<FormState>();

  // ── Controllers ────────────────────────────────────────────
  final _headNameController    = TextEditingController();
  final _addressController     = TextEditingController();
  final _phoneController       = TextEditingController();
  final _aadhaarController     = TextEditingController();
  final _rationCardController  = TextEditingController();
  final _totalMembersController = TextEditingController();

  // ── Dropdown state ─────────────────────────────────────────
  String? _houseType;
  String? _houseCondition;
  String? _financialStatus;

  bool _submitting = false;
  bool get _isEditMode => widget.existingData != null;

  // ── Dropdown options ───────────────────────────────────────
  static const _houseTypes = ['Oodu', 'Terrace', 'Rented'];
  static const _houseConditions = ['Good', 'Average', 'Poor'];
  static const _rationCardTypes = [
    'Yellow (BPL)',
    'Pink (AAY)',
    'Blue (APL)',
    'White (NPHH)',
  ];

  @override
  void initState() {
    super.initState();
    final d = widget.existingData;
    if (d != null) {
      _headNameController.text      = d['head_name']?.toString()         ?? '';
      _addressController.text       = d['address']?.toString()           ?? '';
      _phoneController.text         = d['phone_number']?.toString()      ?? '';
      _aadhaarController.text       = d['aadhaar_number']?.toString()    ?? '';
      _rationCardController.text    = d['ration_card_number']?.toString() ?? '';
      _totalMembersController.text  =
          d['total_members'] != null ? d['total_members'].toString() : '';

      _houseType       = _valid(d['house_type'],       _houseTypes);
      _houseCondition  = _valid(d['house_condition'],  _houseConditions);
      _financialStatus = _valid(d['financial_status'], _rationCardTypes);
    }
  }

  /// Returns [value] only if it exists in [opts], otherwise null.
  String? _valid(dynamic value, List<String> opts) {
    if (value == null) return null;
    final s = value.toString();
    return opts.contains(s) ? s : null;
  }

  @override
  void dispose() {
    _headNameController.dispose();
    _addressController.dispose();
    _phoneController.dispose();
    _aadhaarController.dispose();
    _rationCardController.dispose();
    _totalMembersController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _submitting = true);

    // Parse total_members safely
    final tmText = _totalMembersController.text.trim();
    final totalMembers = tmText.isNotEmpty ? int.tryParse(tmText) : null;

    final payload = <String, dynamic>{
      'house_id':           widget.houseId,
      'head_name':          _headNameController.text.trim(),
      'address':            _addressController.text.trim(),
      'phone_number':       _phoneController.text.trim().isNotEmpty
                              ? _phoneController.text.trim() : null,
      'aadhaar_number':     _aadhaarController.text.trim().isNotEmpty
                              ? _aadhaarController.text.trim() : null,
      'ration_card_number': _rationCardController.text.trim().isNotEmpty
                              ? _rationCardController.text.trim() : null,
      'house_type':         _houseType,
      'house_condition':    _houseCondition,
      'financial_status':   _financialStatus,
      'total_members':      totalMembers,
    };

    try {
      if (_isEditMode) {
        debugPrint('HouseDetailsPage: updating id=${widget.existingData!['id']}');
        await Supabase.instance.client
            .from('house_details')
            .update(payload)
            .eq('id', widget.existingData!['id']);
      } else {
        debugPrint('HouseDetailsPage: inserting for house_id=${widget.houseId}');
        await Supabase.instance.client.from('house_details').insert(payload);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_isEditMode
            ? 'House details updated successfully'
            : 'House details saved successfully'),
      ));
      Navigator.of(context).pop(true);
    } catch (e) {
      debugPrint('HouseDetailsPage submit error: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error: $e')),
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  // ── Helper Widgets ─────────────────────────────────────────

  Widget _sectionTitle(String title) => Padding(
        padding: const EdgeInsets.only(top: 28, bottom: 10),
        child: Row(children: [
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              title,
              style: const TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 14,
                color: Colors.deepPurple,
                letterSpacing: 0.3,
              ),
            ),
          ),
        ]),
      );

  Widget _field({
    required TextEditingController controller,
    required String label,
    TextInputType keyboardType = TextInputType.text,
    List<TextInputFormatter>? formatters,
    int maxLines = 1,
    bool required = false,
    String? hint,
    String? Function(String?)? extraValidator,
  }) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: TextFormField(
          controller: controller,
          keyboardType: keyboardType,
          inputFormatters: formatters,
          maxLines: maxLines,
          textCapitalization: keyboardType == TextInputType.text
              ? TextCapitalization.words
              : TextCapitalization.none,
          decoration: InputDecoration(
            labelText: required ? '$label *' : label,
            hintText: hint,
            border: const OutlineInputBorder(),
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          ),
          validator: (v) {
            if (required && (v == null || v.trim().isEmpty)) return 'Required';
            if (extraValidator != null) return extraValidator(v);
            return null;
          },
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
        title: Text(_isEditMode ? 'Edit House Details' : 'House Details'),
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
                  // ── Section 1: Basic Info ──────────────────────────
                  _sectionTitle('1. Basic Information'),
                  _field(
                    controller: _headNameController,
                    label: 'Head Name',
                    required: true,
                  ),
                  _field(
                    controller: _addressController,
                    label: 'Address',
                    required: true,
                    maxLines: 2,
                    keyboardType: TextInputType.streetAddress,
                  ),
                  _field(
                    controller: _phoneController,
                    label: 'Phone Number',
                    keyboardType: TextInputType.phone,
                    formatters: [FilteringTextInputFormatter.digitsOnly],
                    hint: '10-digit mobile number',
                  ),
                  _field(
                    controller: _totalMembersController,
                    label: 'Total Members',
                    keyboardType: TextInputType.number,
                    formatters: [FilteringTextInputFormatter.digitsOnly],
                    hint: 'Number of family members',
                    extraValidator: (v) {
                      if (v != null && v.trim().isNotEmpty) {
                        final n = int.tryParse(v.trim());
                        if (n == null || n < 1) return 'Enter a valid number';
                      }
                      return null;
                    },
                  ),

                  // ── Section 2: Identification ──────────────────────
                  _sectionTitle('2. Identification'),
                  _field(
                    controller: _aadhaarController,
                    label: 'Aadhaar Number',
                    keyboardType: TextInputType.number,
                    formatters: [FilteringTextInputFormatter.digitsOnly],
                    hint: '12 digits',
                  ),
                  _field(
                    controller: _rationCardController,
                    label: 'Ration Card Number',
                  ),
                  _dropdown(
                    label: 'Ration Card Type',
                    items: _rationCardTypes,
                    value: _financialStatus,
                    onChanged: (v) => setState(() => _financialStatus = v),
                  ),

                  // ── Section 3: House Info ──────────────────────────
                  _sectionTitle('3. House Information'),
                  _dropdown(
                    label: 'House Type',
                    items: _houseTypes,
                    value: _houseType,
                    onChanged: (v) => setState(() => _houseType = v),
                  ),
                  _dropdown(
                    label: 'House Condition',
                    items: _houseConditions,
                    value: _houseCondition,
                    onChanged: (v) => setState(() => _houseCondition = v),
                  ),

                  const SizedBox(height: 32),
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
                        : Text(_isEditMode ? 'Update Details' : 'Save Details'),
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
