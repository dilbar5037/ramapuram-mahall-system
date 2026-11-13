import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'members_list_page.dart';

class HouseDetailsPage extends StatefulWidget {
  final String houseId;
  final String houseNumber;

  /// Pass existing data to pre-fill the form in edit mode.
  final Map<String, dynamic>? existingData;

  /// Whether to automatically navigate to [MembersListPage] upon the first
  /// successful save of house details when no family members exist.
  /// Defaults to false so staff or ordinary callers never trigger automatic redirects.
  final bool autoNavigateToAddMemberOnFirstSave;

  /// Visible for testing: mock hook for database save.
  @visibleForTesting
  static Future<void> Function(
    Map<String, dynamic> payload, {
    required bool isEdit,
  })?
  testSaveHandler;

  /// Visible for testing: mock hook to verify if household has members.
  @visibleForTesting
  static Future<bool> Function(String houseId)? testHasMembersHandler;

  const HouseDetailsPage({
    super.key,
    required this.houseId,
    required this.houseNumber,
    this.existingData,
    this.autoNavigateToAddMemberOnFirstSave = false,
  });

  @override
  State<HouseDetailsPage> createState() => _HouseDetailsPageState();
}

class _HouseDetailsPageState extends State<HouseDetailsPage> {
  final _formKey = GlobalKey<FormState>();

  // ── Controllers ────────────────────────────────────────────
  final _headNameController = TextEditingController();
  final _fatherNameController = TextEditingController();
  final _houseNameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _whatsAppNumberController = TextEditingController();
  final _rationCardController = TextEditingController();

  // ── Dropdown state ─────────────────────────────────────────
  String? _houseType;
  String? _wardNumber;
  String? _locality;
  String? _rationCardType;
  bool? _fatherAlive;

  static const _fatherAliveOptions = ['Yes', 'No'];

  bool _submitting = false;
  bool get _isEditMode => widget.existingData != null;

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
    final d = widget.existingData;
    if (d != null) {
      _headNameController.text = d['head_name']?.toString() ?? '';
      _fatherNameController.text = d['father_name']?.toString() ?? '';
      _houseNameController.text = d['house_name']?.toString() ?? '';
      _wardNumber = _valid(d['mahall_ward_number'], _wardNumbers);
      _locality = d['locality']?.toString();
      if (_locality?.isEmpty == true) _locality = null;
      _phoneController.text = d['phone_number']?.toString() ?? '';
      _whatsAppNumberController.text = d['whatsapp_number']?.toString() ?? '';
      _rationCardController.text = d['ration_card_no']?.toString() ?? '';

      _houseType = _valid(d['house_type'], _houseTypes);
      _rationCardType = _valid(d['ration_card_type'], _rationCardTypes);

      final fa = d['father_alive'];
      if (fa == true) {
        _fatherAlive = true;
      } else if (fa == false) {
        _fatherAlive = false;
      }
    } else {
      _loadParentHouseDefaults();
    }
  }

  Future<void> _loadParentHouseDefaults() async {
    try {
      final res = await Supabase.instance.client
          .from('houses')
          .select('mahall_ward_number, locality')
          .eq('id', widget.houseId)
          .maybeSingle();
      if (res != null && mounted) {
        setState(() {
          if (res['mahall_ward_number'] != null) {
            _wardNumber = _valid(res['mahall_ward_number'], _wardNumbers);
          }
          if (res['locality'] != null &&
              res['locality'].toString().trim().isNotEmpty) {
            _locality = res['locality'].toString().trim();
          }
        });
      }
    } catch (_) {}
  }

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
    _headNameController.dispose();
    _fatherNameController.dispose();
    _houseNameController.dispose();
    _phoneController.dispose();
    _whatsAppNumberController.dispose();
    _rationCardController.dispose();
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
    if (_submitting) return;

    if (widget.houseNumber.trim().isEmpty) {
      debugPrint('ERROR: houseNumber is empty; stopping house details insert.');
      return;
    }
    if (!_formKey.currentState!.validate()) return;
    setState(() => _submitting = true);

    final payload = <String, dynamic>{
      'house_id': widget.houseId,
      'mahall_house_number': widget.houseNumber,
      'head_name': _headNameController.text.trim(),
      'father_name': _fatherNameController.text.trim().isNotEmpty
          ? _fatherNameController.text.trim()
          : null,
      'father_alive': _fatherAlive,
      'house_name': _houseNameController.text.trim(),
      'mahall_ward_number': _wardNumber,
      'locality': _locality,
      'phone_number': _phoneController.text.trim().isNotEmpty
          ? _phoneController.text.trim()
          : null,
      'whatsapp_number': _whatsAppNumberController.text.trim().isNotEmpty
          ? _whatsAppNumberController.text.trim()
          : null,
      'ration_card_no': _rationCardController.text.trim().isNotEmpty
          ? _rationCardController.text.trim()
          : null,
      'house_type': _houseType,
      'ration_card_type': _rationCardType,
    };

    try {
      if (_isEditMode) {
        if (HouseDetailsPage.testSaveHandler != null) {
          await HouseDetailsPage.testSaveHandler!(payload, isEdit: true);
        } else {
          await Supabase.instance.client
              .from('house_details')
              .update(payload)
              .eq('id', widget.existingData!['id']);
        }
        if (!mounted) return;
        _showSnack('House details updated successfully', isError: false);
        Navigator.of(context).pop(true);
      } else {
        if (HouseDetailsPage.testSaveHandler != null) {
          await HouseDetailsPage.testSaveHandler!(payload, isEdit: false);
        } else {
          await Supabase.instance.client.from('house_details').insert(payload);
        }
        if (!mounted) return;
        _showSnack('House details saved successfully', isError: false);

        // Only resident first-time onboarding with explicit flag may auto-navigate to Add Member
        if (!widget.autoNavigateToAddMemberOnFirstSave) {
          Navigator.of(context).pop(true);
          return;
        }

        // Verify whether the household has no existing members before auto-opening Add Family Member
        bool hasMembers = false;
        try {
          if (HouseDetailsPage.testHasMembersHandler != null) {
            hasMembers = await HouseDetailsPage.testHasMembersHandler!(
              widget.houseId,
            );
          } else {
            final memberCheck = await Supabase.instance.client
                .from('members')
                .select('id')
                .eq('house_id', widget.houseId)
                .limit(1);
            hasMembers = memberCheck.isNotEmpty;
          }
        } catch (e) {
          debugPrint('Member existence check error: $e');
        }

        if (!mounted) return;

        if (!hasMembers) {
          try {
            await Navigator.of(context).pushReplacement(
              MaterialPageRoute(
                builder: (_) => MembersListPage(houseId: widget.houseId),
              ),
            );
          } catch (navError) {
            debugPrint('Navigation error to MembersListPage: $navError');
            if (mounted) {
              Navigator.of(context).pop(true);
            }
          }
        } else {
          Navigator.of(context).pop(true);
        }
      }
    } catch (e) {
      debugPrint('HouseDetailsPage submit error: $e');
      if (!mounted) return;
      _showSnack('Error saving details: $e', isError: true);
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
              hintStyle: const TextStyle(
                color: Color(0xFF9CA3AF),
                fontSize: 13,
              ),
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
    required void Function(String?) onChanged,
    bool required = false,
    String? helperText,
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
              helperText: helperText,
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
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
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
                        controller: _houseNameController,
                        label: 'House Name',
                        icon: Icons.house_outlined,
                        required: true,
                        hint: 'House name',
                      ),
                      _dropdown(
                        label: 'Mahall Ward Number',
                        icon: Icons.map_outlined,
                        items: _wardNumbers,
                        value: _wardNumber,
                        onChanged: (v) => setState(() {
                          _wardNumber = v;
                          if (!_localitiesFor(v).contains(_locality)) {
                            _locality = null;
                          }
                        }),
                      ),
                      _dropdown(
                        label: 'Locality',
                        icon: Icons.place_outlined,
                        items: _localitiesFor(_wardNumber),
                        value: _localitiesFor(_wardNumber).contains(_locality)
                            ? _locality
                            : null,
                        helperText:
                            _locality != null &&
                                !_localitiesFor(_wardNumber).contains(_locality)
                            ? 'Existing locality "$_locality" is not listed for Ward ${_wardNumber ?? '—'}; select a locality to replace it.'
                            : null,
                        onChanged: (v) => setState(() => _locality = v),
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
                      _dropdown(
                        label: 'House Type',
                        icon: Icons.house_rounded,
                        items: _houseTypes,
                        value: _houseType,
                        onChanged: (v) => setState(() => _houseType = v),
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
