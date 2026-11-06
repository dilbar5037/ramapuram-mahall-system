import 'package:flutter/material.dart';

/// Clean, responsive, full-screen module selection presentation component.
/// Displays ONLY the modules verified and supplied by the backend.
/// AppSessionGate centrally owns session state, module activation, and sign-out.
class ModuleSelectionPage extends StatelessWidget {
  const ModuleSelectionPage({
    super.key,
    required this.modules,
    required this.onModuleSelected,
    required this.onSignOut,
  });

  final List<String> modules;
  final Future<void> Function(String module) onModuleSelected;
  final Future<void> Function() onSignOut;

  static const _primaryGreen = Color(0xFF2E7D32);
  static const _darkGreen = Color(0xFF1B5E20);

  Future<void> _handleSelection(String moduleKey) async {
    // Strictly prevent selection of any module not present in the authorized list
    if (!modules.contains(moduleKey)) return;
    await onModuleSelected(moduleKey);
  }

  Future<void> _handleSignOut() async {
    await onSignOut();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final isWide = size.width > 700;

    return Scaffold(
      backgroundColor: const Color(0xFFF0F4F8),
      body: Stack(
        children: [
          // ── Gradient header background ──
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: size.height * 0.38,
            child: Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  colors: [_darkGreen, Color(0xFF388E3C)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.only(
                  bottomLeft: Radius.circular(40),
                  bottomRight: Radius.circular(40),
                ),
              ),
            ),
          ),

          // ── Main Content ──
          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: EdgeInsets.symmetric(
                  horizontal: isWide ? 0 : 20,
                  vertical: 24,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 540),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(height: 12),

                      // ── App Emblem ──
                      Container(
                        width: 76,
                        height: 76,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: Colors.white,
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.15),
                              blurRadius: 18,
                              offset: const Offset(0, 6),
                            ),
                          ],
                        ),
                        child: const Icon(
                          Icons.dashboard_customize_rounded,
                          size: 38,
                          color: _primaryGreen,
                        ),
                      ),
                      const SizedBox(height: 16),

                      // ── Header Titles ──
                      const Text(
                        'Ramapuram Mahall',
                        style: TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                          letterSpacing: 0.5,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Select Workspace',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                          color: Colors.white.withValues(alpha: 0.9),
                        ),
                      ),
                      const SizedBox(height: 24),

                      // ── Card Container ──
                      Card(
                        elevation: 6,
                        shadowColor: Colors.black.withValues(alpha: 0.1),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                'Your account is authorized for multiple modules. Choose the portal you wish to open:',
                                style: TextStyle(
                                  fontSize: 14,
                                  color: Colors.grey.shade700,
                                  height: 1.4,
                                ),
                              ),
                              const SizedBox(height: 20),

                              // ── Admin Management Portal (if authorized) ──
                              if (modules.contains('admin')) ...[
                                _ModuleOptionCard(
                                  icon: Icons.admin_panel_settings_rounded,
                                  title: 'Admin Management Portal',
                                  badge: 'Full Administrator',
                                  badgeColor: const Color(0xFF1B5E20),
                                  description:
                                      'Committee accounts, household reviews, administrative actions, and Mahall oversight.',
                                  onTap: () => _handleSelection('admin'),
                                ),
                                const SizedBox(height: 14),
                              ],

                              // ── Committee Member Portal (if authorized) ──
                              if (modules.contains('committee')) ...[
                                _ModuleOptionCard(
                                  icon: Icons.groups_rounded,
                                  title: 'Committee Member Portal',
                                  badge: 'Staff Access',
                                  badgeColor: const Color(0xFF2E7D32),
                                  description:
                                      'Review pending household registrations, verify records, and oversee Mahall operations.',
                                  onTap: () => _handleSelection('committee'),
                                ),
                                const SizedBox(height: 14),
                              ],

                              // ── My Household Portal (if authorized) ──
                              if (modules.contains('household')) ...[
                                _ModuleOptionCard(
                                  icon: Icons.home_rounded,
                                  title: 'My Household Portal',
                                  badge: 'Resident Access',
                                  badgeColor: const Color(0xFF388E3C),
                                  description:
                                      'Manage family members, house details, and monitor household submission status.',
                                  onTap: () => _handleSelection('household'),
                                ),
                                const SizedBox(height: 14),
                              ],

                              const SizedBox(height: 8),

                              // ── Sign Out ──
                              Center(
                                child: TextButton.icon(
                                  onPressed: _handleSignOut,
                                  icon: const Icon(
                                    Icons.logout_rounded,
                                    size: 18,
                                    color: Color(0xFFC62828),
                                  ),
                                  label: const Text(
                                    'Sign Out',
                                    style: TextStyle(
                                      color: Color(0xFFC62828),
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ModuleOptionCard extends StatelessWidget {
  const _ModuleOptionCard({
    required this.icon,
    required this.title,
    required this.badge,
    required this.badgeColor,
    required this.description,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String badge;
  final Color badgeColor;
  final String description;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        hoverColor: const Color(0xFF2E7D32).withValues(alpha: 0.05),
        splashColor: const Color(0xFF2E7D32).withValues(alpha: 0.1),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            border: Border.all(color: Colors.grey.shade300, width: 1.2),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: badgeColor, size: 24),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            title,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF1B5E20),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: badgeColor.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            badge,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: badgeColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      description,
                      style: TextStyle(
                        fontSize: 13,
                        color: Colors.grey.shade700,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              const Padding(
                padding: EdgeInsets.only(top: 10),
                child: Icon(
                  Icons.arrow_forward_ios_rounded,
                  size: 16,
                  color: Colors.grey,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
