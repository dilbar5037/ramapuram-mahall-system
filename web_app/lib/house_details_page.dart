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

  static const _green = Color(0xFF2E7D32);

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
    if (widget.houseNumber.trim().isEmpty) {
      debugPrint('ERROR: houseNumber is empty; stopping house details insert.');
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
        debugPrint(
          'HouseDetailsPage: inserting for house_id=${widget.houseId}',
        );
        await Supabase.instance.client.from('house_details').insert(payload);
      }
      if (!mounted) return;
      _showSnack(
        _isEditMode
            ? 'House details updated successfully'
            : 'House details saved successfully',
        isError: false,
      );
      Navigator.of(context).pop(true);
    } catch (e) {
      debugPrint('HouseDetailsPage submit error: $e');
      if (!mounted) return;
      _showSnack('Error saving details: $e', isError: true);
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
    String? Function(String?)? extraValidator,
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
            textCapitalization: keyboardType == TextInputType.text
                ? TextCapitalization.words
                : TextCapitalization.none,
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
            validator: (v) {
              if (required && (v == null || v.trim().isEmpty)) return 'Required';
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
                    margin: const EdgeInsets.only(bottom: 16),
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFE8F5E9),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.home_rounded, color: _green, size: 20),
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
                        icon: Icons.location_on_outlined,
                        required: true,
                        maxLines: 2,
                        keyboardType: TextInputType.streetAddress,
                        hint: 'Full residential address',
                      ),
                      _field(
                        controller: _wardNumberController,
                        label: 'Mahall Ward Number',
                        icon: Icons.map_outlined,
                        hint: 'e.g. 3',
                      ),
                      _field(
                        controller: _phoneController,
                        label: 'Phone Number',
                        icon: Icons.phone_outlined,
                        keyboardType: TextInputType.phone,
                        formatters: [FilteringTextInputFormatter.digitsOnly],
                        hint: '10-digit mobile number',
                      ),
                      _field(
                        controller: _totalMembersController,
                        label: 'Total Members',
                        icon: Icons.group_outlined,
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
                    ],
                  ),

                  // ── Section 2: Identification ──────────────────────
                  _sectionCard(
                    title: 'IDENTIFICATION',
                    children: [
                      _field(
                        controller: _aadhaarController,
                        label: 'Aadhaar Number',
                        icon: Icons.fingerprint_rounded,
                        keyboardType: TextInputType.number,
                        formatters: [FilteringTextInputFormatter.digitsOnly],
                        hint: '12-digit Aadhaar number',
                      ),
                      _field(
                        controller: _rationCardController,
                        label: 'Ration Card Number',
                        icon: Icons.credit_card_rounded,
                        hint: 'e.g. RC12345',
                      ),
                      _dropdown(
                        label: 'Ration Card Type',
                        icon: Icons.category_outlined,
                        items: _rationCardTypes,
                        value: _rationCardType,
                        onChanged: (v) => setState(() => _rationCardType = v),
                      ),
                    ],
                  ),

                  // ── Section 3: House Info ──────────────────────────
                  _sectionCard(
                    title: 'HOUSE INFORMATION',
                    children: [
                      _dropdown(
                        label: 'House Type',
                        icon: Icons.house_rounded,
                        items: _houseTypes,
                        value: _houseType,
                        onChanged: (v) => setState(() => _houseType = v),
                      ),
                      _dropdown(
                        label: 'House Condition',
                        icon: Icons.construction_rounded,
                        items: _houseConditions,
                        value: _houseCondition,
                        onChanged: (v) => setState(() => _houseCondition = v),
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
                              _isEditMode ? 'Update Details' : 'Save Details',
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
