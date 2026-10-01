import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class EditMemberPage extends StatefulWidget {
  final Map<String, dynamic> member;

  const EditMemberPage({super.key, required this.member});

  @override
  State<EditMemberPage> createState() => _EditMemberPageState();
}

class _EditMemberPageState extends State<EditMemberPage> {
  late final TextEditingController _nameController;
  late final TextEditingController _ageController;
  late final TextEditingController _occupationController;
  late final TextEditingController _educationController;
  late final TextEditingController _diseaseController;

  late String _gender;
  late bool _handicapped;
  bool _loading = false;

  final _genderOptions = ['Male', 'Female', 'Other'];

  @override
  void initState() {
    super.initState();
    final m = widget.member;
    _nameController = TextEditingController(text: m['full_name'] ?? '');
    _ageController = TextEditingController(
        text: m['age'] != null ? m['age'].toString() : '');
    _occupationController =
        TextEditingController(text: m['occupation'] ?? '');
    _educationController =
        TextEditingController(text: m['education'] ?? '');
    _diseaseController = TextEditingController(text: m['disease'] ?? '');
    _gender = _genderOptions.contains(m['gender']) ? m['gender'] : 'Male';
    _handicapped = m['handicapped'] == true;
  }

  Future<void> _handleUpdate() async {
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      _showSnackBar('Full name is required');
      return;
    }

    final ageText = _ageController.text.trim();
    final age = ageText.isNotEmpty ? int.tryParse(ageText) : null;
    if (ageText.isNotEmpty && age == null) {
      _showSnackBar('Age must be a valid number');
      return;
    }

    setState(() => _loading = true);

    try {
      await Supabase.instance.client
          .from('members')
          .update({
            'full_name': name,
            'gender': _gender,
            'age': age,
            'occupation': _occupationController.text.trim().isNotEmpty
                ? _occupationController.text.trim()
                : null,
            'education': _educationController.text.trim().isNotEmpty
                ? _educationController.text.trim()
                : null,
            'disease': _diseaseController.text.trim().isNotEmpty
                ? _diseaseController.text.trim()
                : null,
            'handicapped': _handicapped,
          })
          .eq('id', widget.member['id']);

      if (!mounted) return;
      _showSnackBar('Member updated successfully');
      Navigator.of(context).pop(true);
    } catch (e) {
      debugPrint('Update member error: $e');
      if (!mounted) return;
      _showSnackBar('Error: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _showSnackBar(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  @override
  void dispose() {
    _nameController.dispose();
    _ageController.dispose();
    _occupationController.dispose();
    _educationController.dispose();
    _diseaseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        title: const Text('Edit Member'),
      ),
      body: Center(
        child: SizedBox(
          width: 360,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: _nameController,
                  decoration: const InputDecoration(
                    labelText: 'Full Name *',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  value: _gender,
                  decoration: const InputDecoration(
                    labelText: 'Gender',
                    border: OutlineInputBorder(),
                  ),
                  items: _genderOptions
                      .map((g) => DropdownMenuItem(value: g, child: Text(g)))
                      .toList(),
                  onChanged: (val) => setState(() => _gender = val ?? 'Male'),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _ageController,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Age',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _occupationController,
                  decoration: const InputDecoration(
                    labelText: 'Occupation',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _educationController,
                  decoration: const InputDecoration(
                    labelText: 'Education',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _diseaseController,
                  decoration: const InputDecoration(
                    labelText: 'Disease (optional)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Handicapped'),
                  value: _handicapped,
                  onChanged: (val) =>
                      setState(() => _handicapped = val ?? false),
                ),
                const SizedBox(height: 24),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: _loading ? null : _handleUpdate,
                    child: _loading
                        ? const SizedBox(
                            height: 20,
                            width: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('Update Member'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
