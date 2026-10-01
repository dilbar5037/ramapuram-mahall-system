import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class AddMemberPage extends StatefulWidget {
  final String houseId;

  const AddMemberPage({super.key, required this.houseId});

  @override
  State<AddMemberPage> createState() => _AddMemberPageState();
}

class _AddMemberPageState extends State<AddMemberPage> {
  final _nameController = TextEditingController();
  final _ageController = TextEditingController();
  final _occupationController = TextEditingController();
  final _educationController = TextEditingController();
  final _diseaseController = TextEditingController();

  String _gender = 'Male';
  bool _handicapped = false;
  bool _loading = false;

  final _genderOptions = ['Male', 'Female', 'Other'];

  Future<void> _handleSubmit() async {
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
      await Supabase.instance.client.from('members').insert({
        'house_id': widget.houseId,
        'full_name': name,
        'gender': _gender,
        if (age != null) 'age': age,
        if (_occupationController.text.trim().isNotEmpty)
          'occupation': _occupationController.text.trim(),
        if (_educationController.text.trim().isNotEmpty)
          'education': _educationController.text.trim(),
        if (_diseaseController.text.trim().isNotEmpty)
          'disease': _diseaseController.text.trim(),
        'handicapped': _handicapped,
      });

      if (!mounted) return;
      _showSnackBar('Member added successfully');
      Navigator.of(context).pop();
    } catch (e) {
      debugPrint('Add member error: $e');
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
        title: const Text('Add Member'),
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
                    onPressed: _loading ? null : _handleSubmit,
                    child: _loading
                        ? const SizedBox(
                            height: 20,
                            width: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('Add Member'),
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
