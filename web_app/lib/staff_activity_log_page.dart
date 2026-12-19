import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

typedef StaffActivityLogApiCaller = Future<Map<String, dynamic>> Function(
  String action,
  Map<String, dynamic> values,
);

String _formatActivityDateTime(String? rawIso) {
  if (rawIso == null || rawIso.trim().isEmpty) return 'Unknown time';
  final parsed = DateTime.tryParse(rawIso.trim());
  if (parsed == null) return rawIso.trim();
  final local = parsed.toLocal();
  final y = local.year.toString();
  final m = local.month.toString().padLeft(2, '0');
  final d = local.day.toString().padLeft(2, '0');
  final hh = local.hour.toString().padLeft(2, '0');
  final mm = local.minute.toString().padLeft(2, '0');
  return '$d-$m-$y $hh:$mm';
}

String _humanizeIdentifier(String raw) {
  final words = raw
      .trim()
      .split(RegExp(r'[_-]+'))
      .where((part) => part.isNotEmpty)
      .map((part) {
        if (part.length == 1) return part.toUpperCase();
        return '${part[0].toUpperCase()}${part.substring(1).toLowerCase()}';
      })
      .toList();
  return words.isEmpty ? raw.trim() : words.join(' ');
}

const List<String> _forbiddenMetadataSubstrings = [
  'password',
  'code',
  'hash',
  'salt',
  'token',
  'secret',
  'answer',
  'disease',
  'cancer',
  'kidney',
  'bedridden',
  'disability',
  'health',
];

bool _isForbiddenMetadataKey(String key) {
  final lower = key.toLowerCase();
  return _forbiddenMetadataSubstrings.any(lower.contains);
}

List<String> _extractMetadataHighlights(dynamic rawMetadata) {
  if (rawMetadata is! Map) return const [];
  final meta = Map<String, dynamic>.from(rawMetadata);
  final highlights = <String>[];

  final rawChangedFields = meta['changed_fields'];
  if (rawChangedFields is List) {
    final safeFields = rawChangedFields
        .whereType<String>()
        .map((f) => f.trim())
        .where((f) => f.isNotEmpty && !_isForbiddenMetadataKey(f))
        .map(_humanizeIdentifier)
        .toList();
    if (safeFields.isNotEmpty) {
      highlights.add('Updated: ${safeFields.join(', ')}');
    }
  }

  const labelMap = <String, String>{
    'house_number': 'House',
    'previous_head_name': 'Previous head',
    'new_head_name': 'New head',
    'previous_status': 'Previous status',
    'new_status': 'New status',
    'status': 'Status',
    'role': 'Role',
    'new_role': 'New role',
    'is_active': 'Active',
    'expected_member_count': 'Expected members',
    'household_count': 'Households',
    'member_count': 'Members',
    'record_count': 'Records',
    'row_count': 'Rows',
    'format': 'Format',
    'export_format': 'Format',
    'reason': 'Reason',
  };

  for (final entry in labelMap.entries) {
    if (_isForbiddenMetadataKey(entry.key)) continue;
    final val = meta[entry.key];
    if (val == null) continue;
    String? formatted;
    if (val is bool) {
      formatted = val ? 'Yes' : 'No';
    } else if (val is num) {
      if (val.isFinite) formatted = val.toString();
    } else if (val is String) {
      final trimmed = val.trim();
      if (trimmed.isNotEmpty) {
        final safe = trimmed.length > 80
            ? '${trimmed.substring(0, 79)}…'
            : trimmed;
        formatted = (entry.key.contains('status') || entry.key.contains('role'))
            ? _humanizeIdentifier(safe)
            : safe;
      }
    }
    if (formatted != null) {
      highlights.add('${entry.value}: $formatted');
    }
  }

  return highlights;
}

class _CategoryOption {
  const _CategoryOption({required this.value, required this.label});

  final String value;
  final String label;
}

const List<_CategoryOption> _categoryOptions = [
  _CategoryOption(value: 'all', label: 'All'),
  _CategoryOption(value: 'household', label: 'Households'),
  _CategoryOption(value: 'member', label: 'Members & Head'),
  _CategoryOption(value: 'account', label: 'Accounts & Resets'),
  _CategoryOption(value: 'export', label: 'Exports'),
];

class StaffActivityLogPage extends StatefulWidget {
  const StaffActivityLogPage({
    super.key,
    this.onBack,
    this.apiCaller,
  });

  final VoidCallback? onBack;
  final StaffActivityLogApiCaller? apiCaller;

  @override
  State<StaffActivityLogPage> createState() => _StaffActivityLogPageState();
}

class _StaffActivityLogPageState extends State<StaffActivityLogPage> {
  static const _green = Color(0xFF2E7D32);
  static const _darkGreen = Color(0xFF1B5E20);
  static const _pageSize = 30;
  static const _searchDebounce = Duration(milliseconds: 350);

  final TextEditingController _searchController = TextEditingController();
  Timer? _debounceTimer;

  List<Map<String, dynamic>> _logs = const [];
  List<Map<String, dynamic>> _actors = const [];
  String _category = 'all';
  String _actorRole = 'all';
  String _selectedActorUserId = '';
  int _totalCount = 0;
  bool _hasMore = false;
  bool _loading = true;
  bool _loadingMore = false;
  bool _lastFailedWasAppend = false;
  String? _error;
  int _requestSequence = 0;

  bool get _hasActiveFilters =>
      _category != 'all' ||
      _actorRole != 'all' ||
      _selectedActorUserId.isNotEmpty ||
      _searchController.text.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    _loadLogs(reset: true);
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<Map<String, dynamic>> _callStaffApi(
    String action, {
    Map<String, dynamic> values = const {},
  }) async {
    if (widget.apiCaller != null) {
      return await widget.apiCaller!(action, values);
    }
    try {
      final response = await Supabase.instance.client.functions.invoke(
        'manage-committee-members',
        body: {'action': action, ...values},
      );
      final data = response.data;
      if (response.status < 200 || response.status >= 300) {
        final msg = data is Map && data['error'] is String
            ? data['error'] as String
            : 'Unable to load activity logs right now.';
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

  String _sanitizeErrorMessage(Object error) {
    final raw = error.toString().replaceFirst('Exception: ', '').trim();
    if (raw.isEmpty ||
        raw.length > 180 ||
        raw.contains('\n') ||
        raw.toLowerCase().contains('stack')) {
      return 'Unable to load activity logs right now. Please try again.';
    }
    final lower = raw.toLowerCase();
    if (lower.contains('forbidden') || lower.contains('admin access')) {
      return 'Only Admin accounts can view the activity log.';
    }
    return raw;
  }

  Future<void> _loadLogs({required bool reset}) async {
    final requestSequence = ++_requestSequence;
    final offset = reset ? 0 : _logs.length;
    final trimmedSearch = _searchController.text.trim();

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
      final payload = <String, dynamic>{
        'category': _category,
        'actor_role': _actorRole,
        if (_selectedActorUserId.isNotEmpty)
          'actor_user_id': _selectedActorUserId,
        if (trimmedSearch.isNotEmpty) 'search': trimmedSearch,
        'limit': _pageSize,
        'offset': offset,
      };
      final response = await _callStaffApi(
        'list_committee_activity_logs',
        values: payload,
      );
      if (!mounted || requestSequence != _requestSequence) return;

      final rawLogs = response['logs'];
      final incomingLogs = rawLogs is List
          ? rawLogs
                .whereType<Map>()
                .map((m) => Map<String, dynamic>.from(m))
                .toList()
          : <Map<String, dynamic>>[];

      final rawActors = response['actors'];
      final parsedActors = rawActors is List
          ? _dedupeActors(
              rawActors
                  .whereType<Map>()
                  .map((m) => Map<String, dynamic>.from(m))
                  .toList(),
            )
          : _actors;

      final mergedLogs = reset
          ? _dedupeLogs(incomingLogs)
          : _dedupeLogs([..._logs, ...incomingLogs]);

      final rawTotal = response['total_count'];
      final totalCount = rawTotal is int ? rawTotal : mergedLogs.length;
      final rawHasMore = response['has_more'];
      final hasMore = rawHasMore is bool
          ? rawHasMore
          : mergedLogs.length < totalCount;

      setState(() {
        _logs = mergedLogs;
        _actors = parsedActors;
        _totalCount = totalCount;
        _hasMore = hasMore;
        _error = null;
        _loading = false;
        _loadingMore = false;
      });
    } catch (error) {
      if (!mounted || requestSequence != _requestSequence) return;
      setState(() {
        _error = _sanitizeErrorMessage(error);
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  List<Map<String, dynamic>> _dedupeLogs(List<Map<String, dynamic>> rows) {
    final seenIds = <String>{};
    final result = <Map<String, dynamic>>[];
    for (final row in rows) {
      final id = row['id']?.toString().trim() ?? '';
      if (id.isNotEmpty) {
        if (!seenIds.add(id)) continue;
      }
      result.add(row);
    }
    return result;
  }

  List<Map<String, dynamic>> _dedupeActors(List<Map<String, dynamic>> rows) {
    final seenIds = <String>{};
    final result = <Map<String, dynamic>>[];
    for (final row in rows) {
      final userId = row['user_id']?.toString().trim() ?? '';
      if (userId.isEmpty || !seenIds.add(userId)) continue;
      result.add(row);
    }
    return result;
  }

  void _onSearchChanged(String _) {
    _debounceTimer?.cancel();
    if (mounted) setState(() {});
    _debounceTimer = Timer(_searchDebounce, () {
      if (!mounted) return;
      _loadLogs(reset: true);
    });
  }

  void _onSearchSubmitted(String _) {
    _debounceTimer?.cancel();
    _loadLogs(reset: true);
  }

  void _clearSearch() {
    _debounceTimer?.cancel();
    _searchController.clear();
    _loadLogs(reset: true);
  }

  void _onCategorySelected(String category) {
    if (_category == category) return;
    _debounceTimer?.cancel();
    setState(() => _category = category);
    _loadLogs(reset: true);
  }

  void _onRoleChanged(String? role) {
    final nextRole = role ?? 'all';
    if (_actorRole == nextRole) return;
    _debounceTimer?.cancel();
    setState(() => _actorRole = nextRole);
    _loadLogs(reset: true);
  }

  void _onActorChanged(String? actorUserId) {
    final nextActor = actorUserId ?? '';
    if (_selectedActorUserId == nextActor) return;
    _debounceTimer?.cancel();
    setState(() => _selectedActorUserId = nextActor);
    _loadLogs(reset: true);
  }

  String _categoryLabel(String rawCategory) {
    return switch (rawCategory.trim().toLowerCase()) {
      'household' => 'Households',
      'member' => 'Members & Head',
      'account' => 'Accounts & Resets',
      'export' => 'Exports',
      _ => _humanizeIdentifier(rawCategory),
    };
  }

  (Color bg, Color fg) _categoryColors(String rawCategory) {
    return switch (rawCategory.trim().toLowerCase()) {
      'household' => (const Color(0xFFE8F5E9), _darkGreen),
      'member' => (const Color(0xFFEFF6FF), const Color(0xFF1E40AF)),
      'account' => (const Color(0xFFFFFBEB), const Color(0xFF92400E)),
      'export' => (const Color(0xFFF3E8FF), const Color(0xFF6B21A8)),
      _ => (const Color(0xFFF3F4F6), const Color(0xFF374151)),
    };
  }

  Widget _buildInfoHeader() {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xFFE8F5E9),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _green.withValues(alpha: 0.2)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.shield_outlined, size: 18, color: _darkGreen),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(
              'Admin-only record of high-impact household, member, account, reset, and export actions. Sensitive credentials and health details are excluded.',
              style: TextStyle(
                fontSize: 12.5,
                height: 1.35,
                color: _darkGreen,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterBar() {
    final validActorIds = _actors
        .map((a) => a['user_id']?.toString().trim() ?? '')
        .where((id) => id.isNotEmpty)
        .toSet();
    final effectiveActorValue =
        _selectedActorUserId.isNotEmpty &&
            validActorIds.contains(_selectedActorUserId)
        ? _selectedActorUserId
        : '';

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const ValueKey('activity_log_search_field'),
            controller: _searchController,
            textInputAction: TextInputAction.search,
            onChanged: _onSearchChanged,
            onSubmitted: _onSearchSubmitted,
            decoration: InputDecoration(
              hintText: 'Search actor, house/target, or action summary',
              prefixIcon: const Icon(Icons.search_rounded, size: 20),
              suffixIcon: _searchController.text.isNotEmpty
                  ? IconButton(
                      key: const ValueKey('activity_log_search_clear_button'),
                      tooltip: 'Clear search',
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: _clearSearch,
                    )
                  : null,
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 12,
              ),
              filled: true,
              fillColor: const Color(0xFFF9FAFB),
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
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final option in _categoryOptions)
                ChoiceChip(
                  key: ValueKey('activity_log_category_${option.value}'),
                  label: Text(option.label),
                  selected: _category == option.value,
                  showCheckmark: false,
                  selectedColor: _green,
                  backgroundColor: const Color(0xFFF3F4F6),
                  side: BorderSide(
                    color: _category == option.value
                        ? _green
                        : const Color(0xFFE5E7EB),
                  ),
                  labelStyle: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: _category == option.value
                        ? Colors.white
                        : const Color(0xFF374151),
                  ),
                  onSelected: (_) => _onCategorySelected(option.value),
                ),
            ],
          ),
          const SizedBox(height: 16),
          LayoutBuilder(
            builder: (context, constraints) {
              final twoColumns = constraints.maxWidth >= 520;
              const labelStyle = TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: Color(0xFF4B5563),
              );
              final dropdownDecoration = InputDecoration(
                isDense: true,
                filled: true,
                fillColor: const Color(0xFFF9FBF9),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 12,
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
              );

              final roleDropdown = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Role', style: labelStyle),
                  const SizedBox(height: 6),
                  DropdownButtonFormField<String>(
                    key: const ValueKey('activity_log_role_filter'),
                    isExpanded: true,
                    isDense: false,
                    value: _actorRole,
                    decoration: dropdownDecoration,
                    items: const [
                      DropdownMenuItem(
                        value: 'all',
                        child: Text(
                          'All roles',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      DropdownMenuItem(
                        value: 'committee',
                        child: Text(
                          'Committee only',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      DropdownMenuItem(
                        value: 'admin',
                        child: Text(
                          'Admin only',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                    onChanged: _onRoleChanged,
                  ),
                ],
              );

              final actorDropdown = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Staff member', style: labelStyle),
                  const SizedBox(height: 6),
                  DropdownButtonFormField<String>(
                    key: const ValueKey('activity_log_actor_filter'),
                    isExpanded: true,
                    isDense: false,
                    value: effectiveActorValue,
                    decoration: dropdownDecoration,
                    items: [
                      const DropdownMenuItem(
                        value: '',
                        child: Text(
                          'All staff',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      for (final actor in _actors)
                        DropdownMenuItem(
                          value: actor['user_id'].toString().trim(),
                          child: Text(
                            _formatActorLabel(actor),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: _onActorChanged,
                  ),
                ],
              );

              if (twoColumns) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 2, child: roleDropdown),
                    const SizedBox(width: 12),
                    Expanded(flex: 3, child: actorDropdown),
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  roleDropdown,
                  const SizedBox(height: 12),
                  actorDropdown,
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  String _formatActorLabel(Map<String, dynamic> actor) {
    final rawName = actor['name']?.toString().trim() ?? '';
    final role = actor['role']?.toString().trim().toLowerCase() ?? '';
    final name = rawName.isNotEmpty
        ? rawName
        : (role == 'admin' ? 'Admin' : 'Committee Member');
    final isActive = actor['is_active'] is bool
        ? actor['is_active'] as bool
        : true;
    return isActive ? name : '$name (Inactive)';
  }

  Widget _buildLogCard(Map<String, dynamic> log) {
    final id = log['id']?.toString() ?? '';
    final actorNameRaw = log['actor_name']?.toString().trim() ?? '';
    final actorRoleRaw =
        log['actor_role']?.toString().trim().toLowerCase() ?? 'committee';
    final isActorAdmin = actorRoleRaw == 'admin';
    final actorName = actorNameRaw.isNotEmpty
        ? actorNameRaw
        : (isActorAdmin ? 'Admin' : 'Committee Member');
    final roleLabel = isActorAdmin ? 'Admin' : 'Committee';
    final categoryRaw = log['category']?.toString().trim() ?? 'household';
    final (catBg, catFg) = _categoryColors(categoryRaw);
    final summary = log['summary']?.toString().trim() ?? '';
    final targetLabel = log['target_label']?.toString().trim() ?? '';
    final timestamp = _formatActivityDateTime(log['created_at']?.toString());
    final highlights = _extractMetadataHighlights(log['metadata']);

    return Card(
      key: id.isNotEmpty ? ValueKey('activity_log_card_$id') : null,
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Color(0xFFE5E7EB)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  actorName,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF111827),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: isActorAdmin
                        ? const Color(0xFFE8F5E9)
                        : const Color(0xFFF3F4F6),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: isActorAdmin
                          ? _green.withValues(alpha: 0.3)
                          : const Color(0xFFE5E7EB),
                    ),
                  ),
                  child: Text(
                    roleLabel,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: isActorAdmin ? _darkGreen : const Color(0xFF4B5563),
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: catBg,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    _categoryLabel(categoryRaw),
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: catFg,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              timestamp,
              style: const TextStyle(fontSize: 12, color: Color(0xFF6B7280)),
            ),
            if (summary.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                summary,
                style: const TextStyle(
                  fontSize: 14,
                  height: 1.35,
                  color: Color(0xFF1F2937),
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
            if (targetLabel.isNotEmpty) ...[
              const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.label_outline_rounded,
                    size: 15,
                    color: Color(0xFF6B7280),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      targetLabel,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: Color(0xFF4B5563),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            if (highlights.isNotEmpty) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final item in highlights)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF9FAFB),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: const Color(0xFFE5E7EB)),
                      ),
                      child: Text(
                        item,
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: Color(0xFF374151),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildErrorBanner(String message) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFFEBEE),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: const Color(0xFFE53935).withValues(alpha: 0.4),
        ),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline_rounded, color: Color(0xFFC62828)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(fontSize: 13, color: Color(0xFFC62828)),
            ),
          ),
          TextButton(
            key: const ValueKey('activity_log_retry_button'),
            onPressed: _loading || _loadingMore
                ? null
                : () => _loadLogs(reset: !_lastFailedWasAppend),
            child: const Text('Retry'),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    final title = _hasActiveFilters
        ? 'No matching activity found'
        : 'No activity recorded yet';
    final subtitle = _hasActiveFilters
        ? 'Try clearing a filter or broadening your search term.'
        : 'High-impact household, member, account, reset, and export actions will appear here.';

    return Card(
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Color(0xFFE5E7EB)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          children: [
            const Icon(Icons.history_rounded, size: 40, color: _green),
            const SizedBox(height: 10),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 13, color: Color(0xFF6B7280)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCenteredError(String message) {
    return Card(
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Color(0xFFFECACA)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.error_outline_rounded,
              size: 40,
              color: Color(0xFFC62828),
            ),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 13.5, color: Color(0xFF374151)),
            ),
            const SizedBox(height: 14),
            ElevatedButton(
              key: const ValueKey('activity_log_retry_button'),
              onPressed: () => _loadLogs(reset: true),
              style: ElevatedButton.styleFrom(
                backgroundColor: _green,
                foregroundColor: Colors.white,
              ),
              child: const Text('Retry'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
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
          'Activity Log',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
        actions: [
          IconButton(
            key: const ValueKey('activity_log_refresh_button'),
            tooltip: 'Refresh activity log',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loading || _loadingMore
                ? null
                : () => _loadLogs(reset: true),
          ),
        ],
      ),
      body: RefreshIndicator(
        color: _green,
        onRefresh: () => _loadLogs(reset: true),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 920),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                _buildInfoHeader(),
                _buildFilterBar(),
                if (_loading && _logs.isNotEmpty)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 12),
                    child: LinearProgressIndicator(color: _green),
                  ),
                if (_error != null && _logs.isNotEmpty)
                  _buildErrorBanner(_error!),
                if (_loading && _logs.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 48),
                    child: Center(
                      child: CircularProgressIndicator(color: _green),
                    ),
                  )
                else if (_error != null && _logs.isEmpty)
                  _buildCenteredError(_error!)
                else if (_logs.isEmpty)
                  _buildEmptyState()
                else ...[
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10, left: 2),
                    child: Text(
                      _totalCount > 0
                          ? 'Showing ${_logs.length} of $_totalCount'
                          : 'Showing ${_logs.length}',
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF6B7280),
                      ),
                    ),
                  ),
                  for (final log in _logs) _buildLogCard(log),
                  if (_hasMore)
                    Padding(
                      padding: const EdgeInsets.only(top: 4, bottom: 12),
                      child: Center(
                        child: OutlinedButton.icon(
                          key: const ValueKey('activity_log_load_more_button'),
                          onPressed: _loading || _loadingMore
                              ? null
                              : () => _loadLogs(reset: false),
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
                            _loadingMore ? 'Loading...' : 'Load more',
                          ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: _green,
                            side: const BorderSide(color: _green),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 12,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
