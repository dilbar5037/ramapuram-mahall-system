import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web_app/staff_activity_log_page.dart';
import 'package:web_app/staff_login_page.dart';

void main() {
  tearDown(() {
    StaffDashboardPage.testSummaryHandler = null;
  });

  List<Map<String, dynamic>> sampleActors() => [
        {
          'id': 'cm-1',
          'user_id': '11111111-1111-4111-8111-111111111111',
          'name': 'Amina Rahman',
          'role': 'committee',
          'is_active': true,
        },
        {
          'id': 'cm-2',
          'user_id': '22222222-2222-4222-8222-222222222222',
          'name': 'Faisal Kareem',
          'role': 'admin',
          'is_active': false,
        },
      ];

  Map<String, dynamic> sampleLog({
    required String id,
    String actorName = 'Amina Rahman',
    String actorRole = 'committee',
    String category = 'member',
    String summary = 'Transferred Household Head for House M-101',
    String targetLabel = 'House M-101',
    Map<String, dynamic>? metadata,
  }) => {
    'id': id,
    'actor_user_id': '11111111-1111-4111-8111-111111111111',
    'actor_name': actorName,
    'actor_role': actorRole,
    'category': category,
    'action': 'transfer_household_head',
    'summary': summary,
    'target_type': 'house',
    'target_id': 'house-1',
    'target_label': targetLabel,
    'metadata': metadata ??
        {
          'changed_fields': ['full_name', 'occupation'],
          'house_number': 'M-101',
        },
    'created_at': '2026-12-19T08:30:00Z',
  };

  testWidgets(
    'Admin sees Activity Log navigation item while non-Admin does not',
    (tester) async {
      StaffDashboardPage.testSummaryHandler = () async => {
        'summary': {
          'total_households': 10,
          'pending_households': 2,
          'approved_households': 8,
          'total_members': 34,
          'committee_accounts': 3,
        },
      };

      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // Admin view
      await tester.pumpWidget(
        const MaterialApp(
          home: StaffDashboardPage(
            profile: StaffProfile(name: 'Faisal', role: 'admin'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('staff_activity_log_nav')),
        findsOneWidget,
      );
      expect(find.text('Activity Log'), findsOneWidget);
      expect(find.text('Track committee actions'), findsOneWidget);

      // Non-Admin Committee Member view
      await tester.pumpWidget(
        const MaterialApp(
          home: StaffDashboardPage(
            profile: StaffProfile(name: 'Amina', role: 'committee'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('staff_activity_log_nav')),
        findsNothing,
      );
      expect(find.text('Activity Log'), findsNothing);
      expect(find.text('Track committee actions'), findsNothing);
    },
  );

  testWidgets(
    'Initial render displays actor, role badge, category, summary, target, and staff dropdown entries',
    (tester) async {
      final calls = <(String, Map<String, dynamic>)>[];

      await tester.pumpWidget(
        MaterialApp(
          home: StaffActivityLogPage(
            apiCaller: (action, values) async {
              calls.add((action, values));
              return {
                'logs': [sampleLog(id: 'log-1')],
                'total_count': 1,
                'has_more': false,
                'actors': sampleActors(),
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(calls, hasLength(1));
      expect(calls.first.$1, 'list_committee_activity_logs');
      expect(calls.first.$2['offset'], 0);
      expect(calls.first.$2['category'], 'all');
      expect(calls.first.$2['actor_role'], 'all');

      expect(find.text('Amina Rahman'), findsOneWidget);
      expect(find.text('Committee'), findsOneWidget);
      expect(find.text('Members & Head'), findsWidgets);
      expect(
        find.text('Transferred Household Head for House M-101'),
        findsOneWidget,
      );
      expect(find.text('House M-101'), findsOneWidget);
      expect(find.text('Updated: Full Name, Occupation'), findsOneWidget);

      // Verify staff dropdown is populated from actors (including Inactive label).
      final actorDropdown = find.byKey(const ValueKey('activity_log_actor_filter'));
      await tester.ensureVisible(actorDropdown);
      await tester.pumpAndSettle();
      await tester.tap(actorDropdown);
      await tester.pumpAndSettle();

      expect(find.text('All staff').last, findsOneWidget);
      expect(find.text('Amina Rahman').last, findsOneWidget);
      expect(find.text('Faisal Kareem (Inactive)').last, findsOneWidget);
    },
  );

  testWidgets(
    'Filtering and search send exact payload with offset 0',
    (tester) async {
      final calls = <(String, Map<String, dynamic>)>[];

      await tester.pumpWidget(
        MaterialApp(
          home: StaffActivityLogPage(
            apiCaller: (action, values) async {
              calls.add((action, Map<String, dynamic>.from(values)));
              return {
                'logs': [sampleLog(id: 'log-1')],
                'total_count': 1,
                'has_more': false,
                'actors': sampleActors(),
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Category chip
      final accountChip = find.byKey(const ValueKey('activity_log_category_account'));
      await tester.ensureVisible(accountChip);
      await tester.pumpAndSettle();
      await tester.tap(accountChip);
      await tester.pumpAndSettle();

      expect(calls.last.$1, 'list_committee_activity_logs');
      expect(calls.last.$2['category'], 'account');
      expect(calls.last.$2['actor_role'], 'all');
      expect(calls.last.$2['offset'], 0);

      // 2. Role filter dropdown
      final roleDropdown = find.byKey(const ValueKey('activity_log_role_filter'));
      await tester.ensureVisible(roleDropdown);
      await tester.pumpAndSettle();
      await tester.tap(roleDropdown);
      await tester.pumpAndSettle();

      final adminOption = find.text('Admin only').last;
      await tester.ensureVisible(adminOption);
      await tester.pumpAndSettle();
      await tester.tap(adminOption);
      await tester.pumpAndSettle();

      expect(calls.last.$2['category'], 'account');
      expect(calls.last.$2['actor_role'], 'admin');
      expect(calls.last.$2['offset'], 0);

      // 3. Staff member dropdown
      final actorDropdown = find.byKey(const ValueKey('activity_log_actor_filter'));
      await tester.ensureVisible(actorDropdown);
      await tester.pumpAndSettle();
      await tester.tap(actorDropdown);
      await tester.pumpAndSettle();

      final actorOption = find.text('Faisal Kareem (Inactive)').last;
      await tester.ensureVisible(actorOption);
      await tester.pumpAndSettle();
      await tester.tap(actorOption);
      await tester.pumpAndSettle();

      expect(calls.last.$2['category'], 'account');
      expect(calls.last.$2['actor_role'], 'admin');
      expect(
        calls.last.$2['actor_user_id'],
        '22222222-2222-4222-8222-222222222222',
      );
      expect(calls.last.$2['offset'], 0);

      // 4. Search field submit
      final searchField = find.byKey(const ValueKey('activity_log_search_field'));
      await tester.ensureVisible(searchField);
      await tester.pumpAndSettle();
      await tester.enterText(searchField, 'M-101');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();

      expect(calls.last.$2['category'], 'account');
      expect(calls.last.$2['actor_role'], 'admin');
      expect(
        calls.last.$2['actor_user_id'],
        '22222222-2222-4222-8222-222222222222',
      );
      expect(calls.last.$2['search'], 'M-101');
      expect(calls.last.$2['offset'], 0);
    },
  );

  testWidgets(
    'Load more sends offset equal to loaded count and appends without duplicates',
    (tester) async {
      // Use a taller viewport so the lazy ListView builds all cards at once,
      // allowing assertions to verify deduplication across the full loaded list.
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final calls = <Map<String, dynamic>>[];

      await tester.pumpWidget(
        MaterialApp(
          home: StaffActivityLogPage(
            apiCaller: (action, values) async {
              calls.add(Map<String, dynamic>.from(values));
              final offset = values['offset'] as int;
              if (offset == 0) {
                return {
                  'logs': [
                    sampleLog(id: 'log-1', summary: 'First action'),
                    sampleLog(id: 'log-2', summary: 'Second action'),
                  ],
                  'total_count': 3,
                  'has_more': true,
                  'actors': sampleActors(),
                };
              }
              return {
                'logs': [
                  // Duplicate id that must be deduplicated
                  sampleLog(id: 'log-2', summary: 'Second action'),
                  sampleLog(id: 'log-3', summary: 'Third action'),
                ],
                'total_count': 3,
                'has_more': false,
                'actors': sampleActors(),
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('First action'), findsOneWidget);
      expect(find.text('Second action'), findsOneWidget);
      expect(find.text('Third action'), findsNothing);

      final loadMoreButton = find.byKey(
        const ValueKey('activity_log_load_more_button'),
      );
      await tester.ensureVisible(loadMoreButton);
      await tester.pumpAndSettle();
      await tester.tap(loadMoreButton);
      await tester.pumpAndSettle();

      expect(calls, hasLength(2));
      expect(calls[0]['offset'], 0);
      expect(calls[1]['offset'], 2);

      expect(find.text('First action'), findsOneWidget);
      expect(find.text('Second action'), findsOneWidget);
      expect(find.text('Third action'), findsOneWidget);
      expect(find.byKey(const ValueKey('activity_log_load_more_button')), findsNothing);
    },
  );

  testWidgets(
    'Failed API call shows friendly error and Retry reloads logs cleanly',
    (tester) async {
      var attempt = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: StaffActivityLogPage(
            apiCaller: (action, values) async {
              attempt++;
              if (attempt == 1) {
                throw Exception('Temporary network issue.');
              }
              return {
                'logs': [sampleLog(id: 'log-9', summary: 'Recovered log entry')],
                'total_count': 1,
                'has_more': false,
                'actors': sampleActors(),
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Temporary network issue.'), findsOneWidget);
      final retryButton = find.byKey(
        const ValueKey('activity_log_retry_button'),
      );
      expect(retryButton, findsOneWidget);

      await tester.ensureVisible(retryButton);
      await tester.pumpAndSettle();
      await tester.tap(retryButton);
      await tester.pumpAndSettle();

      expect(attempt, 2);
      expect(find.text('Recovered log entry'), findsOneWidget);
      expect(find.text('Temporary network issue.'), findsNothing);
    },
  );
}
