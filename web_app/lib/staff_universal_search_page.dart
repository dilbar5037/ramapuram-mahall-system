import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'household_head_transfer_dialog.dart';
import 'staff_household_management_page.dart';
import 'universal_search_print_service.dart';

typedef UniversalSearchFetcher = Future<Map<String, dynamic>> Function(
  Map<String, dynamic> filters,
);

class StaffUniversalSearchPage extends StatefulWidget {
  const StaffUniversalSearchPage({
    super.key,
    required this.isAdmin,
    this.searchFetcher,
    this.onDataChanged,
    this.onBack,
  });

  final bool isAdmin;
  final UniversalSearchFetcher? searchFetcher;
  final Future<void> Function()? onDataChanged;
  final VoidCallback? onBack;

  @override
  State<StaffUniversalSearchPage> createState() =>
      _StaffUniversalSearchPageState();
}

class _StaffUniversalSearchPageState extends State<StaffUniversalSearchPage> {
  static const _green = Color(0xFF2E7D32);
  static const _darkGreen = Color(0xFF1B5E20);
  static const _pageSize = 50;
  static const _searchDebounce = Duration(milliseconds: 350);

  static const _wards = ['1', '2', '3', '4'];
  static const Map<String, List<String>> _localitiesByWard = {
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
      'Konganpara',
      'Urunian Kulambu',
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
      'Chovvana',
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
      'Karinchapadi',
      'Chovvana',
    ],
  };

  static const _houseTypes = ['Oodu', 'Terrace', 'Rented'];
  static const _rationCardTypes = [
    'Yellow (BPL)',
    'Pink (AAY)',
    'Blue (APL)',
    'White (NPHH)',
  ];
  static const _genders = ['Male', 'Female', 'Other'];
  static const _maritalOptions = ['Single', 'Married', 'Divorced', 'Widowed'];
  static const _unmarriedAfter30Options = ['Yes', 'No', 'Not Applicable'];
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

  static const _statusScopeOptions = <(String, String)>[
    ('all_active', 'All Active'),
    ('approved', 'Approved'),
    ('pending', 'Pending'),
    ('incomplete', 'Incomplete'),
    ('unclaimed', 'Unclaimed'),
    ('all', 'All'),
  ];

  static const _householdSortOptions = <(String, String)>[
    ('house_number_asc', 'House Number ↑'),
    ('house_number_desc', 'House Number ↓'),
    ('ward_asc', 'Ward'),
    ('head_name_asc', 'Head Name A–Z'),
    ('head_name_desc', 'Head Name Z–A'),
    ('member_count_desc', 'Member Count ↓'),
    ('member_count_asc', 'Member Count ↑'),
    ('created_at_desc', 'Recently Added'),
  ];

  static const _memberSortOptions = <(String, String)>[
    ('house_number_asc', 'House Number ↑'),
    ('house_number_desc', 'House Number ↓'),
    ('name_asc', 'Name A–Z'),
    ('name_desc', 'Name Z–A'),
    ('age_asc', 'Age Youngest'),
    ('age_desc', 'Age Oldest'),
    ('ward_asc', 'Ward'),
    ('created_at_desc', 'Recently Added'),
  ];

  // Controllers
  final _searchController = TextEditingController();
  final _minMembersController = TextEditingController();
  final _maxMembersController = TextEditingController();
  final _minAgeController = TextEditingController();
  final _maxAgeController = TextEditingController();
  final _madrasaController = TextEditingController();
  Timer? _debounceTimer;

  // View & sort state
  String _viewMode = 'households';
  String _sortBy = 'house_number_asc';
  bool _filtersExpanded = false;

  // Household filters
  String _statusScope = 'all_active';
  String _ward = '';
  String _locality = '';
  String _houseType = '';
  String _rationCardType = '';
  String _fatherAlive = ''; // '', 'true', 'false'

  // Member filters
  String _relation = '';
  String _gender = '';
  String _maritalStatus = '';
  String _unmarriedAfter30 = '';
  String _education = '';
  String _educationStatus = '';
  bool _hasAnyMadrasa = false;
  String _occupation = '';
  String _bloodGroup = '';

  // Member boolean health/welfare flags
  bool _anyHealthCondition = false;
  bool _isBedridden = false;
  bool _hasCancer = false;
  bool _hasKidneyDisease = false;
  bool _hasDisabilityOver40 = false;
  bool _hasOtherHealthCondition = false;
  bool _isOrphanUnder18 = false;
  bool _interestedInBloodDonation = false;
  bool _wantsCompetitiveExamTraining = false;

  // Results & async state
  List<Map<String, dynamic>> _items = const [];
  int _totalHouses = 0;
  int _totalMembers = 0;
  int _totalCount = 0;
  bool _hasMore = false;
  bool _loading = true;
  bool _loadingMore = false;
  bool _printing = false;
  String? _error;
  bool _lastFailedWasAppend = false;
  int _requestSequence = 0;

  @override
  void initState() {
    super.initState();
    _loadResults(reset: true);
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _searchController.dispose();
    _minMembersController.dispose();
    _maxMembersController.dispose();
    _minAgeController.dispose();
    _maxAgeController.dispose();
    _madrasaController.dispose();
    super.dispose();
  }

  List<String> _availableLocalities() {
    if (_ward.isNotEmpty) {
      return _localitiesByWard[_ward] ?? const [];
    }
    final seen = <String>{};
    final result = <String>[];
    for (final list in _localitiesByWard.values) {
      for (final loc in list) {
        final key = loc.toLowerCase();
        if (seen.add(key)) result.add(loc);
      }
    }
    result.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return result;
  }

  List<(String, String)> get _currentSortOptions =>
      _viewMode == 'members' ? _memberSortOptions : _householdSortOptions;

  int? _parseNonNegativeInt(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final parsed = int.tryParse(trimmed);
    return (parsed != null && parsed >= 0) ? parsed : null;
  }

  Map<String, dynamic> _buildFilters({
    int limit = _pageSize,
    int offset = 0,
  }) {
    final search = _searchController.text.trim();
    final minMembers = _parseNonNegativeInt(_minMembersController.text);
    final maxMembers = _parseNonNegativeInt(_maxMembersController.text);
    final minAge = _parseNonNegativeInt(_minAgeController.text);
    final maxAge = _parseNonNegativeInt(_maxAgeController.text);
    final madrasaText = _madrasaController.text.trim();

    return <String, dynamic>{
      'view_mode': _viewMode,
      'sort_by': _sortBy,
      'status_scope': _statusScope,
      'limit': limit,
      'offset': offset,
      if (search.isNotEmpty) 'search': search,
      if (_ward.isNotEmpty) 'ward': _ward,
      if (_locality.isNotEmpty) 'locality': _locality,
      if (_houseType.isNotEmpty) 'house_type': _houseType,
      if (_rationCardType.isNotEmpty) 'ration_card_type': _rationCardType,
      if (_fatherAlive == 'true') 'father_alive': true,
      if (_fatherAlive == 'false') 'father_alive': false,
      if (minMembers != null) 'min_members': minMembers,
      if (maxMembers != null) 'max_members': maxMembers,
      if (_relation.isNotEmpty) 'relation': _relation,
      if (_gender.isNotEmpty) 'gender': _gender,
      if (_maritalStatus.isNotEmpty) 'marital_status': _maritalStatus,
      if (_unmarriedAfter30.isNotEmpty)
        'unmarried_after_30': _unmarriedAfter30,
      if (_education.isNotEmpty) 'education': _education,
      if (_educationStatus.isNotEmpty) 'education_status': _educationStatus,
      if (_hasAnyMadrasa)
        'madrasa_education': '__ANY__'
      else if (madrasaText.isNotEmpty)
        'madrasa_education': madrasaText,
      if (_occupation.isNotEmpty) 'occupation': _occupation,
      if (_bloodGroup.isNotEmpty) 'blood_group': _bloodGroup,
      if (minAge != null) 'min_age': minAge,
      if (maxAge != null) 'max_age': maxAge,
      if (_anyHealthCondition) 'any_health_condition': true,
      if (_isBedridden) 'is_bedridden': true,
      if (_hasCancer) 'has_cancer': true,
      if (_hasKidneyDisease) 'has_kidney_disease': true,
      if (_hasDisabilityOver40) 'has_disability_over_40_percent': true,
      if (_hasOtherHealthCondition) 'has_other_health_condition': true,
      if (_isOrphanUnder18) 'is_orphan_under_18': true,
      if (_interestedInBloodDonation) 'interested_in_blood_donation': true,
      if (_wantsCompetitiveExamTraining)
        'wants_competitive_exam_training': true,
    };
  }

  List<(String label, VoidCallback onRemove)> _activeFilterChips() {
    final chips = <(String, VoidCallback)>[];
    void add(String label, VoidCallback remove) => chips.add((label, remove));

    if (_statusScope != 'all_active') {
      final label = _statusScopeOptions
          .firstWhere(
            (o) => o.$1 == _statusScope,
            orElse: () => (_statusScope, _statusScope),
          )
          .$2;
      add('Status: $label', () => _updateAndReload(() => _statusScope = 'all_active'));
    }
    if (_ward.isNotEmpty) {
      add('Ward $_ward', () => _updateAndReload(() {
        _ward = '';
        _locality = '';
      }));
    }
    if (_locality.isNotEmpty) {
      add('Locality: $_locality', () => _updateAndReload(() => _locality = ''));
    }
    if (_houseType.isNotEmpty) {
      add('House: $_houseType', () => _updateAndReload(() => _houseType = ''));
    }
    if (_rationCardType.isNotEmpty) {
      add(
        'Card: $_rationCardType',
        () => _updateAndReload(() => _rationCardType = ''),
      );
    }
    if (_fatherAlive.isNotEmpty) {
      add(
        'Father Alive: ${_fatherAlive == 'true' ? 'Yes' : 'No'}',
        () => _updateAndReload(() => _fatherAlive = ''),
      );
    }
    if (_minMembersController.text.trim().isNotEmpty) {
      add(
        'Min Members: ${_minMembersController.text.trim()}',
        () => _updateAndReload(() => _minMembersController.clear()),
      );
    }
    if (_maxMembersController.text.trim().isNotEmpty) {
      add(
        'Max Members: ${_maxMembersController.text.trim()}',
        () => _updateAndReload(() => _maxMembersController.clear()),
      );
    }
    if (_relation.isNotEmpty) {
      add('Relation: $_relation', () => _updateAndReload(() => _relation = ''));
    }
    if (_gender.isNotEmpty) {
      add('Gender: $_gender', () => _updateAndReload(() => _gender = ''));
    }
    if (_minAgeController.text.trim().isNotEmpty) {
      add(
        'Min Age: ${_minAgeController.text.trim()}',
        () => _updateAndReload(() => _minAgeController.clear()),
      );
    }
    if (_maxAgeController.text.trim().isNotEmpty) {
      add(
        'Max Age: ${_maxAgeController.text.trim()}',
        () => _updateAndReload(() => _maxAgeController.clear()),
      );
    }
    if (_maritalStatus.isNotEmpty) {
      add(
        'Marital: $_maritalStatus',
        () => _updateAndReload(() => _maritalStatus = ''),
      );
    }
    if (_unmarriedAfter30.isNotEmpty) {
      add(
        'Unmarried >30: $_unmarriedAfter30',
        () => _updateAndReload(() => _unmarriedAfter30 = ''),
      );
    }
    if (_education.isNotEmpty) {
      add('Education: $_education', () => _updateAndReload(() => _education = ''));
    }
    if (_educationStatus.isNotEmpty) {
      add(
        'Edu Status: $_educationStatus',
        () => _updateAndReload(() => _educationStatus = ''),
      );
    }
    if (_hasAnyMadrasa) {
      add('Has Madrasa', () => _updateAndReload(() => _hasAnyMadrasa = false));
    } else if (_madrasaController.text.trim().isNotEmpty) {
      add(
        'Madrasa: ${_madrasaController.text.trim()}',
        () => _updateAndReload(() => _madrasaController.clear()),
      );
    }
    if (_occupation.isNotEmpty) {
      add(
        'Occupation: $_occupation',
        () => _updateAndReload(() => _occupation = ''),
      );
    }
    if (_bloodGroup.isNotEmpty) {
      add('Blood: $_bloodGroup', () => _updateAndReload(() => _bloodGroup = ''));
    }
    if (_anyHealthCondition) {
      add(
        'Any Health Condition',
        () => _updateAndReload(() => _anyHealthCondition = false),
      );
    }
    if (_isBedridden) {
      add('Bedridden', () => _updateAndReload(() => _isBedridden = false));
    }
    if (_hasCancer) {
      add('Cancer', () => _updateAndReload(() => _hasCancer = false));
    }
    if (_hasKidneyDisease) {
      add(
        'Kidney Disease',
        () => _updateAndReload(() => _hasKidneyDisease = false),
      );
    }
    if (_hasDisabilityOver40) {
      add(
        'Disability >40%',
        () => _updateAndReload(() => _hasDisabilityOver40 = false),
      );
    }
    if (_hasOtherHealthCondition) {
      add(
        'Other Health Condition',
        () => _updateAndReload(() => _hasOtherHealthCondition = false),
      );
    }
    if (_isOrphanUnder18) {
      add('Orphan <18', () => _updateAndReload(() => _isOrphanUnder18 = false));
    }
    if (_interestedInBloodDonation) {
      add(
        'Blood Donor',
        () => _updateAndReload(() => _interestedInBloodDonation = false),
      );
    }
    if (_wantsCompetitiveExamTraining) {
      add(
        'Exam Training',
        () => _updateAndReload(() => _wantsCompetitiveExamTraining = false),
      );
    }
    return chips;
  }

  Future<Map<String, dynamic>> _callSearchApi(
    Map<String, dynamic> filters,
  ) async {
    if (widget.searchFetcher != null) {
      return await widget.searchFetcher!(filters);
    }
    try {
      final response = await Supabase.instance.client.functions.invoke(
        'manage-committee-members',
        body: {'action': 'universal_search', 'filters': filters},
      );
      final data = response.data;
      if (response.status < 200 || response.status >= 300) {
        final msg = data is Map && data['error'] is String
            ? data['error'] as String
            : 'Unable to run filter search right now.';
        throw Exception(msg);
      }
      return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
    } on FunctionException catch (e) {
      final details = e.details;
      if (details is Map && details['error'] is String) {
        throw Exception(details['error'] as String);
      }
      throw Exception('Failed to reach committee service.');
    }
  }

  String _sanitizeError(Object error) {
    final raw = error.toString().replaceFirst('Exception: ', '').trim();
    if (raw.isEmpty ||
        raw.length > 180 ||
        raw.contains('\n') ||
        raw.toLowerCase().contains('stack')) {
      return 'Unable to load search results right now. Please try again.';
    }
    return raw;
  }

  Future<void> _loadResults({required bool reset}) async {
    final requestSequence = ++_requestSequence;
    final offset = reset ? 0 : _items.length;

    setState(() {
      if (reset) {
        _loading = true;
        _loadingMore = false;
      } else {
        _loadingMore = true;
      }
      _error = null;
      _lastFailedWasAppend = !reset;
    });

    try {
      final filters = _buildFilters(limit: _pageSize, offset: offset);
      final res = await _callSearchApi(filters);
      if (!mounted || requestSequence != _requestSequence) return;

      final incoming = (res['items'] as List? ?? const [])
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();

      final merged = reset
          ? _dedupeById(incoming)
          : _dedupeById([..._items, ...incoming]);

      final totalHouses = res['total_houses'] is int
          ? res['total_houses'] as int
          : (res['total_count'] is int ? res['total_count'] as int : merged.length);
      final totalMembers = res['total_members'] is int
          ? res['total_members'] as int
          : (_viewMode == 'members' ? merged.length : 0);
      final totalCount = res['total_count'] is int
          ? res['total_count'] as int
          : (_viewMode == 'members' ? totalMembers : totalHouses);
      final hasMore = res['has_more'] is bool
          ? res['has_more'] as bool
          : merged.length < totalCount;

      setState(() {
        _items = merged;
        _totalHouses = totalHouses;
        _totalMembers = totalMembers;
        _totalCount = totalCount;
        _hasMore = hasMore;
        _error = null;
        _loading = false;
        _loadingMore = false;
      });
    } catch (error) {
      if (!mounted || requestSequence != _requestSequence) return;
      setState(() {
        _error = _sanitizeError(error);
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  List<Map<String, dynamic>> _dedupeById(List<Map<String, dynamic>> rows) {
    final seen = <String>{};
    final out = <Map<String, dynamic>>[];
    for (final row in rows) {
      final id = row['id']?.toString().trim() ?? '';
      if (id.isNotEmpty && !seen.add(id)) continue;
      out.add(row);
    }
    return out;
  }

  void _updateAndReload(VoidCallback mutate) {
    _debounceTimer?.cancel();
    setState(mutate);
    _loadResults(reset: true);
  }

  void _onSearchInputChanged(String _) {
    _debounceTimer?.cancel();
    if (mounted) setState(() {});
    _debounceTimer = Timer(_searchDebounce, () {
      if (!mounted) return;
      _loadResults(reset: true);
    });
  }

  void _switchViewMode(String mode) {
    if (_viewMode == mode) return;
    _updateAndReload(() {
      _viewMode = mode;
      final validSorts = _currentSortOptions.map((e) => e.$1).toSet();
      if (!validSorts.contains(_sortBy)) {
        _sortBy = 'house_number_asc';
      }
    });
  }

  void _clearAllFilters() {
    _debounceTimer?.cancel();
    setState(() {
      _searchController.clear();
      _minMembersController.clear();
      _maxMembersController.clear();
      _minAgeController.clear();
      _maxAgeController.clear();
      _madrasaController.clear();
      _statusScope = 'all_active';
      _ward = '';
      _locality = '';
      _houseType = '';
      _rationCardType = '';
      _fatherAlive = '';
      _relation = '';
      _gender = '';
      _maritalStatus = '';
      _unmarriedAfter30 = '';
      _education = '';
      _educationStatus = '';
      _hasAnyMadrasa = false;
      _occupation = '';
      _bloodGroup = '';
      _anyHealthCondition = false;
      _isBedridden = false;
      _hasCancer = false;
      _hasKidneyDisease = false;
      _hasDisabilityOver40 = false;
      _hasOtherHealthCondition = false;
      _isOrphanUnder18 = false;
      _interestedInBloodDonation = false;
      _wantsCompetitiveExamTraining = false;
      _sortBy = 'house_number_asc';
    });
    _loadResults(reset: true);
  }

  Future<void> _printFilteredList() async {
    if (_printing) return;
    setState(() => _printing = true);
    try {
      List<Map<String, dynamic>> rowsToPrint = _items;
      int houses = _totalHouses;
      int members = _totalMembers;
      bool truncated = false;

      if (_hasMore && _items.length < 500) {
        final fullRes = await _callSearchApi(
          _buildFilters(limit: 500, offset: 0),
        );
        rowsToPrint = (fullRes['items'] as List? ?? const [])
            .whereType<Map>()
            .map((m) => Map<String, dynamic>.from(m))
            .toList();
        houses = fullRes['total_houses'] is int
            ? fullRes['total_houses'] as int
            : _totalHouses;
        members = fullRes['total_members'] is int
            ? fullRes['total_members'] as int
            : _totalMembers;
        final fullTotal = fullRes['total_count'] is int
            ? fullRes['total_count'] as int
            : rowsToPrint.length;
        truncated = fullTotal > rowsToPrint.length;
      } else if (_hasMore) {
        truncated = true;
      }

      final filterLabels = [
        if (_searchController.text.trim().isNotEmpty)
          'Search: ${_searchController.text.trim()}',
        for (final chip in _activeFilterChips()) chip.$1,
      ];

      final ok = await UniversalSearchPrintService.printFilteredList(
        viewMode: _viewMode,
        items: rowsToPrint,
        totalHouses: houses,
        totalMembers: members,
        activeFilterLabels: filterLabels,
        truncated: truncated,
      );
      if (!mounted || ok) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Printing is not available on this device/browser.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not prepare the print report. Please try again.'),
          backgroundColor: Color(0xFFC62828),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } finally {
      if (mounted) setState(() => _printing = false);
    }
  }

  Future<void> _openHouseholdFromItem(Map<String, dynamic> item) async {
    final isMembers = _viewMode == 'members';
    final houseId = (isMembers ? item['house_id'] : item['id'])?.toString() ?? '';
    if (houseId.isEmpty) return;

    final householdMap = <String, dynamic>{
      'id': houseId,
      'mahall_house_number': item['mahall_house_number'],
      'status': isMembers ? item['house_status'] : item['status'],
      'is_approved': isMembers ? item['house_is_approved'] : item['is_approved'],
      'mahall_ward_number': item['mahall_ward_number'],
      'locality': item['locality'],
    };

    var changed = false;
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => StaffHouseholdManagementPage.buildDetailPage(
          household: householdMap,
          isAdmin: widget.isAdmin,
          onStatusChanged: () async {
            changed = true;
            await widget.onDataChanged?.call();
          },
        ),
      ),
    );
    if (!mounted) return;
    if (changed) {
      await _loadResults(reset: true);
    }
  }

  Widget _labeledDropdown({
    required Key dropdownKey,
    required String label,
    required String value,
    required List<DropdownMenuItem<String>> items,
    required ValueChanged<String?> onChanged,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: Color(0xFF4B5563),
          ),
        ),
        const SizedBox(height: 5),
        DropdownButtonFormField<String>(
          key: dropdownKey,
          isExpanded: true,
          isDense: true,
          value: value,
          decoration: InputDecoration(
            filled: true,
            fillColor: const Color(0xFFF9FBF9),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 10,
              vertical: 10,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: const BorderSide(color: Color(0xFFDDE3DD)),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: const BorderSide(color: Color(0xFFDDE3DD)),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: const BorderSide(color: _green, width: 1.4),
            ),
          ),
          items: items,
          onChanged: onChanged,
        ),
      ],
    );
  }

  Widget _labeledNumberInput({
    required Key fieldKey,
    required String label,
    required String hint,
    required TextEditingController controller,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: Color(0xFF4B5563),
          ),
        ),
        const SizedBox(height: 5),
        TextField(
          key: fieldKey,
          controller: controller,
          keyboardType: TextInputType.number,
          onChanged: _onSearchInputChanged,
          onSubmitted: (_) {
            _debounceTimer?.cancel();
            _loadResults(reset: true);
          },
          decoration: InputDecoration(
            hintText: hint,
            isDense: true,
            filled: true,
            fillColor: const Color(0xFFF9FBF9),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 10,
              vertical: 10,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: const BorderSide(color: Color(0xFFDDE3DD)),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: const BorderSide(color: Color(0xFFDDE3DD)),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: const BorderSide(color: _green, width: 1.4),
            ),
          ),
        ),
      ],
    );
  }

  List<DropdownMenuItem<String>> _stringMenuItems(
    List<String> options, {
    String anyLabel = 'Any',
  }) {
    return [
      DropdownMenuItem(
        value: '',
        child: Text(anyLabel, overflow: TextOverflow.ellipsis),
      ),
      for (final opt in options)
        DropdownMenuItem(
          value: opt,
          child: Text(opt, overflow: TextOverflow.ellipsis),
        ),
    ];
  }

  Widget _buildQuickPresets() {
    Widget presetChip({
      required Key key,
      required String label,
      required bool selected,
      required VoidCallback onTap,
    }) {
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: FilterChip(
          key: key,
          label: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: selected ? Colors.white : const Color(0xFF374151),
            ),
          ),
          selected: selected,
          showCheckmark: false,
          selectedColor: _green,
          backgroundColor: Colors.white,
          side: BorderSide(
            color: selected ? _green : const Color(0xFFD1D5DB),
          ),
          onSelected: (_) => onTap(),
        ),
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          // House presets
          presetChip(
            key: const ValueKey('us_preset_rented'),
            label: 'Rented Houses',
            selected: _houseType == 'Rented',
            onTap: () => _updateAndReload(() {
              _viewMode = 'households';
              _houseType = _houseType == 'Rented' ? '' : 'Rented';
            }),
          ),
          for (final card in _rationCardTypes)
            presetChip(
              key: ValueKey('us_preset_card_$card'),
              label: card,
              selected: _rationCardType == card,
              onTap: () => _updateAndReload(() {
                _viewMode = 'households';
                _rationCardType = _rationCardType == card ? '' : card;
              }),
            ),
          presetChip(
            key: const ValueKey('us_preset_approved'),
            label: 'Approved Only',
            selected: _statusScope == 'approved',
            onTap: () => _updateAndReload(() {
              _viewMode = 'households';
              _statusScope = _statusScope == 'approved'
                  ? 'all_active'
                  : 'approved';
            }),
          ),
          // Member presets
          presetChip(
            key: const ValueKey('us_preset_heads'),
            label: 'Household Heads',
            selected: _relation == 'Head',
            onTap: () => _updateAndReload(() {
              if (_viewMode != 'members') _viewMode = 'members';
              _relation = _relation == 'Head' ? '' : 'Head';
            }),
          ),
          presetChip(
            key: const ValueKey('us_preset_kidney'),
            label: 'Kidney Disease',
            selected: _hasKidneyDisease,
            onTap: () => _updateAndReload(() {
              if (_viewMode != 'members') _viewMode = 'members';
              _hasKidneyDisease = !_hasKidneyDisease;
            }),
          ),
          presetChip(
            key: const ValueKey('us_preset_cancer'),
            label: 'Cancer',
            selected: _hasCancer,
            onTap: () => _updateAndReload(() {
              if (_viewMode != 'members') _viewMode = 'members';
              _hasCancer = !_hasCancer;
            }),
          ),
          presetChip(
            key: const ValueKey('us_preset_bedridden'),
            label: 'Bedridden',
            selected: _isBedridden,
            onTap: () => _updateAndReload(() {
              if (_viewMode != 'members') _viewMode = 'members';
              _isBedridden = !_isBedridden;
            }),
          ),
          presetChip(
            key: const ValueKey('us_preset_disability'),
            label: 'Disability >40%',
            selected: _hasDisabilityOver40,
            onTap: () => _updateAndReload(() {
              if (_viewMode != 'members') _viewMode = 'members';
              _hasDisabilityOver40 = !_hasDisabilityOver40;
            }),
          ),
          presetChip(
            key: const ValueKey('us_preset_orphan'),
            label: 'Orphans (<18)',
            selected: _isOrphanUnder18,
            onTap: () => _updateAndReload(() {
              if (_viewMode != 'members') _viewMode = 'members';
              _isOrphanUnder18 = !_isOrphanUnder18;
            }),
          ),
          presetChip(
            key: const ValueKey('us_preset_unmarried_30'),
            label: 'Unmarried >30',
            selected: _unmarriedAfter30 == 'Yes',
            onTap: () => _updateAndReload(() {
              if (_viewMode != 'members') _viewMode = 'members';
              _unmarriedAfter30 = _unmarriedAfter30 == 'Yes' ? '' : 'Yes';
            }),
          ),
          presetChip(
            key: const ValueKey('us_preset_blood_donors'),
            label: 'Blood Donors',
            selected: _interestedInBloodDonation,
            onTap: () => _updateAndReload(() {
              if (_viewMode != 'members') _viewMode = 'members';
              _interestedInBloodDonation = !_interestedInBloodDonation;
            }),
          ),
          presetChip(
            key: const ValueKey('us_preset_exam_training'),
            label: 'Exam Training',
            selected: _wantsCompetitiveExamTraining,
            onTap: () => _updateAndReload(() {
              if (_viewMode != 'members') _viewMode = 'members';
              _wantsCompetitiveExamTraining = !_wantsCompetitiveExamTraining;
            }),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterPanel() {
    final localities = _availableLocalities();
    final effectiveLocality = localities.contains(_locality) ? _locality : '';

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxWidth = constraints.maxWidth;
          final itemWidth = maxWidth >= 680
              ? (maxWidth - 24) / 3
              : maxWidth >= 440
              ? (maxWidth - 12) / 2
              : maxWidth;

          Widget cell(Widget child) => SizedBox(width: itemWidth, child: child);

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Household Filters',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: _darkGreen,
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  cell(
                    _labeledDropdown(
                      dropdownKey: const ValueKey('us_filter_status_scope'),
                      label: 'Status Scope',
                      value: _statusScope,
                      items: [
                        for (final opt in _statusScopeOptions)
                          DropdownMenuItem(
                            value: opt.$1,
                            child: Text(opt.$2, overflow: TextOverflow.ellipsis),
                          ),
                      ],
                      onChanged: (v) => _updateAndReload(
                        () => _statusScope = v ?? 'all_active',
                      ),
                    ),
                  ),
                  cell(
                    _labeledDropdown(
                      dropdownKey: const ValueKey('us_filter_ward'),
                      label: 'Ward',
                      value: _ward,
                      items: _stringMenuItems(_wards, anyLabel: 'All Wards'),
                      onChanged: (v) => _updateAndReload(() {
                        _ward = v ?? '';
                        if (!_availableLocalities().contains(_locality)) {
                          _locality = '';
                        }
                      }),
                    ),
                  ),
                  cell(
                    _labeledDropdown(
                      dropdownKey: const ValueKey('us_filter_locality'),
                      label: 'Locality',
                      value: effectiveLocality,
                      items: _stringMenuItems(
                        localities,
                        anyLabel: 'All Localities',
                      ),
                      onChanged: (v) =>
                          _updateAndReload(() => _locality = v ?? ''),
                    ),
                  ),
                  cell(
                    _labeledDropdown(
                      dropdownKey: const ValueKey('us_filter_house_type'),
                      label: 'House Type',
                      value: _houseType,
                      items: _stringMenuItems(_houseTypes),
                      onChanged: (v) =>
                          _updateAndReload(() => _houseType = v ?? ''),
                    ),
                  ),
                  cell(
                    _labeledDropdown(
                      dropdownKey: const ValueKey('us_filter_ration_card'),
                      label: 'Ration Card Type',
                      value: _rationCardType,
                      items: _stringMenuItems(_rationCardTypes),
                      onChanged: (v) =>
                          _updateAndReload(() => _rationCardType = v ?? ''),
                    ),
                  ),
                  cell(
                    _labeledDropdown(
                      dropdownKey: const ValueKey('us_filter_father_alive'),
                      label: 'Father Alive',
                      value: _fatherAlive,
                      items: const [
                        DropdownMenuItem(value: '', child: Text('Any')),
                        DropdownMenuItem(value: 'true', child: Text('Yes')),
                        DropdownMenuItem(value: 'false', child: Text('No')),
                      ],
                      onChanged: (v) =>
                          _updateAndReload(() => _fatherAlive = v ?? ''),
                    ),
                  ),
                  cell(
                    _labeledNumberInput(
                      fieldKey: const ValueKey('us_filter_min_members'),
                      label: 'Min Members',
                      hint: 'e.g. 1',
                      controller: _minMembersController,
                    ),
                  ),
                  cell(
                    _labeledNumberInput(
                      fieldKey: const ValueKey('us_filter_max_members'),
                      label: 'Max Members',
                      hint: 'e.g. 10',
                      controller: _maxMembersController,
                    ),
                  ),
                ],
              ),
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 14),
                child: Divider(height: 1),
              ),
              const Text(
                'Member Filters',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: _darkGreen,
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  cell(
                    _labeledDropdown(
                      dropdownKey: const ValueKey('us_filter_relation'),
                      label: 'Relation',
                      value: _relation,
                      items: _stringMenuItems(memberRelationDropdownOptions),
                      onChanged: (v) =>
                          _updateAndReload(() => _relation = v ?? ''),
                    ),
                  ),
                  cell(
                    _labeledDropdown(
                      dropdownKey: const ValueKey('us_filter_gender'),
                      label: 'Gender',
                      value: _gender,
                      items: _stringMenuItems(_genders),
                      onChanged: (v) =>
                          _updateAndReload(() => _gender = v ?? ''),
                    ),
                  ),
                  cell(
                    _labeledNumberInput(
                      fieldKey: const ValueKey('us_filter_min_age'),
                      label: 'Min Age',
                      hint: 'e.g. 18',
                      controller: _minAgeController,
                    ),
                  ),
                  cell(
                    _labeledNumberInput(
                      fieldKey: const ValueKey('us_filter_max_age'),
                      label: 'Max Age',
                      hint: 'e.g. 60',
                      controller: _maxAgeController,
                    ),
                  ),
                  cell(
                    _labeledDropdown(
                      dropdownKey: const ValueKey('us_filter_marital_status'),
                      label: 'Marital Status',
                      value: _maritalStatus,
                      items: _stringMenuItems(_maritalOptions),
                      onChanged: (v) =>
                          _updateAndReload(() => _maritalStatus = v ?? ''),
                    ),
                  ),
                  cell(
                    _labeledDropdown(
                      dropdownKey: const ValueKey('us_filter_unmarried_30'),
                      label: 'Unmarried After 30',
                      value: _unmarriedAfter30,
                      items: _stringMenuItems(_unmarriedAfter30Options),
                      onChanged: (v) =>
                          _updateAndReload(() => _unmarriedAfter30 = v ?? ''),
                    ),
                  ),
                  cell(
                    _labeledDropdown(
                      dropdownKey: const ValueKey('us_filter_education'),
                      label: 'Education',
                      value: _education,
                      items: _stringMenuItems(memberEducationDropdownOptions),
                      onChanged: (v) =>
                          _updateAndReload(() => _education = v ?? ''),
                    ),
                  ),
                  cell(
                    _labeledDropdown(
                      dropdownKey: const ValueKey('us_filter_education_status'),
                      label: 'Education Status',
                      value: _educationStatus,
                      items: _stringMenuItems(memberEducationStatusOptions),
                      onChanged: (v) =>
                          _updateAndReload(() => _educationStatus = v ?? ''),
                    ),
                  ),
                  cell(
                    _labeledDropdown(
                      dropdownKey: const ValueKey('us_filter_occupation'),
                      label: 'Occupation',
                      value: _occupation,
                      items: _stringMenuItems(memberOccupationDropdownOptions),
                      onChanged: (v) =>
                          _updateAndReload(() => _occupation = v ?? ''),
                    ),
                  ),
                  cell(
                    _labeledDropdown(
                      dropdownKey: const ValueKey('us_filter_blood_group'),
                      label: 'Blood Group',
                      value: _bloodGroup,
                      items: _stringMenuItems(_bloodGroups),
                      onChanged: (v) =>
                          _updateAndReload(() => _bloodGroup = v ?? ''),
                    ),
                  ),
                  cell(
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text(
                          'Madrasa Education',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF4B5563),
                          ),
                        ),
                        const SizedBox(height: 5),
                        TextField(
                          key: const ValueKey('us_filter_madrasa'),
                          controller: _madrasaController,
                          enabled: !_hasAnyMadrasa,
                          onChanged: _onSearchInputChanged,
                          onSubmitted: (_) {
                            _debounceTimer?.cancel();
                            _loadResults(reset: true);
                          },
                          decoration: InputDecoration(
                            hintText: 'e.g. 10th, Hifz',
                            isDense: true,
                            filled: true,
                            fillColor: const Color(0xFFF9FBF9),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 10,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: const BorderSide(
                                color: Color(0xFFDDE3DD),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              const Text(
                'Health & Welfare',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF4B5563),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _boolFilterChip(
                    label: 'Has Madrasa Education',
                    selected: _hasAnyMadrasa,
                    onTap: () => _updateAndReload(
                      () => _hasAnyMadrasa = !_hasAnyMadrasa,
                    ),
                  ),
                  _boolFilterChip(
                    label: 'Any Health Condition',
                    selected: _anyHealthCondition,
                    onTap: () => _updateAndReload(
                      () => _anyHealthCondition = !_anyHealthCondition,
                    ),
                  ),
                  _boolFilterChip(
                    label: 'Bedridden',
                    selected: _isBedridden,
                    onTap: () =>
                        _updateAndReload(() => _isBedridden = !_isBedridden),
                  ),
                  _boolFilterChip(
                    label: 'Cancer',
                    selected: _hasCancer,
                    onTap: () =>
                        _updateAndReload(() => _hasCancer = !_hasCancer),
                  ),
                  _boolFilterChip(
                    label: 'Kidney Disease',
                    selected: _hasKidneyDisease,
                    onTap: () => _updateAndReload(
                      () => _hasKidneyDisease = !_hasKidneyDisease,
                    ),
                  ),
                  _boolFilterChip(
                    label: 'Disability >40%',
                    selected: _hasDisabilityOver40,
                    onTap: () => _updateAndReload(
                      () => _hasDisabilityOver40 = !_hasDisabilityOver40,
                    ),
                  ),
                  _boolFilterChip(
                    label: 'Other Health Condition',
                    selected: _hasOtherHealthCondition,
                    onTap: () => _updateAndReload(
                      () =>
                          _hasOtherHealthCondition = !_hasOtherHealthCondition,
                    ),
                  ),
                  _boolFilterChip(
                    label: 'Orphan <18',
                    selected: _isOrphanUnder18,
                    onTap: () => _updateAndReload(
                      () => _isOrphanUnder18 = !_isOrphanUnder18,
                    ),
                  ),
                  _boolFilterChip(
                    label: 'Blood Donor',
                    selected: _interestedInBloodDonation,
                    onTap: () => _updateAndReload(
                      () => _interestedInBloodDonation =
                          !_interestedInBloodDonation,
                    ),
                  ),
                  _boolFilterChip(
                    label: 'Exam Training',
                    selected: _wantsCompetitiveExamTraining,
                    onTap: () => _updateAndReload(
                      () => _wantsCompetitiveExamTraining =
                          !_wantsCompetitiveExamTraining,
                    ),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _boolFilterChip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return FilterChip(
      label: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: selected ? Colors.white : const Color(0xFF374151),
        ),
      ),
      selected: selected,
      showCheckmark: false,
      selectedColor: _green,
      backgroundColor: const Color(0xFFF3F4F6),
      side: BorderSide(
        color: selected ? _green : const Color(0xFFE5E7EB),
      ),
      onSelected: (_) => onTap(),
    );
  }

  String _statusText(Object? status) {
    final s = status?.toString().trim().toLowerCase() ?? '';
    return switch (s) {
      'approved' => 'Approved',
      'pending' => 'Pending',
      'draft' => 'Incomplete',
      'unclaimed' => 'Unclaimed',
      'archived' => 'Archived',
      _ => s.isEmpty ? 'Unknown' : s,
    };
  }

  Widget _miniTag(String text, {Color bg = const Color(0xFFF3F4F6), Color fg = const Color(0xFF374151)}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: fg),
      ),
    );
  }

  Widget _buildHouseholdCard(Map<String, dynamic> h) {
    final houseNum = h['mahall_house_number']?.toString().trim() ?? '—';
    final houseName = h['house_name']?.toString().trim() ?? '';
    final headName = h['head_name']?.toString().trim() ?? '';
    final ward = h['mahall_ward_number']?.toString().trim() ?? '';
    final locality = h['locality']?.toString().trim() ?? '';
    final phone = h['phone_number']?.toString().trim() ?? '';
    final houseType = h['house_type']?.toString().trim() ?? '';
    final cardType = h['ration_card_type']?.toString().trim() ?? '';
    final memberCount = h['actual_member_count'] ?? 0;
    final status = h['status']?.toString().trim().toLowerCase() ?? '';

    final (statusBg, statusFg) = switch (status) {
      'approved' => (const Color(0xFFE8F5E9), _darkGreen),
      'pending' => (const Color(0xFFFFFBEB), const Color(0xFF92400E)),
      _ => (const Color(0xFFF3F4F6), const Color(0xFF4B5563)),
    };

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Color(0xFFE5E7EB)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openHouseholdFromItem(h),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    'House $houseNum',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF111827),
                    ),
                  ),
                  _miniTag(_statusText(status), bg: statusBg, fg: statusFg),
                ],
              ),
              if (houseName.isNotEmpty || headName.isNotEmpty) ...[
                const SizedBox(height: 5),
                Text(
                  [
                    if (houseName.isNotEmpty) houseName,
                    if (headName.isNotEmpty) headName,
                  ].join(' · '),
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF374151),
                  ),
                ),
              ],
              const SizedBox(height: 5),
              Text(
                [
                  if (ward.isNotEmpty) 'Ward $ward',
                  if (locality.isNotEmpty) locality,
                  if (phone.isNotEmpty) phone,
                  '$memberCount member${memberCount == 1 ? '' : 's'}',
                ].join(' · '),
                style: const TextStyle(fontSize: 12.5, color: Color(0xFF6B7280)),
              ),
              if (houseType.isNotEmpty || cardType.isNotEmpty) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if (houseType.isNotEmpty)
                      _miniTag(
                        houseType,
                        bg: const Color(0xFFEFF6FF),
                        fg: const Color(0xFF1E40AF),
                      ),
                    if (cardType.isNotEmpty)
                      _miniTag(
                        cardType,
                        bg: const Color(0xFFFEF3C7),
                        fg: const Color(0xFF92400E),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMemberCard(Map<String, dynamic> m) {
    final fullName = m['full_name']?.toString().trim() ?? 'Unnamed Member';
    final relation = m['relation']?.toString().trim() ?? '';
    final isHead = relation.toLowerCase() == 'head';
    final effAge = m['effective_age'] ?? m['age'];
    final gender = m['gender']?.toString().trim() ?? '';
    final houseNum = m['mahall_house_number']?.toString().trim() ?? '';
    final houseName = m['house_name']?.toString().trim() ?? '';
    final ward = m['mahall_ward_number']?.toString().trim() ?? '';
    final phone = m['phone_number']?.toString().trim() ?? '';
    final bloodGroup = m['blood_group']?.toString().trim() ?? '';

    final eduParts = [
      if ((m['education']?.toString().trim() ?? '').isNotEmpty)
        m['education'].toString().trim(),
      if ((m['education_details']?.toString().trim() ?? '').isNotEmpty)
        '(${m['education_details'].toString().trim()})',
      if ((m['education_status']?.toString().trim() ?? '').isNotEmpty)
        m['education_status'].toString().trim(),
    ].join(' ');
    final occParts = [
      if ((m['occupation']?.toString().trim() ?? '').isNotEmpty)
        m['occupation'].toString().trim(),
      if ((m['occupation_details']?.toString().trim() ?? '').isNotEmpty)
        '(${m['occupation_details'].toString().trim()})',
    ].join(' ');

    final tags = <(String, Color, Color)>[];
    if (m['is_bedridden'] == true) {
      tags.add(('Bedridden', const Color(0xFFFEE2E2), const Color(0xFF991B1B)));
    }
    if (m['has_cancer'] == true) {
      tags.add(('Cancer', const Color(0xFFFEE2E2), const Color(0xFF991B1B)));
    }
    if (m['has_kidney_disease'] == true) {
      tags.add(('Kidney Disease', const Color(0xFFFEE2E2), const Color(0xFF991B1B)));
    }
    if (m['has_disability_over_40_percent'] == true) {
      tags.add(('Disability >40%', const Color(0xFFFEE2E2), const Color(0xFF991B1B)));
    }
    if (m['has_other_health_condition'] == true) {
      tags.add(('Other Health', const Color(0xFFFFFBEB), const Color(0xFF92400E)));
    }
    if (m['is_orphan_under_18'] == true) {
      tags.add(('Orphan <18', const Color(0xFFF3E8FF), const Color(0xFF6B21A8)));
    }
    if (m['interested_in_blood_donation'] == true) {
      tags.add(('Blood Donor', const Color(0xFFE8F5E9), _darkGreen));
    }
    if (m['wants_competitive_exam_training'] == true) {
      tags.add(('Exam Training', const Color(0xFFEFF6FF), const Color(0xFF1E40AF)));
    }
    if (bloodGroup.isNotEmpty) {
      tags.add((bloodGroup, const Color(0xFFFEF2F2), const Color(0xFFB91C1C)));
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Color(0xFFE5E7EB)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openHouseholdFromItem(m),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    fullName,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF111827),
                    ),
                  ),
                  if (relation.isNotEmpty)
                    _miniTag(
                      isHead ? 'Household Head' : relation,
                      bg: isHead
                          ? const Color(0xFFE8F5E9)
                          : const Color(0xFFF3F4F6),
                      fg: isHead ? _darkGreen : const Color(0xFF374151),
                    ),
                ],
              ),
              const SizedBox(height: 5),
              Text(
                [
                  if (effAge != null) '$effAge yrs',
                  if (gender.isNotEmpty) gender,
                  if (houseNum.isNotEmpty)
                    houseName.isNotEmpty
                        ? 'House $houseNum ($houseName)'
                        : 'House $houseNum',
                  if (ward.isNotEmpty) 'Ward $ward',
                  if (phone.isNotEmpty) phone,
                ].join(' · '),
                style: const TextStyle(fontSize: 12.5, color: Color(0xFF6B7280)),
              ),
              if (eduParts.isNotEmpty || occParts.isNotEmpty) ...[
                const SizedBox(height: 5),
                Text(
                  [
                    if (eduParts.isNotEmpty) 'Edu: $eduParts',
                    if (occParts.isNotEmpty) 'Occ: $occParts',
                  ].join(' · '),
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: Color(0xFF374151),
                  ),
                ),
              ],
              if (tags.isNotEmpty) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final t in tags) _miniTag(t.$1, bg: t.$2, fg: t.$3),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final activeChips = _activeFilterChips();
    final validSorts = _currentSortOptions.map((e) => e.$1).toSet();
    final effectiveSort = validSorts.contains(_sortBy)
        ? _sortBy
        : 'house_number_asc';
    final isMembers = _viewMode == 'members';

    return Scaffold(
      backgroundColor: const Color(0xFFF9FAFB),
      appBar: AppBar(
        toolbarHeight: 68,
        backgroundColor: _green,
        foregroundColor: Colors.white,
        leading: widget.onBack != null
            ? IconButton(
                tooltip: 'Back to overview',
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: widget.onBack,
              )
            : null,
        title: const Text(
          'Filter & Sort',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
        actions: [
          IconButton(
            key: const ValueKey('us_print_list_button'),
            tooltip: 'Print List',
            onPressed: _loading || _printing ? null : _printFilteredList,
            icon: _printing
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.print_rounded),
          ),
          IconButton(
            key: const ValueKey('us_refresh_button'),
            tooltip: 'Refresh results',
            onPressed: _loading || _loadingMore
                ? null
                : () => _loadResults(reset: true),
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1000),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              // View Switcher + Search + Sort + Action Row
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: const Color(0xFFE5E7EB)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Segmented Households | Members toggle
                    Container(
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF3F4F6),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: InkWell(
                              key: const ValueKey('us_view_households'),
                              borderRadius: BorderRadius.circular(10),
                              onTap: () => _switchViewMode('households'),
                              child: Container(
                                padding: const EdgeInsets.symmetric(vertical: 9),
                                decoration: BoxDecoration(
                                  color: !isMembers
                                      ? _green
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Center(
                                  child: Text(
                                    'Households',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color: !isMembers
                                          ? Colors.white
                                          : const Color(0xFF4B5563),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          Expanded(
                            child: InkWell(
                              key: const ValueKey('us_view_members'),
                              borderRadius: BorderRadius.circular(10),
                              onTap: () => _switchViewMode('members'),
                              child: Container(
                                padding: const EdgeInsets.symmetric(vertical: 9),
                                decoration: BoxDecoration(
                                  color: isMembers
                                      ? _green
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Center(
                                  child: Text(
                                    'Members',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color: isMembers
                                          ? Colors.white
                                          : const Color(0xFF4B5563),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      key: const ValueKey('us_search_field'),
                      controller: _searchController,
                      textInputAction: TextInputAction.search,
                      onChanged: _onSearchInputChanged,
                      onSubmitted: (_) {
                        _debounceTimer?.cancel();
                        _loadResults(reset: true);
                      },
                      decoration: InputDecoration(
                        hintText:
                            'Search house no, name, head, phone, education, job, remarks',
                        prefixIcon: const Icon(Icons.search_rounded, size: 20),
                        suffixIcon: _searchController.text.isNotEmpty
                            ? IconButton(
                                key: const ValueKey('us_search_clear'),
                                tooltip: 'Clear search',
                                icon: const Icon(Icons.close_rounded, size: 18),
                                onPressed: () {
                                  _debounceTimer?.cancel();
                                  _searchController.clear();
                                  _loadResults(reset: true);
                                },
                              )
                            : null,
                        isDense: true,
                        filled: true,
                        fillColor: const Color(0xFFF9FAFB),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 12,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(color: _green, width: 1.4),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      alignment: WrapAlignment.spaceBetween,
                      children: [
                        SizedBox(
                          width: 210,
                          child: DropdownButtonFormField<String>(
                            key: const ValueKey('us_sort_dropdown'),
                            isExpanded: true,
                            isDense: true,
                            value: effectiveSort,
                            decoration: InputDecoration(
                              filled: true,
                              fillColor: const Color(0xFFF9FBF9),
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 10,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                                borderSide: const BorderSide(
                                  color: Color(0xFFDDE3DD),
                                ),
                              ),
                            ),
                            items: [
                              for (final opt in _currentSortOptions)
                                DropdownMenuItem(
                                  value: opt.$1,
                                  child: Text(
                                    opt.$2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                            onChanged: (v) => _updateAndReload(
                              () => _sortBy = v ?? 'house_number_asc',
                            ),
                          ),
                        ),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            OutlinedButton.icon(
                              key: const ValueKey('us_filters_toggle'),
                              onPressed: () => setState(
                                () => _filtersExpanded = !_filtersExpanded,
                              ),
                              icon: const Icon(Icons.tune_rounded, size: 17),
                              label: Text(
                                activeChips.isNotEmpty
                                    ? 'Filters (${activeChips.length})'
                                    : 'Filters',
                              ),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: _green,
                                side: const BorderSide(color: _green),
                              ),
                            ),
                            if (activeChips.isNotEmpty ||
                                _searchController.text.trim().isNotEmpty)
                              TextButton.icon(
                                key: const ValueKey('us_clear_all_button'),
                                onPressed: _clearAllFilters,
                                icon: const Icon(
                                  Icons.clear_all_rounded,
                                  size: 17,
                                ),
                                label: const Text('Clear All'),
                                style: TextButton.styleFrom(
                                  foregroundColor: const Color(0xFFC62828),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              _buildQuickPresets(),

              if (_filtersExpanded) _buildFilterPanel(),

              if (activeChips.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final chip in activeChips)
                        InputChip(
                          label: Text(
                            chip.$1,
                            style: const TextStyle(fontSize: 11.5),
                          ),
                          backgroundColor: const Color(0xFFE8F5E9),
                          onDeleted: chip.$2,
                        ),
                    ],
                  ),
                ),

              if (_loading && _items.isNotEmpty)
                const Padding(
                  padding: EdgeInsets.only(bottom: 10),
                  child: LinearProgressIndicator(color: _green),
                ),

              if (_error != null && _items.isNotEmpty)
                Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFEBEE),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.error_outline_rounded,
                        color: Color(0xFFC62828),
                      ),
                      const SizedBox(width: 8),
                      Expanded(child: Text(_error!)),
                      TextButton(
                        key: const ValueKey('us_retry_button'),
                        onPressed: () =>
                            _loadResults(reset: !_lastFailedWasAppend),
                        child: const Text('Retry'),
                      ),
                    ],
                  ),
                ),

              if (_loading && _items.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 48),
                  child: Center(
                    child: CircularProgressIndicator(color: _green),
                  ),
                )
              else if (_error != null && _items.isEmpty)
                Card(
                  elevation: 0,
                  color: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                    side: const BorderSide(color: Color(0xFFFECACA)),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      children: [
                        const Icon(
                          Icons.error_outline_rounded,
                          size: 38,
                          color: Color(0xFFC62828),
                        ),
                        const SizedBox(height: 10),
                        Text(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        ElevatedButton(
                          key: const ValueKey('us_retry_button'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: _green,
                            foregroundColor: Colors.white,
                          ),
                          onPressed: () => _loadResults(reset: true),
                          child: const Text('Retry'),
                        ),
                      ],
                    ),
                  ),
                )
              else if (_items.isEmpty)
                Card(
                  elevation: 0,
                  color: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                    side: const BorderSide(color: Color(0xFFE5E7EB)),
                  ),
                  child: const Padding(
                    padding: EdgeInsets.all(28),
                    child: Column(
                      children: [
                        Icon(
                          Icons.search_off_rounded,
                          size: 40,
                          color: _green,
                        ),
                        SizedBox(height: 10),
                        Text(
                          'No matching records found',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        SizedBox(height: 4),
                        Text(
                          'Try clearing a filter or broadening your search.',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: Color(0xFF6B7280),
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else ...[
                Padding(
                  padding: const EdgeInsets.only(bottom: 10, left: 2),
                  child: Text(
                    isMembers
                        ? 'Showing ${_items.length} of $_totalCount members · across $_totalHouses households'
                        : 'Showing ${_items.length} of $_totalCount households',
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF4B5563),
                    ),
                  ),
                ),
                for (final item in _items)
                  isMembers ? _buildMemberCard(item) : _buildHouseholdCard(item),
                if (_hasMore)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Center(
                      child: OutlinedButton.icon(
                        key: const ValueKey('us_load_more_button'),
                        onPressed: _loading || _loadingMore
                            ? null
                            : () => _loadResults(reset: false),
                        icon: _loadingMore
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: _green,
                                ),
                              )
                            : const Icon(Icons.expand_more_rounded, size: 18),
                        label: Text(
                          _loadingMore ? 'Loading...' : 'Load More',
                        ),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: _green,
                          side: const BorderSide(color: _green),
                        ),
                      ),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
