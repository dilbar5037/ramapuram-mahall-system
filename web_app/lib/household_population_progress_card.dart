import 'package:flutter/material.dart';

/// Pure presentation model for household population & Head progress metrics.
class HouseholdProgressSummary {
  final bool isVerified;
  final int actualCount;
  final int? expectedCount;
  final bool hasHeadMember;
  final bool headMemberValid;
  final bool headNameMatches;
  final bool allMembersEntered;
  final bool membersValid;
  final bool householdComplete;
  final bool isComplete;
  final int incompleteMemberCount;
  final int legacyHeaMemberCount;

  const HouseholdProgressSummary({
    required this.isVerified,
    required this.actualCount,
    required this.expectedCount,
    required this.hasHeadMember,
    required this.headMemberValid,
    required this.headNameMatches,
    required this.allMembersEntered,
    required this.membersValid,
    required this.householdComplete,
    required this.isComplete,
    this.incompleteMemberCount = 0,
    this.legacyHeaMemberCount = 0,
  });

  const HouseholdProgressSummary.unverified()
    : isVerified = false,
      actualCount = 0,
      expectedCount = null,
      hasHeadMember = false,
      headMemberValid = false,
      headNameMatches = false,
      allMembersEntered = false,
      membersValid = false,
      householdComplete = false,
      isComplete = false,
      incompleteMemberCount = 0,
      legacyHeaMemberCount = 0;

  static int? _parseWholeInt(dynamic raw, {required int min}) {
    if (raw is int) return raw >= min ? raw : null;
    if (raw is num && raw == raw.truncateToDouble()) {
      final v = raw.toInt();
      return v >= min ? v : null;
    }
    return null;
  }

  /// Validates and maps the canonical SQL `compute_household_completeness`
  /// payload strictly, returning [HouseholdProgressSummary.unverified] when
  /// completeness data is absent, partial, null-coerced, or contradictory.
  factory HouseholdProgressSummary.fromCompleteness(
    Map<String, dynamic>? completeness,
  ) {
    if (completeness == null) {
      return const HouseholdProgressSummary.unverified();
    }

    if (!completeness.containsKey('expected_member_count')) {
      return const HouseholdProgressSummary.unverified();
    }

    final rawExpected = completeness['expected_member_count'];
    final int? expected = rawExpected == null
        ? null
        : _parseWholeInt(rawExpected, min: 1);
    if (rawExpected != null && expected == null) {
      return const HouseholdProgressSummary.unverified();
    }

    final actual = _parseWholeInt(completeness['actual_member_count'], min: 0);
    final incomplete = _parseWholeInt(
      completeness['incomplete_member_count'],
      min: 0,
    );
    final headCount = _parseWholeInt(completeness['head_member_count'], min: 0);
    final legacyHea =
        _parseWholeInt(completeness['legacy_hea_member_count'], min: 0) ?? 0;
    if (actual == null || incomplete == null || headCount == null) {
      return const HouseholdProgressSummary.unverified();
    }

    final rawHasHead = completeness['has_head_member'];
    final rawHeadValid = completeness['head_member_valid'];
    final rawHeadMatches = completeness['head_name_matches'];
    final rawAllEntered = completeness['all_members_entered'];
    final rawMembersValid = completeness['members_valid'];
    final rawHouseholdComplete = completeness['household_complete'];
    final rawIsComplete = completeness['is_complete'];

    if (rawHasHead is! bool ||
        rawHeadValid is! bool ||
        rawHeadMatches is! bool ||
        rawAllEntered is! bool ||
        rawMembersValid is! bool ||
        rawHouseholdComplete is! bool ||
        rawIsComplete is! bool) {
      return const HouseholdProgressSummary.unverified();
    }

    // Strict invariant checks matching PostgreSQL compute_household_completeness.
    if (incomplete > actual || headCount > actual) {
      return const HouseholdProgressSummary.unverified();
    }
    if (rawHasHead != (headCount == 1)) {
      return const HouseholdProgressSummary.unverified();
    }
    if (actual == 0 &&
        (rawHasHead || rawMembersValid || rawAllEntered || incomplete > 0)) {
      return const HouseholdProgressSummary.unverified();
    }
    if (!rawHasHead && rawHeadValid) {
      return const HouseholdProgressSummary.unverified();
    }
    if (!rawHeadValid && rawHeadMatches) {
      return const HouseholdProgressSummary.unverified();
    }
    if (rawMembersValid != (actual > 0 && incomplete == 0)) {
      return const HouseholdProgressSummary.unverified();
    }
    if (rawAllEntered) {
      if (expected == null || expected < 1 || actual < 1 || actual != expected) {
        return const HouseholdProgressSummary.unverified();
      }
    } else if (expected != null && actual >= 1 && actual == expected) {
      return const HouseholdProgressSummary.unverified();
    }

    final expectedComplete =
        rawHouseholdComplete &&
        rawHasHead &&
        rawHeadValid &&
        rawHeadMatches &&
        rawAllEntered &&
        rawMembersValid;
    if (rawIsComplete != expectedComplete) {
      return const HouseholdProgressSummary.unverified();
    }

    return HouseholdProgressSummary(
      isVerified: true,
      actualCount: actual,
      expectedCount: expected,
      hasHeadMember: rawHasHead == true,
      headMemberValid: rawHeadValid == true,
      headNameMatches: rawHeadMatches == true,
      allMembersEntered: rawAllEntered == true,
      membersValid: rawMembersValid == true,
      householdComplete: rawHouseholdComplete == true,
      isComplete: rawIsComplete == true,
      incompleteMemberCount: incomplete,
      legacyHeaMemberCount: legacyHea,
    );
  }
}

/// Shared graphical household member count & Household Head completeness card.
///
/// NOTE: Avoids rendering standalone `'Draft'`, `'Pending'`, or `'Approved'`
/// strings so Home / Draft tests never confuse progress indicators with approval badges.
class HouseholdPopulationProgressCard extends StatelessWidget {
  final HouseholdProgressSummary summary;
  final String householdStatus;
  final VoidCallback? onAddHead;
  final VoidCallback? onAddMember;
  final VoidCallback? onReconcileCount;
  final EdgeInsetsGeometry margin;

  const HouseholdPopulationProgressCard({
    super.key,
    required this.summary,
    this.householdStatus = 'draft',
    this.onAddHead,
    this.onAddMember,
    this.onReconcileCount,
    this.margin = EdgeInsets.zero,
  });

  static const _green = Color(0xFF2E7D32);
  static const _greenSoft = Color(0xFFE8F5E9);
  static const _amber = Color(0xFFED6C02);
  static const _amberSoft = Color(0xFFFFF4E5);
  static const _red = Color(0xFFC62828);
  static const _redSoft = Color(0xFFFFEBEE);
  static const _slate = Color(0xFF475569);
  static const _slateSoft = Color(0xFFF1F5F9);

  Widget _buildHeaderRow({
    required Color accentColor,
    required Color badgeBg,
    required String badgeText,
  }) {
    return SizedBox(
      width: double.infinity,
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.groups_2_outlined, size: 18, color: accentColor),
              const SizedBox(width: 8),
              const Flexible(
                child: Text(
                  'Household Population Progress',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF1A1C1E),
                  ),
                ),
              ),
            ],
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
            decoration: BoxDecoration(
              color: badgeBg,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              badgeText,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: accentColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!summary.isVerified) {
      return Container(
        margin: margin,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: _amber.withValues(alpha: 0.3)),
          boxShadow: const [
            BoxShadow(
              color: Color(0x0A000000),
              blurRadius: 8,
              offset: Offset(0, 2),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildHeaderRow(
              accentColor: _amber,
              badgeBg: _amberSoft,
              badgeText: 'Completeness unverified',
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: const LinearProgressIndicator(
                      value: 0.0,
                      minHeight: 9,
                      backgroundColor: Color(0xFFE5E7EB),
                      valueColor: AlwaysStoppedAnimation<Color>(_slate),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                const Text(
                  'Unverified',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: _slate,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            const Row(
              children: [
                Expanded(
                  child: _MetricTile(
                    label: 'Expected',
                    value: 'Unverified',
                    color: _slate,
                    bg: _slateSoft,
                  ),
                ),
                SizedBox(width: 8),
                Expanded(
                  child: _MetricTile(
                    label: 'Registered',
                    value: 'Unverified',
                    color: _slate,
                    bg: _slateSoft,
                  ),
                ),
                SizedBox(width: 8),
                Expanded(
                  child: _MetricTile(
                    label: 'Remaining',
                    value: '—',
                    color: _slate,
                    bg: _slateSoft,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: _amberSoft,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.help_outline_rounded, size: 14, color: _amber),
                      SizedBox(width: 5),
                      Text(
                        'Head: Unverified',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: _amber,
                        ),
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: _slateSoft,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Text(
                    'Overall: Unverified',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: _slate,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'Authoritative household completeness could not be verified yet. Refresh to sync live verification status.',
              style: TextStyle(
                fontSize: 12.5,
                height: 1.35,
                color: Colors.grey.shade800,
              ),
            ),
          ],
        ),
      );
    }

    final expected = summary.expectedCount;
    final actual = summary.actualCount;
    final hasExpected = expected != null && expected > 0;
    final overCount = hasExpected && actual > expected;
    final countMatched = hasExpected && actual == expected;
    final headReady =
        summary.hasHeadMember && summary.headMemberValid && summary.headNameMatches;

    final double barValue;
    final String percentageText;
    if (!hasExpected) {
      barValue = 0.0;
      percentageText = 'Not set';
    } else {
      final clamped = (actual / expected).clamp(0.0, 1.0).toDouble();
      barValue = clamped;
      percentageText = overCount ? 'Over' : '${(clamped * 100).round()}%';
    }

    final Color accentColor;
    final Color badgeBg;
    final String badgeText;
    final String statusHeadline;

    final int legacyHeaCount = summary.legacyHeaMemberCount;
    final int otherIncompleteCount =
        (summary.incompleteMemberCount - legacyHeaCount)
            .clamp(0, summary.incompleteMemberCount);
    final String legacyHeaPhrase =
        '$legacyHeaCount ${legacyHeaCount == 1 ? 'member has an incomplete "hea" relationship' : 'members have incomplete "hea" relationships'}';
    final String mixedDetailsPhrase = otherIncompleteCount > 0
        ? ' and $otherIncompleteCount other ${otherIncompleteCount == 1 ? 'member needs' : 'members need'} required details'
        : '';

    if (!hasExpected) {
      accentColor = _amber;
      badgeBg = _amberSoft;
      badgeText = 'Count not set';
      if (legacyHeaCount > 0) {
        statusHeadline =
            '$legacyHeaPhrase$mixedDetailsPhrase — resolve in Members (expected count not yet recorded).';
      } else if (!summary.hasHeadMember) {
        statusHeadline =
            'Household Head record is missing and expected count is not set.';
      } else if (!headReady) {
        statusHeadline =
            '$actual ${actual == 1 ? 'member' : 'members'} registered; verify Household Head details (expected count not yet recorded).';
      } else {
        statusHeadline =
            '$actual ${actual == 1 ? 'member' : 'members'} registered (expected count not yet recorded).';
      }
    } else if (overCount) {
      accentColor = _red;
      badgeBg = _redSoft;
      badgeText = 'Over by ${actual - expected}';
      statusHeadline =
          '$actual registered members exceed expected count ($expected) — review list or update expected count.';
    } else if (summary.isComplete) {
      accentColor = _green;
      badgeBg = _greenSoft;
      badgeText = 'Household complete';
      statusHeadline = expected == 1
          ? 'All 1 of 1 member complete (Household Head registered).'
          : 'All $expected of $expected members complete (including Household Head).';
    } else if (countMatched) {
      accentColor = _amber;
      badgeBg = _amberSoft;
      badgeText = 'Count matched — incomplete';
      if (legacyHeaCount > 0) {
        statusHeadline =
            'Count reached $actual / $expected, but $legacyHeaPhrase$mixedDetailsPhrase — update the "hea" relationship in Members.';
      } else if (!summary.hasHeadMember) {
        statusHeadline =
            'Count reached $actual / $expected, but Household Head record is missing.';
      } else if (!summary.headMemberValid) {
        statusHeadline =
            'Count reached $actual / $expected, but Household Head record needs Full Name and Gender.';
      } else if (!summary.headNameMatches) {
        statusHeadline =
            'Count reached $actual / $expected, but Household Head name does not match House Details.';
      } else if (!summary.membersValid && summary.incompleteMemberCount > 0) {
        statusHeadline =
            'Count reached $actual / $expected, but ${summary.incompleteMemberCount} member ${summary.incompleteMemberCount == 1 ? 'record needs' : 'records need'} required details.';
      } else if (!summary.householdComplete) {
        statusHeadline =
            'All $actual of $expected members entered — complete remaining House Details so household is complete.';
      } else {
        statusHeadline =
            'Count matched ($actual / $expected) — overall household checks still need attention.';
      }
    } else if (legacyHeaCount > 0) {
      accentColor = _amber;
      badgeBg = _amberSoft;
      badgeText = 'Legacy "hea" fix needed';
      statusHeadline =
          '$legacyHeaPhrase$mixedDetailsPhrase — update the "hea" relationship in Members.';
    } else if (!summary.hasHeadMember) {
      accentColor = _amber;
      badgeBg = _amberSoft;
      badgeText = '${expected - actual} remaining';
      statusHeadline =
          'Registered $actual of $expected (including Head) — add the Household Head member record.';
    } else if (!summary.headMemberValid || !summary.headNameMatches) {
      accentColor = _amber;
      badgeBg = _amberSoft;
      badgeText = 'Head check needed';
      statusHeadline =
          'Registered $actual of $expected — verify Household Head name and gender match House Details.';
    } else if (!summary.membersValid && summary.incompleteMemberCount > 0) {
      accentColor = _amber;
      badgeBg = _amberSoft;
      badgeText = '${expected - actual} remaining';
      statusHeadline =
          '${summary.incompleteMemberCount} member ${summary.incompleteMemberCount == 1 ? 'record needs' : 'records need'} required details.';
    } else {
      final remaining = expected - actual;
      accentColor = _amber;
      badgeBg = _amberSoft;
      badgeText = '$remaining remaining';
      statusHeadline =
          'Registered $actual of $expected (including Head) — add $remaining more ${remaining == 1 ? 'member' : 'members'}.';
    }

    final String headPillText;
    final Color headPillColor;
    final Color headPillBg;
    final IconData headPillIcon;
    if (!summary.hasHeadMember) {
      headPillText = 'Head: Missing';
      headPillColor = _amber;
      headPillBg = _amberSoft;
      headPillIcon = Icons.person_off_outlined;
    } else if (!summary.headMemberValid) {
      headPillText = 'Head: Incomplete';
      headPillColor = _amber;
      headPillBg = _amberSoft;
      headPillIcon = Icons.warning_amber_rounded;
    } else if (!summary.headNameMatches) {
      headPillText = 'Head: Name mismatch';
      headPillColor = _amber;
      headPillBg = _amberSoft;
      headPillIcon = Icons.sync_problem_rounded;
    } else {
      headPillText = 'Head: Registered';
      headPillColor = _green;
      headPillBg = _greenSoft;
      headPillIcon = Icons.verified_user_outlined;
    }

    final remainingMetricLabel = overCount ? 'Over by' : 'Remaining';
    final remainingMetricValue = !hasExpected
        ? '—'
        : (overCount ? '${actual - expected}' : '${expected - actual}');

    return Container(
      margin: margin,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accentColor.withValues(alpha: 0.25)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0A000000),
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildHeaderRow(
            accentColor: accentColor,
            badgeBg: badgeBg,
            badgeText: badgeText,
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    value: barValue,
                    minHeight: 9,
                    backgroundColor: const Color(0xFFE5E7EB),
                    valueColor: AlwaysStoppedAnimation<Color>(accentColor),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Text(
                percentageText,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: hasExpected ? accentColor : _slate,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _MetricTile(
                  label: 'Expected',
                  value: hasExpected ? '$expected' : 'Not set',
                  color: hasExpected ? const Color(0xFF1A1C1E) : _slate,
                  bg: _slateSoft,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _MetricTile(
                  label: 'Registered',
                  value: hasExpected ? '$actual / $expected' : '$actual',
                  color: accentColor,
                  bg: badgeBg,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _MetricTile(
                  label: remainingMetricLabel,
                  value: remainingMetricValue,
                  color: overCount
                      ? _red
                      : (hasExpected && actual == expected
                            ? _green
                            : const Color(0xFF1A1C1E)),
                  bg: overCount ? _redSoft : _slateSoft,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: headPillBg,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(headPillIcon, size: 14, color: headPillColor),
                    const SizedBox(width: 5),
                    Text(
                      headPillText,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: headPillColor,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: summary.isComplete ? _greenSoft : _slateSoft,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  summary.isComplete
                      ? 'Overall: Complete'
                      : 'Overall: Incomplete',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: summary.isComplete ? _green : _slate,
                  ),
                ),
              ),
              Text(
                hasExpected
                    ? 'Count includes Household Head'
                    : (householdStatus == 'approved'
                          ? 'Legacy household without expected count'
                          : 'Expected count needed'),
                style: TextStyle(
                  fontSize: 11.5,
                  color: Colors.grey.shade700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            statusHeadline,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.35,
              color: Colors.grey.shade800,
            ),
          ),
          if (onAddHead != null || onAddMember != null || onReconcileCount != null) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (onAddHead != null)
                  FilledButton.icon(
                    onPressed: onAddHead,
                    icon: const Icon(Icons.person_add_alt_1_rounded, size: 17),
                    label: const Text('Add Household Head'),
                    style: FilledButton.styleFrom(
                      backgroundColor: _amber,
                      foregroundColor: Colors.white,
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                if (onAddMember != null)
                  OutlinedButton.icon(
                    onPressed: onAddMember,
                    icon: const Icon(Icons.group_add_outlined, size: 17),
                    label: const Text('Add Family Member'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: _green,
                      side: const BorderSide(color: _green),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                if (onReconcileCount != null)
                  OutlinedButton.icon(
                    onPressed: onReconcileCount,
                    icon: const Icon(Icons.pin_outlined, size: 17),
                    label: const Text('Reconcile Expected Count'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: _amber,
                      side: const BorderSide(color: _amber),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _MetricTile extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  final Color bg;

  const _MetricTile({
    required this.label,
    required this.value,
    required this.color,
    required this.bg,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w500,
              color: Colors.grey.shade700,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}
