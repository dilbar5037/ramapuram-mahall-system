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
  static const _householdTeal = Color(0xFF0F766E);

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
    return Scaffold(
      backgroundColor: const Color(0xFFF3F6F4),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isDesktop = constraints.maxWidth >= 720;
          final headerHeight = isDesktop ? 210.0 : 196.0;
          final count = [
            'admin',
            'committee',
            'household',
          ].where(modules.contains).length;
          final isMultiCardGrid = isDesktop && count >= 2;
          final portalCards = <Widget>[
            if (modules.contains('admin'))
              _ModuleOptionCard(
                icon: Icons.admin_panel_settings_rounded,
                title: 'Admin Management Portal',
                badge: 'Full Administrator',
                accentColor: _darkGreen,
                surfaceTint: const Color(0xFFEDF7EE),
                description:
                    'Committee accounts, household reviews, administrative actions, and Mahall oversight.',
                actionLabel: 'Open Admin Portal',
                stretchHeight: isMultiCardGrid,
                onTap: () => _handleSelection('admin'),
              ),
            if (modules.contains('committee'))
              _ModuleOptionCard(
                icon: Icons.groups_rounded,
                title: 'Committee Member Portal',
                badge: 'Staff Access',
                accentColor: _primaryGreen,
                surfaceTint: const Color(0xFFF0F9F1),
                description:
                    'Review pending household registrations, verify records, and oversee Mahall operations.',
                actionLabel: 'Open Committee Portal',
                stretchHeight: isMultiCardGrid,
                onTap: () => _handleSelection('committee'),
              ),
            if (modules.contains('household'))
              _ModuleOptionCard(
                icon: Icons.home_rounded,
                title: 'My Household Portal',
                badge: 'Resident Access',
                accentColor: _householdTeal,
                surfaceTint: const Color(0xFFF0FDFA),
                description:
                    'Manage family members, house details, and monitor household submission status.',
                actionLabel: 'Open Household Portal',
                stretchHeight: isMultiCardGrid,
                onTap: () => _handleSelection('household'),
              ),
          ];

          return Stack(
            children: [
              // ── Compact Branded Hero Header ──
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: headerHeight,
                child: Container(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      colors: [_darkGreen, _primaryGreen, Color(0xFF388E3C)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.only(
                      bottomLeft: Radius.circular(32),
                      bottomRight: Radius.circular(32),
                    ),
                  ),
                ),
              ),

              // ── Main Scrollable Content ──
              SafeArea(
                child: Center(
                  child: SingleChildScrollView(
                    padding: EdgeInsets.symmetric(
                      horizontal: isDesktop ? 28 : 16,
                      vertical: isDesktop ? 24 : 18,
                    ),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: isMultiCardGrid ? 880 : 520,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // ── Header Hierarchy ──
                          Container(
                            width: 60,
                            height: 60,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: Colors.white,
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.14),
                                  blurRadius: 16,
                                  offset: const Offset(0, 6),
                                ),
                              ],
                            ),
                            child: const Icon(
                              Icons.mosque_rounded,
                              size: 30,
                              color: _primaryGreen,
                            ),
                          ),
                          const SizedBox(height: 12),
                          const Text(
                            'Ramapuram Mahall',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 23,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                              letterSpacing: 0.3,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Select Workspace',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                              color: Colors.white.withValues(alpha: 0.92),
                            ),
                          ),
                          const SizedBox(height: 20),

                          // ── Workspace Panel ──
                          Container(
                            width: double.infinity,
                            padding: EdgeInsets.all(isDesktop ? 28 : 20),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(24),
                              border: Border.all(
                                color: const Color(0xFFE2E8F0),
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.06),
                                  blurRadius: 24,
                                  offset: const Offset(0, 10),
                                ),
                              ],
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Text(
                                  'Choose your workspace',
                                  style: Theme.of(context).textTheme.titleMedium
                                      ?.copyWith(
                                        fontWeight: FontWeight.w700,
                                        color: const Color(0xFF0F172A),
                                      ),
                                ),
                                const SizedBox(height: 4),
                                const Text(
                                  'Your account is authorized for multiple portals. Select where you want to continue.',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    color: Color(0xFF475569),
                                    height: 1.45,
                                  ),
                                ),
                                const SizedBox(height: 20),

                                // ── Responsive Portal Cards ──
                                if (isMultiCardGrid)
                                  IntrinsicHeight(
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        for (
                                          int i = 0;
                                          i < portalCards.length;
                                          i++
                                        ) ...[
                                          if (i > 0) const SizedBox(width: 16),
                                          Expanded(child: portalCards[i]),
                                        ],
                                      ],
                                    ),
                                  )
                                else
                                  Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      for (
                                        int i = 0;
                                        i < portalCards.length;
                                        i++
                                      ) ...[
                                        if (i > 0) const SizedBox(height: 14),
                                        portalCards[i],
                                      ],
                                    ],
                                  ),

                                const SizedBox(height: 20),
                                const Divider(
                                  height: 1,
                                  color: Color(0xFFE2E8F0),
                                ),
                                const SizedBox(height: 16),

                                // ── Secondary Sign Out Action ──
                                Center(
                                  child: OutlinedButton.icon(
                                    onPressed: _handleSignOut,
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: const Color(0xFFB91C1C),
                                      side: const BorderSide(
                                        color: Color(0xFFFECACA),
                                      ),
                                      backgroundColor: const Color(0xFFFEF2F2),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 18,
                                        vertical: 11,
                                      ),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                    ),
                                    icon: const Icon(
                                      Icons.logout_rounded,
                                      size: 18,
                                    ),
                                    label: const Text(
                                      'Sign Out',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _ModuleOptionCard extends StatefulWidget {
  const _ModuleOptionCard({
    required this.icon,
    required this.title,
    required this.badge,
    required this.accentColor,
    required this.surfaceTint,
    required this.description,
    required this.actionLabel,
    required this.stretchHeight,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String badge;
  final Color accentColor;
  final Color surfaceTint;
  final String description;
  final String actionLabel;
  final bool stretchHeight;
  final VoidCallback onTap;

  @override
  State<_ModuleOptionCard> createState() => _ModuleOptionCardState();
}

class _ModuleOptionCardState extends State<_ModuleOptionCard> {
  bool _hovered = false;
  bool _focused = false;
  bool _pressed = false;

  bool get _active => _hovered || _focused;

  @override
  Widget build(BuildContext context) {
    final borderColor = _active
        ? widget.accentColor
        : const Color(0xFFE2E8F0);
    final backgroundColor = _pressed
        ? widget.surfaceTint
        : _active
        ? Color.lerp(Colors.white, widget.surfaceTint, 0.72)!
        : const Color(0xFFFAFAFA);

    return Semantics(
      button: true,
      label: '${widget.title}, ${widget.badge}',
      child: AnimatedScale(
        scale: _pressed ? 0.99 : 1.0,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          decoration: BoxDecoration(
            color: backgroundColor,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: borderColor,
              width: _active ? 1.6 : 1.1,
            ),
            boxShadow: [
              BoxShadow(
                color: widget.accentColor.withValues(
                  alpha: _active ? 0.12 : 0.04,
                ),
                blurRadius: _active ? 18 : 8,
                offset: Offset(0, _active ? 6 : 2),
              ),
            ],
          ),
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(18),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: widget.onTap,
              onHover: (value) => setState(() => _hovered = value),
              onFocusChange: (value) => setState(() => _focused = value),
              onHighlightChanged: (value) => setState(() => _pressed = value),
              hoverColor: widget.accentColor.withValues(alpha: 0.04),
              splashColor: widget.accentColor.withValues(alpha: 0.1),
              focusColor: widget.accentColor.withValues(alpha: 0.08),
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: widget.stretchHeight
                      ? MainAxisSize.max
                      : MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            color: widget.accentColor.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Icon(
                            widget.icon,
                            color: widget.accentColor,
                            size: 26,
                          ),
                        ),
                        const Spacer(),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: widget.accentColor.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            widget.badge,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: widget.accentColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Text(
                      widget.title,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF0F172A),
                        letterSpacing: -0.1,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      widget.description,
                      style: const TextStyle(
                        fontSize: 13.5,
                        color: Color(0xFF475569),
                        height: 1.45,
                      ),
                    ),
                    if (widget.stretchHeight) const Spacer(),
                    const SizedBox(height: 18),
                    Row(
                      children: [
                        Text(
                          widget.actionLabel,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: widget.accentColor,
                          ),
                        ),
                        const SizedBox(width: 6),
                        AnimatedPadding(
                          duration: const Duration(milliseconds: 160),
                          curve: Curves.easeOut,
                          padding: EdgeInsets.only(left: _active ? 4 : 0),
                          child: Icon(
                            Icons.arrow_forward_rounded,
                            size: 17,
                            color: widget.accentColor,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
