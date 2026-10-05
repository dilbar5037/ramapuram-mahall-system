import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'members_page.dart';
import 'house_details_page.dart';
import 'session.dart' as app_session;
import 'login_page.dart';

class HomePage extends StatefulWidget {
  final String houseId;
  final String houseNumber;

  const HomePage({super.key, required this.houseId, required this.houseNumber});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  String? _status;
  bool _loadingStatus = true;
  bool _submitting = false;

  // null = loading in progress, {} = not found, non-empty = data exists
  Map<String, dynamic>? _houseDetails;
  bool _houseDetailsLoading = true;

  @override
  void initState() {
    super.initState();
    _fetchStatus();
    _checkHouseDetails();
  }

  /// Fetches the house_details row for this house, or null if none found.
  Future<Map<String, dynamic>?> _fetchHouseDetailsRow() async {
    print("FETCH houseNumber: ${widget.houseNumber}");
    try {
      final data = await Supabase.instance.client
          .from('house_details')
          .select()
          .eq('mahall_house_number', widget.houseNumber)
          .limit(1);
      final list = data as List;
      debugPrint('checkHouseDetails: found ${list.length} rows');
      return list.isNotEmpty ? Map<String, dynamic>.from(list.first) : null;
    } catch (e) {
      debugPrint('checkHouseDetails error: $e');
      return null;
    }
  }

  Future<void> _checkHouseDetails() async {
    setState(() => _houseDetailsLoading = true);
    final row = await _fetchHouseDetailsRow();
    if (!mounted) return;
    setState(() {
      _houseDetails = row;
      _houseDetailsLoading = false;
    });
  }

  Future<void> _fetchStatus() async {
    setState(() => _loadingStatus = true);
    try {
      final data = await Supabase.instance.client
          .from('houses')
          .select('status')
          .eq('id', widget.houseId)
          .single();
      if (!mounted) return;
      setState(() => _status = data['status']?.toString() ?? 'pending');
    } catch (e) {
      debugPrint('Fetch status error: $e');
      if (!mounted) return;
      setState(() => _status = null);
    } finally {
      if (mounted) setState(() => _loadingStatus = false);
    }
  }

  Future<void> _submitData() async {
    setState(() => _submitting = true);
    try {
      await Supabase.instance.client
          .from('houses')
          .update({'is_approved': false, 'status': 'pending'})
          .eq('id', widget.houseId);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Data submitted for approval')),
      );
      _fetchStatus();
    } catch (e) {
      debugPrint('Submit error: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Error: $e')));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  // ── Status badge ──────────────────────────────────────────

  Widget _buildStatusBadge() {
    if (_loadingStatus) {
      return const SizedBox(
        height: 16,
        width: 16,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    final status = _status?.toLowerCase() ?? '';
    Color color;
    String label;
    switch (status) {
      case 'approved':
        color = Colors.green;
        label = 'Approved';
        break;
      case 'rejected':
        color = Colors.red;
        label = 'Rejected';
        break;
      default:
        color = Colors.orange;
        label = 'Pending';
    }
    return Chip(
      label: Text(
        label,
        style: const TextStyle(color: Colors.white, fontSize: 12),
      ),
      backgroundColor: color,
    );
  }

  // ── Detail row helper ─────────────────────────────────────

  Widget _row(String label, String? value) {
    if (value == null || value.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 148,
            child: Text(
              label,
              style: const TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 13,
                color: Colors.black87,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontSize: 13, color: Colors.black54),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionHeader(String title) => Padding(
    padding: const EdgeInsets.only(top: 12, bottom: 6),
    child: Text(
      title,
      style: const TextStyle(
        fontWeight: FontWeight.bold,
        fontSize: 12,
        color: Colors.deepPurple,
        letterSpacing: 0.5,
      ),
    ),
  );

  Widget _buildSummaryCard(Map<String, dynamic> d) {
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      elevation: 2,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'House Details',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                ),
                _buildStatusBadge(),
              ],
            ),
            const Divider(height: 20),

            // Basic Info
            _sectionHeader('BASIC INFORMATION'),
            _row('Head Name', d['head_name']?.toString()),
            _row('Father Name', d['father_name']?.toString()),
            _row(
              'Father Alive',
              d['father_alive'] == null
                  ? null
                  : (d['father_alive'] == true ? 'Yes' : 'No'),
            ),
            _row('Address', d['address']?.toString()),
            _row('Ward Number', d['mahall_ward_number']?.toString()),
            _row('Phone', d['phone_number']?.toString()),
            _row('Total Members', d['total_members']?.toString()),

            // Identification
            _sectionHeader('IDENTIFICATION'),
            _row('Aadhaar No.', d['aadhaar_number']?.toString()),
            _row('Ration Card', d['ration_card_no']?.toString()),
            _row('Card Type', d['ration_card_type']?.toString()),

            // House Info
            _sectionHeader('HOUSE INFORMATION'),
            _row('House Type', d['house_type']?.toString()),
            _row('Condition', d['house_condition']?.toString()),
          ],
        ),
      ),
    );
  }

  Widget _actionButton({
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
    bool outlined = false,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: SizedBox(
        width: double.infinity,
        child: outlined
            ? OutlinedButton.icon(
                icon: Icon(icon),
                label: Text(label),
                onPressed: onPressed,
              )
            : ElevatedButton.icon(
                icon: Icon(icon),
                label: Text(label),
                onPressed: onPressed,
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        title: Text('House: ${widget.houseNumber}'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh',
            onPressed: () {
              _fetchStatus();
              _checkHouseDetails();
            },
          ),
          IconButton(
            icon: const Icon(Icons.logout),
            tooltip: 'Logout',
            onPressed: () async {
              await app_session.Session.instance.clearSession();
              if (!mounted) return;
              // ignore: use_build_context_synchronously
              Navigator.of(context).pushAndRemoveUntil(
                MaterialPageRoute(builder: (_) => const LoginPage()),
                (route) => false,
              );
            },
          ),
        ],
      ),
      body: Center(
        child: SizedBox(
          width: 440,
          child: _houseDetailsLoading
              ? const Center(child: CircularProgressIndicator())
              : SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(height: 24),

                      if (_houseDetails == null) ...[
                        // ── No house details yet ──────────────────────
                        const Icon(
                          Icons.home_outlined,
                          size: 64,
                          color: Colors.deepPurple,
                        ),
                        const SizedBox(height: 12),
                        const Text(
                          'House details not filled yet.',
                          style: TextStyle(fontSize: 16),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 4),
                        const Text(
                          'Please fill your house details to continue.',
                          style: TextStyle(fontSize: 13, color: Colors.black54),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 24),
                        _actionButton(
                          icon: Icons.home,
                          label: 'Fill House Details',
                          onPressed: () async {
                            final result = await Navigator.of(context)
                                .push<bool>(
                                  MaterialPageRoute(
                                    builder: (_) => HouseDetailsPage(
                                      houseId: widget.houseId,
                                      houseNumber: widget.houseNumber,
                                    ),
                                  ),
                                );
                            if (result == true) _checkHouseDetails();
                          },
                        ),
                      ] else ...[
                        // ── House details exist ───────────────────────
                        _buildSummaryCard(_houseDetails!),
                        const SizedBox(height: 16),
                        _actionButton(
                          icon: Icons.edit,
                          label: 'Edit House Details',
                          outlined: true,
                          onPressed: () async {
                            final result = await Navigator.of(context)
                                .push<bool>(
                                  MaterialPageRoute(
                                    builder: (_) => HouseDetailsPage(
                                      houseId: widget.houseId,
                                      houseNumber: widget.houseNumber,
                                      existingData: _houseDetails,
                                    ),
                                  ),
                                );
                            if (result == true) _checkHouseDetails();
                          },
                        ),
                        _actionButton(
                          icon: Icons.people,
                          label: 'View / Manage Members',
                          onPressed: () async {
                            await Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) =>
                                    MembersPage(houseId: widget.houseId),
                              ),
                            );
                            // Refresh status when returning from members
                            _checkHouseDetails();
                          },
                        ),
                        const SizedBox(height: 12),
                        // Submit for approval button
                        if (_status != 'approved')
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: SizedBox(
                              width: double.infinity,
                              child: TextButton.icon(
                                icon: const Icon(Icons.send),
                                label: _submitting
                                    ? const SizedBox(
                                        height: 16,
                                        width: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Text('Submit for Approval'),
                                onPressed: _submitting ? null : _submitData,
                              ),
                            ),
                          ),
                      ],
                      const SizedBox(height: 32),
                    ],
                  ),
                ),
        ),
      ),
    );
  }
}
