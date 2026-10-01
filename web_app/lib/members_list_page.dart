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
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error loading members: $e')),
      );
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _deleteMember(Map<String, dynamic> member) async {
    final name = member['full_name'] ?? 'this member';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Member'),
        content: Text('Are you sure you want to delete "$name"?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete', style: TextStyle(color: Colors.red)),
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
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Member deleted')),
      );
      _fetchMembers();
    } catch (e) {
      debugPrint('Delete member error: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error: $e')),
      );
    }
  }

  /// Returns a short subtitle line for the member card.
  String _subtitle(Map<String, dynamic> m) {
    final parts = <String>[];
    if (m['age'] != null) parts.add('Age: ${m['age']}');
    if (m['relation'] != null && (m['relation'] as String).isNotEmpty) {
      parts.add(m['relation'] as String);
    }
    if (m['occupation'] != null && (m['occupation'] as String).isNotEmpty) {
      parts.add(m['occupation'] as String);
    }
    return parts.join('  •  ');
  }

  /// Returns gender icon
  IconData _genderIcon(String? gender) {
    switch (gender) {
      case 'Female':
        return Icons.female;
      case 'Male':
        return Icons.male;
      default:
        return Icons.person;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        title: const Text('Family Members'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh',
            onPressed: _fetchMembers,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _members.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.people_outline,
                          size: 64, color: Colors.deepPurple),
                      const SizedBox(height: 12),
                      const Text('No members added yet.',
                          style: TextStyle(fontSize: 16)),
                      const SizedBox(height: 4),
                      const Text(
                        'Tap + to add the first member.',
                        style: TextStyle(
                            fontSize: 13, color: Colors.black54),
                      ),
                    ],
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                      child: Text(
                        '${_members.length} member${_members.length == 1 ? '' : 's'}',
                        style: Theme.of(context)
                            .textTheme
                            .bodySmall
                            ?.copyWith(color: Colors.black54),
                      ),
                    ),
                    Expanded(
                      child: ListView.separated(
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 80),
                        itemCount: _members.length,
                        separatorBuilder: (_, __) =>
                            const SizedBox(height: 6),
                        itemBuilder: (context, index) {
                          final m = _members[index];
                          return Card(
                            elevation: 1,
                            child: ListTile(
                              leading: CircleAvatar(
                                backgroundColor: Colors.deepPurple.shade100,
                                child: Icon(
                                  _genderIcon(m['gender']?.toString()),
                                  color: Colors.deepPurple,
                                ),
                              ),
                              title: Text(
                                m['full_name'] ?? '',
                                style: const TextStyle(
                                    fontWeight: FontWeight.w600),
                              ),
                              subtitle: Text(_subtitle(m)),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    icon: const Icon(Icons.edit,
                                        size: 20, color: Colors.deepPurple),
                                    tooltip: 'Edit',
                                    onPressed: () async {
                                      final updated =
                                          await Navigator.of(context)
                                              .push<bool>(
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
                                    icon: const Icon(Icons.delete_outline,
                                        size: 20, color: Colors.red),
                                    tooltip: 'Delete',
                                    onPressed: () => _deleteMember(m),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
      floatingActionButton: FloatingActionButton.extended(
        tooltip: 'Add Member',
        onPressed: () async {
          final added = await Navigator.of(context).push<bool>(
            MaterialPageRoute(
              builder: (_) => MemberFormPage(houseId: widget.houseId),
            ),
          );
          if (added == true) _fetchMembers();
        },
        icon: const Icon(Icons.person_add),
        label: const Text('Add Member'),
      ),
    );
  }
}
