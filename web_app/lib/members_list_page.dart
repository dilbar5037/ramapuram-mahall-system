import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'member_form_page.dart';

/// Lists all members for a given house.
/// Supports Add, Edit, and Delete with confirmation dialog.
class MembersListPage extends StatefulWidget {
  final String houseId;

  const MembersListPage({super.key, required this.houseId});

  @override
  State<MembersListPage> createState() => _MembersListPageState();
}

class _MembersListPageState extends State<MembersListPage> {
  List<Map<String, dynamic>> _members = [];
  bool _loading = true;

  static const _green = Color(0xFF2E7D32);

  @override
  void initState() {
    super.initState();
    _fetchMembers();
  }

  Future<void> _fetchMembers() async {
    setState(() => _loading = true);
    try {
      final data = await Supabase.instance.client
          .from('members')
          .select()
          .eq('house_id', widget.houseId)
          .order('created_at', ascending: true);
      if (!mounted) return;
      setState(() => _members = List<Map<String, dynamic>>.from(data));
      debugPrint('MembersListPage: loaded ${_members.length} members');
    } catch (e) {
      debugPrint('MembersListPage fetch error: $e');
      if (!mounted) return;
      _showSnack('Error loading members: $e', isError: true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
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

  Future<void> _deleteMember(Map<String, dynamic> member) async {
    final name = member['full_name'] ?? 'this member';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(
              Icons.warning_amber_rounded,
              color: Color(0xFFD32F2F),
              size: 22,
            ),
            SizedBox(width: 8),
            Text(
              'Delete Member',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
          ],
        ),
        content: Text(
          'Are you sure you want to delete "$name"?',
          style: const TextStyle(fontSize: 14, color: Color(0xFF4B5563)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text(
              'Cancel',
              style: TextStyle(color: Color(0xFF6B7280)),
            ),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFD32F2F),
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await Supabase.instance.client
          .from('members')
          .delete()
          .eq('id', member['id']);
      if (!mounted) return;
      _showSnack('Member deleted successfully', isError: false);
      _fetchMembers();
    } catch (e) {
      debugPrint('Delete member error: $e');
      if (!mounted) return;
      _showSnack('Error deleting member: $e', isError: true);
    }
  }

  /// Returns a formatted list of badges/tags for the member
  List<String> _memberTags(Map<String, dynamic> m) {
    final tags = <String>[];
    if (m['relation'] != null && (m['relation'] as String).trim().isNotEmpty) {
      tags.add(m['relation'].toString().trim());
    }
    if (m['age'] != null) {
      tags.add('${m['age']} yrs');
    }
    if (m['gender'] != null && (m['gender'] as String).trim().isNotEmpty) {
      tags.add(m['gender'].toString().trim());
    }
    if (m['occupation'] != null &&
        (m['occupation'] as String).trim().isNotEmpty) {
      tags.add(m['occupation'].toString().trim());
    }
    return tags;
  }

  IconData _genderIcon(String? gender) {
    switch (gender) {
      case 'Female':
        return Icons.female_rounded;
      case 'Male':
        return Icons.male_rounded;
      default:
        return Icons.person_rounded;
    }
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
        title: const Text(
          'Family Members',
          style: TextStyle(
            color: Colors.white,
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded, color: Colors.white),
            tooltip: 'Refresh',
            onPressed: _fetchMembers,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: _green))
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: _members.isEmpty
                    ? _buildEmptyState()
                    : _buildMembersList(),
              ),
            ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: _green,
        foregroundColor: Colors.white,
        elevation: 2,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        tooltip: 'Add Member',
        onPressed: () async {
          final added = await Navigator.of(context).push<bool>(
            MaterialPageRoute(
              builder: (_) => MemberFormPage(houseId: widget.houseId),
            ),
          );
          if (added == true) _fetchMembers();
        },
        icon: const Icon(Icons.person_add_rounded, size: 20),
        label: const Text(
          'Add Member',
          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 48),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 88,
            height: 88,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              color: Color(0xFFE8F5E9),
            ),
            child: const Icon(Icons.group_outlined, size: 44, color: _green),
          ),
          const SizedBox(height: 20),
          const Text(
            'No Members Added',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: Color(0xFF111827),
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'Add all residents living in this household to complete the census.',
            style: TextStyle(fontSize: 13, color: Color(0xFF6B7280)),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 28),
          SizedBox(
            height: 48,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: _green,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              onPressed: () async {
                final added = await Navigator.of(context).push<bool>(
                  MaterialPageRoute(
                    builder: (_) => MemberFormPage(houseId: widget.houseId),
                  ),
                );
                if (added == true) _fetchMembers();
              },
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text(
                'Add First Member',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMembersList() {
    return RefreshIndicator(
      color: _green,
      onRefresh: _fetchMembers,
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
        itemCount: _members.length + 1,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (context, index) {
          if (index == 0) {
            // Count summary header
            return Padding(
              padding: const EdgeInsets.only(bottom: 4, left: 4),
              child: Row(
                children: [
                  const Icon(Icons.people_alt_rounded, size: 16, color: _green),
                  const SizedBox(width: 6),
                  Text(
                    '${_members.length} Member${_members.length == 1 ? '' : 's'} Registered',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF4B5563),
                    ),
                  ),
                ],
              ),
            );
          }

          final m = _members[index - 1];
          final tags = _memberTags(m);
          final isFemale = m['gender'] == 'Female';

          return Container(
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
              padding: const EdgeInsets.all(14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  // Avatar
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: isFemale
                          ? const Color(0xFFFCE7F3)
                          : const Color(0xFFE8F5E9),
                    ),
                    child: Icon(
                      _genderIcon(m['gender']?.toString()),
                      color: isFemale ? const Color(0xFFDB2777) : _green,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 14),

                  // Name & Info tags
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          m['full_name'] ?? 'Unnamed',
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF111827),
                          ),
                        ),
                        if (tags.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: tags.map((t) {
                              return Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFF3F4F6),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  t,
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w500,
                                    color: Color(0xFF4B5563),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ],
                      ],
                    ),
                  ),

                  // Action Buttons
                  IconButton(
                    icon: const Icon(Icons.edit_outlined, size: 20),
                    color: _green,
                    tooltip: 'Edit Member',
                    splashRadius: 20,
                    onPressed: () async {
                      final updated = await Navigator.of(context).push<bool>(
                        MaterialPageRoute(
                          builder: (_) => MemberFormPage(
                            houseId: widget.houseId,
                            existingMember: m,
                          ),
                        ),
                      );
                      if (updated == true) _fetchMembers();
                    },
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline_rounded, size: 20),
                    color: const Color(0xFFEF4444),
                    tooltip: 'Delete Member',
                    splashRadius: 20,
                    onPressed: () => _deleteMember(m),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
