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
      backgroundColor: const Color(0xFFF9FAFB),
      appBar: AppBar(
        toolbarHeight: 68,
        backgroundColor: _primaryGreen,
        elevation: 0,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.only(
            bottomLeft: Radius.circular(18),
            bottomRight: Radius.circular(18),
          ),
        ),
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
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: const Text(
                  'Select Workspace',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isDesktop = constraints.maxWidth >= 720;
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
                title: 'Committee Workspace',
                badge: 'Staff Access',
                accentColor: _primaryGreen,
                surfaceTint: const Color(0xFFF0F9F1),
                description:
                    'Review pending household registrations, verify records, and oversee Mahall operations.',
                actionLabel: 'Open Committee Workspace',
                stretchHeight: isMultiCardGrid,
                onTap: () => _handleSelection('committee'),
              ),
            if (modules.contains('household'))
              _ModuleOptionCard(
                icon: Icons.home_rounded,
                title: 'My Household Workspace',
                badge: 'Resident Access',
                accentColor: _householdTeal,
                surfaceTint: const Color(0xFFF0FDFA),
                description:
                    'Manage family members, house details, and monitor household submission status.',
                actionLabel: 'Open Household Workspace',
                stretchHeight: isMultiCardGrid,
                onTap: () => _handleSelection('household'),
              ),
          ];

          return Center(
            child: SingleChildScrollView(
              padding: EdgeInsets.symmetric(
                horizontal: isDesktop ? 28 : 16,
                vertical: isDesktop ? 28 : 20,
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: isMultiCardGrid ? 880 : 480,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // ── Clean Page Header ──
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Choose your workspace',
                            style: Theme.of(context).textTheme.titleLarge
                                ?.copyWith(
                                  fontWeight: FontWeight.w700,
                                  color: const Color(0xFF111827),
                                  fontSize: 20,
                                ),
                          ),
                          const SizedBox(height: 6),
                          const Text(
                            'Your account is authorized for multiple portals. Select where you want to continue.',
                            style: TextStyle(
                              fontSize: 13.5,
                              color: Color(0xFF6B7280),
                              height: 1.45,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),

                    // ── Responsive Portal Cards ──
                    if (isMultiCardGrid)
                      IntrinsicHeight(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (int i = 0; i < portalCards.length; i++) ...[
                              if (i > 0) const SizedBox(width: 16),
                              Expanded(child: portalCards[i]),
                            ],
                          ],
                        ),
                      )
                    else
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (int i = 0; i < portalCards.length; i++) ...[
                            if (i > 0) const SizedBox(height: 14),
                            portalCards[i],
                          ],
                        ],
                      ),

                    const SizedBox(height: 24),

                    // ── Pill-shaped Sign Out Action ──
                    SizedBox(
                      height: 50,
                      child: OutlinedButton.icon(
                        onPressed: _handleSignOut,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: const Color(0xFFDC2626),
                          side: const BorderSide(
                            color: Color(0xFFFECACA),
                            width: 1.5,
                          ),
                          backgroundColor: const Color(0xFFFEF2F2),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(30),
                          ),
                          elevation: 0,
                        ),
                        icon: const Icon(Icons.logout_rounded, size: 18),
                        label: const Text(
                          'Sign Out',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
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
        : const Color(0xFFE5E7EB);
    final backgroundColor = _pressed
        ? widget.surfaceTint
        : _active
        ? Color.lerp(Colors.white, widget.surfaceTint, 0.55)!
        : Colors.white;

    return Semantics(
      button: true,
      label: '${widget.title}, ${widget.badge}',
      child: AnimatedScale(
        scale: _pressed ? 0.985 : 1.0,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          decoration: BoxDecoration(
            color: backgroundColor,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(
              color: borderColor,
              width: _active ? 1.6 : 1.0,
            ),
            boxShadow: [
              BoxShadow(
                color: _active
                    ? widget.accentColor.withValues(alpha: 0.12)
                    : Colors.black.withValues(alpha: 0.04),
                blurRadius: _active ? 20 : 14,
                offset: Offset(0, _active ? 6 : 4),
              ),
            ],
          ),
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(22),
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
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: widget.accentColor.withValues(
                          alpha: _active ? 0.14 : 0.08,
                        ),
                        borderRadius: BorderRadius.circular(30),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            widget.actionLabel,
                            style: TextStyle(
                              fontSize: 13,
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
                              size: 16,
                              color: widget.accentColor,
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
      ),
    );
  }
}
