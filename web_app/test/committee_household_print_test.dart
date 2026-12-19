import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web_app/household_print_service.dart';
import 'package:web_app/staff_household_management_page.dart';

void main() {
  tearDown(() {
    StaffHouseholdManagementPage.testApiHandler = null;
    StaffHouseholdManagementPage.testCurrentTimeProvider = null;
    HouseholdPrintService.testPrintOverride = null;
  });

  const sampleHouseUuid = '11111111-1111-4111-8111-111111111111';
  const sampleMemberUuid = '22222222-2222-4222-8222-222222222222';
  const sampleDetailsUuid = '33333333-3333-4333-8333-333333333333';

  Map<String, dynamic> sampleHouseholdResponse() => {
    'household': {
      'id': sampleHouseUuid,
      'mahall_house_number': 'M-101',
      'status': 'approved',
      'is_approved': true,
      'mahall_ward_number': '2',
      'locality': 'Konganpara',
      'pin': '999999', // must never appear in print sheet
    },
    'details': {
      'id': sampleDetailsUuid,
      'house_id': sampleHouseUuid,
      'mahall_house_number': 'M-101',
      'head_name': 'Abdul <Rahman> & Sons',
      'father_name': 'Koya',
      'father_alive': false,
      'house_name': 'Baitul "Noor"',
      'mahall_ward_number': '2',
      'locality': 'Konganpara',
      'phone_number': '9876543210',
      'whatsapp_number': '9876543211',
      'house_type': 'Terrace',
      'ration_card_type': 'White (NPHH)',
      'expected_member_count': 2,
      'row_version': 42,
      'updated_at': '2026-12-19T08:00:00Z',
    },
    'members': [
      {
        'id': sampleMemberUuid,
        'house_id': sampleHouseUuid,
        'full_name': 'Fathima',
        'gender': 'Female',
        'date_of_birth': '2004-05-10',
        'age': 22,
        'relation': 'Daughter',
        'marital_status': 'Single',
        'unmarried_after_30': 'No',
        'education': 'B.Sc',
        'education_details': 'Physics Final Year',
        'education_status': 'Completed / Passed Out',
        'occupation': 'Private',
        'occupation_details': 'Lab Assistant',
        'madrasa_education': '10th',
        'wants_competitive_exam_training': true,
        'is_bedridden': false,
        'has_cancer': false,
        'has_kidney_disease': false,
        'has_disability_over_40_percent': false,
        'has_other_health_condition': true,
        'other_health_condition_details': 'Asthma <mild>',
        'disease': 'Legacy note check',
        'is_orphan_under_18': false,
        'blood_group': 'O+',
        'interested_in_blood_donation': true,
        'remarks': "Needs follow-up 'Q4' & check",
        'row_version': 7,
      },
      {
        'id': '44444444-4444-4444-8444-444444444444',
        'house_id': sampleHouseUuid,
        'full_name': 'Abdul <Rahman> & Sons',
        'gender': 'Male',
        'date_of_birth': '1970-01-01',
        'age': 56,
        'relation': 'Head',
        'marital_status': 'Married',
        'education': 'SSLC',
        'occupation': 'Business',
        'row_version': 9,
      },
    ],
    'completeness': {
      'expected_member_count': 2,
      'actual_member_count': 2,
      'head_member_count': 1,
      'has_head_member': true,
      'head_member_valid': true,
      'head_name_matches': true,
      'all_members_entered': true,
      'members_valid': true,
      'incomplete_member_count': 0,
      'household_complete': true,
      'is_complete': true,
    },
  };

  testWidgets(
    'Committee sees Print inside household detail and does NOT see Export Data on household list',
    (tester) async {
      StaffHouseholdManagementPage.testCurrentTimeProvider = () =>
          DateTime(2026, 12, 19, 10, 30);
      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'list_households') {
          return {
            'households': [sampleHouseholdResponse()['household']],
            'total': 1,
          };
        }
        if (action == 'get_household') {
          return sampleHouseholdResponse();
        }
        return {};
      };

      String? capturedHtml;
      HouseholdPrintService.testPrintOverride = (html) async {
        capturedHtml = html;
        return true;
      };

      // 1. Household list hides Export Data and has no Print button
      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage(
            isAdmin: false,
            initialStatusFilter: 'all',
            onStatusChanged: () async {},
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byTooltip('Export Data'), findsNothing);
      expect(find.text('Export Data'), findsNothing);
      expect(
        find.byKey(const ValueKey('committee_print_household_button')),
        findsNothing,
      );

      // 2. Open household detail -> Print button visible and triggers print HTML
      await tester.tap(find.text('Household M-101'));
      await tester.pumpAndSettle();

      final printBtn = find.byKey(
        const ValueKey('committee_print_household_button'),
      );
      expect(printBtn, findsOneWidget);
      expect(find.text('Print'), findsOneWidget);

      await tester.tap(printBtn);
      await tester.pumpAndSettle();

      expect(capturedHtml, isNotNull);
      expect(capturedHtml, contains('Ramapuram Mahall — Household Record'));
      expect(capturedHtml, contains('M-101'));
    },
  );

  testWidgets(
    'Admin does NOT see Print inside household detail and DOES see Export Data on household list',
    (tester) async {
      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'list_households') {
          return {
            'households': [sampleHouseholdResponse()['household']],
            'total': 1,
          };
        }
        if (action == 'get_household') {
          return sampleHouseholdResponse();
        }
        return {};
      };

      // 1. Admin sees Export Data on household list
      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage(
            isAdmin: true,
            initialStatusFilter: 'all',
            onStatusChanged: () async {},
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byTooltip('Export Data'), findsOneWidget);
      expect(find.text('Export Data'), findsOneWidget);

      // 2. Open household detail -> Print button is hidden for Admin
      await tester.tap(find.text('Household M-101'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('committee_print_household_button')),
        findsNothing,
      );
      expect(find.text('Print'), findsNothing);
    },
  );

  test(
    'buildA4Html renders A4 layout, full house & member details, escapes HTML, orders Head first, and excludes internal/sensitive fields',
    () {
      final resp = sampleHouseholdResponse();
      final html = HouseholdPrintService.buildA4Html(
        household: Map<String, dynamic>.from(resp['household'] as Map),
        details: Map<String, dynamic>.from(resp['details'] as Map),
        members: (resp['members'] as List)
            .map((m) => Map<String, dynamic>.from(m as Map))
            .toList(),
        printedAt: DateTime(2026, 12, 19, 14, 15),
      );

      // A4 page rule & header
      expect(html, contains('@page'));
      expect(html, contains('size: A4 portrait'));
      expect(html, contains('Ramapuram Mahall — Household Record'));
      expect(html, contains('M-101'));
      expect(html, contains('Approved'));
      expect(html, contains('19/12/2026 14:15'));

      // House details
      expect(html, contains('Konganpara'));
      expect(html, contains('9876543210'));
      expect(html, contains('9876543211'));
      expect(html, contains('Terrace'));
      expect(html, contains('White (NPHH)'));

      // Head ordered before Daughter
      final headIdx = html.indexOf('Household Head');
      final daughterIdx = html.indexOf('Fathima');
      expect(headIdx, greaterThan(-1));
      expect(daughterIdx, greaterThan(headIdx));

      // Full member details including health, education/occupation details, remarks
      expect(html, contains('Physics Final Year'));
      expect(html, contains('Completed / Passed Out'));
      expect(html, contains('Lab Assistant'));
      expect(html, contains('Competitive Exam Training'));
      expect(html, contains('Unmarried After 30'));
      expect(html, contains('O+'));
      expect(html, contains('Legacy note check'));

      // HTML escaping for special characters
      expect(html, contains('Abdul &lt;Rahman&gt; &amp; Sons'));
      expect(html, contains('Baitul &quot;Noor&quot;'));
      expect(html, contains('Asthma &lt;mild&gt;'));
      expect(html, contains('Needs follow-up &#39;Q4&#39; &amp; check'));
      expect(html.contains('<Rahman>'), isFalse);
      expect(html.contains('<mild>'), isFalse);

      // Internal/sensitive fields strictly excluded
      expect(html.contains('999999'), isFalse); // pin
      expect(html.contains('row_version'), isFalse);
      expect(html.contains(sampleHouseUuid), isFalse);
      expect(html.contains(sampleMemberUuid), isFalse);
      expect(html.contains(sampleDetailsUuid), isFalse);
    },
  );
}
