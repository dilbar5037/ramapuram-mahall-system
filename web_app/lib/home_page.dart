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

  Map<String, dynamic>? _houseDetails;
  bool _houseDetailsLoading = true;
  int? _memberCount;

  static const _green = Color(0xFF2E7D32);

  @override
  void initState() {
    super.initState();
    _fetchStatus();
    _checkHouseDetails();
    _fetchMemberCount();
  }

  Future<void> _fetchMemberCount() async {
    try {
      final count = await Supabase.instance.client
          .from('members')
          .count()
          .eq('house_id', widget.houseId);
      if (!mounted) return;
      setState(() => _memberCount = count);
    } catch (e) {
      debugPrint('Fetch member count error: $e');
      if (!mounted) return;
      _showSnack('Error loading member count: $e', isError: true);
    }
  }

  Future<Map<String, dynamic>?> _fetchHouseDetailsRow() async {
    print("FETCH houseNumber: ${widget.houseNumber}");
    try {
      final data = await Supabase.instance.client
          .from('house_details')
          .select()
          .eq('mahall_house_number', widget.houseNumber)
          .limit(1);
      final list = data as List;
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
          .update({'is_approved': false, 'status': 'pending'}).eq(
              'id', widget.houseId);
      if (!mounted) return;
      _showSnack('Submitted for approval', isError: false);
      _fetchStatus();
    } catch (e) {
      debugPrint('Submit error: $e');
      if (!mounted) return;
      _showSnack('Error submitting data', isError: true);
    } finally {
      if (mounted) setState(() => _submitting = false);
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

  // ── Status chip ───────────────────────────────────────────

  Widget _statusChip() {
    if (_loadingStatus) {
      return const SizedBox(
        height: 14,
        width: 14,
        child: CircularProgressIndicator(strokeWidth: 2, color: _green),
      );
    }
    final status = _status?.toLowerCase() ?? '';
    Color dot;
    String label;
    switch (status) {
      case 'approved':
        dot = Colors.green;
        label = 'Approved';
        break;
      case 'rejected':
        dot = Colors.red;
        label = 'Rejected';
        break;
      default:
        dot = Colors.orange;
        label = 'Pending';
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(shape: BoxShape.circle, color: dot),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: dot,
          ),
        ),
      ],
    );
  }

  // ── Single info row ───────────────────────────────────────

  Widget _infoRow(String label, String? value) {
    if (value == null || value.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          SizedBox(
            width: 140,
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 13,
                color: Color(0xFF6B7280),
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Color(0xFF111827),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── White info card with section title ────────────────────

  Widget _infoCard(String title, List<Widget> rows) {
    // Filter out empty SizedBox.shrink() rows to avoid empty dividers
    final validRows = rows.where((w) => w is! SizedBox || (w).width != null).toList();

    final rowsWithDividers = <Widget>[];
    for (int i = 0; i < rows.length; i++) {
      rowsWithDividers.add(rows[i]);
      if (i < rows.length - 1) {
        rowsWithDividers.add(const Divider(height: 1, color: Color(0xFFF3F4F6)));
      }
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
            child: Text(
              title,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: Color(0xFF9CA3AF),
                letterSpacing: 1.0,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: rowsWithDividers,
            ),
          ),
          const SizedBox(height: 4),
        ],
      ),
    );
  }

  // ── Summary hero card ─────────────────────────────────────

  Widget _heroCard(Map<String, dynamic> d) {
    final headName = d['head_name']?.toString() ?? 'House ${widget.houseNumber}';
    final totalMembers = _memberCount?.toString();

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Row(
        children: [
          // Avatar circle
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: const Color(0xFFE8F5E9),
            ),
            child: const Icon(Icons.person_rounded, color: _green, size: 26),
          ),
          const SizedBox(width: 14),
          // Name & house
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  headName,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF111827),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'House #${widget.houseNumber}',
                  style: const TextStyle(
                    fontSize: 12,
                    color: Color(0xFF9CA3AF),
                  ),
                ),
              ],
            ),
          ),
          // Status + members
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              _statusChip(),
              if (totalMembers != null && totalMembers.isNotEmpty) ...[
                const SizedBox(height: 6),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.group_rounded,
                        size: 13, color: Color(0xFF9CA3AF)),
                    const SizedBox(width: 4),
                    Text(
                      '$totalMembers members',
                      style: const TextStyle(
                        fontSize: 12,
                        color: Color(0xFF9CA3AF),
                      ),
                    ),
                  ],
                ),
              ],
            ],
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
        title: const Row(
          children: [
            Icon(Icons.mosque_rounded, color: Colors.white, size: 20),
            SizedBox(width: 8),
            Text(
              'Ramapuram Mahall',
              style: TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded, color: Colors.white),
            tooltip: 'Refresh',
            onPressed: () {
              _fetchStatus();
              _checkHouseDetails();
            },
          ),
          IconButton(
            icon: const Icon(Icons.logout_rounded, color: Colors.white),
            tooltip: 'Logout',
            onPressed: () async {
              await app_session.Session.instance.clearSession();
              if (!mounted) return;
              // ignore: use_build_context_synchronously
              Navigator.of(context).pushAndRemoveUntil(
                PageRouteBuilder(
                  pageBuilder: (_, __, ___) => const LoginPage(),
                  transitionDuration: Duration.zero,
                  reverseTransitionDuration: Duration.zero,
                ),
                (route) => false,
              );
            },
          ),
        ],
      ),
      body: _houseDetailsLoading
          ? const Center(child: CircularProgressIndicator(color: _green))
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: RefreshIndicator(
                  color: _green,
                  onRefresh: () async {
                    await Future.wait([_fetchStatus(), _checkHouseDetails()]);
                  },
                  child: SingleChildScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                    child: _houseDetails == null
                        ? _buildEmptyState()
                        : _buildFullView(),
                  ),
                ),
              ),
            ),
    );
  }

  // ── Empty state ───────────────────────────────────────────

  Widget _buildEmptyState() {
    return Column(
      children: [
        const SizedBox(height: 60),
        Container(
          width: 88,
          height: 88,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: const Color(0xFFE8F5E9),
          ),
          child: const Icon(Icons.home_work_outlined, size: 42, color: _green),
        ),
        const SizedBox(height: 20),
        const Text(
          'No House Details Yet',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.bold,
            color: Color(0xFF111827),
          ),
        ),
        const SizedBox(height: 6),
        const Text(
          'Fill in your house details to get started.',
          style: TextStyle(fontSize: 13, color: Color(0xFF9CA3AF)),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 32),
        SizedBox(
          width: double.infinity,
          height: 50,
          child: ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: _green,
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: () async {
              final result = await Navigator.of(context).push<bool>(
                MaterialPageRoute(
                  builder: (_) => HouseDetailsPage(
                    houseId: widget.houseId,
                    houseNumber: widget.houseNumber,
                  ),
                ),
              );
              if (result == true) _checkHouseDetails();
            },
            child: const Text('Fill House Details',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
          ),
        ),
      ],
    );
  }

  // ── Full view ─────────────────────────────────────────────

  Widget _buildFullView() {
    final d = _houseDetails!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Hero summary card
        _heroCard(d),

        // Basic Information
        _infoCard('BASIC INFORMATION', [
          _infoRow('Head Name', d['head_name']?.toString()),
          _infoRow('Father Name', d['father_name']?.toString()),
          _infoRow('Father Alive',
              d['father_alive'] == null ? null : (d['father_alive'] == true ? 'Yes' : 'No')),
          _infoRow('House Name', d['house_name']?.toString()),
          _infoRow('Ward Number', d['mahall_ward_number']?.toString()),
          _infoRow('Locality', d['locality']?.toString()),
          _infoRow('Phone', d['phone_number']?.toString()),
          _infoRow('WhatsApp Number', d['whatsapp_number']?.toString()),
          _infoRow('Total Members', _memberCount?.toString()),
        ]),

        // House Information
        _infoCard('HOUSE INFORMATION', [
          _infoRow('House Type', d['house_type']?.toString()),
          _infoRow('Ration Card', d['ration_card_no']?.toString()),
          _infoRow('Card Type', d['ration_card_type']?.toString()),
        ]),

        const SizedBox(height: 8),

        // ── Edit House Details ── (outlined)
        _actionBtn(
          label: 'Edit House Details',
          icon: Icons.edit_rounded,
          bg: Colors.white,
          fg: _green,
          border: _green,
          onPressed: () async {
            final result = await Navigator.of(context).push<bool>(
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

        const SizedBox(height: 10),

        // ── View / Manage Members ── (solid green)
        _actionBtn(
          label: 'View / Manage Members',
          icon: Icons.group_rounded,
          bg: _green,
          fg: Colors.white,
          border: _green,
          badge: _memberCount?.toString(),
          onPressed: () async {
            await Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => MembersPage(houseId: widget.houseId),
              ),
            );
            await _fetchMemberCount();
          },
        ),

        // ── Submit for Approval ── (only when not approved)
        if (_status != 'approved') ...[
          const SizedBox(height: 10),
          _actionBtn(
            label: _submitting ? 'Submitting…' : 'Submit for Approval',
            icon: Icons.send_rounded,
            bg: const Color(0xFFFFF8F0),
            fg: const Color(0xFFD97706),
            border: const Color(0xFFD97706),
            loading: _submitting,
            onPressed: _submitting ? null : _submitData,
          ),
        ],
      ],
    );
  }

  Widget _actionBtn({
    required String label,
    required IconData icon,
    required Color bg,
    required Color fg,
    required Color border,
    String? badge,
    bool loading = false,
    VoidCallback? onPressed,
  }) {
    return SizedBox(
      width: double.infinity,
      height: 50,
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          backgroundColor: bg,
          foregroundColor: fg,
          side: BorderSide(color: border, width: 1.5),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          elevation: 0,
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (loading)
              SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2, color: fg),
              )
            else
              Icon(icon, size: 17, color: fg),
            const SizedBox(width: 8),
            Text(label,
                style: TextStyle(
                    fontSize: 14, fontWeight: FontWeight.w600, color: fg)),
            if (badge != null && badge.isNotEmpty) ...[
              const SizedBox(width: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: fg.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(badge,
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: fg)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
