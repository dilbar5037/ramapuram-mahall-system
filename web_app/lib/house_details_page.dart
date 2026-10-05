import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class HouseDetailsPage extends StatefulWidget {
  final String houseId;
  final String houseNumber;

  /// Pass existing data to pre-fill the form in edit mode.
  final Map<String, dynamic>? existingData;

  const HouseDetailsPage({
    super.key,
    required this.houseId,
    required this.houseNumber,
    this.existingData,
  });

  @override
  State<HouseDetailsPage> createState() => _HouseDetailsPageState();
}

class _HouseDetailsPageState extends State<HouseDetailsPage> {
  final _formKey = GlobalKey<FormState>();

  // ── Controllers ────────────────────────────────────────────
  final _headNameController = TextEditingController();
  final _fatherNameController = TextEditingController();
  final _addressController = TextEditingController();
  final _wardNumberController = TextEditingController();
  final _phoneController = TextEditingController();
  final _aadhaarController = TextEditingController();
  final _rationCardController = TextEditingController();
  final _totalMembersController = TextEditingController();

  // ── Dropdown state ─────────────────────────────────────────
  String? _houseType;
  String? _houseCondition;
  String? _rationCardType;
  bool? _fatherAlive;

  static const _fatherAliveOptions = ['Yes', 'No'];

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
      _headNameController.text = d['head_name']?.toString() ?? '';
      _fatherNameController.text = d['father_name']?.toString() ?? '';
      _addressController.text = d['address']?.toString() ?? '';
      _wardNumberController.text = d['mahall_ward_number']?.toString() ?? '';
      _phoneController.text = d['phone_number']?.toString() ?? '';
      _aadhaarController.text = d['aadhaar_number']?.toString() ?? '';
      _rationCardController.text = d['ration_card_no']?.toString() ?? '';
      _totalMembersController.text = d['total_members'] != null
          ? d['total_members'].toString()
          : '';

      _houseType = _valid(d['house_type'], _houseTypes);
      _houseCondition = _valid(d['house_condition'], _houseConditions);
      _rationCardType = _valid(d['ration_card_type'], _rationCardTypes);

      final fa = d['father_alive'];
      if (fa == true) {
        _fatherAlive = true;
      } else if (fa == false) {
        _fatherAlive = false;
      }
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
    _fatherNameController.dispose();
    _addressController.dispose();
    _wardNumberController.dispose();
    _phoneController.dispose();
    _aadhaarController.dispose();
    _rationCardController.dispose();
    _totalMembersController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (widget.houseNumber.trim().isEmpty) {
      print('ERROR: houseNumber is empty; stopping house details insert.');
      return;
    }
    if (!_formKey.currentState!.validate()) return;
    setState(() => _submitting = true);

    // Parse total_members safely
    final tmText = _totalMembersController.text.trim();
    final totalMembers = tmText.isNotEmpty ? int.tryParse(tmText) : null;

    final payload = <String, dynamic>{
      'house_id': widget.houseId,
      'mahall_house_number': widget.houseNumber,
      'head_name': _headNameController.text.trim(),
      'father_name': _fatherNameController.text.trim().isNotEmpty
          ? _fatherNameController.text.trim()
          : null,
      'father_alive': _fatherAlive,
      'address': _addressController.text.trim(),
      'mahall_ward_number': _wardNumberController.text.trim().isNotEmpty
          ? _wardNumberController.text.trim()
          : null,
      'phone_number': _phoneController.text.trim().isNotEmpty
          ? _phoneController.text.trim()
          : null,
      'aadhaar_number': _aadhaarController.text.trim().isNotEmpty
          ? _aadhaarController.text.trim()
          : null,
      'ration_card_no': _rationCardController.text.trim().isNotEmpty
          ? _rationCardController.text.trim()
          : null,
      'house_type': _houseType,
      'house_condition': _houseCondition,
      'ration_card_type': _rationCardType,
      'total_members': totalMembers,
    };

    try {
      if (_isEditMode) {
        debugPrint(
          'HouseDetailsPage: updating id=${widget.existingData!['id']}',
        );
        await Supabase.instance.client
            .from('house_details')
            .update(payload)
            .eq('id', widget.existingData!['id']);
      } else {
        print("INSERT houseNumber: ${widget.houseNumber}");
        debugPrint(
          'HouseDetailsPage: inserting for house_id=${widget.houseId}',
        );
        await Supabase.instance.client.from('house_details').insert(payload);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _isEditMode
                ? 'House details updated successfully'
                : 'House details saved successfully',
          ),
        ),
      );
      Navigator.of(context).pop(true);
    } catch (e) {
      debugPrint('HouseDetailsPage submit error: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Error: $e')));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  // ── Helper Widgets ─────────────────────────────────────────

  Widget _sectionTitle(String title) => Padding(
    padding: const EdgeInsets.only(top: 28, bottom: 10),
    child: Row(
      children: [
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
      ],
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
    String? Function(String?)? extraValidator,
  }) => Padding(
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
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 14,
        ),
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
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: DropdownButtonFormField<String>(
      value: value,
      decoration: InputDecoration(
        labelText: required ? '$label *' : label,
        border: const OutlineInputBorder(),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 14,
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
                    controller: _fatherNameController,
                    label: 'Father Name',
                  ),
                  _dropdown(
                    label: 'Father Alive',
                    items: _fatherAliveOptions,
                    value: _fatherAlive == null
                        ? null
                        : (_fatherAlive! ? 'Yes' : 'No'),
                    onChanged: (v) => setState(() {
                      if (v == 'Yes') {
                        _fatherAlive = true;
                      } else if (v == 'No') {
                        _fatherAlive = false;
                      } else {
                        _fatherAlive = null;
                      }
                    }),
                  ),
                  _field(
                    controller: _addressController,
                    label: 'Address',
                    required: true,
                    maxLines: 2,
                    keyboardType: TextInputType.streetAddress,
                  ),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: TextFormField(
                      initialValue: widget.houseNumber,
                      readOnly: true,
                      decoration: const InputDecoration(
                        labelText: 'Mahall House Number',
                        border: OutlineInputBorder(),
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 14,
                        ),
                      ),
                    ),
                  ),
                  _field(
                    controller: _wardNumberController,
                    label: 'Mahall Ward Number',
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
                    value: _rationCardType,
                    onChanged: (v) => setState(() => _rationCardType = v),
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
