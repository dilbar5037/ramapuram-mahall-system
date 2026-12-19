import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web_app/staff_household_management_page.dart';
import 'package:web_app/staff_universal_search_page.dart';
import 'package:web_app/universal_search_print_service.dart';

void main() {
  tearDown(() {
    UniversalSearchPrintService.testPrintOverride = null;
    StaffHouseholdManagementPage.testApiHandler = null;
  });

  const sampleHouseUuid = '11111111-1111-4111-8111-111111111111';
  const sampleMemberUuid = '22222222-2222-4222-8222-222222222222';

  Map<String, dynamic> sampleHouse({
    String id = sampleHouseUuid,
    String number = '101',
    String name = 'Baitul Noor',
    String head = 'Abdul <Rahman>',
  }) => {
    'id': id,
    'mahall_house_number': number,
    'status': 'approved',
    'is_approved': true,
    'house_name': name,
    'head_name': head,
    'mahall_ward_number': '1',
    'locality': 'Naranath',
    'phone_number': '9876543210',
    'house_type': 'Rented',
    'ration_card_type': 'Blue (APL)',
    'actual_member_count': 3,
    'matching_member_count': 1,
    'pin': '999999', // must never print
  };

  Map<String, dynamic> sampleMember({
    String id = sampleMemberUuid,
    String name = 'Fathima',
  }) => {
    'id': id,
    'house_id': sampleHouseUuid,
    'full_name': name,
    'relation': 'Head',
    'gender': 'Female',
    'age': 38,
    'effective_age': 38,
    'education': 'Degree',
    'education_details': 'B.Sc',
    'education_status': 'Completed / Passed Out',
    'occupation': 'Government',
    'occupation_details': 'Clerk',
    'blood_group': 'O+',
    'has_kidney_disease': true,
    'mahall_house_number': '101',
    'house_status': 'approved',
    'house_is_approved': true,
    'house_name': 'Baitul Noor',
    'head_name': name,
    'mahall_ward_number': '1',
    'locality': 'Naranath',
    'phone_number': '9876543210',
  };

  testWidgets(
    'Households view applies Rented & Blue (APL) presets with exact payload and has no overflow at 360px',
    (tester) async {
      final calls = <Map<String, dynamic>>[];

      await tester.pumpWidget(
        MaterialApp(
          home: StaffUniversalSearchPage(
            isAdmin: true,
            searchFetcher: (filters) async {
              calls.add(Map<String, dynamic>.from(filters));
              return {
                'view_mode': filters['view_mode'] ?? 'households',
                'total_houses': 1,
                'total_members': 3,
                'total_count': 1,
                'has_more': false,
                'items': [sampleHouse()],
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final rentedPreset = find.byKey(const ValueKey('us_preset_rented'));
      await tester.ensureVisible(rentedPreset);
      await tester.pumpAndSettle();
      await tester.tap(rentedPreset);
      await tester.pumpAndSettle();

      final blueCardPreset = find.byKey(
        const ValueKey('us_preset_card_Blue (APL)'),
      );
      await tester.ensureVisible(blueCardPreset);
      await tester.pumpAndSettle();
      await tester.tap(blueCardPreset);
      await tester.pumpAndSettle();

      expect(calls.last['view_mode'], 'households');
      expect(calls.last['status_scope'], 'all_active');
      expect(calls.last['house_type'], 'Rented');
      expect(calls.last['ration_card_type'], 'Blue (APL)');
      expect(find.text('House 101'), findsOneWidget);
      expect(find.text('Showing 1 of 1 households'), findsOneWidget);

      // Verify zero overflow on narrow 360x800 screen
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Member presets & Education/Occupation filters send exact payload and preserve filters across view toggle',
    (tester) async {
      // Use a taller viewport so the lazy ListView keeps both the top view
      // switcher and the expanded filter panel mounted during interactions.
      tester.view.physicalSize = const Size(1000, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final calls = <Map<String, dynamic>>[];

      await tester.pumpWidget(
        MaterialApp(
          home: StaffUniversalSearchPage(
            isAdmin: false,
            searchFetcher: (filters) async {
              calls.add(Map<String, dynamic>.from(filters));
              return {
                'view_mode': filters['view_mode'] ?? 'households',
                'total_houses': 1,
                'total_members': 1,
                'total_count': 1,
                'has_more': false,
                'items': (filters['view_mode'] == 'members')
                    ? [sampleMember()]
                    : [sampleHouse()],
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tap Kidney Disease & Household Heads presets (auto-switches to members view)
      final kidneyPreset = find.byKey(const ValueKey('us_preset_kidney'));
      await tester.ensureVisible(kidneyPreset);
      await tester.pumpAndSettle();
      await tester.tap(kidneyPreset);
      await tester.pumpAndSettle();

      final headsPreset = find.byKey(const ValueKey('us_preset_heads'));
      await tester.ensureVisible(headsPreset);
      await tester.pumpAndSettle();
      await tester.tap(headsPreset);
      await tester.pumpAndSettle();

      // Expand filter panel and select Education=Degree, Occupation=Government
      final filtersToggle = find.byKey(const ValueKey('us_filters_toggle'));
      await tester.ensureVisible(filtersToggle);
      await tester.pumpAndSettle();
      await tester.tap(filtersToggle);
      await tester.pumpAndSettle();

      final eduDropdown = find.byKey(const ValueKey('us_filter_education'));
      await tester.ensureVisible(eduDropdown);
      await tester.pumpAndSettle();
      await tester.tap(eduDropdown);
      await tester.pumpAndSettle();
      final degreeItem = find.text('Degree').last;
      await tester.ensureVisible(degreeItem);
      await tester.pumpAndSettle();
      await tester.tap(degreeItem);
      await tester.pumpAndSettle();

      final occDropdown = find.byKey(const ValueKey('us_filter_occupation'));
      await tester.ensureVisible(occDropdown);
      await tester.pumpAndSettle();
      await tester.tap(occDropdown);
      await tester.pumpAndSettle();
      final govtItem = find.text('Government').last;
      await tester.ensureVisible(govtItem);
      await tester.pumpAndSettle();
      await tester.tap(govtItem);
      await tester.pumpAndSettle();

      expect(calls.last['view_mode'], 'members');
      expect(calls.last['has_kidney_disease'], true);
      expect(calls.last['relation'], 'Head');
      expect(calls.last['education'], 'Degree');
      expect(calls.last['occupation'], 'Government');

      // Switch back to Households view -> all active cross-filters remain intact!
      final householdsTab = find.byKey(const ValueKey('us_view_households'));
      await tester.ensureVisible(householdsTab);
      await tester.pumpAndSettle();
      await tester.tap(householdsTab);
      await tester.pumpAndSettle();

      expect(calls.last['view_mode'], 'households');
      expect(calls.last['has_kidney_disease'], true);
      expect(calls.last['relation'], 'Head');
      expect(calls.last['education'], 'Degree');
      expect(calls.last['occupation'], 'Government');
    },
  );

  testWidgets(
    'Print List works for both Admin and Committee and outputs escaped A4 HTML without secrets',
    (tester) async {
      String? capturedHtml;
      UniversalSearchPrintService.testPrintOverride = (html) async {
        capturedHtml = html;
        return true;
      };

      for (final isAdmin in [true, false]) {
        capturedHtml = null;
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('print-test-$isAdmin'),
            home: StaffUniversalSearchPage(
              isAdmin: isAdmin,
              searchFetcher: (filters) async => {
                'view_mode': 'households',
                'total_houses': 1,
                'total_members': 3,
                'total_count': 1,
                'has_more': false,
                'items': [sampleHouse()],
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        final printBtn = find.byKey(const ValueKey('us_print_list_button'));
        expect(printBtn, findsOneWidget);
        await tester.tap(printBtn);
        await tester.pumpAndSettle();

        expect(capturedHtml, isNotNull);
        expect(capturedHtml, contains('@page'));
        expect(capturedHtml, contains('size: A4 portrait'));
        expect(
          capturedHtml,
          contains('Ramapuram Mahall — Filtered Directory Report'),
        );
        expect(capturedHtml, contains('Abdul &lt;Rahman&gt;'));
        expect(capturedHtml!.contains('<Rahman>'), isFalse);
        expect(capturedHtml!.contains('999999'), isFalse); // pin
        expect(capturedHtml!.contains(sampleHouseUuid), isFalse);
      }
    },
  );

  testWidgets(
    'Tapping a result opens Household Detail page and Load More appends next page',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final offsets = <int>[];
      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'get_household') {
          return {
            'household': sampleHouse(),
            'details': {
              'id': 'det-1',
              'head_name': 'Abdul Rahman',
              'house_name': 'Baitul Noor',
              'phone_number': '9876543210',
              'row_version': 1,
            },
            'members': const [],
            'completeness': const {},
          };
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffUniversalSearchPage(
            isAdmin: false,
            searchFetcher: (filters) async {
              final offset = filters['offset'] as int;
              offsets.add(offset);
              if (offset == 0) {
                return {
                  'view_mode': 'households',
                  'total_houses': 2,
                  'total_members': 4,
                  'total_count': 2,
                  'has_more': true,
                  'items': [
                    sampleHouse(id: sampleHouseUuid, number: '101'),
                  ],
                };
              }
              return {
                'view_mode': 'households',
                'total_houses': 2,
                'total_members': 4,
                'total_count': 2,
                'has_more': false,
                'items': [
                  sampleHouse(
                    id: '33333333-3333-4333-8333-333333333333',
                    number: '102',
                    name: 'Green Villa',
                    head: 'Faisal',
                  ),
                ],
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('House 101'), findsOneWidget);
      expect(find.text('House 102'), findsNothing);

      final loadMore = find.byKey(const ValueKey('us_load_more_button'));
      await tester.ensureVisible(loadMore);
      await tester.pumpAndSettle();
      await tester.tap(loadMore);
      await tester.pumpAndSettle();

      expect(offsets, [0, 1]);
      expect(find.text('House 101'), findsOneWidget);
      expect(find.text('House 102'), findsOneWidget);
      expect(find.byKey(const ValueKey('us_load_more_button')), findsNothing);

      // Tap result -> opens StaffHouseholdManagementPage detail screen
      final card101 = find.text('House 101');
      await tester.ensureVisible(card101);
      await tester.pumpAndSettle();
      await tester.tap(card101);
      await tester.pumpAndSettle();

      expect(find.text('Household 101'), findsOneWidget);
      expect(find.text('HOUSEHOLD DETAILS'), findsOneWidget);
    },
  );
}
