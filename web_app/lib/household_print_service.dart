import 'package:flutter/foundation.dart';

import 'household_print_stub.dart'
    if (dart.library.js_interop) 'household_print_web.dart';

/// Builds a self-contained A4-formatted HTML sheet for Committee household
/// review and triggers the browser print / "Save as PDF" dialog.
class HouseholdPrintService {
  HouseholdPrintService._();

  /// Visible for testing: intercepts generated A4 HTML without opening a real
  /// browser print dialog.
  @visibleForTesting
  static Future<bool> Function(String html)? testPrintOverride;

  /// Escapes HTML special characters so user-supplied text cannot inject markup.
  static String escapeHtml(String raw) {
    return raw
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&#39;');
  }

  static String _textOrFallback(
    Object? value, {
    String fallback = 'Not provided',
  }) {
    if (value == null) return fallback;
    final trimmed = value.toString().trim();
    return trimmed.isEmpty ? fallback : trimmed;
  }

  static String _boolLabel(
    Object? value, {
    String nullLabel = 'Not answered',
  }) {
    if (value == true) return 'Yes';
    if (value == false) return 'No';
    return nullLabel;
  }

  static String _formatDate(Object? rawDate) {
    if (rawDate == null) return '';
    final trimmed = rawDate.toString().trim();
    if (trimmed.isEmpty) return '';
    final parsed = DateTime.tryParse(trimmed);
    if (parsed == null) return trimmed;
    final d = parsed.day.toString().padLeft(2, '0');
    final m = parsed.month.toString().padLeft(2, '0');
    final y = parsed.year.toString().padLeft(4, '0');
    return '$d/$m/$y';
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

  static String _resolveDobAndAge(Map<String, dynamic> member, DateTime now) {
    final dobRaw = member['date_of_birth']?.toString().trim() ?? '';
    final formattedDob = _formatDate(dobRaw);
    int? age;
    if (dobRaw.isNotEmpty) {
      final parsed = DateTime.tryParse(dobRaw);
      if (parsed != null) {
        age = now.year - parsed.year;
        if (now.month < parsed.month ||
            (now.month == parsed.month && now.day < parsed.day)) {
          age--;
        }
      }
    }
    if (age == null) {
      final rawAge = member['age'];
      if (rawAge is int) {
        age = rawAge;
      } else if (rawAge != null) {
        age = int.tryParse(rawAge.toString().trim());
      }
    }
    if (formattedDob.isNotEmpty && age != null) {
      return '$formattedDob ($age yrs)';
    }
    if (formattedDob.isNotEmpty) return formattedDob;
    if (age != null) return '$age yrs';
    return 'Not provided';
  }

  static String _statusLabel(Map<String, dynamic> household) {
    final status = household['status']?.toString().trim().toLowerCase() ?? '';
    return switch (status) {
      'approved' => 'Approved',
      'pending' => 'Pending Review',
      'draft' => 'Incomplete',
      'unclaimed' => 'Unclaimed',
      'archived' => 'Archived',
      _ => status.isEmpty ? 'Unknown' : status,
    };
  }

  static bool _isHeadMember(Map<String, dynamic> member) {
    return (member['relation']?.toString().trim().toLowerCase() ?? '') ==
        'head';
  }

  static String _cell(String label, String value) {
    return '<div class="field">'
        '<div class="label">${escapeHtml(label)}</div>'
        '<div class="value">${escapeHtml(value)}</div>'
        '</div>';
  }

  static String _tableRow(
    String label1,
    String value1,
    String label2,
    String value2,
  ) {
    return '<tr>'
        '<th class="k">${escapeHtml(label1)}</th>'
        '<td class="v">${escapeHtml(value1)}</td>'
        '<th class="k">${escapeHtml(label2)}</th>'
        '<td class="v">${escapeHtml(value2)}</td>'
        '</tr>';
  }

  /// Generates a clean, self-contained A4 portrait HTML document containing
  /// House Details and full Family Member details (Head first).
  ///
  /// Internal/system fields (`id`, `house_id`, `row_version`, `updated_at`,
  /// `created_at`, `pin`, auth user IDs) are never included.
  static String buildA4Html({
    required Map<String, dynamic> household,
    required Map<String, dynamic>? details,
    required List<Map<String, dynamic>> members,
    DateTime? printedAt,
  }) {
    final now = printedAt ?? DateTime.now();
    final houseNumber = _textOrFallback(
      household['mahall_house_number'] ?? details?['mahall_house_number'],
      fallback: '—',
    );
    final statusText = _statusLabel(household);
    final printedText = _formatDateTime(now);

    final d = details ?? const <String, dynamic>{};
    final ward = _textOrFallback(
      d['mahall_ward_number'] ?? household['mahall_ward_number'],
    );
    final locality = _textOrFallback(d['locality'] ?? household['locality']);

    final orderedMembers = [
      ...members.where(_isHeadMember),
      ...members.where((m) => !_isHeadMember(m)),
    ];

    final membersBuffer = StringBuffer();
    if (orderedMembers.isEmpty) {
      membersBuffer.write(
        '<div class="empty-note">No family members are recorded for this household.</div>',
      );
    } else {
      for (var i = 0; i < orderedMembers.length; i++) {
        final m = orderedMembers[i];
        final isHead = _isHeadMember(m);
        final fullName = _textOrFallback(m['full_name'], fallback: 'Unnamed Member');
        final relation = _textOrFallback(m['relation']);
        final maritalStatus = m['marital_status']?.toString().trim() ?? '';
        final showUnmarriedAfter30 =
            const {'single', 'divorced', 'widowed'}.contains(
              maritalStatus.toLowerCase(),
            ) ||
            (m['unmarried_after_30']?.toString().trim().isNotEmpty ?? false);

        final eduStatusRaw = m['education_status']?.toString().trim() ?? '';
        final isStudying = eduStatusRaw.toLowerCase() == 'currently studying';
        final occupationText = isStudying
            ? 'Student (Currently Studying)'
            : _textOrFallback(m['occupation']);
        final occupationDetails = m['occupation_details']?.toString().trim() ?? '';
        final eduDetails = m['education_details']?.toString().trim() ?? '';
        final otherHealthDetails =
            m['other_health_condition_details']?.toString().trim() ?? '';
        final legacyDisease = m['disease']?.toString().trim() ?? '';
        final remarks = _textOrFallback(m['remarks']);

        membersBuffer.write('<section class="member-card">');
        membersBuffer.write('<div class="member-head">');
        membersBuffer.write(
          '<div class="member-title">'
          '<span class="idx">${i + 1}.</span> '
          '${escapeHtml(fullName)}'
          '</div>',
        );
        membersBuffer.write(
          '<span class="badge ${isHead ? 'badge-head' : 'badge-rel'}">'
          '${escapeHtml(isHead ? 'Household Head' : relation)}'
          '</span>',
        );
        membersBuffer.write('</div>');

        membersBuffer.write('<div class="grid">');
        membersBuffer.write(_cell('Relation', relation));
        membersBuffer.write(_cell('Gender', _textOrFallback(m['gender'])));
        membersBuffer.write(_cell('Date of Birth & Age', _resolveDobAndAge(m, now)));
        membersBuffer.write(_cell('Marital Status', _textOrFallback(m['marital_status'])));
        if (showUnmarriedAfter30) {
          membersBuffer.write(
            _cell('Unmarried After 30', _textOrFallback(m['unmarried_after_30'])),
          );
        }
        membersBuffer.write(_cell('Education', _textOrFallback(m['education'])));
        if (eduDetails.isNotEmpty) {
          membersBuffer.write(_cell('Education Details', eduDetails));
        }
        membersBuffer.write(_cell('Education Status', _textOrFallback(eduStatusRaw)));
        membersBuffer.write(
          _cell('Madrasa Education', _textOrFallback(m['madrasa_education'])),
        );
        membersBuffer.write(
          _cell(
            'Competitive Exam Training',
            _boolLabel(m['wants_competitive_exam_training']),
          ),
        );
        membersBuffer.write(_cell('Occupation', occupationText));
        if (!isStudying && occupationDetails.isNotEmpty) {
          membersBuffer.write(_cell('Occupation Details', occupationDetails));
        }
        membersBuffer.write(_cell('Blood Group', _textOrFallback(m['blood_group'])));
        membersBuffer.write(
          _cell(
            'Blood Donation Interest',
            _boolLabel(m['interested_in_blood_donation']),
          ),
        );
        membersBuffer.write(
          _cell('Orphan (under 18)', _boolLabel(m['is_orphan_under_18'])),
        );
        membersBuffer.write('</div>');

        membersBuffer.write('<div class="sub-heading">Health Conditions</div>');
        membersBuffer.write('<div class="grid health-grid">');
        membersBuffer.write(_cell('Bedridden', _boolLabel(m['is_bedridden'])));
        membersBuffer.write(_cell('Cancer', _boolLabel(m['has_cancer'])));
        membersBuffer.write(
          _cell('Kidney Disease', _boolLabel(m['has_kidney_disease'])),
        );
        membersBuffer.write(
          _cell(
            'Disability > 40%',
            _boolLabel(m['has_disability_over_40_percent']),
          ),
        );
        membersBuffer.write(
          _cell(
            'Other Health Condition',
            _boolLabel(m['has_other_health_condition']),
          ),
        );
        if (m['has_other_health_condition'] == true &&
            otherHealthDetails.isNotEmpty) {
          membersBuffer.write(
            _cell('Other Condition Details', otherHealthDetails),
          );
        }
        if (legacyDisease.isNotEmpty) {
          membersBuffer.write(_cell('Legacy Health Note', legacyDisease));
        }
        membersBuffer.write('</div>');

        membersBuffer.write(
          '<div class="remarks">'
          '<span class="label">Remarks:</span> '
          '<span class="value">${escapeHtml(remarks)}</span>'
          '</div>',
        );
        membersBuffer.write('</section>');
      }
    }

    return '''<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <title>Ramapuram Mahall — House ${escapeHtml(houseNumber)}</title>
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
      font-size: 11px;
      line-height: 1.4;
    }
    .header {
      display: flex;
      justify-content: space-between;
      align-items: flex-start;
      gap: 12px;
      padding-bottom: 10px;
      margin-bottom: 12px;
      border-bottom: 2px solid #2E7D32;
    }
    .header h1 {
      margin: 0;
      font-size: 17px;
      font-weight: 700;
      color: #1B5E20;
    }
    .header .subtitle {
      margin: 3px 0 0 0;
      font-size: 12px;
      color: #374151;
      font-weight: 600;
    }
    .header-meta {
      text-align: right;
      font-size: 10px;
      color: #4B5563;
    }
    .status-pill {
      display: inline-block;
      margin-bottom: 4px;
      padding: 2px 9px;
      border-radius: 12px;
      font-size: 10px;
      font-weight: 700;
      color: #1B5E20;
      background: #E8F5E9;
      border: 1px solid #A5D6A7;
    }
    h2.section-title {
      margin: 12px 0 6px 0;
      font-size: 12.5px;
      font-weight: 700;
      color: #1B5E20;
      text-transform: uppercase;
      letter-spacing: 0.4px;
    }
    table.details {
      width: 100%;
      border-collapse: collapse;
      margin-bottom: 12px;
    }
    table.details th.k,
    table.details td.v {
      border: 1px solid #D1D5DB;
      padding: 5px 8px;
      vertical-align: top;
      text-align: left;
      font-size: 10.5px;
    }
    table.details th.k {
      width: 18%;
      background: #F3F7F3;
      color: #374151;
      font-weight: 600;
    }
    table.details td.v {
      width: 32%;
      color: #111827;
    }
    .member-card {
      border: 1px solid #D1D5DB;
      border-radius: 6px;
      padding: 8px 10px;
      margin-bottom: 9px;
      page-break-inside: avoid;
      break-inside: avoid;
    }
    .member-head {
      display: flex;
      justify-content: space-between;
      align-items: center;
      gap: 8px;
      padding-bottom: 5px;
      margin-bottom: 6px;
      border-bottom: 1px solid #E5E7EB;
    }
    .member-title {
      font-size: 12px;
      font-weight: 700;
      color: #111827;
    }
    .idx {
      color: #2E7D32;
    }
    .badge {
      padding: 2px 8px;
      border-radius: 10px;
      font-size: 9.5px;
      font-weight: 700;
      white-space: nowrap;
    }
    .badge-head {
      background: #E8F5E9;
      color: #1B5E20;
      border: 1px solid #A5D6A7;
    }
    .badge-rel {
      background: #F3F4F6;
      color: #374151;
      border: 1px solid #D1D5DB;
    }
    .grid {
      display: grid;
      grid-template-columns: repeat(3, minmax(0, 1fr));
      gap: 5px 10px;
    }
    .health-grid {
      grid-template-columns: repeat(3, minmax(0, 1fr));
      background: #F9FAFB;
      border: 1px solid #E5E7EB;
      border-radius: 4px;
      padding: 5px 8px;
    }
    .field .label {
      font-size: 9px;
      font-weight: 600;
      color: #6B7280;
      text-transform: uppercase;
      letter-spacing: 0.25px;
    }
    .field .value {
      font-size: 10.5px;
      color: #111827;
      word-break: break-word;
    }
    .sub-heading {
      margin: 7px 0 4px 0;
      font-size: 9.5px;
      font-weight: 700;
      color: #1B5E20;
      text-transform: uppercase;
      letter-spacing: 0.3px;
    }
    .remarks {
      margin-top: 6px;
      padding-top: 5px;
      border-top: 1px dashed #E5E7EB;
      font-size: 10px;
      color: #374151;
    }
    .remarks .label {
      font-weight: 700;
      color: #4B5563;
    }
    .empty-note {
      padding: 12px;
      border: 1px dashed #D1D5DB;
      border-radius: 6px;
      color: #6B7280;
      text-align: center;
      font-size: 11px;
    }
    @media print {
      body {
        margin: 0;
        background: #ffffff;
      }
      .no-print {
        display: none !important;
      }
    }
  </style>
</head>
<body>
  <header class="header">
    <div>
      <h1>Ramapuram Mahall — Household Record</h1>
      <p class="subtitle">Mahall House No: ${escapeHtml(houseNumber)}</p>
    </div>
    <div class="header-meta">
      <div class="status-pill">${escapeHtml(statusText)}</div><br>
      Printed: ${escapeHtml(printedText)}
    </div>
  </header>

  <h2 class="section-title">House Details</h2>
  <table class="details">
    <tbody>
      ${_tableRow('Mahall House No', houseNumber, 'House Name', _textOrFallback(d['house_name']))}
      ${_tableRow('Head of Family', _textOrFallback(d['head_name']), "Father's Name", _textOrFallback(d['father_name']))}
      ${_tableRow('Father Alive', _boolLabel(d['father_alive'], nullLabel: 'Not provided'), 'Status', statusText)}
      ${_tableRow('Ward Number', ward, 'Locality', locality)}
      ${_tableRow('Phone Number', _textOrFallback(d['phone_number']), 'WhatsApp Number', _textOrFallback(d['whatsapp_number']))}
      ${_tableRow('House Type', _textOrFallback(d['house_type']), 'Ration Card Type', _textOrFallback(d['ration_card_type']))}
      ${_tableRow('Expected Members', _textOrFallback(d['expected_member_count']), 'Recorded Members', '${orderedMembers.length}')}
    </tbody>
  </table>

  <h2 class="section-title">Family Members (${orderedMembers.length})</h2>
  ${membersBuffer.toString()}
</body>
</html>''';
  }

  /// Generates the A4 HTML sheet and invokes printing via the platform driver
  /// (or [onPrintHtml] / [testPrintOverride] in tests).
  static Future<bool> printHousehold({
    required Map<String, dynamic> household,
    required Map<String, dynamic>? details,
    required List<Map<String, dynamic>> members,
    DateTime? printedAt,
    Future<bool> Function(String html)? onPrintHtml,
  }) async {
    final html = buildA4Html(
      household: household,
      details: details,
      members: members,
      printedAt: printedAt,
    );
    final handler = onPrintHtml ?? testPrintOverride ?? triggerBrowserPrintHtml;
    return handler(html);
  }
}
