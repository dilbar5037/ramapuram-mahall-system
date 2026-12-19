import 'package:flutter/foundation.dart';

import 'household_print_stub.dart'
    if (dart.library.js_interop) 'household_print_web.dart';

/// Builds a self-contained A4-formatted HTML directory report for filtered
/// Households or Members results and triggers the browser print / PDF dialog.
class UniversalSearchPrintService {
  UniversalSearchPrintService._();

  /// Visible for testing: intercepts generated A4 HTML without opening a real
  /// browser print dialog.
  @visibleForTesting
  static Future<bool> Function(String html)? testPrintOverride;

  /// Escapes HTML special characters so user-supplied values cannot inject markup.
  static String escapeHtml(String raw) {
    return raw
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&#39;');
  }

  static String _text(Object? value, {String fallback = '—'}) {
    if (value == null) return fallback;
    final trimmed = value.toString().trim();
    return trimmed.isEmpty ? fallback : trimmed;
  }

  static String _formatDateTime(DateTime dt) {
    final local = dt.toLocal();
    final d = local.day.toString().padLeft(2, '0');
    final m = local.month.toString().padLeft(2, '0');
    final y = local.year.toString().padLeft(4, '0');
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    return '$d/$m/$y $hh:$mm';
  }

  static String _statusLabel(Object? rawStatus) {
    final s = rawStatus?.toString().trim().toLowerCase() ?? '';
    return switch (s) {
      'approved' => 'Approved',
      'pending' => 'Pending',
      'draft' => 'Incomplete',
      'unclaimed' => 'Unclaimed',
      'archived' => 'Archived',
      _ => s.isEmpty ? '—' : s,
    };
  }

  static String _healthWelfareTags(Map<String, dynamic> m) {
    final tags = <String>[];
    if (m['is_bedridden'] == true) tags.add('Bedridden');
    if (m['has_cancer'] == true) tags.add('Cancer');
    if (m['has_kidney_disease'] == true) tags.add('Kidney Disease');
    if (m['has_disability_over_40_percent'] == true) tags.add('Disability >40%');
    if (m['has_other_health_condition'] == true) {
      final detail = m['other_health_condition_details']?.toString().trim() ?? '';
      tags.add(detail.isNotEmpty ? 'Other Health: $detail' : 'Other Health');
    }
    final legacy = m['disease']?.toString().trim() ?? '';
    if (legacy.isNotEmpty) tags.add('Legacy: $legacy');
    if (m['is_orphan_under_18'] == true) tags.add('Orphan <18');
    if (m['interested_in_blood_donation'] == true) tags.add('Blood Donor');
    if (m['wants_competitive_exam_training'] == true) tags.add('Exam Training');
    final bg = m['blood_group']?.toString().trim() ?? '';
    if (bg.isNotEmpty) tags.add('Blood: $bg');
    return tags.isEmpty ? '—' : tags.join(', ');
  }

  /// Generates a clean, printable A4 directory report HTML document.
  ///
  /// Internal identifiers (`id`, `house_id`, `pin`, tokens) are never printed.
  static String buildA4ListHtml({
    required String viewMode,
    required List<Map<String, dynamic>> items,
    required int totalHouses,
    required int totalMembers,
    required List<String> activeFilterLabels,
    bool truncated = false,
    DateTime? printedAt,
  }) {
    final isMembers = viewMode == 'members';
    final now = printedAt ?? DateTime.now();
    final printedText = _formatDateTime(now);
    final modeLabel = isMembers ? 'Members' : 'Households';

    final filterBadgesHtml = activeFilterLabels.isEmpty
        ? '<span class="filter-none">No filters applied</span>'
        : activeFilterLabels
              .map((label) => '<span class="chip">${escapeHtml(label)}</span>')
              .join(' ');

    final tableHeaderHtml = isMembers
        ? '<tr>'
              '<th class="num">#</th>'
              '<th>Name</th>'
              '<th>Relation</th>'
              '<th>Age / Gender</th>'
              '<th>House No &amp; Name</th>'
              '<th>Ward</th>'
              '<th>Education / Occupation</th>'
              '<th>Health &amp; Welfare Tags</th>'
              '<th>Phone</th>'
              '</tr>'
        : '<tr>'
              '<th class="num">#</th>'
              '<th>House No</th>'
              '<th>House Name</th>'
              '<th>Head Name</th>'
              '<th>Ward / Locality</th>'
              '<th>House Type</th>'
              '<th>Ration Card</th>'
              '<th>Phone</th>'
              '<th class="num">Members</th>'
              '<th>Status</th>'
              '</tr>';

    final rowsBuffer = StringBuffer();
    if (items.isEmpty) {
      final colSpan = isMembers ? 9 : 10;
      rowsBuffer.write(
        '<tr><td colspan="$colSpan" class="empty-cell">No matching records found.</td></tr>',
      );
    } else if (isMembers) {
      for (var i = 0; i < items.length; i++) {
        final m = items[i];
        final effAge = m['effective_age'] ?? m['age'];
        final ageGenderParts = [
          if (effAge != null && effAge.toString().trim().isNotEmpty)
            '$effAge yrs',
          if (_text(m['gender'], fallback: '').isNotEmpty) _text(m['gender']),
        ];
        final houseParts = [
          _text(m['mahall_house_number'], fallback: ''),
          _text(m['house_name'], fallback: ''),
        ].where((p) => p.isNotEmpty).join(' — ');

        final eduBase = _text(m['education'], fallback: '');
        final eduDet = _text(m['education_details'], fallback: '');
        final eduStat = _text(m['education_status'], fallback: '');
        final eduParts = [
          if (eduBase.isNotEmpty)
            eduDet.isNotEmpty ? '$eduBase ($eduDet)' : eduBase
          else if (eduDet.isNotEmpty)
            eduDet,
          if (eduStat.isNotEmpty) eduStat,
        ].join(' · ');

        final occBase = _text(m['occupation'], fallback: '');
        final occDet = _text(m['occupation_details'], fallback: '');
        final occText = occBase.isNotEmpty
            ? (occDet.isNotEmpty ? '$occBase ($occDet)' : occBase)
            : occDet;

        final eduOcc = [
          if (eduParts.isNotEmpty) 'Edu: $eduParts',
          if (occText.isNotEmpty) 'Occ: $occText',
        ].join(' / ');

        rowsBuffer.write('<tr>');
        rowsBuffer.write('<td class="num">${i + 1}</td>');
        rowsBuffer.write('<td>${escapeHtml(_text(m['full_name']))}</td>');
        rowsBuffer.write('<td>${escapeHtml(_text(m['relation']))}</td>');
        rowsBuffer.write(
          '<td>${escapeHtml(ageGenderParts.isEmpty ? '—' : ageGenderParts.join(' · '))}</td>',
        );
        rowsBuffer.write(
          '<td>${escapeHtml(houseParts.isEmpty ? '—' : houseParts)}</td>',
        );
        rowsBuffer.write(
          '<td>${escapeHtml(_text(m['mahall_ward_number']))}</td>',
        );
        rowsBuffer.write(
          '<td>${escapeHtml(eduOcc.isEmpty ? '—' : eduOcc)}</td>',
        );
        rowsBuffer.write('<td>${escapeHtml(_healthWelfareTags(m))}</td>');
        rowsBuffer.write('<td>${escapeHtml(_text(m['phone_number']))}</td>');
        rowsBuffer.write('</tr>');
      }
    } else {
      for (var i = 0; i < items.length; i++) {
        final h = items[i];
        final ward = _text(h['mahall_ward_number'], fallback: '');
        final loc = _text(h['locality'], fallback: '');
        final wardLoc = [
          if (ward.isNotEmpty) 'Ward $ward',
          if (loc.isNotEmpty) loc,
        ].join(' / ');

        rowsBuffer.write('<tr>');
        rowsBuffer.write('<td class="num">${i + 1}</td>');
        rowsBuffer.write(
          '<td>${escapeHtml(_text(h['mahall_house_number']))}</td>',
        );
        rowsBuffer.write('<td>${escapeHtml(_text(h['house_name']))}</td>');
        rowsBuffer.write('<td>${escapeHtml(_text(h['head_name']))}</td>');
        rowsBuffer.write(
          '<td>${escapeHtml(wardLoc.isEmpty ? '—' : wardLoc)}</td>',
        );
        rowsBuffer.write('<td>${escapeHtml(_text(h['house_type']))}</td>');
        rowsBuffer.write(
          '<td>${escapeHtml(_text(h['ration_card_type']))}</td>',
        );
        rowsBuffer.write('<td>${escapeHtml(_text(h['phone_number']))}</td>');
        rowsBuffer.write(
          '<td class="num">${escapeHtml(_text(h['actual_member_count'], fallback: '0'))}</td>',
        );
        rowsBuffer.write('<td>${escapeHtml(_statusLabel(h['status']))}</td>');
        rowsBuffer.write('</tr>');
      }
    }

    final truncationNote = truncated
        ? '<p class="trunc-note">Note: Showing the first ${items.length} matching records in this printout.</p>'
        : '';

    return '''<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <title>Ramapuram Mahall — Filtered Directory Report ($modeLabel)</title>
  <style>
    @page {
      size: A4 portrait;
      margin: 12mm;
    }
    * {
      box-sizing: border-box;
    }
    body {
      margin: 0;
      padding: 0;
      color: #111827;
      background: #ffffff;
      font-family: "Noto Sans Malayalam", "Nirmala UI", "Inter", system-ui, -apple-system, sans-serif;
      font-size: 9px;
      line-height: 1.35;
    }
    .header {
      display: flex;
      justify-content: space-between;
      align-items: flex-start;
      gap: 10px;
      padding-bottom: 8px;
      margin-bottom: 8px;
      border-bottom: 2px solid #2E7D32;
    }
    .header h1 {
      margin: 0;
      font-size: 14px;
      font-weight: 700;
      color: #1B5E20;
    }
    .header .subtitle {
      margin: 2px 0 0 0;
      font-size: 10px;
      color: #374151;
      font-weight: 600;
    }
    .header-meta {
      text-align: right;
      font-size: 8.5px;
      color: #4B5563;
      white-space: nowrap;
    }
    .counts {
      margin: 0 0 6px 0;
      font-size: 9.5px;
      font-weight: 700;
      color: #1B5E20;
    }
    .filters {
      margin-bottom: 8px;
      font-size: 8.5px;
      color: #374151;
    }
    .chip {
      display: inline-block;
      margin: 1px 3px 1px 0;
      padding: 1px 6px;
      border-radius: 10px;
      background: #E8F5E9;
      border: 1px solid #A5D6A7;
      color: #1B5E20;
      font-weight: 600;
      font-size: 8px;
    }
    .filter-none {
      color: #6B7280;
      font-style: italic;
    }
    .trunc-note {
      margin: 0 0 6px 0;
      padding: 4px 8px;
      background: #FFFBEB;
      border: 1px solid #FDE68A;
      color: #92400E;
      border-radius: 4px;
      font-size: 8.5px;
    }
    table {
      width: 100%;
      border-collapse: collapse;
      table-layout: auto;
    }
    thead {
      display: table-header-group;
    }
    tr {
      page-break-inside: avoid;
      break-inside: avoid;
    }
    th, td {
      border: 1px solid #D1D5DB;
      padding: 3.5px 5px;
      text-align: left;
      vertical-align: top;
      word-break: break-word;
      font-size: 8px;
    }
    th {
      background: #F3F7F3;
      color: #1F2937;
      font-weight: 700;
    }
    .num {
      text-align: right;
      white-space: nowrap;
      width: 24px;
    }
    .empty-cell {
      text-align: center;
      color: #6B7280;
      padding: 12px;
    }
    @media print {
      body {
        margin: 0;
        background: #ffffff;
      }
    }
  </style>
</head>
<body>
  <header class="header">
    <div>
      <h1>Ramapuram Mahall — Filtered Directory Report</h1>
      <p class="subtitle">View: ${escapeHtml(modeLabel)}</p>
    </div>
    <div class="header-meta">
      Printed: ${escapeHtml(printedText)}
    </div>
  </header>

  <p class="counts">$totalHouses Households &middot; $totalMembers Members</p>
  <div class="filters"><strong>Active Filters:</strong> $filterBadgesHtml</div>
  $truncationNote

  <table>
    <thead>$tableHeaderHtml</thead>
    <tbody>${rowsBuffer.toString()}</tbody>
  </table>
</body>
</html>''';
  }

  /// Generates the A4 HTML directory report and invokes printing via the
  /// platform driver (or [onPrintHtml] / [testPrintOverride] in tests).
  static Future<bool> printFilteredList({
    required String viewMode,
    required List<Map<String, dynamic>> items,
    required int totalHouses,
    required int totalMembers,
    required List<String> activeFilterLabels,
    bool truncated = false,
    DateTime? printedAt,
    Future<bool> Function(String html)? onPrintHtml,
  }) async {
    final html = buildA4ListHtml(
      viewMode: viewMode,
      items: items,
      totalHouses: totalHouses,
      totalMembers: totalMembers,
      activeFilterLabels: activeFilterLabels,
      truncated: truncated,
      printedAt: printedAt,
    );
    final handler = onPrintHtml ?? testPrintOverride ?? triggerBrowserPrintHtml;
    return handler(html);
  }
}
