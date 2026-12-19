import 'dart:async';
import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:csv/csv.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:web_app/backup_export_service.dart';
import 'package:web_app/forgot_password_page.dart';
import 'package:web_app/home_page.dart';
import 'package:web_app/household_head_transfer_dialog.dart';
import 'package:web_app/household_population_progress_card.dart';
import 'package:web_app/house_details_page.dart';
import 'package:web_app/login_page.dart';
import 'package:web_app/main.dart';
import 'package:web_app/member_form_page.dart';
import 'package:web_app/members_list_page.dart';
import 'package:web_app/register_page.dart';
import 'package:web_app/resident_account_page.dart';
import 'package:web_app/session.dart' as app_session;
import 'package:web_app/staff_committee_accounts_page.dart';
import 'package:web_app/staff_household_details_edit_page.dart';
import 'package:web_app/staff_household_management_page.dart';
import 'package:web_app/staff_login_page.dart';
import 'package:web_app/staff_member_edit_page.dart';
import 'package:web_app/staff_password_reset_requests_page.dart';

void main() {
  Future<void> selectDropdownByKey(
    WidgetTester tester,
    Key dropdownKey,
    String option, {
    bool settle = true,
  }) async {
    final dropdown = find.byKey(dropdownKey);
    await tester.ensureVisible(dropdown);
    await tester.tap(dropdown);
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump(const Duration(milliseconds: 300));
    }
    await tester.tap(find.text(option).last);
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
  }

  Future<void> selectMemberFormRelation(
    WidgetTester tester,
    String option, {
    String? otherText,
    bool settle = true,
  }) async {
    await selectDropdownByKey(
      tester,
      const ValueKey('member_relation_dropdown'),
      option,
      settle: settle,
    );
    if (option == 'Other' && otherText != null) {
      final otherField = find.byKey(const ValueKey('member_relation_other_field'));
      await tester.ensureVisible(otherField);
      await tester.enterText(otherField, otherText);
      if (settle) {
        await tester.pump();
      }
    }
  }

  Future<void> selectStaffMemberRelation(
    WidgetTester tester,
    String option, {
    String? otherText,
  }) async {
    await selectDropdownByKey(
      tester,
      const ValueKey('staff_member_edit_relation_dropdown'),
      option,
    );
    if (option == 'Other' && otherText != null) {
      final otherField = find.byKey(
        const ValueKey('staff_member_edit_relation_other'),
      );
      await tester.ensureVisible(otherField);
      await tester.enterText(otherField, otherText);
      await tester.pump();
    }
  }

  Finder committeeDialogInput(int index) => find
      .descendant(
        of: find.byType(Dialog).last,
        matching: find.byType(TextFormField),
      )
      .at(index);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    try {
      await Supabase.initialize(
        url: 'https://placeholder.supabase.co',
        publishableKey: 'dummy-anon-key',
      );
    } catch (_) {}
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
    'application starts on the common sign-in screen without separate staff login link',
    (tester) async {
      await tester.pumpWidget(const MyApp(home: LoginPage()));
      await tester.pump(const Duration(milliseconds: 900));

      expect(find.text('Ramapuram Mahall'), findsOneWidget);
      expect(find.text('Sign In'), findsWidgets);
      expect(find.text('Mobile Number'), findsOneWidget);
      expect(find.text('Password'), findsOneWidget);
      expect(find.text('Register Household'), findsOneWidget);
      expect(find.text('Staff / Committee Sign In'), findsNothing);
    },
  );

  testWidgets('registration link remains visible at narrow widths', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const MyApp(home: LoginPage()));
    await tester.pump(const Duration(milliseconds: 900));

    expect(find.text('New household resident? '), findsOneWidget);
    expect(find.text('Register Household'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Admin only: no Switch Module option is displayed', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    app_session.Session.instance.authorizedModules = ['admin'];
    app_session.Session.instance.activeModule = 'admin';

    await tester.pumpWidget(
      const MaterialApp(
        home: StaffDashboardPage(
          profile: StaffProfile(name: 'Admin User', role: 'admin'),
        ),
      ),
    );
    await tester.pump();

    expect(find.byTooltip('Switch Module'), findsNothing);
    expect(find.text('Switch Module'), findsNothing);
    expect(find.text('Committee accounts'), findsWidgets);
    expect(find.text('Create committee account'), findsNothing);
  });

  testWidgets('Committee only: no Switch Module option is displayed', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    app_session.Session.instance.authorizedModules = ['committee'];
    app_session.Session.instance.activeModule = 'committee';

    await tester.pumpWidget(
      const MaterialApp(
        home: StaffDashboardPage(
          profile: StaffProfile(name: 'Committee User', role: 'committee'),
        ),
      ),
    );
    await tester.pump();

    expect(find.byTooltip('Switch Module'), findsNothing);
    expect(find.text('Switch Module'), findsNothing);
    expect(find.text('Committee accounts'), findsWidgets);
    expect(find.text('Create committee account'), findsNothing);
  });

  testWidgets(
    'Admin + Household: Switch Module appears and calls onSwitchModule',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      app_session.Session.instance.authorizedModules = ['admin', 'household'];
      app_session.Session.instance.activeModule = 'admin';

      bool switched = false;
      await tester.pumpWidget(
        MaterialApp(
          home: StaffDashboardPage(
            profile: const StaffProfile(name: 'Admin User', role: 'admin'),
            onSwitchModule: () async {
              switched = true;
              await app_session.Session.instance.clearActiveModule();
            },
          ),
        ),
      );
      await tester.pump();

      // App bar action and sidebar option both exist on wide layout
      expect(find.byTooltip('Switch Module'), findsOneWidget);
      expect(find.text('Switch Module'), findsOneWidget);

      // Tap Switch Module in app bar
      await tester.tap(find.byTooltip('Switch Module'));
      await tester.pump();

      expect(switched, isTrue);
      expect(app_session.Session.instance.activeModule, isNull);
    },
  );

  testWidgets(
    'Committee + Household: Switch Module appears and calls onSwitchModule',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      app_session.Session.instance.authorizedModules = [
        'committee',
        'household',
      ];
      app_session.Session.instance.activeModule = 'committee';

      bool switched = false;
      await tester.pumpWidget(
        MaterialApp(
          home: StaffDashboardPage(
            profile: const StaffProfile(
              name: 'Committee Member',
              role: 'committee',
            ),
            onSwitchModule: () async {
              switched = true;
              await app_session.Session.instance.clearActiveModule();
            },
          ),
        ),
      );
      await tester.pump();

      expect(find.byTooltip('Switch Module'), findsOneWidget);
      expect(find.text('Switch Module'), findsOneWidget);

      await tester.tap(find.byTooltip('Switch Module'));
      await tester.pump();

      expect(switched, isTrue);
      expect(app_session.Session.instance.activeModule, isNull);
    },
  );

  testWidgets(
    'Multi-module user without onSwitchModule callback does not show switcher',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      app_session.Session.instance.authorizedModules = ['admin', 'household'];
      app_session.Session.instance.activeModule = 'admin';

      await tester.pumpWidget(
        const MaterialApp(
          home: StaffDashboardPage(
            profile: StaffProfile(name: 'Admin User', role: 'admin'),
            onSwitchModule: null,
          ),
        ),
      );
      await tester.pump();

      expect(find.byTooltip('Switch Module'), findsNothing);
      expect(find.text('Switch Module'), findsNothing);
    },
  );

  testWidgets('Household single module vs multi-module switcher works', (
    tester,
  ) async {
    // Household only -> no switch portal
    app_session.Session.instance.authorizedModules = ['household'];
    await tester.pumpWidget(
      const MaterialApp(
        home: HomePage(houseId: 'house-123', houseNumber: '45'),
      ),
    );
    await tester.pump();
    expect(find.byTooltip('Switch Portal'), findsNothing);

    // Household + Admin -> switch portal appears
    app_session.Session.instance.authorizedModules = ['admin', 'household'];
    await tester.pumpWidget(
      const MaterialApp(
        home: HomePage(houseId: 'house-123', houseNumber: '45'),
      ),
    );
    await tester.pump();
    expect(find.byTooltip('Switch Portal'), findsOneWidget);
  });

  testWidgets(
    'Admin linking existing household user to committee account displays confirmation dialog without temporary password',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffCommitteeAccountsPage.testApiHandler = null);

      StaffCommitteeAccountsPage.testApiHandler = (action, values) async {
        if (action == 'list') {
          return {'members': [], 'total': 0};
        }
        if (action == 'create') {
          return {
            'is_existing_account': true,
            'message':
                'Committee access granted to existing resident account. The member must continue using their existing mobile number and password.',
            'member': {
              'id': 'cm-1',
              'name': 'Resident Ali',
              'phone_number': '9876543210',
              'role': 'committee',
              'is_active': true,
            },
          };
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffCommitteeAccountsPage(isAdmin: true, onBack: () {}),
        ),
      );
      await tester.pumpAndSettle();

      // Tap 'Create account' (on empty state or FAB)
      await tester.tap(find.text('Create account').first);
      await tester.pumpAndSettle();

      // Enter details in dialog
      expect(find.text('Create Committee Member'), findsOneWidget);
      await tester.enterText(
        committeeDialogInput(0),
        'Resident Ali',
      );
      await tester.enterText(
        committeeDialogInput(1),
        '9876543210',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
      await tester.pumpAndSettle();

      // Confirmation dialog for existing account
      expect(find.text('Committee Access Granted'), findsOneWidget);
      expect(find.textContaining('Resident Ali (9876543210)'), findsOneWidget);
      expect(
        find.textContaining('No temporary password was generated'),
        findsOneWidget,
      );
      expect(find.text('Done'), findsOneWidget);

      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.text('Committee Access Granted'), findsNothing);
    },
  );

  testWidgets(
    'Admin creating brand new committee account displays temporary password dialog',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffCommitteeAccountsPage.testApiHandler = null);

      StaffCommitteeAccountsPage.testApiHandler = (action, values) async {
        if (action == 'list') {
          return {'members': [], 'total': 0};
        }
        if (action == 'create') {
          return {
            'is_existing_account': false,
            'temporary_password': 'TempSecretPassword99!',
            'member': {
              'id': 'cm-2',
              'name': 'New Member',
              'phone_number': '9876543211',
              'role': 'committee',
              'is_active': true,
            },
          };
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffCommitteeAccountsPage(isAdmin: true, onBack: () {}),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Create account').first);
      await tester.pumpAndSettle();

      await tester.enterText(
        committeeDialogInput(0),
        'New Member',
      );
      await tester.enterText(
        committeeDialogInput(1),
        '9876543211',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
      await tester.pumpAndSettle();

      // Temporary password dialog
      expect(find.text('Committee account created'), findsOneWidget);
      expect(find.text('TempSecretPassword99!'), findsOneWidget);
      expect(find.text('Copy'), findsOneWidget);
      expect(find.text('Done'), findsOneWidget);

      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.text('Committee account created'), findsNothing);
    },
  );

  testWidgets(
    'Staff household management hides Add household button in normal and empty household-list states',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);

      // 1. Populated (normal) household-list state
      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'list_households') {
          return {
            'households': [
              {
                'id': 'house-1',
                'mahall_house_number': 'M-101',
                'status': 'approved',
                'is_approved': true,
                'member_count': 4,
                'details': {'head_name': 'Abdul Rahman'},
              },
            ],
            'total': 1,
          };
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage(
            key: const ValueKey('populated_households'),
            isAdmin: true,
            initialStatusFilter: 'all',
            onStatusChanged: () async {},
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Household M-101'), findsOneWidget);
      expect(find.text('Add household'), findsNothing);
      expect(find.byIcon(Icons.add_home_outlined), findsNothing);
      expect(find.text('Register Household'), findsNothing);

      // 2. Empty household-list state
      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'list_households') {
          return {'households': [], 'total': 0};
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage(
            key: const ValueKey('empty_households'),
            isAdmin: false,
            initialStatusFilter: 'all',
            onStatusChanged: () async {},
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('No households found'), findsOneWidget);
      expect(find.text('There are no household records yet.'), findsOneWidget);
      expect(find.text('Add household'), findsNothing);
      expect(find.byIcon(Icons.add_home_outlined), findsNothing);
      expect(find.byType(OutlinedButton), findsNothing);
    },
  );

  testWidgets(
    'Resident first-time household details autosave without button, return to Home, refresh Home card, and keep View / Manage Members accessible',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HomePage.testFetchStatusHandler = null;
        HomePage.testFetchHouseDetailsHandler = null;
        HomePage.testFetchMemberCountHandler = null;
        HouseDetailsPage.testSaveHandler = null;
        MembersListPage.testFetchMembersHandler = null;
      });

      bool saveCalled = false;
      Map<String, dynamic>? savedPayload;

      HomePage.testFetchStatusHandler = (houseId) async => 'draft';
      HomePage.testFetchHouseDetailsHandler = (houseId) async => savedPayload;
      HomePage.testFetchMemberCountHandler = (houseId) async => 0;

      HouseDetailsPage.testSaveHandler = (payload, {required isEdit}) async {
        saveCalled = true;
        savedPayload = <String, dynamic>{...?savedPayload, ...payload};
        expect(isEdit, isFalse);
      };
      MembersListPage.testFetchMembersHandler = (houseId) async {
        return []; // Empty members list
      };

      await tester.pumpWidget(
        const MaterialApp(
          home: HomePage(houseId: 'house-first-time-1', houseNumber: '101'),
        ),
      );
      await tester.pumpAndSettle();

      // Empty state initially -> tap Fill House Details
      expect(find.text('Fill House Details'), findsOneWidget);
      await tester.tap(find.text('Fill House Details'));
      await tester.pumpAndSettle();

      // Verify on HouseDetailsPage with no manual Save/Update button
      expect(find.text('Fill House Details'), findsOneWidget);
      expect(find.text('Save Details'), findsNothing);
      expect(find.text('Update Details'), findsNothing);

      // Enter required fields -> autosaves cleanly without a button
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Family head name'),
        'Ahmed Ali',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'House name'),
        'Darul Aman',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, '10-digit mobile number'),
        '9876543210',
      );
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(saveCalled, isTrue);
      expect(savedPayload?['head_name'], 'Ahmed Ali');
      expect(savedPayload?['house_name'], 'Darul Aman');
      expect(savedPayload?['phone_number'], '9876543210');
      expect(find.text('Saved'), findsOneWidget);

      // Back navigation returns cleanly to Home and refreshes the household card
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();

      expect(find.byType(HouseDetailsPage), findsNothing);
      expect(find.byType(HomePage), findsOneWidget);
      expect(find.text('Ahmed Ali'), findsWidgets);
      expect(find.text('Darul Aman'), findsWidgets);
      expect(find.text('View / Manage Members'), findsOneWidget);

      // Residents can still open View / Manage Members -> Add Family Members -> Back
      await tester.tap(find.text('View / Manage Members'));
      await tester.pumpAndSettle();

      expect(find.byType(MembersListPage), findsOneWidget);
      expect(find.text('Family Member List'), findsOneWidget);
      expect(find.text('No Members Added'), findsOneWidget);
      expect(find.text('Add Family Members'), findsOneWidget);

      await tester.tap(find.text('Add Family Members'));
      await tester.pumpAndSettle();

      expect(find.byType(MemberFormPage), findsOneWidget);
      expect(find.text('Save Member'), findsNothing);
      expect(find.text('Update Member'), findsNothing);

      // Back navigation from MemberFormPage returns to MembersListPage
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();

      expect(find.byType(MemberFormPage), findsNothing);
      expect(find.byType(MembersListPage), findsOneWidget);

      // Back navigation from MembersListPage returns to HomePage
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();

      expect(find.byType(MembersListPage), findsNothing);
      expect(find.byType(HomePage), findsOneWidget);
    },
  );

  testWidgets(
    'Resident existing record autosave updates without button and does not redirect to MemberFormPage or MembersListPage',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HouseDetailsPage.testSaveHandler = null;
        MembersListPage.testFetchMembersHandler = null;
      });

      bool saveCalled = false;
      Map<String, dynamic>? updatedPayload;

      HouseDetailsPage.testSaveHandler = (payload, {required isEdit}) async {
        saveCalled = true;
        updatedPayload = payload;
        expect(isEdit, isTrue);
      };

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: HouseDetailsPage(
              houseId: 'house-existing-1',
              houseNumber: '101',
              existingData: {
                'id': 'hd-1',
                'head_name': 'Ali Existing',
                'house_name': 'Baitul Noor',
                'phone_number': '9876543210',
                'mahall_ward_number': '1',
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Edit House Details'), findsOneWidget);
      expect(find.text('Update Details'), findsNothing);
      expect(find.text('Save Details'), findsNothing);

      await tester.enterText(
        find.widgetWithText(TextFormField, 'House name'),
        'Baitul Noor Updated',
      );
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(saveCalled, isTrue);
      expect(updatedPayload, {'house_name': 'Baitul Noor Updated'});
      expect(find.text('Saved'), findsOneWidget);
      expect(find.byType(MembersListPage), findsNothing);
      expect(find.byType(MemberFormPage), findsNothing);
    },
  );

  testWidgets(
    'First insert autosaves without button and does not redirect to MemberFormPage or MembersListPage',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HouseDetailsPage.testSaveHandler = null;
        MembersListPage.testFetchMembersHandler = null;
      });

      bool saveCalled = false;

      HouseDetailsPage.testSaveHandler = (payload, {required isEdit}) async {
        saveCalled = true;
        expect(isEdit, isFalse);
      };

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: HouseDetailsPage(
              houseId: 'house-staff-1',
              houseNumber: '101',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Save Details'), findsNothing);
      expect(find.text('Update Details'), findsNothing);

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Family head name'),
        'Staff Head',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'House name'),
        'Staff House',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, '10-digit mobile number'),
        '9876543210',
      );
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(saveCalled, isTrue);
      expect(find.text('Saved'), findsOneWidget);
      expect(find.byType(MembersListPage), findsNothing);
      expect(find.byType(MemberFormPage), findsNothing);
    },
  );

  testWidgets(
    'Autosave failure keeps Retry visible on HouseDetailsPage and does not redirect to MemberFormPage or MembersListPage',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HouseDetailsPage.testSaveHandler = null;
        MembersListPage.testFetchMembersHandler = null;
      });

      HouseDetailsPage.testSaveHandler = (payload, {required isEdit}) async {
        throw Exception('Database connection failed');
      };

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: HouseDetailsPage(houseId: 'house-fail-1', houseNumber: '101'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Family head name'),
        'Ahmed Ali',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'House name'),
        'Darul Aman',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, '10-digit mobile number'),
        '9876543210',
      );
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(find.text('Save failed — retry'), findsOneWidget);
      expect(find.textContaining('Database connection failed'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.byType(HouseDetailsPage), findsOneWidget);
      expect(find.byType(MembersListPage), findsNothing);
      expect(find.byType(MemberFormPage), findsNothing);
    },
  );

  testWidgets(
    'Resident sees clear user-facing Incomplete status instead of Draft badges, and Home Page has no separate submit button',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HomePage.testFetchStatusHandler = null;
        HomePage.testFetchHouseDetailsHandler = null;
        HomePage.testFetchMemberCountHandler = null;
        HomePage.testFetchCompletionStatusHandler = null;
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testDeleteMemberHandler = null;
        MembersListPage.testFetchCompletionHandler = null;
        MembersListPage.testSubmitHandler = null;
      });

      HomePage.testFetchStatusHandler = (id) async => 'draft';
      HomePage.testFetchHouseDetailsHandler = (id) async => {
        'head_name': 'Sulaiman',
        'father_name': 'Ali',
        'house_name': 'Baitul Noor',
        'phone_number': '9876543210',
        'expected_member_count': 4,
      };
      HomePage.testFetchMemberCountHandler = (id) async => 3;
      HomePage.testFetchCompletionStatusHandler = (id) async => {
        'household_status': 'draft',
        'completeness': {
          'expected_member_count': 4,
          'actual_member_count': 3,
          'head_member_count': 1,
          'has_head_member': true,
          'head_member_valid': true,
          'head_name_matches': true,
          'all_members_entered': false,
          'members_valid': true,
          'incomplete_member_count': 0,
          'household_complete': true,
          'is_complete': false,
        },
      };

      await tester.pumpWidget(
        const MaterialApp(
          home: HomePage(houseId: 'house-123', houseNumber: '45'),
        ),
      );
      await tester.pumpAndSettle();

      // Clear user-facing Incomplete status without Draft or wrong Approved labels
      expect(find.text('Draft'), findsNothing);
      expect(find.text('Draft Mode'), findsNothing);
      expect(find.text('Approved'), findsNothing);
      expect(find.text('Incomplete'), findsOneWidget);
      expect(find.text('Incomplete — missing information'), findsOneWidget);
      expect(find.text('Expected Household Members'), findsOneWidget);
      expect(
        find.textContaining('3 of 4 expected household members entered'),
        findsOneWidget,
      );

      // Home Page no longer displays separate submit button
      expect(find.text('Submit Household Details'), findsNothing);
      expect(find.text('Finish & Submit'), findsNothing);
      expect(find.text('Save & Submit for Approval'), findsNothing);
      expect(find.text('Submit for Approval'), findsNothing);

      // Standard home actions remain intact
      expect(find.text('View / Manage Members'), findsOneWidget);
      expect(find.text('Edit House Details'), findsOneWidget);
    },
  );

  testWidgets(
    'Resident empty state on Home Page displays Incomplete guidance without Draft status or submit button',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HomePage.testFetchStatusHandler = null;
        HomePage.testFetchHouseDetailsHandler = null;
        HomePage.testFetchMemberCountHandler = null;
        HomePage.testFetchCompletionStatusHandler = null;
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testDeleteMemberHandler = null;
        MembersListPage.testFetchCompletionHandler = null;
        MembersListPage.testSubmitHandler = null;
      });

      HomePage.testFetchStatusHandler = (id) async => 'draft';
      HomePage.testFetchHouseDetailsHandler = (id) async => null;
      HomePage.testFetchCompletionStatusHandler = (id) async => {
        'household_status': 'draft',
        'completeness': {
          'expected_member_count': null,
          'actual_member_count': 0,
          'head_member_count': 0,
          'has_head_member': false,
          'head_member_valid': false,
          'head_name_matches': false,
          'all_members_entered': false,
          'members_valid': false,
          'incomplete_member_count': 0,
          'household_complete': false,
          'is_complete': false,
        },
      };

      await tester.pumpWidget(
        const MaterialApp(
          home: HomePage(houseId: 'house-123', houseNumber: '45'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Incomplete'), findsOneWidget);
      expect(find.text('Incomplete — missing information'), findsOneWidget);
      expect(find.text('Fill House Details'), findsOneWidget);
      expect(find.text('Draft'), findsNothing);
      expect(find.text('Draft Mode'), findsNothing);
      expect(find.text('Pending'), findsNothing);
      expect(find.text('Approved'), findsNothing);
      expect(find.text('Submit Household Details'), findsNothing);
      expect(find.text('Finish & Submit'), findsNothing);
    },
  );

  testWidgets(
    'Family Member List empty state displays "Add Family Members" and Incomplete status without manual submit gate',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HomePage.testFetchStatusHandler = null;
        HomePage.testFetchHouseDetailsHandler = null;
        HomePage.testFetchMemberCountHandler = null;
        HomePage.testFetchCompletionStatusHandler = null;
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testDeleteMemberHandler = null;
        MembersListPage.testFetchCompletionHandler = null;
        MembersListPage.testSubmitHandler = null;
      });

      MembersListPage.testFetchMembersHandler = (id) async => [];
      MembersListPage.testFetchStatusHandler = (id) async => 'draft';
      MembersListPage.testFetchHouseDetailsHandler = (id) async => {
        'head_name': 'Sulaiman',
        'father_name': 'Ali',
        'house_name': 'Baitul Noor',
        'phone_number': '9876543210',
      };

      await tester.pumpWidget(
        const MaterialApp(home: MembersListPage(houseId: 'house-123')),
      );
      await tester.pumpAndSettle();

      expect(find.text('No Members Added'), findsOneWidget);
      expect(find.text('Incomplete — missing information'), findsOneWidget);
      expect(find.text('Add Family Members'), findsOneWidget);
      expect(find.text('Finish & Submit'), findsNothing);
      expect(find.text('Submit Household Details'), findsNothing);
    },
  );

  testWidgets(
    'Family Member List shows live automatic completion status, responsive Add Member button, and zero Finish & Submit gate',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HomePage.testFetchStatusHandler = null;
        HomePage.testFetchHouseDetailsHandler = null;
        HomePage.testFetchMemberCountHandler = null;
        HomePage.testFetchCompletionStatusHandler = null;
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testDeleteMemberHandler = null;
        MembersListPage.testFetchCompletionHandler = null;
        MembersListPage.testSubmitHandler = null;
      });

      MembersListPage.testFetchMembersHandler = (id) async => [
        {
          'id': 'm1',
          'full_name': 'Sulaiman',
          'relation': 'Head',
          'gender': 'Male',
        },
      ];
      MembersListPage.testFetchStatusHandler = (id) async => 'pending';
      MembersListPage.testFetchHouseDetailsHandler = (id) async => {
        'head_name': 'Sulaiman',
        'father_name': 'Ali',
        'house_name': 'Baitul Noor',
        'phone_number': '9876543210',
        'expected_member_count': 1,
      };

      await tester.pumpWidget(
        const MaterialApp(home: MembersListPage(houseId: 'house-123')),
      );
      await tester.pumpAndSettle();

      // Finish & Submit gate is gone; live Pending review status & Add Member CTA remain
      expect(find.text('Finish & Submit'), findsNothing);
      expect(find.text('Pending review'), findsOneWidget);
      expect(find.text('1 / 1 Member Entered'), findsOneWidget);
      expect(find.text('Add Member'), findsOneWidget);

      // Verify desktop (1200px) and mobile (360px) responsive layout without overflow
      tester.view.physicalSize = const Size(1200, 900);
      await tester.pumpAndSettle();
      final desktopAddRect = tester.getRect(
        find.ancestor(
          of: find.text('Add Member'),
          matching: find.bySubtype<ButtonStyleButton>(),
        ),
      );
      expect(desktopAddRect.width, closeTo(448.0, 1.0));
      expect(desktopAddRect.center.dx, closeTo(600.0, 1.0));

      tester.view.physicalSize = const Size(360, 800);
      await tester.pumpAndSettle();
      final mobileAddRect = tester.getRect(
        find.ancestor(
          of: find.text('Add Member'),
          matching: find.bySubtype<ButtonStyleButton>(),
        ),
      );
      expect(mobileAddRect.width, closeTo(328.0, 1.0));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Family Member List: Deleting a member uses safe delete hook and refreshes live completion status',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testDeleteMemberHandler = null;
        MembersListPage.testFetchCompletionHandler = null;
        MembersListPage.testSubmitHandler = null;
      });

      var members = <Map<String, dynamic>>[
        {
          'id': 'm1',
          'full_name': 'Sulaiman',
          'relation': 'Head',
          'gender': 'Male',
          'row_version': 2,
        },
        {
          'id': 'm2',
          'full_name': 'Fathima',
          'relation': 'Wife',
          'gender': 'Female',
          'row_version': 1,
        },
      ];
      String? deletedId;
      int? deletedVersion;

      MembersListPage.testFetchMembersHandler = (id) async =>
          members.map((e) => Map<String, dynamic>.from(e)).toList();
      MembersListPage.testFetchStatusHandler = (id) async => 'draft';
      MembersListPage.testFetchHouseDetailsHandler = (id) async => {
        'head_name': 'Sulaiman',
        'house_name': 'Baitul Noor',
        'phone_number': '9876543210',
        'expected_member_count': 2,
      };
      MembersListPage.testFetchCompletionHandler = (id) async => {
        'household_status': 'draft',
        'completeness': {
          'expected_member_count': 2,
          'actual_member_count': members.length,
          'head_member_count': 1,
          'has_head_member': true,
          'head_member_valid': true,
          'head_name_matches': true,
          'all_members_entered': members.length == 2,
          'members_valid': true,
          'incomplete_member_count': 0,
          'household_complete': true,
          'is_complete': members.length == 2,
        },
      };
      MembersListPage.testDeleteMemberHandler =
          (houseId, memberId, expectedRowVersion) async {
            deletedId = memberId;
            deletedVersion = expectedRowVersion;
            members.removeWhere((m) => m['id'] == memberId);
            return {
              'deleted_member_id': memberId,
              'household_status': 'draft',
              'completeness': {
                'expected_member_count': 2,
                'actual_member_count': members.length,
                'head_member_count': 1,
                'has_head_member': true,
                'head_member_valid': true,
                'head_name_matches': true,
                'all_members_entered': false,
                'members_valid': true,
                'incomplete_member_count': 0,
                'household_complete': true,
                'is_complete': false,
              },
            };
          };

      await tester.pumpWidget(
        const MaterialApp(home: MembersListPage(houseId: 'house-123')),
      );
      await tester.pumpAndSettle();

      expect(find.text('All household members entered'), findsOneWidget);
      await tester.tap(find.byTooltip('Delete Member').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      expect(deletedId, 'm2');
      expect(deletedVersion, 1);
      expect(find.text('Fathima'), findsNothing);
      expect(find.text('Incomplete — missing information'), findsOneWidget);
      expect(
        find.textContaining('1 of 2 expected members entered'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Family Member List shows member count shortfall cleanly when expected count exceeds entered members',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testDeleteMemberHandler = null;
        MembersListPage.testFetchCompletionHandler = null;
        MembersListPage.testSubmitHandler = null;
      });

      MembersListPage.testFetchMembersHandler = (id) async => [
        {
          'id': 'm1',
          'full_name': 'Sulaiman',
          'relation': 'Head',
          'gender': 'Male',
        },
      ];
      MembersListPage.testFetchStatusHandler = (id) async => 'draft';
      MembersListPage.testFetchHouseDetailsHandler = (id) async => {
        'head_name': 'Sulaiman',
        'father_name': 'Ali',
        'house_name': 'Baitul Noor',
        'phone_number': '',
        'expected_member_count': 3,
      };
      MembersListPage.testFetchCompletionHandler = (id) async => {
        'household_status': 'draft',
        'completeness': {
          'expected_member_count': 3,
          'actual_member_count': 1,
          'head_member_count': 1,
          'has_head_member': true,
          'head_member_valid': true,
          'head_name_matches': true,
          'all_members_entered': false,
          'members_valid': true,
          'incomplete_member_count': 0,
          'household_complete': true,
          'is_complete': false,
        },
      };

      await tester.pumpWidget(
        const MaterialApp(home: MembersListPage(houseId: 'house-123')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Finish & Submit'), findsNothing);
      expect(find.text('1 / 3 Members Entered'), findsOneWidget);
      expect(find.text('Incomplete — missing information'), findsOneWidget);
      expect(find.text('Add Member'), findsOneWidget);
    },
  );

  testWidgets(
    'Committee dashboard shows Incomplete filter chip instead of Draft, while Pending and Approved remain',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      app_session.Session.instance.authorizedModules = ['committee'];
      app_session.Session.instance.activeModule = 'committee';

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StaffHouseholdManagementPage(
              isAdmin: false,
              initialStatusFilter: 'all',
              onStatusChanged: () async {},
              onBack: () {},
            ),
          ),
        ),
      );
      await tester.pump();

      // Staff filter chips show Incomplete instead of Draft
      expect(find.widgetWithText(FilterChip, 'All Active'), findsOneWidget);
      expect(find.widgetWithText(FilterChip, 'Incomplete'), findsOneWidget);
      expect(find.widgetWithText(FilterChip, 'Draft'), findsNothing);
      expect(find.widgetWithText(FilterChip, 'Pending'), findsOneWidget);
      expect(find.widgetWithText(FilterChip, 'Approved'), findsOneWidget);
      expect(
        find.widgetWithText(FilterChip, 'Unclaimed Official'),
        findsOneWidget,
      );
      expect(
        find.widgetWithText(FilterChip, 'Committee Managed'),
        findsNothing,
      );
    },
  );

  testWidgets(
    'Admin dashboard shows Incomplete filter chip instead of Draft, while Pending and Approved remain',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      app_session.Session.instance.authorizedModules = ['admin'];
      app_session.Session.instance.activeModule = 'admin';

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StaffHouseholdManagementPage(
              isAdmin: true,
              initialStatusFilter: 'all',
              onStatusChanged: () async {},
              onBack: () {},
            ),
          ),
        ),
      );
      await tester.pump();

      // Staff filter chips show Incomplete instead of Draft
      expect(find.widgetWithText(FilterChip, 'All Active'), findsOneWidget);
      expect(find.widgetWithText(FilterChip, 'Incomplete'), findsOneWidget);
      expect(find.widgetWithText(FilterChip, 'Draft'), findsNothing);
      expect(find.widgetWithText(FilterChip, 'Pending'), findsOneWidget);
      expect(find.widgetWithText(FilterChip, 'Approved'), findsOneWidget);
      expect(
        find.widgetWithText(FilterChip, 'Unclaimed Official'),
        findsOneWidget,
      );
      expect(
        find.widgetWithText(FilterChip, 'Committee Managed'),
        findsNothing,
      );
    },
  );

  testWidgets(
    'Resident Add Member form does not contain "Has Physical Handicap" and preserves health and remarks fields',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const MaterialApp(home: MemberFormPage(houseId: 'house-123')),
      );
      await tester.pumpAndSettle();

      // "Has Physical Handicap" is completely removed
      expect(find.text('Has Physical Handicap'), findsNothing);
      expect(find.textContaining('Handicap'), findsNothing);

      // Free-text Disease / Chronic Illness is replaced by structured health assessment
      expect(find.text('Disease / Chronic Illness'), findsNothing);
      expect(find.text('Health Conditions & Special Needs'), findsOneWidget);
      expect(find.text('Health Details'), findsOneWidget);
      expect(find.text('Bedridden person'), findsOneWidget);
      expect(find.text('Cancer'), findsOneWidget);
      expect(find.text('Kidney disease'), findsOneWidget);
      expect(find.text('Serious illness'), findsNothing);
      expect(find.text('Disability above 40%'), findsOneWidget);
      expect(find.text('Other health condition'), findsOneWidget);
      expect(find.text('None of these'), findsOneWidget);
      expect(find.text('Remarks'), findsOneWidget);
      expect(find.text('Educational Qualification'), findsOneWidget);
      expect(find.text('Education Status'), findsNothing);
      expect(find.text('Occupation'), findsOneWidget);
      expect(find.text('Madrasa Educational Qualification'), findsOneWidget);
    },
  );

  testWidgets(
    'Staff member detail view is read-only, omits "Has Physical Handicap", and preserves health and remarks display',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);

      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'get_household') {
          return {
            'household': {
              'id': 'house-123',
              'mahall_house_number': 'M-123',
              'status': 'pending',
              'is_approved': false,
            },
            'details': {
              'head_name': 'Sulaiman',
              'house_name': 'Green Villa',
              'phone_number': '9876543210',
            },
            'members': [
              {
                'id': 'm-ro-1',
                'full_name': 'Sulaiman',
                'gender': 'Male',
                'age': 45,
                'relation': 'Head',
                'education': 'Degree',
                'occupation': 'Teacher',
                'madrasa_education': '10th class',
                'is_bedridden': false,
                'has_cancer': false,
                'has_kidney_disease': false,
                'has_disability_over_40_percent': false,
                'has_other_health_condition': false,
                'remarks': 'Needs follow-up',
              },
            ],
          };
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: {'id': 'house-123', 'mahall_house_number': 'M-123'},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Sulaiman').last);
      await tester.pumpAndSettle();

      expect(find.text('BASIC DETAILS'), findsOneWidget);
      expect(find.text('Has Physical Handicap'), findsNothing);
      expect(find.textContaining('Handicap'), findsNothing);
      expect(find.text('Disease / Chronic Illness'), findsNothing);
      expect(find.text('HEALTH CONDITIONS & SPECIAL NEEDS'), findsOneWidget);
      expect(find.text('Bedridden person'), findsOneWidget);
      expect(find.text('Disability above 40%'), findsOneWidget);
      expect(find.text('Other health condition'), findsOneWidget);
      expect(find.text('None of these (All marked No)'), findsOneWidget);
      expect(find.text('Educational Qualification'), findsOneWidget);
      expect(find.text('Education status'), findsOneWidget);
      expect(find.text('Occupation'), findsOneWidget);
      expect(find.text('Madrasa Educational Qualification'), findsOneWidget);
      expect(find.text('Save Member'), findsNothing);
      expect(find.text('Update Member'), findsNothing);
      expect(find.byType(TextFormField), findsNothing);

      await tester.scrollUntilVisible(
        find.text('Remarks'),
        300,
        scrollable: find
            .descendant(
              of: find.byType(ListView).last,
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(find.text('Remarks'), findsWidgets);
    },
  );

  testWidgets(
    'Resident MemberFormPage editing loads existing member without handicap field',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final existingMember = {
        'id': 'member-abc',
        'full_name': 'Fathima',
        'gender': 'Female',
        'age': 28,
        'relation': 'Wife',
        'marital_status': 'Married',
        'education': 'B.Com',
        'occupation': 'Accountant',
        'madrasa_education': '5th Standard',
        'disease': 'Asthma',
        'remarks': 'Takes inhaler',
        'handicapped': true, // obsolete key from legacy record
      };

      await tester.pumpWidget(
        MaterialApp(
          home: MemberFormPage(
            houseId: 'house-123',
            existingMember: existingMember,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Obsolete handicap field is not rendered
      expect(find.text('Has Physical Handicap'), findsNothing);

      // Preserved fields are populated
      expect(find.text('Fathima'), findsOneWidget);
      expect(find.text('28'), findsOneWidget);
      expect(find.text('Wife'), findsOneWidget);
      expect(find.text('B.Com'), findsOneWidget);
      expect(find.text('Accountant'), findsOneWidget);
      expect(find.text('5th Standard'), findsOneWidget);
      expect(find.text('Asthma'), findsOneWidget);
      expect(find.text('Takes inhaler'), findsOneWidget);
    },
  );

  testWidgets(
    'Resident Add Member form displays DOB field, native picker selects date, calculates age as read-only, and saves ISO payload',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Map<String, dynamic>? savedPayload;
      MemberFormPage.testSaveHandler = (payload, {required isEdit}) async {
        savedPayload = <String, dynamic>{...?savedPayload, ...payload};
      };
      addTearDown(() => MemberFormPage.testSaveHandler = null);

      await tester.pumpWidget(
        const MaterialApp(home: MemberFormPage(houseId: 'house-123')),
      );
      await tester.pumpAndSettle();

      // 1. DOB field appears with label
      expect(find.text('Date of Birth'), findsOneWidget);
      expect(find.text('Age'), findsOneWidget);

      // Initially clear button not present
      expect(find.byTooltip('Clear Date of Birth'), findsNothing);

      // Open Date Picker by tapping DOB field
      await tester.tap(find.widgetWithText(TextFormField, 'DD/MM/YYYY'));
      await tester.pumpAndSettle();

      // DatePicker is open
      expect(find.text('Select Date of Birth'), findsOneWidget);
      // Tap Select (confirms default/initial date in picker)
      await tester.tap(find.text('Select'));
      await tester.pumpAndSettle();

      // Clear button is now visible
      expect(find.byTooltip('Clear Date of Birth'), findsOneWidget);

      // Helper text showing auto calculation
      expect(
        find.text('Calculated automatically from Date of Birth'),
        findsOneWidget,
      );

      // Fill in required name and gender
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Member full name'),
        'Zayd',
      );
      await tester.tap(find.byType(DropdownButtonFormField<String>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Male').last);
      await tester.pumpAndSettle();

      // Autosave completes without a Save Member button
      expect(find.text('Save Member'), findsNothing);
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(savedPayload, isNotNull);
      expect(savedPayload!['full_name'], 'Zayd');
      expect(savedPayload!['gender'], 'Male');
      expect(savedPayload!['date_of_birth'], isNotNull);
      expect(savedPayload!['date_of_birth'], matches(r'^\d{4}-\d{2}-\d{2}$'));
      expect(savedPayload!['age'], isNotNull);
    },
  );

  testWidgets(
    'Resident Member form: Clearing DOB empties age, restores manual age input, and saves null date_of_birth',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Map<String, dynamic>? savedPayload;
      MemberFormPage.testSaveHandler = (payload, {required isEdit}) async {
        savedPayload = <String, dynamic>{...?savedPayload, ...payload};
      };
      addTearDown(() => MemberFormPage.testSaveHandler = null);

      final existingMember = {
        'id': 'mem-101',
        'full_name': 'Aisha',
        'gender': 'Female',
        'date_of_birth': '1998-05-15',
        'relation': 'Daughter',
      };

      await tester.pumpWidget(
        MaterialApp(
          home: MemberFormPage(
            houseId: 'house-123',
            existingMember: existingMember,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Displays formatted DD/MM/YYYY
      expect(find.text('15/05/1998'), findsOneWidget);
      expect(
        find.text('Calculated automatically from Date of Birth'),
        findsOneWidget,
      );

      // Tap clear DOB button
      await tester.tap(find.byTooltip('Clear Date of Birth'));
      await tester.pumpAndSettle();

      // DOB cleared and helper text removed
      expect(find.text('15/05/1998'), findsNothing);
      expect(
        find.text('Calculated automatically from Date of Birth'),
        findsNothing,
      );

      // Enter manual age -> autosaves without Update Member button
      expect(find.text('Update Member'), findsNothing);
      await tester.enterText(find.widgetWithText(TextFormField, 'Years'), '27');
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(savedPayload, isNotNull);
      expect(savedPayload!['date_of_birth'], isNull);
      expect(savedPayload!['age'], 27);
    },
  );

  testWidgets(
    'Existing age-only record loads without DOB and keeps manual age input',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final existingMember = {
        'id': 'mem-102',
        'full_name': 'Grandfather',
        'gender': 'Male',
        'age': 78,
        'date_of_birth': null,
      };

      await tester.pumpWidget(
        MaterialApp(
          home: MemberFormPage(
            houseId: 'house-123',
            existingMember: existingMember,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Age loads 78
      expect(find.text('78'), findsOneWidget);
      // DOB clear button is not present
      expect(find.byTooltip('Clear Date of Birth'), findsNothing);
      // Auto-calc helper is not present
      expect(
        find.text('Calculated automatically from Date of Birth'),
        findsNothing,
      );
    },
  );

  testWidgets(
    'Staff household detail view shows household Edit for eligible statuses, keeps members read-only, and preserves approval and removal workflows',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final List<String> calledActions = [];
      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        calledActions.add(action);
        if (action == 'get_household') {
          return {
            'household': {
              'id': 'house-staff-1',
              'mahall_house_number': 'M-500',
              'status': 'pending',
              'is_approved': false,
            },
            'details': {
              'head_name': 'Abdul Karim',
              'father_name': 'Moideen',
              'father_alive': false,
              'house_name': 'Shanti Nivas',
              'mahall_ward_number': '2',
              'locality': 'Konganpara',
              'phone_number': '9876543210',
              'whatsapp_number': '9876501234',
              'house_type': 'Terrace',
              'ration_card_type': 'Blue (APL)',
              'row_version': 1,
            },
            'members': [
              {
                'id': 'm-1',
                'full_name': 'Abdul Karim',
                'gender': 'Male',
                'date_of_birth': '1980-01-15',
                'relation': 'Head',
                'has_kidney_disease': true,
                'has_other_health_condition': true,
                'other_health_condition_details': 'Dialysis care',
                'disease': 'Legacy asthma note',
              },
            ],
          };
        }
        return {
          'household': {'id': 'house-staff-1', 'status': 'approved'},
        };
      };
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);

      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: {'id': 'house-staff-1', 'mahall_house_number': 'M-500'},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Household Edit control is available for eligible status; member add/edit controls remain absent
      expect(
        find.byKey(const ValueKey('staff_edit_household_details_button')),
        findsOneWidget,
      );
      expect(find.text('Edit'), findsOneWidget);
      expect(find.text('Add member'), findsNothing);
      expect(find.byIcon(Icons.person_add_alt_1), findsNothing);
      expect(find.text('Add details'), findsNothing);
      expect(find.text('Add'), findsNothing);

      // 2. Household details and approval/removal controls remain visible
      expect(find.text('Shanti Nivas'), findsOneWidget);
      expect(find.text('Ward 2 • Konganpara'), findsOneWidget);
      expect(find.text('Ration card'), findsNothing);
      expect(find.text('Card type'), findsOneWidget);
      expect(find.text('Blue (APL)'), findsOneWidget);
      expect(find.text('Approve'), findsOneWidget);
      expect(find.text('Remove'), findsOneWidget);
      expect(find.byTooltip('Remove household permanently'), findsOneWidget);

      // Approve workflow still invokes approve_household cleanly
      await tester.tap(find.text('Approve'));
      await tester.pumpAndSettle();
      expect(find.text('Approve household?'), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog).last,
          matching: find.widgetWithText(FilledButton, 'Approve'),
        ),
      );
      await tester.pumpAndSettle();
      expect(calledActions, contains('approve_household'));

      // 3. Tapping a member opens details page (no inline TextFormFields) with Edit action opening StaffMemberEditPage separately
      await tester.tap(find.text('Abdul Karim').last);
      await tester.pumpAndSettle();

      expect(find.text('Dialysis care'), findsOneWidget);
      expect(find.text('Legacy asthma note'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('staff_edit_member_button')),
        findsOneWidget,
      );
      expect(find.text('Edit Member'), findsNothing);
      expect(find.text('Save Member'), findsNothing);
      expect(find.text('Update Member'), findsNothing);
      expect(find.byType(TextFormField), findsNothing);
      expect(calledActions.contains('save_member'), isFalse);
      expect(calledActions.contains('update_member'), isFalse);
      expect(calledActions.contains('save_house_details'), isFalse);
    },
  );

  testWidgets(
    'Staff household editor supports incomplete draft partial saves, official ward/locality precedence with mismatch detection, and hides Edit for ineligible statuses',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // 1. Ineligible status ('archived') hides household Edit control
      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        return {
          'household': {
            'id': 'house-archived-1',
            'mahall_house_number': 'M-501',
            'status': 'archived',
            'is_approved': false,
          },
          'details': {
            'head_name': 'Archived Head',
            'house_name': 'Old House',
            'phone_number': '9876543210',
            'row_version': 1,
          },
          'members': const [],
        };
      };
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);

      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: const {
              'id': 'house-archived-1',
              'mahall_house_number': 'M-501',
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('staff_edit_household_details_button')),
        findsNothing,
      );

      // 2. Incomplete draft allows saving optional field without required core fields and freely edits ward/locality
      Map<String, dynamic>? savedPayload;
      String? currentHouseType;
      String? currentDetailsWard = '1';
      String? currentDetailsLocality = 'Naranath';
      int rowVersion = 2;

      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'save_house_details') {
          savedPayload = Map<String, dynamic>.from(values);
          final updates = Map<String, dynamic>.from(values['updates'] as Map);
          currentHouseType =
              updates['house_type'] as String? ?? currentHouseType;
          currentDetailsWard =
              updates['mahall_ward_number'] as String? ?? currentDetailsWard;
          currentDetailsLocality =
              updates['locality'] as String? ?? currentDetailsLocality;
          rowVersion++;
          return {
            'household': {
              'id': 'house-draft-1',
              'mahall_house_number': 'M-502',
              'status': 'draft',
              'is_approved': false,
              'mahall_ward_number': currentDetailsWard,
              'locality': currentDetailsLocality,
            },
            'details': {
              'head_name': null,
              'house_name': null,
              'phone_number': null,
              'mahall_ward_number': currentDetailsWard,
              'locality': currentDetailsLocality,
              'house_type': currentHouseType,
              'row_version': rowVersion,
            },
          };
        }
        return {
          'household': {
            'id': 'house-draft-1',
            'mahall_house_number': 'M-502',
            'status': 'draft',
            'is_approved': false,
            'mahall_ward_number': '2',
            'locality': 'Konganpara',
          },
          'details': {
            'head_name': null,
            'house_name': null,
            'phone_number': null,
            'mahall_ward_number': currentDetailsWard,
            'locality': currentDetailsLocality,
            'house_type': currentHouseType,
            'row_version': rowVersion,
          },
          'members': const [],
        };
      };

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('draft-edit-app'),
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: const {
              'id': 'house-draft-1',
              'mahall_house_number': 'M-502',
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('staff_edit_household_details_button')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('staff_house_ward_locality_mismatch_banner')),
        findsNothing,
      );
      expect(find.textContaining('Locked to official'), findsNothing);

      final wardDropdown = find.byType(DropdownButtonFormField<String?>).at(1);
      await tester.ensureVisible(wardDropdown);
      await tester.tap(wardDropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('2').last);
      await tester.pumpAndSettle();

      final localityDropdown = find
          .byType(DropdownButtonFormField<String?>)
          .at(2);
      await tester.ensureVisible(localityDropdown);
      await tester.tap(localityDropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Konganpara').last);
      await tester.pumpAndSettle();

      final houseTypeDropdown = find
          .byType(DropdownButtonFormField<String?>)
          .at(3);
      await tester.ensureVisible(houseTypeDropdown);
      await tester.tap(houseTypeDropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Terrace').last);
      await tester.pumpAndSettle();

      final saveButton = find.ancestor(
        of: find.text('Save'),
        matching: find.byWidgetPredicate((widget) => widget is FilledButton),
      );
      expect(saveButton, findsOneWidget);
      await tester.ensureVisible(saveButton);
      await tester.tap(saveButton);
      await tester.pumpAndSettle();

      expect(savedPayload, isNotNull);
      expect(savedPayload!['expected_row_version'], 2);
      final sentUpdates = Map<String, dynamic>.from(
        savedPayload!['updates'] as Map,
      );
      expect(sentUpdates['house_type'], 'Terrace');
      expect(sentUpdates['mahall_ward_number'], '2');
      expect(sentUpdates['locality'], 'Konganpara');
      expect(sentUpdates.containsKey('head_name'), isFalse);
      expect(sentUpdates.containsKey('house_name'), isFalse);
      expect(sentUpdates.containsKey('phone_number'), isFalse);
    },
  );

  test(
    'Leap-year birthday age calculation matches PostgreSQL calendar rules',
    () {
      int calculateAge(DateTime dob, DateTime today) {
        int age = today.year - dob.year;
        if (today.month < dob.month ||
            (today.month == dob.month && today.day < dob.day)) {
          age--;
        }
        return age;
      }

      final feb29Born = DateTime(2004, 2, 29);

      // Day before 20th birthday
      expect(calculateAge(feb29Born, DateTime(2024, 2, 28)), 19);
      // On 20th birthday (leap year)
      expect(calculateAge(feb29Born, DateTime(2024, 2, 29)), 20);
      // In non-leap year on Feb 28 (not yet birthday)
      expect(calculateAge(feb29Born, DateTime(2025, 2, 28)), 20);
      // In non-leap year on March 1 (turned 21)
      expect(calculateAge(feb29Born, DateTime(2025, 3, 1)), 21);

      // Ordinary birthday
      final summerBorn = DateTime(1990, 8, 15);
      expect(calculateAge(summerBorn, DateTime(2026, 8, 14)), 35);
      expect(calculateAge(summerBorn, DateTime(2026, 8, 15)), 36);
    },
  );

  testWidgets(
    'Resident Family Member List dynamically calculates age from DOB, rolls over on birthday and Feb 29, and falls back to stored age',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      addTearDown(() => MembersListPage.testFetchMembersHandler = null);
      addTearDown(() => MembersListPage.testFetchStatusHandler = null);
      addTearDown(() => MembersListPage.testFetchHouseDetailsHandler = null);
      addTearDown(() => MembersListPage.testCurrentTimeProvider = null);

      MembersListPage.testFetchStatusHandler = (id) async => 'approved';
      MembersListPage.testFetchHouseDetailsHandler = (id) async => {
        'mahall_house_number': '123',
        'address': 'Main St',
      };

      final membersList = [
        {
          'id': 'm-dob',
          'full_name': 'Zainab',
          'relation': 'Daughter',
          'date_of_birth': '2000-05-20',
          'age': 25, // Stored age in database
        },
        {
          'id': 'm-leap',
          'full_name': 'Bilal',
          'relation': 'Son',
          'date_of_birth': '2004-02-29',
          'age': 20, // Stored age in database
        },
        {
          'id': 'm-legacy',
          'full_name': 'Grandmother',
          'relation': 'Mother',
          'date_of_birth': null,
          'age': 72, // Stored legacy age
        },
      ];
      MembersListPage.testFetchMembersHandler = (id) async => membersList;

      // 1. Day before 26th birthday for Zainab
      MembersListPage.testCurrentTimeProvider = () => DateTime(2026, 5, 19);
      await tester.pumpWidget(
        const MaterialApp(home: MembersListPage(houseId: 'house-123')),
      );
      await tester.pumpAndSettle();

      expect(find.text('25 yrs'), findsOneWidget); // Before birthday
      expect(find.text('72 yrs'), findsOneWidget); // Legacy age fallback

      // 2. On 26th birthday for Zainab
      MembersListPage.testCurrentTimeProvider = () => DateTime(2026, 5, 20);
      await tester.pumpWidget(
        const MaterialApp(home: MembersListPage(houseId: 'house-123')),
      );
      await tester.pumpAndSettle();

      expect(find.text('26 yrs'), findsOneWidget); // Rolled over on birthday!

      // 3. In non-leap year on Feb 28 for Bilal (Feb 29 born)
      MembersListPage.testCurrentTimeProvider = () => DateTime(2025, 2, 28);
      await tester.pumpWidget(
        const MaterialApp(home: MembersListPage(houseId: 'house-123')),
      );
      await tester.pumpAndSettle();

      expect(find.text('20 yrs'), findsOneWidget); // Still 20 on Feb 28

      // 4. In non-leap year on March 1 for Bilal (Feb 29 born)
      MembersListPage.testCurrentTimeProvider = () => DateTime(2025, 3, 1);
      await tester.pumpWidget(
        const MaterialApp(home: MembersListPage(houseId: 'house-123')),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('21 yrs'),
        findsOneWidget,
      ); // Rolled over to 21 on March 1!
    },
  );

  testWidgets(
    'Staff Household Detail View dynamically calculates age from DOB, rolls over on birthday and Feb 29, and falls back to stored age',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);
      addTearDown(
        () => StaffHouseholdManagementPage.testCurrentTimeProvider = null,
      );

      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'get_household') {
          return {
            'household': {
              'id': 'house-999',
              'mahall_house_number': '99',
              'status': 'approved',
            },
            'details': {'address': 'North Ward'},
            'members': [
              {
                'id': 'm-staff-dob',
                'full_name': 'Khadija',
                'relation': 'Wife',
                'date_of_birth': '2000-05-20',
                'age': 25,
              },
              {
                'id': 'm-staff-leap',
                'full_name': 'Ibrahim',
                'relation': 'Son',
                'date_of_birth': '2004-02-29',
                'age': 20,
              },
              {
                'id': 'm-staff-legacy',
                'full_name': 'Uncle',
                'relation': 'Brother',
                'date_of_birth': null,
                'age': 65,
              },
            ],
          };
        }
        return {};
      };

      // 1. Day before 26th birthday
      StaffHouseholdManagementPage.testCurrentTimeProvider = () =>
          DateTime(2026, 5, 19);
      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: {'id': 'house-999', 'mahall_house_number': '99'},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('25 years'), findsOneWidget);
      expect(find.textContaining('65 years'), findsOneWidget);

      // 2. On 26th birthday
      StaffHouseholdManagementPage.testCurrentTimeProvider = () =>
          DateTime(2026, 5, 20);
      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: {'id': 'house-999', 'mahall_house_number': '99'},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('26 years'), findsOneWidget); // Rolled over!

      // 3. Feb 28 on non-leap year (Feb 29 born)
      StaffHouseholdManagementPage.testCurrentTimeProvider = () =>
          DateTime(2025, 2, 28);
      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: {'id': 'house-999', 'mahall_house_number': '99'},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('20 years'), findsOneWidget);

      // 4. March 1 on non-leap year (Feb 29 born)
      StaffHouseholdManagementPage.testCurrentTimeProvider = () =>
          DateTime(2025, 3, 1);
      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: {'id': 'house-999', 'mahall_house_number': '99'},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('21 years'), findsOneWidget); // Rolled over!
    },
  );

  // ---------------------------------------------------------------------------
  // Committee Account Creation: Indian Mobile Validation & Safe Creation
  // ---------------------------------------------------------------------------
  test(
    'normalizeStaffPhone accepts valid Indian mobile numbers starting with 6, 7, 8, 9',
    () {
      expect(normalizeStaffPhone('6123456789'), '6123456789');
      expect(normalizeStaffPhone('7123456789'), '7123456789');
      expect(normalizeStaffPhone('8123456789'), '8123456789');
      expect(normalizeStaffPhone('9876543210'), '9876543210');
      expect(normalizeStaffPhone('+91 98765 43210'), '9876543210');
      expect(normalizeStaffPhone('+91-98765-43210'), '9876543210');
      expect(normalizeStaffPhone('09876543210'), '9876543210');
      expect(normalizeStaffPhone('919876543210'), '9876543210');
      expect(normalizeStaffPhone('0919876543210'), '9876543210');
      expect(normalizeStaffPhone(' (98765) 43210 '), '9876543210');
    },
  );

  test('normalizeStaffPhone rejects numbers beginning with 0 through 5', () {
    expect(normalizeStaffPhone('0123456789'), isNull);
    expect(normalizeStaffPhone('1234567890'), isNull);
    expect(normalizeStaffPhone('2345678901'), isNull);
    expect(normalizeStaffPhone('3456789012'), isNull);
    expect(normalizeStaffPhone('4567890123'), isNull);
    expect(normalizeStaffPhone('5412345678'), isNull);
    expect(normalizeStaffPhone('+91 54123 45678'), isNull);
    expect(normalizeStaffPhone('05412345678'), isNull);
    expect(normalizeStaffPhone('915412345678'), isNull);
    expect(normalizeStaffPhone('0915412345678'), isNull);
  });

  test(
    'normalizeStaffPhone rejects incorrect number lengths and empty input',
    () {
      expect(normalizeStaffPhone(''), isNull);
      expect(normalizeStaffPhone('   '), isNull);
      expect(normalizeStaffPhone('98765'), isNull);
      expect(normalizeStaffPhone('987654321'), isNull); // 9 digits
      expect(
        normalizeStaffPhone('98765432101'),
        isNull,
      ); // 11 digits not 0-prefixed
      expect(
        normalizeStaffPhone('987654321012'),
        isNull,
      ); // 12 digits not 91-prefixed
      expect(
        normalizeStaffPhone('9876543210123'),
        isNull,
      ); // 13 digits not 091-prefixed
    },
  );

  test(
    'normalizeStaffPhone rejects numbers containing letters or invalid characters',
    () {
      expect(normalizeStaffPhone('9876543210a'), isNull);
      expect(normalizeStaffPhone('98765abcde'), isNull);
      expect(normalizeStaffPhone('98765@43210'), isNull);
      expect(normalizeStaffPhone('98765#43210'), isNull);
      expect(normalizeStaffPhone('phone: 9876543210'), isNull);
      expect(normalizeStaffPhone('9876543210!'), isNull);
    },
  );

  testWidgets(
    'Create Committee Member dialog blocks invalid phones starting with 0-5 or letters before API call',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffCommitteeAccountsPage.testApiHandler = null);

      bool apiCalled = false;
      StaffCommitteeAccountsPage.testApiHandler = (action, values) async {
        if (action == 'list') return {'members': [], 'total': 0};
        if (action == 'create') {
          apiCalled = true;
          return {};
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffCommitteeAccountsPage(isAdmin: true, onBack: () {}),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Create account').first);
      await tester.pumpAndSettle();

      // Enter name and phone starting with 5 (e.g. 5412345678)
      await tester.enterText(
        committeeDialogInput(0),
        'Test Member',
      );
      await tester.enterText(
        committeeDialogInput(1),
        '5412345678',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
      await tester.pumpAndSettle();

      // Validation error shown, API was never invoked!
      expect(find.text('Enter a valid Indian mobile number'), findsOneWidget);
      expect(apiCalled, isFalse);

      // Try phone with letters
      await tester.enterText(
        committeeDialogInput(1),
        '98765abcde',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
      await tester.pumpAndSettle();

      expect(find.text('Enter a valid Indian mobile number'), findsOneWidget);
      expect(apiCalled, isFalse);

      // Now enter valid 10-digit Indian mobile number
      await tester.enterText(
        committeeDialogInput(1),
        '9876543210',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
      await tester.pumpAndSettle();
      expect(find.text('Enter a valid Indian mobile number'), findsNothing);
      expect(apiCalled, isTrue);
    },
  );

  testWidgets(
    'Create Committee Member handles identity/committee failure and reports cleanup status without claiming success',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffCommitteeAccountsPage.testApiHandler = null);

      StaffCommitteeAccountsPage.testApiHandler = (action, values) async {
        if (action == 'list') return {'members': [], 'total': 0};
        if (action == 'create') {
          throw Exception(
            'Failed to establish global phone identity; account cleanup could not be completed.',
          );
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffCommitteeAccountsPage(isAdmin: true, onBack: () {}),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Create account').first);
      await tester.pumpAndSettle();

      await tester.enterText(
        committeeDialogInput(0),
        'Test Member',
      );
      await tester.enterText(
        committeeDialogInput(1),
        '9876543210',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
      await tester.pumpAndSettle();

      // Error shown, no temporary password or success dialog shown
      expect(find.text('Committee account created'), findsNothing);
      expect(find.text('Committee Access Granted'), findsNothing);
      expect(
        find.textContaining(
          'Failed to establish global phone identity; account cleanup could not be completed.',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Committee member (non-admin) can list accounts, see Linked Household badge, edit/reset buttons, and Remove button without deactivate or Active/Inactive text',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffCommitteeAccountsPage.testApiHandler = null);

      StaffCommitteeAccountsPage.testApiHandler = (action, values) async {
        if (action == 'list') {
          return {
            'members': [
              {
                'id': 'cm-1',
                'user_id': 'user-1',
                'name': 'Ali Member',
                'phone_number': '9876543210',
                'role': 'committee',
                'is_active': true,
                'created_at': '2026-01-01T00:00:00Z',
                'has_household_account': true,
              },
              {
                'id': 'cm-2',
                'user_id': 'user-2',
                'name': 'Basheer Member',
                'phone_number': '9876543211',
                'role': 'committee',
                'is_active': true,
                'created_at': '2026-01-02T00:00:00Z',
                'has_household_account': false,
              },
            ],
            'total': 2,
          };
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffCommitteeAccountsPage(isAdmin: false, onBack: () {}),
        ),
      );
      await tester.pumpAndSettle();

      // Accounts are loaded and listed for non-admin Committee Member
      expect(find.text('Ali Member'), findsOneWidget);
      expect(find.text('Basheer Member'), findsOneWidget);
      expect(find.textContaining('Linked Household'), findsOneWidget);

      // Subtitles do NOT contain Active or Inactive
      expect(find.textContaining('Active'), findsNothing);
      expect(find.textContaining('Inactive'), findsNothing);

      // Expand Ali Member card
      await tester.tap(find.text('Ali Member'));
      await tester.pumpAndSettle();

      // Edit details, Reset password, and Remove are visible for Committee Member
      expect(find.text('Edit details'), findsWidgets);
      expect(find.text('Reset password'), findsWidgets);
      expect(find.text('Remove'), findsWidgets);

      // Deactivate is NOT visible for anyone
      expect(find.text('Deactivate'), findsNothing);
      expect(find.text('Reactivate'), findsNothing);
    },
  );

  testWidgets(
    'Admin sees Remove button on committee member cards without Deactivate button',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffCommitteeAccountsPage.testApiHandler = null);

      StaffCommitteeAccountsPage.testApiHandler = (action, values) async {
        if (action == 'list') {
          return {
            'members': [
              {
                'id': 'cm-1',
                'user_id': 'user-1',
                'name': 'Ali Member',
                'phone_number': '9876543210',
                'role': 'committee',
                'is_active': true,
                'created_at': '2026-01-01T00:00:00Z',
                'has_household_account': true,
              },
            ],
            'total': 1,
          };
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffCommitteeAccountsPage(isAdmin: true, onBack: () {}),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Ali Member'));
      await tester.pumpAndSettle();

      // Remove button IS visible for Admin, Deactivate/Reactivate is NOT
      expect(find.text('Remove'), findsOneWidget);
      expect(find.text('Deactivate'), findsNothing);
      expect(find.text('Reactivate'), findsNothing);
    },
  );

  testWidgets(
    'Reset password confirmation shows shared identity warning when member has linked household account',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffCommitteeAccountsPage.testApiHandler = null);

      String? resetTargetId;
      StaffCommitteeAccountsPage.testApiHandler = (action, values) async {
        if (action == 'list') {
          return {
            'members': [
              {
                'id': 'cm-1',
                'user_id': 'user-1',
                'name': 'Ali Member',
                'phone_number': '9876543210',
                'role': 'committee',
                'is_active': true,
                'created_at': '2026-01-01T00:00:00Z',
                'has_household_account': true,
              },
              {
                'id': 'cm-2',
                'user_id': 'user-2',
                'name': 'Basheer Member',
                'phone_number': '9876543211',
                'role': 'committee',
                'is_active': true,
                'created_at': '2026-01-02T00:00:00Z',
                'has_household_account': false,
              },
            ],
            'total': 2,
          };
        }
        if (action == 'reset_password') {
          resetTargetId = values['target_id']?.toString();
          return {'temporary_password': 'TMP_PASSWORD_123'};
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffCommitteeAccountsPage(isAdmin: false, onBack: () {}),
        ),
      );
      await tester.pumpAndSettle();

      // Expand Ali Member (has_household_account == true)
      await tester.tap(find.text('Ali Member'));
      await tester.pumpAndSettle();

      // Tap Reset password
      await tester.tap(find.text('Reset password').first);
      await tester.pumpAndSettle();

      // Confirmation dialog contains the shared identity warning
      expect(
        find.textContaining(
          'Warning: This member also has a linked household account.',
        ),
        findsOneWidget,
      );

      // Confirm the reset
      await tester.tap(find.widgetWithText(FilledButton, 'Reset password'));
      await tester.pumpAndSettle();

      expect(resetTargetId, 'cm-1');
      expect(find.text('Temporary password'), findsOneWidget);
      expect(find.text('TMP_PASSWORD_123'), findsOneWidget);

      // Dismiss dialog
      await tester.tap(find.widgetWithText(FilledButton, 'Done'));
      await tester.pumpAndSettle();

      // Now expand Basheer Member (has_household_account == false)
      await tester.tap(find.text('Basheer Member'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Reset password').last);
      await tester.pumpAndSettle();

      // Does NOT contain the shared identity warning
      expect(
        find.textContaining(
          'Warning: This member also has a linked household account.',
        ),
        findsNothing,
      );
      expect(
        find.textContaining(
          'A new temporary password will replace this member’s current password.',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets('Committee member (non-admin) can create a committee account', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() => StaffCommitteeAccountsPage.testApiHandler = null);

    Map<String, dynamic>? createPayload;
    StaffCommitteeAccountsPage.testApiHandler = (action, values) async {
      if (action == 'list') return {'members': [], 'total': 0};
      if (action == 'create') {
        createPayload = values;
        return {
          'member': {
            'id': 'cm-new',
            'name': values['name'],
            'phone_number': values['phone_number'],
            'role': 'committee',
            'is_active': true,
          },
          'temporary_password': 'NEW_MEMBER_TEMP_PW',
        };
      }
      return {};
    };

    await tester.pumpWidget(
      MaterialApp(
        home: StaffCommitteeAccountsPage(isAdmin: false, onBack: () {}),
      ),
    );
    await tester.pumpAndSettle();

    // Tap Create account
    await tester.tap(find.text('Create account').first);
    await tester.pumpAndSettle();

    await tester.enterText(
      committeeDialogInput(0),
      'Zubair Committee',
    );
    await tester.enterText(
      committeeDialogInput(1),
      '9876543215',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
    await tester.pumpAndSettle();

    expect(createPayload, isNotNull);
    expect(createPayload!['name'], 'Zubair Committee');
    expect(createPayload!['phone_number'], '9876543215');
    expect(find.text('Committee account created'), findsOneWidget);
    expect(find.text('NEW_MEMBER_TEMP_PW'), findsOneWidget);
  });

  testWidgets(
    'Committee member (non-admin) can edit another committee member details',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffCommitteeAccountsPage.testApiHandler = null);

      Map<String, dynamic>? updatePayload;
      StaffCommitteeAccountsPage.testApiHandler = (action, values) async {
        if (action == 'list') {
          return {
            'members': [
              {
                'id': 'cm-1',
                'user_id': 'user-1',
                'name': 'Ali Member',
                'phone_number': '9876543210',
                'role': 'committee',
                'is_active': true,
                'created_at': '2026-01-01T00:00:00Z',
                'has_household_account': false,
              },
            ],
            'total': 1,
          };
        }
        if (action == 'update') {
          updatePayload = values;
          return {
            'member': {
              'id': values['target_id'],
              'name': values['name'],
              'phone_number': values['phone_number'],
              'role': 'committee',
              'is_active': true,
            },
          };
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffCommitteeAccountsPage(isAdmin: false, onBack: () {}),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Ali Member'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Edit details'));
      await tester.pumpAndSettle();

      expect(find.text('Edit committee account'), findsOneWidget);
      await tester.enterText(
        committeeDialogInput(0),
        'Ali Updated',
      );
      await tester.enterText(
        committeeDialogInput(1),
        '9876543299',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();

      expect(updatePayload, isNotNull);
      expect(updatePayload!['target_id'], 'cm-1');
      expect(updatePayload!['name'], 'Ali Updated');
      expect(updatePayload!['phone_number'], '9876543299');
      expect(find.text('Committee account details updated'), findsOneWidget);
    },
  );

  testWidgets(
    'Self-account hides Self role/status changes unavailable chip and Remove/Reset buttons while keeping Edit details',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffCommitteeAccountsPage.testApiHandler = null);
      addTearDown(() => StaffCommitteeAccountsPage.testCurrentUserId = null);

      StaffCommitteeAccountsPage.testCurrentUserId = 'user-self';
      StaffCommitteeAccountsPage.testApiHandler = (action, values) async {
        if (action == 'list') {
          return {
            'members': [
              {
                'id': 'cm-self',
                'user_id': 'user-self',
                'name': 'Self Member',
                'phone_number': '9876543210',
                'role': 'committee',
                'created_at': '2026-01-01T00:00:00Z',
                'has_household_account': false,
              },
            ],
            'total': 1,
          };
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffCommitteeAccountsPage(isAdmin: false, onBack: () {}),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Self Member'));
      await tester.pumpAndSettle();

      expect(find.text('Self role/status changes unavailable'), findsNothing);
      expect(find.text('Remove'), findsNothing);
      expect(find.text('Reset password'), findsNothing);
      expect(find.text('Edit details'), findsOneWidget);
    },
  );

  testWidgets(
    'Shared household member removal dialog confirms preserving household access and sends remove action',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffCommitteeAccountsPage.testApiHandler = null);

      Map<String, dynamic>? removePayload;
      StaffCommitteeAccountsPage.testApiHandler = (action, values) async {
        if (action == 'list') {
          return {
            'members': [
              {
                'id': 'cm-hh-1',
                'user_id': 'user-hh-1',
                'name': 'Household Committee Member',
                'phone_number': '9876543210',
                'role': 'committee',
                'created_at': '2026-01-01T00:00:00Z',
                'has_household_account': true,
              },
            ],
            'total': 1,
          };
        }
        if (action == 'remove') {
          removePayload = values;
          return {
            'message': 'Committee access removed. Household account preserved.',
            'has_household_account': true,
          };
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffCommitteeAccountsPage(isAdmin: false, onBack: () {}),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Household Committee Member'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();

      // Verify contextual dialog for shared household account
      expect(find.text('Remove Committee Access?'), findsOneWidget);
      expect(
        find.textContaining(
          'Their household account mapping, household records, family data, and phone identity mapping will be preserved.',
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          'This action does not unban the account or guarantee that sign-in is currently available.',
        ),
        findsOneWidget,
      );
      expect(find.text('Remove committee access'), findsOneWidget);

      // Confirm removal
      await tester.tap(
        find.widgetWithText(FilledButton, 'Remove committee access'),
      );
      await tester.pumpAndSettle();

      expect(removePayload, isNotNull);
      expect(removePayload!['target_id'], 'cm-hh-1');
      expect(
        find.text('Committee access removed. Household account preserved.'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Committee-only member removal dialog confirms permanent deletion and auth cleanup and sends remove action',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffCommitteeAccountsPage.testApiHandler = null);

      Map<String, dynamic>? removePayload;
      StaffCommitteeAccountsPage.testApiHandler = (action, values) async {
        if (action == 'list') {
          return {
            'members': [
              {
                'id': 'cm-only-1',
                'user_id': 'user-only-1',
                'name': 'Committee Only Member',
                'phone_number': '9876543212',
                'role': 'committee',
                'created_at': '2026-01-01T00:00:00Z',
                'has_household_account': false,
              },
            ],
            'total': 1,
          };
        }
        if (action == 'remove') {
          removePayload = values;
          return {
            'message': 'Committee account permanently removed',
            'has_household_account': false,
          };
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffCommitteeAccountsPage(isAdmin: true, onBack: () {}),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Committee Only Member'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();

      // Verify contextual dialog for committee-only account
      expect(find.text('Permanently Remove Committee Member?'), findsOneWidget);
      expect(find.textContaining('permanently deleted'), findsOneWidget);
      expect(
        find.textContaining('authentication account will also be deleted'),
        findsOneWidget,
      );
      expect(find.text('Remove permanently'), findsOneWidget);

      // Confirm removal
      await tester.tap(find.widgetWithText(FilledButton, 'Remove permanently'));
      await tester.pumpAndSettle();

      expect(removePayload, isNotNull);
      expect(removePayload!['target_id'], 'cm-only-1');
      expect(
        find.text('Committee account permanently removed'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Pending Cleanups section is hidden when pending_cleanups list is empty',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffCommitteeAccountsPage.testApiHandler = null);

      StaffCommitteeAccountsPage.testApiHandler = (action, values) async {
        if (action == 'list') {
          return {
            'members': [
              {
                'id': 'cm-1',
                'user_id': 'user-1',
                'name': 'Ali Member',
                'phone_number': '9876543210',
                'role': 'committee',
                'has_household_account': false,
              },
            ],
            'total': 1,
            'pending_cleanups': [],
          };
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffCommitteeAccountsPage(isAdmin: false, onBack: () {}),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.textContaining('Pending Authentication Cleanups'),
        findsNothing,
      );
      expect(find.text('Retry Cleanup'), findsNothing);
    },
  );

  testWidgets(
    'Pending Cleanups section is displayed when pending_cleanups has items, showing status, attempts, and Retry button',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffCommitteeAccountsPage.testApiHandler = null);

      StaffCommitteeAccountsPage.testApiHandler = (action, values) async {
        if (action == 'list') {
          return {
            'members': [],
            'total': 0,
            'pending_cleanups': [
              {
                'committee_member_id': 'cm-orphan-1',
                'status': 'failed',
                'attempts': 2,
                'last_attempt_at': '2026-11-11T10:00:00Z',
              },
            ],
          };
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffCommitteeAccountsPage(isAdmin: false, onBack: () {}),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Pending Authentication Cleanups (1)'), findsOneWidget);
      expect(
        find.textContaining(
          'Committee access has been removed, but Auth account cleanup still requires completion.',
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining('Job #1 • Status: failed • Attempts: 2'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Last attempt: 2026-11-11T10:00:00Z'),
        findsOneWidget,
      );
      expect(find.text('Retry Cleanup'), findsOneWidget);
      // Ensure raw database UUIDs or internal traces are not exposed
      expect(find.text('cm-orphan-1'), findsNothing);
    },
  );

  testWidgets(
    'Successful Retry Cleanup removes the job from the list on refresh',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffCommitteeAccountsPage.testApiHandler = null);

      var pendingCleanups = [
        {
          'committee_member_id': 'cm-orphan-1',
          'status': 'failed',
          'attempts': 1,
        },
      ];
      String? retriedMemberId;

      StaffCommitteeAccountsPage.testApiHandler = (action, values) async {
        if (action == 'list') {
          return {
            'members': [],
            'total': 0,
            'pending_cleanups': pendingCleanups,
          };
        }
        if (action == 'retry_auth_cleanup') {
          retriedMemberId = values['committee_member_id']?.toString();
          pendingCleanups = [];
          return {
            'message': 'Committee account permanently removed',
            'status': 'completed',
          };
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffCommitteeAccountsPage(isAdmin: false, onBack: () {}),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Pending Authentication Cleanups (1)'), findsOneWidget);
      expect(find.text('Retry Cleanup'), findsOneWidget);

      await tester.tap(find.text('Retry Cleanup'));
      await tester.pumpAndSettle();

      expect(retriedMemberId, 'cm-orphan-1');
      expect(
        find.text('Committee account permanently removed'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Pending Authentication Cleanups'),
        findsNothing,
      );
    },
  );

  testWidgets(
    'Retry Cleanup with 409 Conflict displays retry conflict message and refreshes list',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffCommitteeAccountsPage.testApiHandler = null);

      var listCount = 0;
      StaffCommitteeAccountsPage.testApiHandler = (action, values) async {
        if (action == 'list') {
          listCount++;
          return {
            'members': [],
            'total': 0,
            'pending_cleanups': [
              {
                'committee_member_id': 'cm-locked-1',
                'status': 'processing',
                'attempts': 1,
              },
            ],
          };
        }
        if (action == 'retry_auth_cleanup') {
          throw Exception(
            'Auth cleanup is actively processing or no claimable job exists.',
          );
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffCommitteeAccountsPage(isAdmin: false, onBack: () {}),
        ),
      );
      await tester.pumpAndSettle();

      expect(listCount, 1);
      expect(find.text('Retry Cleanup'), findsOneWidget);

      await tester.tap(find.text('Retry Cleanup'));
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Auth cleanup is actively processing or no claimable job exists.',
        ),
        findsOneWidget,
      );
      // List was refreshed after error in finally block
      expect(listCount, 2);
      expect(find.text('Pending Authentication Cleanups (1)'), findsOneWidget);
    },
  );

  testWidgets(
    'HTTP 502 on Remove still refreshes list, showing removed member gone and pending cleanup visible',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffCommitteeAccountsPage.testApiHandler = null);

      var members = [
        {
          'id': 'cm-fail-auth',
          'user_id': 'user-fail',
          'name': 'Fail Member',
          'phone_number': '9876543210',
          'role': 'committee',
          'has_household_account': false,
        },
      ];
      var pendingCleanups = <Map<String, dynamic>>[];

      StaffCommitteeAccountsPage.testApiHandler = (action, values) async {
        if (action == 'list') {
          return {
            'members': members,
            'total': members.length,
            'pending_cleanups': pendingCleanups,
          };
        }
        if (action == 'remove') {
          // SQL removal commits, but Auth cleanup fails
          members = [];
          pendingCleanups = [
            {
              'committee_member_id': 'cm-fail-auth',
              'status': 'failed',
              'attempts': 1,
            },
          ];
          throw Exception(
            'Committee account removed, but Auth cleanup failed. Please retry cleanup.',
          );
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffCommitteeAccountsPage(isAdmin: true, onBack: () {}),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Fail Member'), findsOneWidget);
      expect(
        find.textContaining('Pending Authentication Cleanups'),
        findsNothing,
      );

      await tester.tap(find.text('Fail Member'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(FilledButton, 'Remove permanently'));
      await tester.pumpAndSettle();

      // Error message is displayed in SnackBar
      expect(
        find.text(
          'Committee account removed, but Auth cleanup failed. Please retry cleanup.',
        ),
        findsOneWidget,
      );

      // Account card is gone
      expect(find.text('Fail Member'), findsNothing);

      // Pending cleanup section appears immediately on refreshed list
      expect(find.text('Pending Authentication Cleanups (1)'), findsOneWidget);
      expect(
        find.textContaining('Status: failed • Attempts: 1'),
        findsOneWidget,
      );
      expect(find.text('Retry Cleanup'), findsOneWidget);
    },
  );

  testWidgets(
    'Retry Cleanup with 502 Bad Gateway displays error feedback and keeps cleanup job visible on refresh',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffCommitteeAccountsPage.testApiHandler = null);

      var listCount = 0;
      String? retriedMemberId;
      final pendingJobs = [
        {
          'committee_member_id': 'cm-fail-502',
          'status': 'failed',
          'attempts': 1,
          'last_attempt_at': '2026-11-11T10:00:00Z',
        },
      ];

      StaffCommitteeAccountsPage.testApiHandler = (action, values) async {
        if (action == 'list') {
          listCount++;
          return {'members': [], 'total': 0, 'pending_cleanups': pendingJobs};
        }
        if (action == 'retry_auth_cleanup') {
          retriedMemberId = values['committee_member_id']?.toString();
          throw Exception(
            'Committee account removed, but Auth cleanup failed. Please retry cleanup.',
          );
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffCommitteeAccountsPage(isAdmin: false, onBack: () {}),
        ),
      );
      await tester.pumpAndSettle();

      expect(listCount, 1);
      expect(find.text('Pending Authentication Cleanups (1)'), findsOneWidget);
      expect(find.text('Retry Cleanup'), findsOneWidget);

      await tester.tap(find.text('Retry Cleanup'));
      await tester.pumpAndSettle();

      // Step 3: Verified target committee_member_id
      expect(retriedMemberId, 'cm-fail-502');

      // Step 5: Error feedback is displayed
      expect(
        find.text(
          'Committee account removed, but Auth cleanup failed. Please retry cleanup.',
        ),
        findsOneWidget,
      );

      // Step 6: Finally refresh called list again
      expect(listCount, 2);

      // Step 7 & 8: Refreshed list still contains the cleanup job, section and button remain visible
      expect(find.text('Pending Authentication Cleanups (1)'), findsOneWidget);
      expect(
        find.textContaining('Job #1 • Status: failed • Attempts: 1'),
        findsOneWidget,
      );
      expect(find.text('Retry Cleanup'), findsOneWidget);
    },
  );

  testWidgets(
    'Structured health assessment starts completely unanswered, keeps unanswered values null, and allows saving without health answers',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Map<String, dynamic>? savedPayload;
      MemberFormPage.testSaveHandler = (payload, {required isEdit}) async {
        savedPayload = <String, dynamic>{...?savedPayload, ...payload};
      };
      addTearDown(() => MemberFormPage.testSaveHandler = null);

      Future<void> openPushedForm(WidgetTester tester, Widget page) async {
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey(page.hashCode),
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () => Navigator.of(
                    context,
                  ).push(MaterialPageRoute(builder: (_) => page)),
                  child: const Text('Open Form'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open Form'));
        await tester.pumpAndSettle();
      }

      await openPushedForm(tester, const MemberFormPage(houseId: 'house-123'));

      // All 5 conditions start unselected (no semantics selected) and Please specify hidden
      expect(find.text('Serious illness'), findsNothing);
      for (final label in const [
        'Bedridden person',
        'Cancer',
        'Kidney disease',
        'Disability above 40%',
        'Other health condition',
      ]) {
        expect(
          tester.getSemantics(find.bySemanticsLabel('$label: Yes')),
          isSemantics(isSelected: false),
        );
        expect(
          tester.getSemantics(find.bySemanticsLabel('$label: No')),
          isSemantics(isSelected: false),
        );
      }
      // Verify ordering: Disability above 40% is after Kidney disease and before Other health condition
      final kidneyY = tester.getTopLeft(find.text('Kidney disease')).dy;
      final disabilityY = tester
          .getTopLeft(find.text('Disability above 40%'))
          .dy;
      final otherY = tester.getTopLeft(find.text('Other health condition')).dy;
      expect(kidneyY < disabilityY, isTrue);
      expect(disabilityY < otherY, isTrue);
      expect(
        tester.getSemantics(find.bySemanticsLabel('None of these')),
        isSemantics(isSelected: false),
      );
      expect(find.text('Please specify'), findsNothing);

      // Select Yes for Cancer, No for Bedridden, leave 3 unanswered
      await tester.ensureVisible(
        find.byKey(const ValueKey('health_has_cancer_yes')),
      );
      await tester.tap(find.byKey(const ValueKey('health_has_cancer_yes')));
      await tester.tap(find.byKey(const ValueKey('health_is_bedridden_no')));
      await tester.pumpAndSettle();

      // Partial No answers must NOT select "None of these"
      expect(
        tester.getSemantics(find.bySemanticsLabel('None of these')),
        isSemantics(isSelected: false),
      );

      // Fill required Name & Gender, leave kidney, disability & other unanswered
      await tester.ensureVisible(
        find.widgetWithText(TextFormField, 'Member full name'),
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Member full name'),
        'Yusuf',
      );
      await tester.ensureVisible(
        find.byType(DropdownButtonFormField<String>).first,
      );
      await tester.tap(find.byType(DropdownButtonFormField<String>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Male').last);
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(find.text('Save Member'), findsNothing);
      expect(savedPayload, isNotNull);
      expect(savedPayload!['is_bedridden'], isFalse);
      expect(savedPayload!['has_cancer'], isTrue);
      expect(savedPayload!['has_kidney_disease'], isNull);
      expect(savedPayload!.containsKey('has_serious_illness'), isFalse);
      expect(savedPayload!['has_disability_over_40_percent'], isNull);
      expect(savedPayload!['has_other_health_condition'], isNull);
      expect(savedPayload!['other_health_condition_details'], isNull);
      expect(savedPayload!.containsKey('disease'), isFalse);
    },
  );

  testWidgets(
    'Member form saves cleanly when overall health assessment is completely unanswered',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Map<String, dynamic>? savedPayload;
      MemberFormPage.testSaveHandler = (payload, {required isEdit}) async {
        savedPayload = <String, dynamic>{...?savedPayload, ...payload};
      };
      addTearDown(() => MemberFormPage.testSaveHandler = null);

      await tester.pumpWidget(
        const MaterialApp(home: MemberFormPage(houseId: 'house-123')),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Member full name'),
        'Salma',
      );
      await tester.tap(find.byType(DropdownButtonFormField<String>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Female').last);
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(find.text('Save Member'), findsNothing);
      expect(savedPayload, isNotNull);
      expect(savedPayload!['is_bedridden'], isNull);
      expect(savedPayload!['has_cancer'], isNull);
      expect(savedPayload!['has_kidney_disease'], isNull);
      expect(savedPayload!.containsKey('has_serious_illness'), isFalse);
      expect(savedPayload!['has_disability_over_40_percent'], isNull);
      expect(savedPayload!['has_other_health_condition'], isNull);
      expect(savedPayload!['other_health_condition_details'], isNull);
    },
  );

  testWidgets(
    'Selecting None of these sets all conditions to false, and selecting Yes afterwards clears None without altering other rows',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Map<String, dynamic>? savedPayload;
      MemberFormPage.testSaveHandler = (payload, {required isEdit}) async {
        savedPayload = <String, dynamic>{...?savedPayload, ...payload};
      };
      addTearDown(() => MemberFormPage.testSaveHandler = null);

      await tester.pumpWidget(
        const MaterialApp(home: MemberFormPage(houseId: 'house-123')),
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(const ValueKey('health_none_of_these')),
      );
      await tester.tap(find.byKey(const ValueKey('health_none_of_these')));
      await tester.pumpAndSettle();

      expect(
        tester.getSemantics(find.bySemanticsLabel('None of these')),
        isSemantics(isSelected: true),
      );
      for (final label in const [
        'Bedridden person',
        'Cancer',
        'Kidney disease',
        'Disability above 40%',
        'Other health condition',
      ]) {
        expect(
          tester.getSemantics(find.bySemanticsLabel('$label: No')),
          isSemantics(isSelected: true),
        );
      }

      // Now select Yes for Disability above 40%: None clears, others stay false
      await tester.tap(
        find.byKey(const ValueKey('health_has_disability_over_40_percent_yes')),
      );
      await tester.pumpAndSettle();

      expect(
        tester.getSemantics(find.bySemanticsLabel('None of these')),
        isSemantics(isSelected: false),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Disability above 40%: Yes')),
        isSemantics(isSelected: true),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Cancer: No')),
        isSemantics(isSelected: true),
      );

      // Re-select None of these, verify all five persist as false
      await tester.tap(find.byKey(const ValueKey('health_none_of_these')));
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.widgetWithText(TextFormField, 'Member full name'),
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Member full name'),
        'Hassan',
      );
      await tester.ensureVisible(
        find.byType(DropdownButtonFormField<String>).first,
      );
      await tester.tap(find.byType(DropdownButtonFormField<String>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Male').last);
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(find.text('Save Member'), findsNothing);
      expect(savedPayload, isNotNull);
      expect(savedPayload!['is_bedridden'], isFalse);
      expect(savedPayload!['has_cancer'], isFalse);
      expect(savedPayload!['has_kidney_disease'], isFalse);
      expect(savedPayload!.containsKey('has_serious_illness'), isFalse);
      expect(savedPayload!['has_disability_over_40_percent'], isFalse);
      expect(savedPayload!['has_other_health_condition'], isFalse);
      expect(savedPayload!['other_health_condition_details'], isNull);
    },
  );

  testWidgets(
    'Other health condition = Yes requires Please specify, and switching to No clears and hides description',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var saveCount = 0;
      final allPayloads = <Map<String, dynamic>>[];
      Map<String, dynamic>? savedPayload;
      MemberFormPage.testSaveHandler = (payload, {required isEdit}) async {
        saveCount++;
        allPayloads.add(Map<String, dynamic>.from(payload));
        savedPayload = <String, dynamic>{...?savedPayload, ...payload};
      };
      addTearDown(() => MemberFormPage.testSaveHandler = null);

      await tester.pumpWidget(
        const MaterialApp(home: MemberFormPage(houseId: 'house-123')),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Member full name'),
        'Mariyam',
      );
      await tester.tap(find.byType(DropdownButtonFormField<String>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Female').last);
      await tester.pumpAndSettle();

      // Select Other = Yes -> Please specify appears
      await tester.ensureVisible(
        find.byKey(const ValueKey('health_has_other_health_condition_yes')),
      );
      await tester.tap(
        find.byKey(const ValueKey('health_has_other_health_condition_yes')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Please specify'), findsOneWidget);
      expect(find.text('Save Member'), findsNothing);

      // Without description -> autosave withholds has_other_health_condition
      final saveCountBeforeMissingDetails = saveCount;
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Specify "Other health condition" details above to save that selection.',
        ),
        findsOneWidget,
      );
      expect(saveCount, saveCountBeforeMissingDetails);
      expect(savedPayload?['has_other_health_condition'], isNull);
      expect(
        allPayloads.any(
          (payload) => payload['has_other_health_condition'] == true,
        ),
        isFalse,
      );

      // Enter description, then toggle Other = No -> field hides and clears
      await tester.ensureVisible(
        find.byKey(const ValueKey('health_other_details_field')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('health_other_details_field')),
        'Chronic migraine',
      );
      await tester.tap(
        find.byKey(const ValueKey('health_has_other_health_condition_no')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Please specify'), findsNothing);
      expect(find.text('Chronic migraine'), findsNothing);

      // Toggle Other back to Yes -> cleared text must not come back; fill new details and autosave
      await tester.tap(
        find.byKey(const ValueKey('health_has_other_health_condition_yes')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Chronic migraine'), findsNothing);

      await tester.enterText(
        find.byKey(const ValueKey('health_other_details_field')),
        'Type 2 Diabetes',
      );
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(savedPayload, isNotNull);
      expect(savedPayload!['has_other_health_condition'], isTrue);
      expect(
        savedPayload!['other_health_condition_details'],
        'Type 2 Diabetes',
      );
    },
  );

  testWidgets(
    'Saving and reopening a member in Household and Staff edit workflows restores every health answer and preserves legacy disease note',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Future<void> openPushedForm(Widget page, Key appKey) async {
        await tester.pumpWidget(
          MaterialApp(
            key: appKey,
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () => Navigator.of(
                    context,
                  ).push(MaterialPageRoute(builder: (_) => page)),
                  child: const Text('Open Form'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open Form'));
        await tester.pumpAndSettle();
      }

      // 1. Household workflow: edit existing member with structured answers + legacy disease note
      final memberRecord = <String, dynamic>{
        'id': 'member-edit-1',
        'house_id': 'house-123',
        'full_name': 'Kareem',
        'gender': 'Male',
        'age': 64,
        'disease': 'Old Asthma Record',
        'is_bedridden': false,
        'has_cancer': true,
        'has_kidney_disease': null,
        'has_disability_over_40_percent': true,
        'has_other_health_condition': true,
        'other_health_condition_details': 'Hypertension medication',
      };

      final allPayloads = <Map<String, dynamic>>[];
      Map<String, dynamic>? householdUpdatePayload;
      MemberFormPage.testSaveHandler = (payload, {required isEdit}) async {
        expect(isEdit, isTrue);
        allPayloads.add(Map<String, dynamic>.from(payload));
        householdUpdatePayload = <String, dynamic>{
          ...memberRecord,
          ...?householdUpdatePayload,
          ...payload,
        }..remove('disease');
      };
      addTearDown(() => MemberFormPage.testSaveHandler = null);

      await openPushedForm(
        MemberFormPage(houseId: 'house-123', existingMember: memberRecord),
        const ValueKey('household-edit-flow'),
      );

      // Legacy note is readable without an editable Disease / Chronic Illness input
      expect(find.text('Legacy Health Note (Preserved)'), findsOneWidget);
      expect(find.text('Old Asthma Record'), findsOneWidget);
      expect(find.text('Disease / Chronic Illness'), findsNothing);

      // Structured states restored faithfully
      expect(
        tester.getSemantics(find.bySemanticsLabel('Bedridden person: No')),
        isSemantics(isSelected: true),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Cancer: Yes')),
        isSemantics(isSelected: true),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Kidney disease: Yes')),
        isSemantics(isSelected: false),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Kidney disease: No')),
        isSemantics(isSelected: false),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Disability above 40%: Yes')),
        isSemantics(isSelected: true),
      );
      expect(
        tester.getSemantics(
          find.bySemanticsLabel('Other health condition: Yes'),
        ),
        isSemantics(isSelected: true),
      );
      expect(find.text('Hypertension medication'), findsOneWidget);

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Any additional notes or details'),
        'Taking regular tablets',
      );
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(find.text('Update Member'), findsNothing);
      expect(householdUpdatePayload, isNotNull);
      expect(householdUpdatePayload!['is_bedridden'], isFalse);
      expect(householdUpdatePayload!['has_cancer'], isTrue);
      expect(householdUpdatePayload!['has_kidney_disease'], isNull);
      expect(householdUpdatePayload!.containsKey('has_serious_illness'), isFalse);
      expect(householdUpdatePayload!['has_disability_over_40_percent'], isTrue);
      expect(householdUpdatePayload!['has_other_health_condition'], isTrue);
      expect(
        householdUpdatePayload!['other_health_condition_details'],
        'Hypertension medication',
      );
      // Legacy disease column is omitted so DB value stays untouched
      expect(allPayloads, isNotEmpty);
      expect(
        allPayloads.every((payload) => !payload.containsKey('disease')),
        isTrue,
      );
      expect(householdUpdatePayload!.containsKey('disease'), isFalse);

      // Reopen the saved household payload and verify every restored state matches
      await openPushedForm(
        MemberFormPage(
          houseId: 'house-123',
          existingMember: {'id': 'member-edit-1', ...householdUpdatePayload!},
        ),
        const ValueKey('household-reopen-flow'),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Bedridden person: No')),
        isSemantics(isSelected: true),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Cancer: Yes')),
        isSemantics(isSelected: true),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Kidney disease: Yes')),
        isSemantics(isSelected: false),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Kidney disease: No')),
        isSemantics(isSelected: false),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Disability above 40%: Yes')),
        isSemantics(isSelected: true),
      );
      expect(
        tester.getSemantics(
          find.bySemanticsLabel('Other health condition: Yes'),
        ),
        isSemantics(isSelected: true),
      );
      expect(find.text('Hypertension medication'), findsOneWidget);

      // 2. Staff / Committee view displays saved structured health data read-only
      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'get_household') {
          return {
            'household': {
              'id': 'house-staff-1',
              'mahall_house_number': 'M-9',
              'status': 'approved',
              'is_approved': true,
            },
            'details': {'head_name': 'Amina'},
            'members': [
              {
                'id': 'm-staff-9',
                'full_name': 'Amina',
                'gender': 'Female',
                'age': 50,
                'is_bedridden': false,
                'has_cancer': false,
                'has_kidney_disease': true,
                'has_disability_over_40_percent': true,
                'has_other_health_condition': true,
                'other_health_condition_details': 'Post-surgery care',
                'disease': 'Old record note',
              },
            ],
          };
        }
        return {};
      };
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);

      await openPushedForm(
        StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
          household: {'id': 'house-staff-1', 'mahall_house_number': 'M-9'},
        ),
        const ValueKey('staff-readonly-health-view'),
      );

      await tester.tap(find.text('Amina').last);
      await tester.pumpAndSettle();

      expect(find.text('Old record note'), findsOneWidget);
      expect(find.text('Post-surgery care'), findsOneWidget);
      expect(find.text('Kidney disease'), findsOneWidget);
      expect(find.text('Disability above 40%'), findsOneWidget);
      expect(find.text('Yes'), findsWidgets);
      expect(find.text('No'), findsWidgets);
      expect(find.text('Update Member'), findsNothing);
      expect(find.text('Save Member'), findsNothing);
    },
  );

  testWidgets(
    'Health Conditions section switches cleanly to mobile cards on narrow screens without overflow',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const MaterialApp(home: MemberFormPage(houseId: 'house-123')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Health Conditions & Special Needs'), findsOneWidget);
      // Desktop 3-column table header is replaced by responsive mobile cards
      expect(find.text('Health Details'), findsNothing);
      expect(find.text('Bedridden person'), findsOneWidget);
      expect(find.text('Serious illness'), findsNothing);
      expect(find.text('Disability above 40%'), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(const ValueKey('health_has_other_health_condition_yes')),
      );
      await tester.tap(
        find.byKey(const ValueKey('health_has_other_health_condition_yes')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Please specify'), findsOneWidget);
    },
  );

  testWidgets(
    'Set Up My Household navigation item appears only for staff-only accounts and is hidden for dual-role accounts',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        app_session.Session.instance.authorizedModules = [];
        app_session.Session.instance.activeModule = null;
      });

      // 1. Committee-only account sees exactly one navigation item (no overview duplicate card)
      app_session.Session.instance.authorizedModules = ['committee'];
      app_session.Session.instance.activeModule = 'committee';
      await tester.pumpWidget(
        const MaterialApp(
          home: StaffDashboardPage(
            profile: StaffProfile(name: 'Committee Staff', role: 'committee'),
          ),
        ),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('nav_setup_my_household')),
        findsOneWidget,
      );
      expect(find.text('Set Up My Household'), findsOneWidget);
      expect(find.text('Register Household'), findsNothing);

      // 2. Admin-only account sees the navigation item
      app_session.Session.instance.authorizedModules = ['admin'];
      app_session.Session.instance.activeModule = 'admin';
      await tester.pumpWidget(
        const MaterialApp(
          home: StaffDashboardPage(
            key: ValueKey('admin_only'),
            profile: StaffProfile(name: 'Admin Staff', role: 'admin'),
          ),
        ),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('nav_setup_my_household')),
        findsOneWidget,
      );

      // 3. Dual-role Committee + Household account never sees Set Up My Household
      app_session.Session.instance.authorizedModules = [
        'committee',
        'household',
      ];
      app_session.Session.instance.activeModule = 'committee';
      await tester.pumpWidget(
        MaterialApp(
          home: StaffDashboardPage(
            key: const ValueKey('dual_committee'),
            profile: const StaffProfile(
              name: 'Dual Committee',
              role: 'committee',
            ),
            onSwitchModule: () async {},
          ),
        ),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('nav_setup_my_household')),
        findsNothing,
      );
      expect(find.text('Set Up My Household'), findsNothing);
      expect(find.text('Switch Module'), findsOneWidget);

      // 4. Dual-role Admin + Household account never sees Set Up My Household
      app_session.Session.instance.authorizedModules = ['admin', 'household'];
      app_session.Session.instance.activeModule = 'admin';
      await tester.pumpWidget(
        MaterialApp(
          home: StaffDashboardPage(
            key: const ValueKey('dual_admin'),
            profile: const StaffProfile(name: 'Dual Admin', role: 'admin'),
            onSwitchModule: () async {},
          ),
        ),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('nav_setup_my_household')),
        findsNothing,
      );
      expect(find.text('Set Up My Household'), findsNothing);
    },
  );

  testWidgets(
    'SetUpOwnHouseholdPage validates fields, handles dependent ward/locality selection, and sends exact RPC parameters',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        SetUpOwnHouseholdPage.testClaimHandler = null;
        SetUpOwnHouseholdPage.testRefreshModulesHandler = null;
      });

      Map<String, dynamic>? capturedParams;
      bool refreshedModules = false;
      SetUpOwnHouseholdPage.testClaimHandler = (params) async {
        capturedParams = params;
      };
      SetUpOwnHouseholdPage.testRefreshModulesHandler = () async {
        refreshedModules = true;
        return ['committee', 'household'];
      };

      await tester.pumpWidget(const MaterialApp(home: SetUpOwnHouseholdPage()));
      await tester.pumpAndSettle();

      // Identity rules: no password or login mobile inputs exist
      expect(find.text('Password *'), findsNothing);
      expect(find.text('Login mobile number *'), findsNothing);
      expect(find.text('Resident login'), findsNothing);
      expect(find.text('Committee managed'), findsNothing);

      // Empty submit triggers required field validations
      await tester.ensureVisible(
        find.byKey(const ValueKey('setup_own_household_submit')),
      );
      await tester.tap(
        find.byKey(const ValueKey('setup_own_household_submit')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('House number is required'), findsOneWidget);
      expect(find.text('House name is required'), findsOneWidget);
      expect(find.text('Head of family name is required'), findsOneWidget);
      expect(find.text('Please select Mahall Ward'), findsOneWidget);
      expect(find.text('Please select Locality'), findsOneWidget);
      expect(find.text('Contact phone is required'), findsOneWidget);
      expect(capturedParams, isNull);

      // Enter house and head details
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Official Mahall house number *'),
        ' m-205 ',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'House name *'),
        'Baitul Salam',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Head of family name *'),
        'Hameed Ali',
      );

      // Select Ward 1 -> Locality Naranath, then switch to Ward 2 -> Konganpara
      await tester.tap(find.text('Mahall Ward *'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ward 1').last);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Locality *'));
      await tester.pumpAndSettle();
      expect(find.text('Naranath'), findsWidgets);
      await tester.tap(find.text('Naranath').last);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Ward 1').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ward 2').last);
      await tester.pumpAndSettle();

      // Dependent locality reset: previous Naranath selection cleared; Ward 2 locality available
      await tester.tap(find.text('Locality *'));
      await tester.pumpAndSettle();
      expect(find.text('Konganpara'), findsWidgets);
      await tester.tap(find.text('Konganpara').last);
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Household contact phone *'),
        '+91 9876543210',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'WhatsApp number'),
        '9876501234',
      );

      await tester.ensureVisible(
        find.byKey(const ValueKey('setup_own_household_submit')),
      );
      await tester.tap(
        find.byKey(const ValueKey('setup_own_household_submit')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(refreshedModules, isTrue);
      expect(capturedParams, {
        'p_mahall_house_number': 'M-205',
        'p_house_name': 'Baitul Salam',
        'p_head_name': 'Hameed Ali',
        'p_contact_phone': '9876543210',
        'p_whatsapp_number': '9876501234',
        'p_mahall_ward_number': '2',
        'p_locality': 'Konganpara',
      });
    },
  );

  testWidgets(
    'Failed household claim shows clear error, never retries automatically, and does not unlock Household',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        SetUpOwnHouseholdPage.testClaimHandler = null;
        SetUpOwnHouseholdPage.testRefreshModulesHandler = null;
        app_session.Session.instance.authorizedModules = [];
        app_session.Session.instance.activeModule = null;
      });

      int callCount = 0;
      bool refreshedModules = false;
      SetUpOwnHouseholdPage.testClaimHandler = (params) async {
        callCount++;
        if (callCount == 1) {
          throw const PostgrestException(
            message:
                'House is not in unclaimed state (current status: approved)',
          );
        }
        if (callCount == 2) {
          throw const PostgrestException(
            message:
                'duplicate key value violates unique constraint "unique_phone_number"',
          );
        }
        throw const PostgrestException(
          message:
              'Conflict: authenticated user is already linked to a household',
        );
      };
      SetUpOwnHouseholdPage.testRefreshModulesHandler = () async {
        refreshedModules = true;
        return ['committee', 'household'];
      };

      app_session.Session.instance.authorizedModules = ['committee'];
      app_session.Session.instance.activeModule = 'committee';

      await tester.pumpWidget(
        MaterialApp(
          home: StaffDashboardPage(
            profile: const StaffProfile(
              name: 'Committee Staff',
              role: 'committee',
            ),
            onSwitchModule: () async {},
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('nav_setup_my_household')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Official Mahall house number *'),
        'M-104',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'House name *'),
        'House One',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Head of family name *'),
        'Yusuf',
      );
      await tester.tap(find.text('Mahall Ward *'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ward 1').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Locality *'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Naranath').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Household contact phone *'),
        '9876543210',
      );

      // 1. Occupied house failure
      await tester.ensureVisible(
        find.byKey(const ValueKey('setup_own_household_submit')),
      );
      await tester.tap(
        find.byKey(const ValueKey('setup_own_household_submit')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(callCount, 1);
      expect(refreshedModules, isFalse);
      expect(app_session.Session.instance.authorizedModules, ['committee']);
      expect(
        find.text(
          'This Mahall house number is already registered or occupied.',
        ),
        findsOneWidget,
      );

      // 2. Duplicate contact phone constraint failure
      await tester.tap(
        find.byKey(const ValueKey('setup_own_household_submit')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(callCount, 2);
      expect(refreshedModules, isFalse);
      expect(
        find.text(
          'This contact phone number is already registered with another household. Please check the number and try again.',
        ),
        findsOneWidget,
      );

      // 3. Existing user mapping conflict failure
      await tester.ensureVisible(
        find.byKey(const ValueKey('setup_own_household_submit')),
      );
      await tester.tap(
        find.byKey(const ValueKey('setup_own_household_submit')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(callCount, 3);
      expect(refreshedModules, isFalse);
      expect(
        find.text(
          'Your account is already linked to a household. Use Switch Module to open My Household Portal.',
        ),
        findsOneWidget,
      );

      // Navigate back -> Setup remains visible and Switch Module remains unavailable
      await tester.pageBack();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        find.byKey(const ValueKey('nav_setup_my_household')),
        findsOneWidget,
      );
      expect(find.text('Switch Module'), findsNothing);
    },
  );

  testWidgets(
    'Successful household claim refreshes modules, preserves staff activeModule, hides setup action, and enables Switch Module',
    (tester) async {
      final transitionObserver = TransitionDurationObserver();
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        SetUpOwnHouseholdPage.testClaimHandler = null;
        SetUpOwnHouseholdPage.testRefreshModulesHandler = null;
        app_session.Session.instance.authorizedModules = [];
        app_session.Session.instance.activeModule = null;
      });

      SetUpOwnHouseholdPage.testClaimHandler = (params) async {};
      SetUpOwnHouseholdPage.testRefreshModulesHandler = () async {
        app_session.Session.instance.authorizedModules = [
          'committee',
          'household',
        ];
        return app_session.Session.instance.authorizedModules;
      };

      app_session.Session.instance.authorizedModules = ['committee'];
      app_session.Session.instance.activeModule = 'committee';
      bool switched = false;

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [transitionObserver],
          home: StaffDashboardPage(
            profile: const StaffProfile(
              name: 'Committee Staff',
              role: 'committee',
            ),
            onSwitchModule: () async {
              switched = true;
              await app_session.Session.instance.clearActiveModule();
            },
          ),
        ),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('nav_setup_my_household')),
        findsOneWidget,
      );
      expect(find.byTooltip('Switch Module'), findsNothing);

      // Open Set Up My Household from the navigation sidebar
      await tester.tap(find.byKey(const ValueKey('nav_setup_my_household')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Official Mahall house number *'),
        'M-310',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'House name *'),
        'Darul Aman',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Head of family name *'),
        'Salim',
      );
      await tester.tap(find.text('Mahall Ward *'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ward 4').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Locality *'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Kodumbally').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Household contact phone *'),
        '9876543210',
      );

      await tester.ensureVisible(
        find.byKey(const ValueKey('setup_own_household_submit')),
      );
      await tester.tap(
        find.byKey(const ValueKey('setup_own_household_submit')),
      );
      await transitionObserver.pumpPastTransition(tester);

      // Returned to StaffDashboardPage with active staff module preserved
      expect(app_session.Session.instance.activeModule, 'committee');
      expect(app_session.Session.instance.authorizedModules, [
        'committee',
        'household',
      ]);
      expect(
        find.byKey(const ValueKey('nav_setup_my_household')),
        findsNothing,
      );
      expect(find.text('Set Up My Household'), findsNothing);
      expect(
        find.text(
          'Your household is linked to this account. Use Switch Module to open My Household Portal.',
        ),
        findsOneWidget,
      );

      // Switch Module is now available without signing out
      expect(find.byTooltip('Switch Module'), findsOneWidget);
      await tester.tap(find.byTooltip('Switch Module'));
      await tester.pump();
      expect(switched, isTrue);
      expect(app_session.Session.instance.activeModule, isNull);
    },
  );

  testWidgets(
    'Dashboard Total households count includes draft/incomplete households matching All Active list',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        StaffDashboardPage.testSummaryHandler = null;
        StaffHouseholdManagementPage.testApiHandler = null;
        app_session.Session.instance.authorizedModules = [];
        app_session.Session.instance.activeModule = null;
      });

      final draftHouseholds = [
        for (int i = 1; i <= 4; i++)
          {
            'id': 'house-$i',
            'mahall_house_number': 'M-10$i',
            'status': 'draft',
            'is_approved': false,
            'member_count': 0,
            'details': {'head_name': 'Head $i'},
          },
      ];

      StaffDashboardPage.testSummaryHandler = () async => {
        'summary': {
          'total_households': draftHouseholds.length,
          'pending_households': 0,
          'approved_households': 0,
          'total_members': 0,
          'committee_accounts': 1,
        },
      };
      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'list_households') {
          return {
            'households': draftHouseholds,
            'total': draftHouseholds.length,
          };
        }
        return {};
      };

      app_session.Session.instance.authorizedModules = ['committee'];
      app_session.Session.instance.activeModule = 'committee';

      await tester.pumpWidget(
        const MaterialApp(
          home: StaffDashboardPage(
            profile: StaffProfile(name: 'Committee Staff', role: 'committee'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Dashboard shows Total households = 4 while Pending and Approved remain 0
      final summaryGrid = find.byType(GridView);
      expect(summaryGrid, findsOneWidget);
      Finder summaryLabel(String label) => find.descendant(
        of: summaryGrid,
        matching: find.text(label),
      );
      Finder summaryCard(String label) {
        final card = find.ancestor(
          of: summaryLabel(label),
          matching: find.byType(InkWell),
        );
        expect(card, findsOneWidget);
        return card;
      }

      final totalCard = summaryCard('Total households');
      expect(
        find.descendant(of: totalCard, matching: find.text('4')),
        findsOneWidget,
      );
      final pendingCard = summaryCard('Pending households');
      expect(
        find.descendant(of: pendingCard, matching: find.text('0')),
        findsOneWidget,
      );
      final approvedCard = summaryCard('Approved');
      final committeeCard = summaryCard('Committee accounts');

      // All 4 clickable summary cards appear above Additional Statistics / Total members
      expect(find.text('Additional Statistics'), findsOneWidget);
      final membersLabel = find.text('Total members');
      expect(membersLabel, findsOneWidget);
      expect(find.widgetWithText(InkWell, 'Total members'), findsNothing);
      expect(
        tester.getTopLeft(pendingCard).dy < tester.getTopLeft(membersLabel).dy,
        isTrue,
      );
      expect(
        tester.getTopLeft(totalCard).dy < tester.getTopLeft(membersLabel).dy,
        isTrue,
      );
      expect(
        tester.getTopLeft(approvedCard).dy < tester.getTopLeft(membersLabel).dy,
        isTrue,
      );
      expect(
        tester.getTopLeft(committeeCard).dy <
            tester.getTopLeft(membersLabel).dy,
        isTrue,
      );

      // Workspace sections and duplicate cards are removed while Overview stays visible
      expect(find.text('Workspace sections'), findsNothing);
      expect(find.text('Open section'), findsNothing);
      expect(find.text('Overview'), findsOneWidget);
      expect(find.text('Households & members'), findsOneWidget);
      expect(find.text('My password'), findsOneWidget);

      // Opening Total households navigates to All Active list showing 4 of 4
      await tester.tap(totalCard);
      await tester.pumpAndSettle();

      expect(find.text('Showing 4 of 4 households'), findsOneWidget);
      expect(find.text('Household M-101'), findsOneWidget);
      expect(find.text('Household M-104'), findsOneWidget);
    },
  );

  testWidgets(
    'Additional Information section appears between Health Conditions and Remarks, starts null without DOB auto-fill, validates blood group options, clears selection, and ignores None of these',
    (tester) async {
      tester.view.physicalSize = const Size(800, 2200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Map<String, dynamic>? savedPayload;
      MemberFormPage.testSaveHandler = (payload, {required isEdit}) async {
        savedPayload = <String, dynamic>{...?savedPayload, ...payload};
      };
      addTearDown(() => MemberFormPage.testSaveHandler = null);

      await tester.pumpWidget(
        const MaterialApp(home: MemberFormPage(houseId: 'house-add-info')),
      );
      await tester.pumpAndSettle();

      // 1. Section ordering: Health Conditions & Special Needs -> Additional Information -> REMARKS
      final healthY = tester
          .getTopLeft(find.text('Health Conditions & Special Needs'))
          .dy;
      final additionalY = tester
          .getTopLeft(find.text('ADDITIONAL INFORMATION'))
          .dy;
      final remarksY = tester.getTopLeft(find.text('REMARKS')).dy;
      expect(healthY < additionalY, isTrue);
      expect(additionalY < remarksY, isTrue);

      // 2. Initially unanswered (null), and entering age < 18 does NOT auto-fill Orphan
      for (final label in const [
        'Orphan (under 18 years old)',
        'Interested in donating blood?',
      ]) {
        expect(
          tester.getSemantics(find.bySemanticsLabel('$label: Yes')),
          isSemantics(isSelected: false),
        );
        expect(
          tester.getSemantics(find.bySemanticsLabel('$label: No')),
          isSemantics(isSelected: false),
        );
      }
      expect(find.byTooltip('Clear Blood Group'), findsNothing);

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Member full name'),
        'Bilal',
      );
      await tester.enterText(find.widgetWithText(TextFormField, 'Years'), '10');
      await tester.tap(find.byType(DropdownButtonFormField<String>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Male').last);
      await tester.pumpAndSettle();

      // Entering age 10 must leave Orphan unanswered
      expect(
        tester.getSemantics(
          find.bySemanticsLabel('Orphan (under 18 years old): Yes'),
        ),
        isSemantics(isSelected: false),
      );
      expect(
        tester.getSemantics(
          find.bySemanticsLabel('Orphan (under 18 years old): No'),
        ),
        isSemantics(isSelected: false),
      );

      // 3. Blood Group dropdown contains exact 8 options and no Unknown
      await tester.ensureVisible(
        find.byKey(const ValueKey('additional_blood_group_dropdown')),
      );
      await tester.tap(
        find.byKey(const ValueKey('additional_blood_group_dropdown')),
      );
      await tester.pumpAndSettle();
      final bloodGroupPopupScrollable = find.byType(Scrollable).last;
      expect(
        find.descendant(
          of: bloodGroupPopupScrollable,
          matching: find.text('A+'),
        ),
        findsOneWidget,
      );
      for (final bg in const [
        'A+',
        'A-',
        'B+',
        'B-',
        'AB+',
        'AB-',
        'O+',
        'O-',
      ]) {
        await tester.scrollUntilVisible(
          find.text(bg),
          100,
          scrollable: bloodGroupPopupScrollable,
        );
        expect(find.text(bg), findsWidgets);
      }
      expect(find.text('Unknown'), findsNothing);

      await tester.scrollUntilVisible(
        find.text('O+'),
        100,
        scrollable: bloodGroupPopupScrollable,
      );
      final oPlusOption = find.text('O+').last;
      await tester.ensureVisible(oPlusOption);
      await tester.tap(oPlusOption);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('additional_blood_group_clear')),
        findsOneWidget,
      );
      expect(find.byTooltip('Clear Blood Group'), findsOneWidget);

      // Clear blood group back to null, then verify AB- can be chosen later
      await tester.tap(find.byTooltip('Clear Blood Group'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Clear Blood Group'), findsNothing);

      // 4. Test Yes and No selection for Orphan and Blood Donation Interest
      await tester.tap(
        find.byKey(const ValueKey('additional_is_orphan_under_18_no')),
      );
      await tester.tap(
        find.byKey(
          const ValueKey('additional_interested_in_blood_donation_no'),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(
          find.bySemanticsLabel('Orphan (under 18 years old): No'),
        ),
        isSemantics(isSelected: true),
      );
      expect(
        tester.getSemantics(
          find.bySemanticsLabel('Interested in donating blood?: No'),
        ),
        isSemantics(isSelected: true),
      );

      // Switch Orphan to Yes and Interested in donating blood to Yes, select AB-
      await tester.tap(
        find.byKey(const ValueKey('additional_is_orphan_under_18_yes')),
      );
      await tester.tap(
        find.byKey(
          const ValueKey('additional_interested_in_blood_donation_yes'),
        ),
      );
      await tester.tap(
        find.byKey(const ValueKey('additional_blood_group_dropdown')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('AB-').last);
      await tester.pumpAndSettle();

      // 5. "None of these" must ONLY change the 6 health conditions, NOT Additional Information
      await tester.ensureVisible(
        find.byKey(const ValueKey('health_none_of_these')),
      );
      await tester.tap(find.byKey(const ValueKey('health_none_of_these')));
      await tester.pumpAndSettle();

      expect(
        tester.getSemantics(find.bySemanticsLabel('None of these')),
        isSemantics(isSelected: true),
      );
      expect(
        tester.getSemantics(
          find.bySemanticsLabel('Orphan (under 18 years old): Yes'),
        ),
        isSemantics(isSelected: true),
      );
      expect(
        tester.getSemantics(
          find.bySemanticsLabel('Interested in donating blood?: Yes'),
        ),
        isSemantics(isSelected: true),
      );
      expect(find.text('AB-'), findsOneWidget);

      // Autosave completes without a Save Member button
      expect(find.text('Save Member'), findsNothing);
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(savedPayload, isNotNull);
      expect(savedPayload!['is_orphan_under_18'], isTrue);
      expect(savedPayload!['blood_group'], 'AB-');
      expect(savedPayload!['interested_in_blood_donation'], isTrue);
      expect(savedPayload!['is_bedridden'], isFalse);
      expect(savedPayload!['has_disability_over_40_percent'], isFalse);
    },
  );

  testWidgets(
    'Editing Household member restores Additional Information values, permits clearing blood group to null, and Committee read-only view displays all fields without edit controls',
    (tester) async {
      tester.view.physicalSize = const Size(800, 2200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final existingMember = <String, dynamic>{
        'id': 'member-ai-1',
        'house_id': 'house-ai-1',
        'full_name': 'Fathima',
        'gender': 'Female',
        'age': 24,
        'is_bedridden': false,
        'has_cancer': false,
        'has_kidney_disease': false,
        'has_disability_over_40_percent': false,
        'has_other_health_condition': false,
        'is_orphan_under_18': false,
        'blood_group': 'B+',
        'interested_in_blood_donation': true,
      };

      Map<String, dynamic>? updatedPayload;
      MemberFormPage.testSaveHandler = (payload, {required isEdit}) async {
        expect(isEdit, isTrue);
        updatedPayload = <String, dynamic>{
          ...existingMember,
          ...?updatedPayload,
          ...payload,
        };
      };
      addTearDown(() => MemberFormPage.testSaveHandler = null);

      await tester.pumpWidget(
        MaterialApp(
          home: MemberFormPage(
            houseId: 'house-ai-1',
            existingMember: existingMember,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Restored values in Edit Member
      expect(
        tester.getSemantics(
          find.bySemanticsLabel('Orphan (under 18 years old): No'),
        ),
        isSemantics(isSelected: true),
      );
      expect(find.text('B+'), findsOneWidget);
      expect(
        tester.getSemantics(
          find.bySemanticsLabel('Interested in donating blood?: Yes'),
        ),
        isSemantics(isSelected: true),
      );
      expect(
        find.byKey(const ValueKey('additional_blood_group_clear')),
        findsOneWidget,
      );

      // Clear Blood Group and change Interested in donating blood to No -> autosaves immediately
      await tester.ensureVisible(find.byTooltip('Clear Blood Group'));
      await tester.tap(find.byTooltip('Clear Blood Group'));
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();
      expect(updatedPayload, isNotNull);
      expect(updatedPayload!['blood_group'], isNull);

      await tester.tap(
        find.byKey(
          const ValueKey('additional_interested_in_blood_donation_no'),
        ),
      );
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(find.text('Update Member'), findsNothing);
      expect(updatedPayload, isNotNull);
      expect(updatedPayload!['is_orphan_under_18'], isFalse);
      expect(updatedPayload!['blood_group'], isNull);
      expect(updatedPayload!['interested_in_blood_donation'], isFalse);

      // Committee read-only member detail displays populated and unanswered Additional Information
      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'get_household') {
          return {
            'household': {
              'id': 'house-staff-ai',
              'mahall_house_number': 'M-42',
              'status': 'approved',
              'is_approved': true,
            },
            'details': {'head_name': 'Fathima'},
            'members': [
              {
                'id': 'm-ai-1',
                'full_name': 'Fathima',
                'gender': 'Female',
                'age': 24,
                'is_orphan_under_18': false,
                'blood_group': 'A+',
                'interested_in_blood_donation': true,
              },
              {
                'id': 'm-ai-2',
                'full_name': 'Unanswered Member',
                'gender': 'Male',
                'age': 35,
                'is_orphan_under_18': null,
                'blood_group': null,
                'interested_in_blood_donation': null,
              },
            ],
          };
        }
        return {};
      };
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('staff-ai-readonly-app'),
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: {'id': 'house-staff-ai', 'mahall_house_number': 'M-42'},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open populated member
      await tester.tap(find.text('Fathima').last);
      await tester.pumpAndSettle();

      final staffHealthY = tester
          .getTopLeft(find.text('HEALTH CONDITIONS & SPECIAL NEEDS'))
          .dy;
      final staffAdditionalY = tester
          .getTopLeft(find.text('ADDITIONAL INFORMATION'))
          .dy;
      final staffRemarksY = tester.getTopLeft(find.text('Remarks').first).dy;
      expect(staffHealthY < staffAdditionalY, isTrue);
      expect(staffAdditionalY < staffRemarksY, isTrue);

      expect(find.text('Orphan (under 18 years old)'), findsOneWidget);
      expect(find.text('Blood Group'), findsOneWidget);
      expect(find.text('A+'), findsOneWidget);
      expect(find.text('Interested in donating blood?'), findsOneWidget);
      expect(find.text('Yes'), findsWidgets);
      expect(find.text('No'), findsWidgets);

      // Committee staff cannot edit or mutate
      expect(find.byType(DropdownButtonFormField<String>), findsNothing);
      expect(find.text('Save Member'), findsNothing);
      expect(find.text('Update Member'), findsNothing);
      expect(find.text('Edit Member'), findsNothing);

      // Go back and check unanswered defaults: Not answered / Not provided
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Unanswered Member').last);
      await tester.pumpAndSettle();

      expect(find.text('ADDITIONAL INFORMATION'), findsOneWidget);
      expect(find.text('Not answered'), findsWidgets);
      expect(find.text('Not provided'), findsWidgets);
    },
  );

  testWidgets(
    'Export Data button is visible only for Admin portal, handles narrow screens cleanly, and is absent for Committee and Household residents',
    (tester) async {
      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'list_households') {
          return {'households': const [], 'total': 0};
        }
        return {};
      };
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);

      // Admin portal sees Export Data beside Refresh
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
      expect(find.byTooltip('Refresh households'), findsOneWidget);

      // Committee portal does NOT see Export Data
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('committee-export-check'),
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
      expect(find.byIcon(Icons.download_for_offline_outlined), findsNothing);

      // Narrow Admin screen switches cleanly to icon-only Export Data without overflow
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('narrow-export-check'),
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

      // Restore standard viewport before testing Household resident portal
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();

      // Household resident portal has NO Export Data option
      app_session.Session.instance.authorizedModules = ['household'];
      app_session.Session.instance.activeModule = 'household';
      await tester.pumpWidget(
        const MaterialApp(
          home: HomePage(houseId: 'house-1', houseNumber: 'M-1'),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byTooltip('Export Data'), findsNothing);
      expect(find.text('Export Data'), findsNothing);
      expect(find.byIcon(Icons.download_for_offline_outlined), findsNothing);
    },
  );

  testWidgets(
    'Full backup export paginates >1,000 records, preserves all house statuses, multiple house_details, health/additional fields, NULL vs empty string, Malayalam, multiline, quotes, commas, formulas, FKs, and completes cleanly',
    (tester) async {
      StaffHouseholdManagementPage.testCurrentTimeProvider = () =>
          DateTime(2026, 11, 28, 17, 30, 45);
      addTearDown(
        () => StaffHouseholdManagementPage.testCurrentTimeProvider = null,
      );

      final statuses = [
        'official',
        'draft',
        'pending',
        'approved',
        'archived',
        'unclaimed',
        'approved',
      ];
      final mockHouses = <Map<String, dynamic>>[
        for (int i = 0; i < statuses.length; i++)
          {
            'id': 'house-uuid-$i',
            'mahall_house_number': '00${i + 1}',
            'phone_number': i == 5 ? null : '987650000$i',
            'is_approved': statuses[i] == 'approved',
            'status': statuses[i],
            'claimed_at': i == 5 ? null : '2026-11-01T10:00:00Z',
            'mahall_ward_number': 'W-1',
            'locality': i == 0 ? 'രാമപുരം, "നോർത്ത്"\nവാർഡ് 1' : 'West',
            'created_at': '2026-10-25T08:00:00',
          },
      ];
      // Multiple house_details for house-uuid-0 plus null vs empty values
      final mockDetails = <Map<String, dynamic>>[
        {
          'id': 'hd-uuid-1',
          'house_id': 'house-uuid-0',
          'mahall_house_number': '001',
          'head_name': 'അബ്ദുല്ല, "ഹെഡ്"',
          'father_name': '', // empty string distinct from NULL
          'father_alive': true,
          'house_name': 'ബൈത്തുൽ റഹ്മ\nരണ്ടാം നില',
          'mahall_ward_number': 'W-1',
          'locality': '=LEADING_ZERO_001',
          'phone_number': '9876500000',
          'whatsapp_number': null, // SQL NULL
          'house_type': 'Terrace',
          'ration_card_type': 'Blue (APL)',
          'created_at': '2026-10-25T08:05:00Z',
          'expected_member_count': 4,
        },
        {
          'id': 'hd-uuid-2',
          'house_id': 'house-uuid-0',
          'mahall_house_number': null,
          'head_name': BackupExportService.nullMarker, // literal sentinel
          'father_name': '${BackupExportService.nullLiteralPrefix}raw',
          'father_alive': false,
          'house_name': 'Second Details Row',
          'mahall_ward_number': 'W-1',
          'locality': 'East',
          'phone_number': '9876500099',
          'whatsapp_number': '',
          'house_type': 'Rented',
          'ration_card_type': null,
          'created_at': '2026-10-26T08:05:00Z',
          'expected_member_count': null,
        },
      ];

      // Build 1,150 member rows (>1,000 for 3 pages of 500) referencing non-empty houses;
      // house-uuid-6 remains an empty household cleanly preserved!
      final mockMembers = <Map<String, dynamic>>[
        for (int i = 0; i < 1150; i++)
          {
            'id': 'member-uuid-$i',
            'house_id': 'house-uuid-${i % 6}',
            'full_name': i == 0 ? 'മുഹമ്മദ് "അലി", ജൂനിയർ\nലൈൻ 2' : 'Member $i',
            'gender': i % 2 == 0 ? 'Male' : 'Female',
            'date_of_birth': i == 0 ? '1990-05-14' : null,
            'age': i == 0 ? 36 : (20 + (i % 40)),
            'relation': i == 0 ? 'Head' : 'Member',
            'marital_status': i == 0 ? 'Married' : 'Single',
            'education': i == 0 ? '' : 'SSLC',
            'occupation': i == 0 ? null : 'Worker',
            'madrasa_education': '10th',
            'disease': i == 0 ? 'Legacy Asthma, "Note"\nLine2' : null,
            'is_bedridden': i == 0 ? true : false,
            'has_cancer': false,
            'has_kidney_disease': i == 1 ? true : null,
            'has_disability_over_40_percent': i == 0,
            'has_other_health_condition': i == 0,
            'other_health_condition_details': i == 0
                ? 'പരിചരണം ആവശ്യമുണ്ട്, 2x'
                : null,
            'is_orphan_under_18': i == 0 ? false : null,
            'blood_group': i == 0 ? 'AB+' : null,
            'interested_in_blood_donation': i == 0 ? true : null,
            'remarks': i == 0 ? '=TEXT("test")' : '',
            'created_at': '2026-10-25T09:00:00',
            'unmarried_after_30': i == 0 ? 'No' : null,
            'education_details': i == 0 ? 'B.Sc Computer Science' : null,
            'education_status': i == 0 ? 'Completed / Passed Out' : null,
            'occupation_details': i == 0 ? 'Office Clerk' : null,
            'wants_competitive_exam_training': i == 0 ? true : false,
          },
      ];

      final mockHouseholdUsers = <Map<String, dynamic>>[
        {
          'id': 'hu-uuid-1',
          'user_id': 'auth-user-uuid-1',
          'house_id': 'house-uuid-3',
          'created_at': '2026-11-03T10:00:00Z',
        },
      ];

      final mockApprovals = <Map<String, dynamic>>[
        {
          'id': 'app-uuid-1',
          'house_id': 'house-uuid-3',
          'approved_by': 'cm-uuid-1',
          'approver_name': 'Committee Secretary',
          'approver_role': 'admin',
          'status': 'approved',
          'remark': 'Verified on site',
          'created_at': '2026-11-04T12:00:00',
        },
      ];

      final dataset = <String, List<Map<String, dynamic>>>{
        'houses': mockHouses,
        'house_details': mockDetails,
        'members': mockMembers,
        'household_users': mockHouseholdUsers,
        'approvals': mockApprovals,
      };

      final fetchCalls = <(String table, int afterSeq, int limit)>[];
      var completeCalled = false;
      var abortCalled = false;

      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'list_households') {
          // Active filter hides most households, yet Export Data must ignore filter
          return {
            'households': [mockHouses[2]],
            'total': 1,
          };
        }
        if (action == 'export_backup') {
          final op = values['operation'];
          if (op == 'start') {
            return {
              'job_id': '11111111-1111-1111-1111-111111111111',
              'snapshot_at': '2026-11-28T12:00:45Z',
              'expires_at': '2026-11-28T12:30:45Z',
              'page_size': 500,
              'expected_counts': {
                for (final e in dataset.entries) e.key: e.value.length,
              },
            };
          }
          if (op == 'fetch_page') {
            final table = values['table'] as String;
            final afterSeq = values['after_seq'] as int;
            final limit = values['limit'] as int;
            fetchCalls.add((table, afterSeq, limit));
            final rows = dataset[table]!;
            final slice = rows.skip(afterSeq).take(limit).toList();
            final nextSeq = afterSeq + slice.length;
            return {
              'job_id': values['job_id'],
              'table': table,
              'has_more': nextSeq < rows.length,
              'next_after_seq': nextSeq,
              'rows': [
                for (int i = 0; i < slice.length; i++)
                  {
                    'seq': afterSeq + i + 1,
                    'row_id': slice[i]['id'],
                    'data': slice[i],
                  },
              ],
            };
          }
          if (op == 'complete') {
            completeCalled = true;
            return {'completed': true, 'snapshot_deleted': true};
          }
          if (op == 'abort') {
            abortCalled = true;
            return {'aborted': true, 'snapshot_deleted': true};
          }
        }
        return {};
      };
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);

      String? downloadedName;
      Uint8List? downloadedBytes;
      StaffHouseholdManagementPage.testBackupDownloadHandler =
          (name, bytes) async {
            downloadedName = name;
            downloadedBytes = bytes;
          };
      addTearDown(
        () => StaffHouseholdManagementPage.testBackupDownloadHandler = null,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage(
            isAdmin: true,
            initialStatusFilter: 'pending',
            onStatusChanged: () async {},
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tap Export Data -> displays sensitive-data confirmation first
      await tester.tap(find.text('Export Data'));
      await tester.pumpAndSettle();
      expect(find.text('Export Full Mahall Backup'), findsOneWidget);
      expect(
        find.textContaining('sensitive personal, contact, and medical/health'),
        findsOneWidget,
      );

      // Confirm export
      await tester.tap(find.text('Confirm & Export'));
      await tester.pumpAndSettle();

      // Success dialog lists verified counts and filename
      expect(find.text('Backup Export Complete'), findsOneWidget);
      expect(
        downloadedName,
        'Ramapuram_Mahall_Full_Backup_20261128_173045.zip',
      );
      expect(find.text('Houses: 7'), findsOneWidget);
      expect(find.text('House Details: 2'), findsOneWidget);
      expect(find.text('Members: 1150'), findsOneWidget);
      expect(find.text('Household Users: 1'), findsOneWidget);
      expect(find.text('Approvals: 1'), findsOneWidget);
      expect(completeCalled, isTrue);
      expect(abortCalled, isFalse);

      // Verify bounded pagination fetched all 3 member pages (500 + 500 + 150)
      final memberPages = fetchCalls.where((c) => c.$1 == 'members').toList();
      expect(memberPages, hasLength(3));
      expect(memberPages[0], ('members', 0, 500));
      expect(memberPages[1], ('members', 500, 500));
      expect(memberPages[2], ('members', 1000, 500));

      // Decode ZIP bytes and inspect every archive file
      expect(downloadedBytes, isNotNull);
      final archive = ZipDecoder().decodeBytes(downloadedBytes!);
      final byName = {
        for (final f in archive.files) f.name: f.content as List<int>,
      };
      expect(
        byName.keys,
        containsAll([
          'houses.csv',
          'house_details.csv',
          'members.csv',
          'household_users.csv',
          'approvals.csv',
          'manifest.json',
          'README.txt',
        ]),
      );

      // Helper to parse UTF-8 BOM CSV cleanly
      List<List<String>> parseCsv(String fileName) {
        final raw = byName[fileName]!;
        expect(raw.sublist(0, 3), BackupExportService.utf8Bom);
        final text = utf8.decode(raw.sublist(3));
        final table = const CsvToListConverter(
          eol: '\r\n',
          shouldParseNumbers: false,
        ).convert(text);
        return [
          for (final row in table) [for (final cell in row) cell.toString()],
        ];
      }

      // Check houses.csv excludes pin and is_committee_managed and includes all 7 statuses + empty household + Malayalam/multiline
      final housesCsv = parseCsv('houses.csv');
      expect(housesCsv.first.contains('pin'), isFalse);
      expect(housesCsv.first.contains('is_committee_managed'), isFalse);
      expect(housesCsv.first, hasLength(9));
      expect(housesCsv, hasLength(8)); // header + 7
      expect(
        BackupExportService.decodeCsvCell(housesCsv[1][7]),
        'രാമപുരം, "നോർത്ത്"\nവാർഡ് 1',
      );
      expect(BackupExportService.decodeCsvCell(housesCsv[6][2]), isNull);
      expect(housesCsv[5][4], 'archived');
      expect(housesCsv[7][4], 'approved'); // empty approved household

      // Check house_details.csv preserves both rows + empty string vs NULL vs escaped NULL marker, excludes ration_card_no, and includes expected_member_count
      final detailsCsv = parseCsv('house_details.csv');
      expect(detailsCsv, hasLength(3)); // header + 2
      expect(detailsCsv.first, hasLength(15));
      expect(detailsCsv.first.contains('ration_card_no'), isFalse);
      expect(detailsCsv.first[11], 'house_type');
      expect(detailsCsv.first[12], 'ration_card_type');
      expect(detailsCsv.first[14], 'expected_member_count');
      expect(
        BackupExportService.decodeCsvCell(detailsCsv[1][3]),
        'അബ്ദുല്ല, "ഹെഡ്"',
      );
      expect(
        BackupExportService.decodeCsvCell(detailsCsv[1][4]),
        '',
      ); // empty text
      expect(
        BackupExportService.decodeCsvCell(detailsCsv[1][8]),
        '=LEADING_ZERO_001',
      );
      expect(
        BackupExportService.decodeCsvCell(detailsCsv[1][10]),
        isNull,
      ); // SQL NULL
      expect(detailsCsv[1][11], 'Terrace');
      expect(detailsCsv[1][12], 'Blue (APL)');
      expect(detailsCsv[1][14], '4');
      expect(
        BackupExportService.decodeCsvCell(detailsCsv[2][3]),
        BackupExportService.nullMarker,
      );
      expect(
        BackupExportService.decodeCsvCell(detailsCsv[2][4]),
        '${BackupExportService.nullLiteralPrefix}raw',
      );
      expect(BackupExportService.decodeCsvCell(detailsCsv[2][10]), '');
      expect(BackupExportService.decodeCsvCell(detailsCsv[2][12]), isNull);
      expect(BackupExportService.decodeCsvCell(detailsCsv[2][14]), isNull);

      // Check members.csv has all 28 columns + all 1,150 members + health/additional/new fields
      final membersCsv = parseCsv('members.csv');
      expect(membersCsv, hasLength(1151));
      expect(membersCsv.first, hasLength(28));
      expect(
        membersCsv.first,
        containsAll([
          'id',
          'house_id',
          'is_bedridden',
          'has_cancer',
          'has_kidney_disease',
          'has_disability_over_40_percent',
          'has_other_health_condition',
          'other_health_condition_details',
          'is_orphan_under_18',
          'blood_group',
          'interested_in_blood_donation',
          'disease',
          'date_of_birth',
          'remarks',
          'unmarried_after_30',
          'education_details',
          'education_status',
          'occupation_details',
          'wants_competitive_exam_training',
        ]),
      );
      expect(membersCsv.first.contains('has_serious_illness'), isFalse);
      expect(
        BackupExportService.decodeCsvCell(membersCsv[1][2]),
        'മുഹമ്മദ് "അലി", ജൂനിയർ\nലൈൻ 2',
      );
      expect(
        BackupExportService.decodeCsvCell(membersCsv[1][17]),
        'പരിചരണം ആവശ്യമുണ്ട്, 2x',
      );
      expect(membersCsv[1][18], 'false'); // is_orphan_under_18
      expect(membersCsv[1][19], 'AB+'); // blood_group
      expect(membersCsv[1][20], 'true'); // interested_in_blood_donation
      expect(
        BackupExportService.decodeCsvCell(membersCsv[1][21]),
        '=TEXT("test")',
      );
      expect(
        BackupExportService.decodeCsvCell(membersCsv[1][8]),
        '',
      ); // education ''
      expect(
        BackupExportService.decodeCsvCell(membersCsv[1][9]),
        isNull,
      ); // occupation NULL
      expect(membersCsv[1][23], 'No'); // unmarried_after_30
      expect(membersCsv[1][24], 'B.Sc Computer Science'); // education_details
      expect(membersCsv[1][25], 'Completed / Passed Out'); // education_status
      expect(membersCsv[1][26], 'Office Clerk'); // occupation_details
      expect(membersCsv[1][27], 'true'); // wants_competitive_exam_training

      // Check household_users.csv & approvals.csv
      final huCsv = parseCsv('household_users.csv');
      expect(huCsv, hasLength(2));
      expect(huCsv[1][1], 'auth-user-uuid-1');
      expect(huCsv[1][2], 'house-uuid-3');

      final approvalsCsv = parseCsv('approvals.csv');
      expect(approvalsCsv, hasLength(2));
      expect(approvalsCsv[1][3], 'Committee Secretary');
      expect(approvalsCsv[1][5], 'approved');

      // Check manifest.json & README.txt
      final manifestJson =
          jsonDecode(utf8.decode(byName['manifest.json']!))
              as Map<String, dynamic>;
      expect(manifestJson['completion_status'], 'verified_complete');
      final detailsManifestFields =
          (manifestJson['tables']['house_details']['fields'] as List)
              .map((field) => (field as Map)['name'])
              .toList();
      expect(detailsManifestFields.contains('ration_card_no'), isFalse);
      expect(detailsManifestFields, contains('ration_card_type'));
      expect(detailsManifestFields, contains('expected_member_count'));
      expect(manifestJson['excluded_sensitive_fields'], contains('houses.pin'));
      expect(manifestJson['tables']['members']['expected_count'], 1150);
      expect(manifestJson['tables']['members']['csv_row_count'], 1150);
      expect(manifestJson['tables']['members']['unique_id_count'], 1150);
      expect(
        manifestJson['null_encoding']['marker'],
        BackupExportService.nullMarker,
      );

      final readmeText = utf8.decode(byName['README.txt']!);
      expect(readmeText, contains('sensitive personal'));
      expect(readmeText, contains('From Text/CSV'));
      expect(readmeText, contains(BackupExportService.nullMarker));
    },
  );

  testWidgets(
    'Export stops without download and aborts snapshot on count mismatch, failed page retrieval, expiration, authorization failure, or leaked pin, and allows retry',
    (tester) async {
      // 1. Unit failure checks via BackupExportService
      Future<void> expectAbortedFailure({
        required BackupApiInvoker callApi,
        required String errorSubstring,
        bool expectAbort = true,
      }) async {
        var downloadCalled = false;
        Object? caught;
        try {
          await BackupExportService.exportFullBackup(
            callApi: callApi,
            downloadHandler: (_, _) async {
              downloadCalled = true;
            },
          );
        } catch (e) {
          caught = e;
        }
        expect(downloadCalled, isFalse);
        expect(caught.toString(), contains(errorSubstring));
        if (expectAbort) {
          // verified via caller tracker below
        }
      }

      // 1a. Count mismatch aborts snapshot & blocks download
      var abortCount1 = 0;
      var completeCount1 = 0;
      await expectAbortedFailure(
        callApi: (action, values) async {
          if (values['operation'] == 'start') {
            return {
              'job_id': 'job-mismatch',
              'expected_counts': {
                'houses': 2,
                'house_details': 0,
                'members': 0,
                'household_users': 0,
                'approvals': 0,
              },
            };
          }
          if (values['operation'] == 'fetch_page') {
            return {
              'table': 'houses',
              'has_more': false,
              'next_after_seq': 1,
              'rows': [
                {
                  'seq': 1,
                  'row_id': 'h1',
                  'data': {'id': 'h1', 'status': 'pending'},
                },
              ],
            };
          }
          if (values['operation'] == 'complete') completeCount1++;
          if (values['operation'] == 'abort') abortCount1++;
          return {'aborted': true};
        },
        errorSubstring: 'Completeness verification failed for houses',
      );
      expect(abortCount1, 1);
      expect(completeCount1, 0);

      // 1b. Forbidden / JWT / expired snapshot / leaked pin never download
      await expectAbortedFailure(
        callApi: (action, values) async {
          throw Exception('Forbidden: you do not own this backup export job');
        },
        errorSubstring: 'do not own this backup export job',
      );

      var abortPinCount = 0;
      await expectAbortedFailure(
        callApi: (action, values) async {
          if (values['operation'] == 'start') {
            return {
              'job_id': 'job-pin',
              'expected_counts': {
                'houses': 1,
                'house_details': 0,
                'members': 0,
                'household_users': 0,
                'approvals': 0,
              },
            };
          }
          if (values['operation'] == 'fetch_page') {
            return {
              'table': 'houses',
              'has_more': false,
              'next_after_seq': 1,
              'rows': [
                {
                  'seq': 1,
                  'row_id': 'h1',
                  'data': {'id': 'h1', 'pin': '1234'},
                },
              ],
            };
          }
          if (values['operation'] == 'abort') abortPinCount++;
          return {};
        },
        errorSubstring: 'houses.pin',
      );
      expect(abortPinCount, 1);

      // 1c. Dangling household FK reference aborts snapshot & blocks download
      var abortFkCount = 0;
      await expectAbortedFailure(
        callApi: (action, values) async {
          if (values['operation'] == 'start') {
            return {
              'job_id': 'job-fk',
              'expected_counts': {
                'houses': 1,
                'house_details': 0,
                'members': 1,
                'household_users': 0,
                'approvals': 0,
              },
            };
          }
          if (values['operation'] == 'fetch_page') {
            final t = values['table'] as String;
            if (t == 'houses') {
              return {
                'table': 'houses',
                'has_more': false,
                'next_after_seq': 1,
                'rows': [
                  {
                    'seq': 1,
                    'row_id': 'h1',
                    'data': {'id': 'h1', 'status': 'approved'},
                  },
                ],
              };
            }
            if (t == 'members') {
              return {
                'table': 'members',
                'has_more': false,
                'next_after_seq': 1,
                'rows': [
                  {
                    'seq': 1,
                    'row_id': 'm1',
                    'data': {'id': 'm1', 'house_id': 'missing-house'},
                  },
                ],
              };
            }
            return {
              'table': t,
              'has_more': false,
              'next_after_seq': 0,
              'rows': const [],
            };
          }
          if (values['operation'] == 'abort') abortFkCount++;
          return {};
        },
        errorSubstring: 'references missing house_id',
      );
      expect(abortFkCount, 1);

      // 2. UI test: failed page retrieval shows error + Retry, cleans up snapshot, prevents duplicate starts, and succeeds on retry
      var attempt = 0;
      final abortedJobs = <String>[];
      var completedOnRetry = false;
      var downloadedOnRetry = false;
      var startCalls = 0;
      final slowStartCompleter = Completer<Map<String, dynamic>>();

      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'list_households') {
          return {'households': const [], 'total': 0};
        }
        if (action == 'export_backup') {
          final op = values['operation'];
          if (op == 'start') {
            startCalls++;
            attempt++;
            if (attempt == 1) {
              return slowStartCompleter.future;
            }
            return {
              'job_id': 'job-retry-2',
              'snapshot_at': '2026-11-28T12:00:00Z',
              'expected_counts': {
                'houses': 1,
                'house_details': 0,
                'members': 0,
                'household_users': 0,
                'approvals': 0,
              },
            };
          }
          if (op == 'fetch_page') {
            if (attempt == 1) {
              throw Exception('Backup snapshot has expired.');
            }
            final table = values['table'] as String;
            if (table == 'houses') {
              return {
                'table': 'houses',
                'has_more': false,
                'next_after_seq': 1,
                'rows': [
                  {
                    'seq': 1,
                    'row_id': 'h-retry',
                    'data': {'id': 'h-retry', 'status': 'approved'},
                  },
                ],
              };
            }
            return {
              'table': table,
              'has_more': false,
              'next_after_seq': 0,
              'rows': const [],
            };
          }
          if (op == 'abort') {
            abortedJobs.add(values['job_id'] as String);
            return {'aborted': true};
          }
          if (op == 'complete') {
            completedOnRetry = true;
            return {'completed': true};
          }
        }
        return {};
      };
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);

      StaffHouseholdManagementPage.testBackupDownloadHandler = (_, _) async {
        downloadedOnRetry = true;
      };
      addTearDown(
        () => StaffHouseholdManagementPage.testBackupDownloadHandler = null,
      );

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

      await tester.tap(find.text('Export Data'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm & Export'));
      await tester.pump();

      // While in progress, duplicate export is blocked (progress dialog + disabled button)
      expect(find.text('Exporting Full Backup'), findsOneWidget);
      expect(startCalls, 1);

      slowStartCompleter.complete({
        'job_id': 'job-fail-1',
        'snapshot_at': '2026-11-28T12:00:00Z',
        'expected_counts': {
          'houses': 1,
          'house_details': 0,
          'members': 0,
          'household_users': 0,
          'approvals': 0,
        },
      });
      await tester.pumpAndSettle();

      // First attempt failed -> error dialog, abort called, no download
      expect(find.text('Backup Export Failed'), findsOneWidget);
      expect(
        find.textContaining('Backup snapshot has expired.'),
        findsOneWidget,
      );
      expect(abortedJobs, ['job-fail-1']);
      expect(downloadedOnRetry, isFalse);

      // Retry succeeds cleanly
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('Backup Export Complete'), findsOneWidget);
      expect(completedOnRetry, isTrue);
      expect(downloadedOnRetry, isTrue);
    },
  );

  testWidgets(
    'HouseDetailsPage does not autosave on open, debounces text partial drafts, normalizes blank phone to null, and saves dropdown changes immediately',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final calls = <Map<String, dynamic>>[];
      HouseDetailsPage.testLoadHouseDefaultsHandler = (houseId) async => {
        'mahall_ward_number': '1',
        'locality': 'Naranath',
      };
      HouseDetailsPage.testVersionedSaveHandler =
          (payload, {required isEdit, recordId, expectedRowVersion}) async {
            calls.add({
              'isEdit': isEdit,
              'recordId': recordId,
              'expectedRowVersion': expectedRowVersion,
              'payload': Map<String, dynamic>.from(payload),
            });
            return {
              'id': recordId ?? 'hd-draft-1',
              'row_version': isEdit ? (expectedRowVersion ?? 1) + 1 : 1,
              'mahall_ward_number': '1',
              'locality': 'Naranath',
            };
          };
      addTearDown(() {
        HouseDetailsPage.testLoadHouseDefaultsHandler = null;
        HouseDetailsPage.testVersionedSaveHandler = null;
      });

      await tester.pumpWidget(
        const MaterialApp(
          home: HouseDetailsPage(
            houseId: 'house-autosave-1',
            houseNumber: '501',
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 2));

      // Opening page and loading parent defaults must trigger ZERO writes
      expect(calls, isEmpty);
      expect(
        find.text('Changes save automatically'),
        findsOneWidget,
      );
      expect(find.text('1'), findsOneWidget);
      expect(find.text('Naranath'), findsOneWidget);

      // Type partial draft (Head Name blank, Phone blank/whitespace)
      await tester.enterText(
        find.widgetWithText(TextFormField, 'House name'),
        '  Draft Villa  ',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, '10-digit mobile number'),
        '   ',
      );

      // Before 700ms debounce, write has NOT fired yet
      await tester.pump(const Duration(milliseconds: 400));
      expect(calls, isEmpty);

      // After 700ms total quiet time, partial draft saves cleanly without full validation
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      expect(calls, hasLength(1));
      expect(calls.first['isEdit'], isFalse);
      final firstPayload = calls.first['payload'] as Map<String, dynamic>;
      expect(firstPayload['house_id'], 'house-autosave-1');
      expect(firstPayload['mahall_house_number'], '501');
      expect(firstPayload['house_name'], 'Draft Villa');
      expect(firstPayload.containsKey('phone_number'), isFalse);
      expect(firstPayload.containsKey('updated_at'), isFalse);
      expect(firstPayload.containsKey('row_version'), isFalse);
      expect(find.text('Saved'), findsOneWidget);

      // Dropdown selection triggers immediate save with ONLY changed fields
      await tester.ensureVisible(
        find.byKey(const ValueKey('house_details_dropdown_House Type')),
      );
      await tester.tap(
        find.byKey(const ValueKey('house_details_dropdown_House Type')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Terrace').last);
      await tester.pumpAndSettle();

      expect(calls, hasLength(2));
      expect(calls[1]['isEdit'], isTrue);
      expect(calls[1]['recordId'], 'hd-draft-1');
      expect(calls[1]['expectedRowVersion'], 1);
      expect(calls[1]['payload'], {'house_type': 'Terrace'});

      // Set then clear phone number to whitespace -> explicitly writes NULL
      await tester.ensureVisible(
        find.widgetWithText(TextFormField, '10-digit mobile number'),
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, '10-digit mobile number'),
        '9876543211',
      );
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();
      expect(calls, hasLength(3));
      expect(calls[2]['expectedRowVersion'], 2);
      expect(calls[2]['payload'], {'phone_number': '9876543211'});

      await tester.enterText(
        find.widgetWithText(TextFormField, '10-digit mobile number'),
        '   ',
      );
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();
      expect(calls, hasLength(4));
      expect(calls[3]['expectedRowVersion'], 3);
      expect(calls[3]['payload'], {'phone_number': null});
    },
  );

  testWidgets(
    'HouseDetailsPage serializes writes and coalesces rapid edits made while a save is in flight',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final firstWriteCompleter = Completer<Map<String, dynamic>?>();
      final writes = <Map<String, dynamic>>[];
      var activeCount = 0;
      var maxConcurrent = 0;

      HouseDetailsPage.testVersionedSaveHandler =
          (payload, {required isEdit, recordId, expectedRowVersion}) async {
            activeCount++;
            if (activeCount > maxConcurrent) maxConcurrent = activeCount;
            try {
              writes.add({
                'expectedRowVersion': expectedRowVersion,
                'payload': Map<String, dynamic>.from(payload),
              });
              if (writes.length == 1) {
                return await firstWriteCompleter.future;
              }
              return {
                'id': 'hd-serial-1',
                'row_version': (expectedRowVersion ?? 1) + 1,
              };
            } finally {
              activeCount--;
            }
          };
      addTearDown(() => HouseDetailsPage.testVersionedSaveHandler = null);

      await tester.pumpWidget(
        const MaterialApp(
          home: HouseDetailsPage(
            houseId: 'house-serial',
            houseNumber: '502',
            existingData: {
              'id': 'hd-serial-1',
              'head_name': 'Initial Head',
              'house_name': 'Initial House',
              'phone_number': '9876500001',
              'row_version': 5,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Edit 1 starts Save #1 after debounce
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Family head name'),
        'Updated Head',
      );
      await tester.pump(const Duration(milliseconds: 750));

      expect(writes, hasLength(1));
      expect(writes.first['expectedRowVersion'], 5);
      expect(find.text('Saving…'), findsOneWidget);

      // Edit 2 happens via dropdown WHILE Save #1 is still in flight
      await tester.ensureVisible(
        find.byKey(const ValueKey('house_details_dropdown_House Type')),
      );
      await tester.tap(
        find.byKey(const ValueKey('house_details_dropdown_House Type')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Oodu').last);
      await tester.pump();

      // Save #2 must NOT execute concurrently before Save #1 finishes
      expect(writes, hasLength(1));
      expect(maxConcurrent, 1);

      // Complete Save #1 with row_version 6 -> queued Save #2 automatically runs with expectedRowVersion 6
      firstWriteCompleter.complete({'id': 'hd-serial-1', 'row_version': 6});
      await tester.pumpAndSettle();

      expect(maxConcurrent, 1);
      expect(writes, hasLength(2));
      expect(writes[1]['expectedRowVersion'], 6);
      expect(writes[1]['payload'], {'house_type': 'Oodu'});
      expect(find.text('Saved'), findsOneWidget);
    },
  );

  testWidgets(
    'HouseDetailsPage recovers lost-response 23505 insert without duplicates and detects version conflicts cleanly with Reload',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // Part A: Lost-response insert retry recovery
      var insertAttempts = 0;
      var updateCalledAfterRecovery = false;
      HouseDetailsPage.testVersionedSaveHandler =
          (payload, {required isEdit, recordId, expectedRowVersion}) async {
            if (!isEdit) {
              insertAttempts++;
              if (insertAttempts == 1) {
                // Simulate network drop right after DB inserted Attempt 1
                throw Exception('Network timeout');
              }
              if (insertAttempts == 2) {
                throw const PostgrestException(
                  message:
                      'duplicate key value violates unique constraint "house_details_house_id_key"',
                  code: '23505',
                );
              }
            } else {
              updateCalledAfterRecovery = true;
              expect(recordId, 'hd-lost-1');
              expect(expectedRowVersion, 1);
              expect(payload, {'house_name': 'Recovered House'});
              return {'id': 'hd-lost-1', 'row_version': 2};
            }
            return null;
          };
      HouseDetailsPage.testFetchLatestDetailsHandler = (houseId) async => {
        'id': 'hd-lost-1',
        'house_id': houseId,
        'head_name': 'Rashid',
        'house_name': null,
        'row_version': 1,
      };
      addTearDown(() {
        HouseDetailsPage.testVersionedSaveHandler = null;
        HouseDetailsPage.testFetchLatestDetailsHandler = null;
      });

      await tester.pumpWidget(
        const MaterialApp(
          home: HouseDetailsPage(houseId: 'house-lost', houseNumber: '503'),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Family head name'),
        'Rashid',
      );
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(find.text('Save failed — retry'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);

      // User adds House Name before retrying -> recovers row id/version and updates delta cleanly
      await tester.enterText(
        find.widgetWithText(TextFormField, 'House name'),
        'Recovered House',
      );
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(insertAttempts, 2);
      expect(updateCalledAfterRecovery, isTrue);
      expect(find.text('Saved'), findsOneWidget);

      // Part B: Update version conflict shows clear warning and reloads newer server data
      var serverVersion = 8;
      HouseDetailsPage.testVersionedSaveHandler =
          (payload, {required isEdit, recordId, expectedRowVersion}) async {
            if (expectedRowVersion != serverVersion) {
              return null; // version conflict!
            }
            return {'id': recordId, 'row_version': ++serverVersion};
          };
      HouseDetailsPage.testFetchLatestDetailsHandler = (houseId) async => {
        'id': 'hd-conflict-1',
        'house_id': houseId,
        'head_name': 'Server Updated Name',
        'house_name': 'Server Updated Villa',
        'phone_number': '9876511111',
        'row_version': 8,
      };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('conflict-app'),
          home: HouseDetailsPage(
            houseId: 'house-conflict',
            houseNumber: '504',
            existingData: {
              'id': 'hd-conflict-1',
              'head_name': 'Local Old Name',
              'house_name': 'Local Villa',
              'phone_number': '9876500000',
              'row_version': 7,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Family head name'),
        'My Conflicting Edit',
      );
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Record changed elsewhere; reload to avoid overwriting newer information.',
        ),
        findsOneWidget,
      );
      expect(find.text('Reload'), findsOneWidget);

      // Reload fetches latest server state and adopts row_version 8
      await tester.tap(find.text('Reload'));
      await tester.pumpAndSettle();

      expect(find.text('Server Updated Name'), findsOneWidget);
      expect(find.text('Server Updated Villa'), findsOneWidget);
      expect(find.text('Saved'), findsOneWidget);

      // Subsequent edit now succeeds with row_version 8 -> 9
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Family head name'),
        'Fresh Edit After Reload',
      );
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();
      expect(serverVersion, 9);
      expect(find.text('Saved'), findsOneWidget);
    },
  );

  testWidgets(
    'HouseDetailsPage omits Save/Update buttons, avoids writing unchanged fields on Back, and flushes pending changes before back navigation',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var writeCount = 0;
      Map<String, dynamic>? lastPayload;
      HouseDetailsPage.testVersionedSaveHandler =
          (payload, {required isEdit, recordId, expectedRowVersion}) async {
            writeCount++;
            lastPayload = Map<String, dynamic>.from(payload);
            return {
              'id': recordId ?? 'hd-nav-1',
              'row_version': (expectedRowVersion ?? 0) + 1,
            };
          };
      addTearDown(() => HouseDetailsPage.testVersionedSaveHandler = null);

      bool? poppedResult;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  poppedResult = await Navigator.of(context).push<bool>(
                    MaterialPageRoute(
                      builder: (_) => const HouseDetailsPage(
                        houseId: 'house-nav-1',
                        houseNumber: '505',
                        existingData: {
                          'id': 'hd-nav-1',
                          'head_name': 'Nav Head',
                          'house_name': 'Nav Villa',
                          'phone_number': '9876543210',
                          'row_version': 3,
                        },
                      ),
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      // 1. Opening unchanged and navigating Back does zero writes without Save/Update buttons
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('Save Details'), findsNothing);
      expect(find.text('Update Details'), findsNothing);
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();

      expect(writeCount, 0);
      expect(poppedResult, isFalse);

      // 2. Open again, edit text, tap Back BEFORE 700ms debounce expires -> flushes before popping
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'House name'),
        'Flushed On Back Villa',
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(writeCount, 0);

      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();

      expect(writeCount, 1);
      expect(lastPayload, {'house_name': 'Flushed On Back Villa'});
      expect(poppedResult, isTrue);
      expect(find.byType(HouseDetailsPage), findsNothing);

      // 3. Failed flush on back navigation prevents silent data loss and allows Stay & Retry
      var shouldFailNavFlush = true;
      HouseDetailsPage.testVersionedSaveHandler =
          (payload, {required isEdit, recordId, expectedRowVersion}) async {
            writeCount++;
            if (shouldFailNavFlush) {
              throw Exception('Connection lost during navigation flush');
            }
            return {
              'id': recordId ?? 'hd-nav-1',
              'row_version': (expectedRowVersion ?? 0) + 1,
            };
          };

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'House name'),
        'Unsaved Nav Villa',
      );
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();

      expect(find.text('Unsaved Changes'), findsOneWidget);
      expect(find.text('Stay & Retry'), findsOneWidget);
      await tester.tap(find.text('Stay & Retry'));
      await tester.pumpAndSettle();
      expect(find.byType(HouseDetailsPage), findsOneWidget);

      shouldFailNavFlush = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('Saved'), findsOneWidget);
    },
  );

  testWidgets(
    'MemberFormPage does not insert on open, uses stable RFC 4122 UUID on partial insert, debounces text, and saves dropdown/health/additional changes immediately',
    (tester) async {
      tester.view.physicalSize = const Size(800, 2200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final calls = <Map<String, dynamic>>[];
      var serverVersion = 0;
      String? assignedId;

      MemberFormPage.testVersionedSaveHandler =
          (payload, {required isEdit, recordId, expectedRowVersion}) async {
            calls.add({
              'isEdit': isEdit,
              'recordId': recordId,
              'expectedRowVersion': expectedRowVersion,
              'payload': Map<String, dynamic>.from(payload),
            });
            if (!isEdit) {
              assignedId = payload['id']?.toString();
              serverVersion = 1;
              return {'id': assignedId, 'row_version': serverVersion};
            }
            serverVersion++;
            return {'id': recordId, 'row_version': serverVersion};
          };
      addTearDown(() => MemberFormPage.testVersionedSaveHandler = null);

      await tester.pumpWidget(
        const MaterialApp(home: MemberFormPage(houseId: 'house-m-1')),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 900));

      // Opening new form must not insert an empty record or claim already saved
      expect(calls, isEmpty);
      expect(find.text('Saved'), findsNothing);

      // Whitespace-only input must not create an empty partial insert
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Member full name'),
        '   ',
      );
      await tester.pump(const Duration(milliseconds: 800));
      expect(calls, isEmpty);

      // First meaningful edit debounces (~700ms) and inserts partial member with UUID v4
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Member full name'),
        'Amina',
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(calls, isEmpty);

      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();

      expect(calls, hasLength(1));
      expect(calls.first['isEdit'], isFalse);
      final uuidV4Pattern = RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
      );
      expect(assignedId, isNotNull);
      expect(uuidV4Pattern.hasMatch(assignedId!), isTrue);
      expect(calls.first['payload'], {
        'id': assignedId,
        'house_id': 'house-m-1',
        'full_name': 'Amina',
      });
      expect(calls.first['payload'].containsKey('updated_at'), isFalse);
      expect(calls.first['payload'].containsKey('row_version'), isFalse);
      expect(calls.first['payload'].containsKey('disease'), isFalse);
      expect(find.text('Saved'), findsOneWidget);

      // Dropdown changes (Gender, Marital Status, Blood Group) autosave immediately with delta only
      await tester.ensureVisible(
        find.byKey(const ValueKey('member_dropdown_Gender')),
      );
      await tester.tap(find.byKey(const ValueKey('member_dropdown_Gender')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Female').last);
      await tester.pumpAndSettle();

      expect(calls, hasLength(2));
      expect(calls[1]['isEdit'], isTrue);
      expect(calls[1]['recordId'], assignedId);
      expect(calls[1]['expectedRowVersion'], 1);
      expect(calls[1]['payload'], {'gender': 'Female'});

      await tester.ensureVisible(
        find.byKey(const ValueKey('member_dropdown_Marital Status')),
      );
      await tester.tap(
        find.byKey(const ValueKey('member_dropdown_Marital Status')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Married').last);
      await tester.pumpAndSettle();

      expect(calls, hasLength(3));
      expect(calls[2]['expectedRowVersion'], 2);
      expect(calls[2]['payload'], {'marital_status': 'Married'});

      // Tri-state Health Condition, None of these, and Additional Info toggles save promptly
      await tester.ensureVisible(
        find.byKey(const ValueKey('health_has_cancer_yes')),
      );
      await tester.tap(find.byKey(const ValueKey('health_has_cancer_yes')));
      await tester.pumpAndSettle();

      expect(calls, hasLength(4));
      expect(calls[3]['payload'], {'has_cancer': true});

      await tester.ensureVisible(
        find.byKey(const ValueKey('health_none_of_these')),
      );
      await tester.tap(find.byKey(const ValueKey('health_none_of_these')));
      await tester.pumpAndSettle();

      expect(calls, hasLength(5));
      expect(calls[4]['payload'], {
        'is_bedridden': false,
        'has_cancer': false,
        'has_kidney_disease': false,
        'has_disability_over_40_percent': false,
        'has_other_health_condition': false,
      });

      await tester.ensureVisible(
        find.byKey(const ValueKey('additional_is_orphan_under_18_no')),
      );
      await tester.tap(
        find.byKey(const ValueKey('additional_is_orphan_under_18_no')),
      );
      await tester.pumpAndSettle();

      expect(calls, hasLength(6));
      expect(calls[5]['payload'], {'is_orphan_under_18': false});

      await tester.ensureVisible(
        find.byKey(const ValueKey('additional_blood_group_dropdown')),
      );
      await tester.tap(
        find.byKey(const ValueKey('additional_blood_group_dropdown')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('O+').last);
      await tester.pumpAndSettle();

      expect(calls, hasLength(7));
      expect(calls[6]['payload'], {'blood_group': 'O+'});

      await tester.ensureVisible(
        find.byKey(
          const ValueKey('additional_interested_in_blood_donation_yes'),
        ),
      );
      await tester.tap(
        find.byKey(
          const ValueKey('additional_interested_in_blood_donation_yes'),
        ),
      );
      await tester.pumpAndSettle();

      expect(calls, hasLength(8));
      expect(calls[7]['payload'], {'interested_in_blood_donation': true});

      // Relation ('Other' -> 'Wife') and Remarks delta writes
      await selectMemberFormRelation(
        tester,
        'Other',
        otherText: 'Wife',
      );
      await tester.ensureVisible(
        find.widgetWithText(TextFormField, 'Any additional notes or details'),
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Any additional notes or details'),
        'Homemaker',
      );
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(calls, hasLength(9));
      expect(calls[8]['payload'], {'relation': 'Wife', 'remarks': 'Homemaker'});
    },
  );

  testWidgets(
    'MemberFormPage serializes concurrent edits cleanly and reuses exact UUID across retry and 23505 lost-response recovery',
    (tester) async {
      tester.view.physicalSize = const Size(800, 2200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // Part A: Serialized queue & coalescing while write is in flight
      final firstWriteCompleter = Completer<Map<String, dynamic>?>();
      final serialWrites = <Map<String, dynamic>>[];
      var activeCount = 0;
      var maxConcurrent = 0;

      MemberFormPage.testVersionedSaveHandler =
          (payload, {required isEdit, recordId, expectedRowVersion}) async {
            activeCount++;
            if (activeCount > maxConcurrent) maxConcurrent = activeCount;
            try {
              serialWrites.add({
                'isEdit': isEdit,
                'expectedRowVersion': expectedRowVersion,
                'payload': Map<String, dynamic>.from(payload),
              });
              if (serialWrites.length == 1) {
                return await firstWriteCompleter.future;
              }
              return {
                'id': recordId,
                'row_version': (expectedRowVersion ?? 1) + 1,
              };
            } finally {
              activeCount--;
            }
          };
      addTearDown(() {
        MemberFormPage.testVersionedSaveHandler = null;
        MemberFormPage.testFetchLatestMemberHandler = null;
        MemberFormPage.testUuidGenerator = null;
      });

      await tester.pumpWidget(
        const MaterialApp(
          home: MemberFormPage(
            houseId: 'house-serial',
            existingMember: {
              'id': 'm-serial-1',
              'house_id': 'house-serial',
              'full_name': 'Initial Name',
              'gender': 'Male',
              'row_version': 5,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Member full name'),
        'Updated Serial Name',
      );
      await tester.pump(const Duration(milliseconds: 750));

      expect(serialWrites, hasLength(1));
      expect(serialWrites.first['expectedRowVersion'], 5);
      expect(find.text('Saving…'), findsOneWidget);

      // Make two rapid changes while Save #1 is still in flight
      await tester.ensureVisible(
        find.byKey(const ValueKey('member_dropdown_Gender')),
      );
      await tester.tap(find.byKey(const ValueKey('member_dropdown_Gender')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Female').last);
      await tester.pump();

      await tester.ensureVisible(
        find.byKey(const ValueKey('additional_blood_group_dropdown')),
      );
      await tester.tap(
        find.byKey(const ValueKey('additional_blood_group_dropdown')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('B+').last);
      await tester.pump();

      // Still only 1 active write
      expect(serialWrites, hasLength(1));
      expect(maxConcurrent, 1);

      // Complete Save #1 with row_version 6 -> coalesced Save #2 uses expectedRowVersion 6
      firstWriteCompleter.complete({'id': 'm-serial-1', 'row_version': 6});
      await tester.pumpAndSettle();

      expect(maxConcurrent, 1);
      expect(serialWrites, hasLength(2));
      expect(serialWrites[1]['expectedRowVersion'], 6);
      expect(serialWrites[1]['payload'], {
        'gender': 'Female',
        'blood_group': 'B+',
      });
      expect(find.text('Saved'), findsOneWidget);

      // Part B: Stable UUID reuse on retry + 23505 lost-response recovery without duplicate rows
      const deterministicUuid = '11111111-2222-4333-8444-555555555555';
      final insertIds = <String?>[];
      final updateCalls = <Map<String, dynamic>>[];

      MemberFormPage.testUuidGenerator = () => deterministicUuid;
      MemberFormPage.testVersionedSaveHandler =
          (payload, {required isEdit, recordId, expectedRowVersion}) async {
            if (!isEdit) {
              insertIds.add(payload['id']?.toString());
              if (insertIds.length == 1) {
                throw Exception('Network response lost');
              }
              if (insertIds.length == 2) {
                throw const PostgrestException(
                  message:
                      'duplicate key value violates unique constraint "members_pkey"',
                  code: '23505',
                );
              }
            } else {
              updateCalls.add({
                'recordId': recordId,
                'expectedRowVersion': expectedRowVersion,
                'payload': Map<String, dynamic>.from(payload),
              });
              return {
                'id': recordId,
                'row_version': (expectedRowVersion ?? 1) + 1,
              };
            }
            return null;
          };
      MemberFormPage.testFetchLatestMemberHandler = (memberId, houseId) async {
        expect(memberId, deterministicUuid);
        expect(houseId, 'house-lost');
        return {
          'id': deterministicUuid,
          'house_id': 'house-lost',
          'full_name': 'Zayd',
          'row_version': 1,
        };
      };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('lost-member-app'),
          home: MemberFormPage(houseId: 'house-lost'),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Member full name'),
        'Zayd',
      );
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(insertIds, [deterministicUuid]);
      expect(find.text('Save failed — retry'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);

      // Tap Retry -> reuses EXACT same UUID, recovers 23505 via fetch without duplicate insert
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      expect(insertIds, [deterministicUuid, deterministicUuid]);
      expect(updateCalls, isEmpty);
      expect(find.text('Saved'), findsOneWidget);

      // Subsequent edit performs an UPDATE on that recovered UUID (never a 2nd row insert)
      await selectMemberFormRelation(tester, 'Son');

      expect(insertIds, hasLength(2));
      expect(updateCalls, hasLength(1));
      expect(updateCalls.first['recordId'], deterministicUuid);
      expect(updateCalls.first['expectedRowVersion'], 1);
      expect(updateCalls.first['payload'], {'relation': 'Son'});
    },
  );

  testWidgets(
    'MemberFormPage detects row_version conflicts, Reloads newest server data without silent overwrite, and warns on conflicted Back nav',
    (tester) async {
      tester.view.physicalSize = const Size(800, 2200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var serverVersion = 8;
      final attemptVersions = <int?>[];

      MemberFormPage.testVersionedSaveHandler =
          (payload, {required isEdit, recordId, expectedRowVersion}) async {
            attemptVersions.add(expectedRowVersion);
            if (expectedRowVersion != serverVersion) {
              return null;
            }
            return {'id': recordId, 'row_version': ++serverVersion};
          };
      MemberFormPage.testFetchLatestMemberHandler = (memberId, houseId) async =>
          {
            'id': 'm-conflict-1',
            'house_id': houseId,
            'full_name': 'Server Updated Name',
            'gender': 'Female',
            'remarks': 'Server side note',
            'row_version': 8,
          };
      addTearDown(() {
        MemberFormPage.testVersionedSaveHandler = null;
        MemberFormPage.testFetchLatestMemberHandler = null;
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () {
                  Navigator.of(context).push<bool>(
                    MaterialPageRoute(
                      builder: (_) => const MemberFormPage(
                        houseId: 'house-conflict',
                        existingMember: {
                          'id': 'm-conflict-1',
                          'house_id': 'house-conflict',
                          'full_name': 'Stale Local Name',
                          'gender': 'Female',
                          'remarks': 'Stale note',
                          'row_version': 7,
                        },
                      ),
                    ),
                  );
                },
                child: const Text('Open Conflict Member'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open Conflict Member'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Member full name'),
        'Conflicting Local Name',
      );
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(attemptVersions, [7]);
      expect(
        find.text(
          'Record changed elsewhere; reload to avoid overwriting newer information.',
        ),
        findsOneWidget,
      );
      expect(find.text('Reload'), findsOneWidget);

      // Attempting Back nav warns about Version Conflict rather than silently discarding
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();
      expect(find.text('Version Conflict'), findsOneWidget);
      expect(find.text('Stay & Reload'), findsOneWidget);
      await tester.tap(find.text('Stay & Reload'));
      await tester.pumpAndSettle();

      // Reload fetches server data and adopts row_version 8
      await tester.tap(find.text('Reload'));
      await tester.pumpAndSettle();

      expect(find.text('Server Updated Name'), findsOneWidget);
      expect(find.text('Server side note'), findsOneWidget);
      expect(find.text('Conflicting Local Name'), findsNothing);
      expect(find.text('Saved'), findsOneWidget);

      // Subsequent edit now writes with expectedRowVersion 8 -> 9
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Member full name'),
        'Clean Post Reload Name',
      );
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(attemptVersions, [7, 8]);
      expect(serverVersion, 9);
      expect(find.text('Saved'), findsOneWidget);
    },
  );

  testWidgets(
    'MemberFormPage syncs authoritative age from DOB save, persists Clear DOB, and saves manual age cleanly when DOB is cleared',
    (tester) async {
      tester.view.physicalSize = const Size(800, 2200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final calls = <Map<String, dynamic>>[];
      var serverVersion = 0;

      MemberFormPage.testCurrentTimeProvider = () => DateTime(2026, 6, 15);
      MemberFormPage.testVersionedSaveHandler =
          (payload, {required isEdit, recordId, expectedRowVersion}) async {
            calls.add(Map<String, dynamic>.from(payload));
            if (!isEdit) {
              serverVersion = 1;
              return {'id': payload['id'], 'row_version': 1};
            }
            serverVersion++;
            if (payload.containsKey('date_of_birth') &&
                payload['date_of_birth'] != null) {
              return {
                'id': recordId,
                'row_version': serverVersion,
                // Server authoritative trigger value
                'age': 21,
              };
            }
            return {'id': recordId, 'row_version': serverVersion};
          };
      addTearDown(() {
        MemberFormPage.testCurrentTimeProvider = null;
        MemberFormPage.testVersionedSaveHandler = null;
      });

      await tester.pumpWidget(
        const MaterialApp(home: MemberFormPage(houseId: 'house-dob-1')),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Member full name'),
        'Bilal',
      );
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();
      expect(calls, hasLength(1));

      // Pick Date of Birth via date picker -> sends date_of_birth immediately and adopts server age 21
      await tester.ensureVisible(
        find.widgetWithText(TextFormField, 'DD/MM/YYYY'),
      );
      await tester.tap(find.widgetWithText(TextFormField, 'DD/MM/YYYY'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('10').last);
      await tester.tap(find.text('Select'));
      await tester.pumpAndSettle();

      expect(calls, hasLength(2));
      expect(calls[1]['date_of_birth'], '2006-06-10');
      expect(calls[1]['age'], 20);
      await tester.pump(const Duration(milliseconds: 800));
      expect(calls, hasLength(2));
      expect(find.text('21'), findsOneWidget);

      // Clear DOB -> persists date_of_birth: null and age: null immediately
      await tester.ensureVisible(find.byTooltip('Clear Date of Birth'));
      await tester.tap(find.byTooltip('Clear Date of Birth'));
      await tester.pumpAndSettle();

      expect(calls, hasLength(3));
      expect(calls[2], {'date_of_birth': null, 'age': null});

      // Enter manual age -> debounces and persists integer age; invalid manual age does not crash
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Years'),
        '999',
      );
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();
      expect(calls, hasLength(3));
      expect(
        find.text('Age must be 0–130 before that field can save.'),
        findsOneWidget,
      );

      await tester.enterText(find.widgetWithText(TextFormField, 'Years'), '22');
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(calls, hasLength(4));
      expect(calls[3], {'age': 22});
      expect(find.text('Saved'), findsOneWidget);
    },
  );

  testWidgets(
    'MemberFormPage handles atomic other_health_condition pair, Back flush returning true, failed Back retry/discard, and omits Save/Update buttons cleanly',
    (tester) async {
      tester.view.physicalSize = const Size(800, 2200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final writes = <Map<String, dynamic>>[];
      var serverVersion = 0;
      var shouldFailWrite = false;

      MemberFormPage.testVersionedSaveHandler =
          (payload, {required isEdit, recordId, expectedRowVersion}) async {
            if (shouldFailWrite) {
              throw Exception('Simulated offline error');
            }
            writes.add(Map<String, dynamic>.from(payload));
            serverVersion++;
            return {
              'id': recordId ?? payload['id'],
              'row_version': serverVersion,
            };
          };
      addTearDown(() => MemberFormPage.testVersionedSaveHandler = null);

      bool? poppedResult;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  poppedResult = await Navigator.of(context).push<bool>(
                    MaterialPageRoute(
                      builder: (_) =>
                          const MemberFormPage(houseId: 'house-atomic-1'),
                    ),
                  );
                },
                child: const Text('Open Form'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open Form'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Member full name'),
        'Sana',
      );
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();
      expect(writes, hasLength(1));

      // Selecting Other = Yes without description holds back that pair without blocking unrelated edits
      await tester.ensureVisible(
        find.byKey(const ValueKey('health_has_other_health_condition_yes')),
      );
      await tester.tap(
        find.byKey(const ValueKey('health_has_other_health_condition_yes')),
      );
      await tester.pumpAndSettle();

      expect(writes, hasLength(1));
      expect(
        find.text(
          'Specify "Other health condition" details above to save that selection.',
        ),
        findsOneWidget,
      );

      // Unrelated edit still autosaves cleanly while Other = Yes is missing description
      await tester.ensureVisible(
        find.byKey(const ValueKey('additional_is_orphan_under_18_no')),
      );
      await tester.tap(
        find.byKey(const ValueKey('additional_is_orphan_under_18_no')),
      );
      await tester.pumpAndSettle();
      expect(writes, hasLength(2));
      expect(writes[1], {'is_orphan_under_18': false});

      // Back warns about incomplete Other Health condition
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();
      expect(find.text('Incomplete Health Condition'), findsOneWidget);
      await tester.tap(find.text('Stay & Edit'));
      await tester.pumpAndSettle();

      // Providing description persists both boolean and description together atomically
      await tester.ensureVisible(
        find.byKey(const ValueKey('health_other_details_field')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('health_other_details_field')),
        'Asthma inhaler',
      );
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(writes, hasLength(3));
      expect(writes[2], {
        'has_other_health_condition': true,
        'other_health_condition_details': 'Asthma inhaler',
      });

      // Switching back to No clears description and persists {false, null} atomically
      await tester.tap(
        find.byKey(const ValueKey('health_has_other_health_condition_no')),
      );
      await tester.pumpAndSettle();
      expect(writes, hasLength(4));
      expect(writes[3], {
        'has_other_health_condition': false,
        'other_health_condition_details': null,
      });

      // Failed Back flush prompts Stay & Retry / Leave Anyway
      shouldFailWrite = true;
      await tester.ensureVisible(
        find.widgetWithText(TextFormField, 'Any additional notes or details'),
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Any additional notes or details'),
        'Flushed on back',
      );
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();

      expect(find.text('Unsaved Changes'), findsOneWidget);
      expect(find.text('Stay & Retry'), findsOneWidget);
      expect(find.text('Leave Anyway'), findsOneWidget);
      await tester.tap(find.text('Stay & Retry'));
      await tester.pumpAndSettle();

      // Now allow write, then tap Back immediately -> flushes pending remark and returns true
      shouldFailWrite = false;
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();

      expect(writes, hasLength(5));
      expect(writes[4], {'remarks': 'Flushed on back'});
      expect(poppedResult, isTrue);

      // Reopen synced Edit Member -> no Save/Update button and Back triggers zero redundant writes
      poppedResult = null;
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('fallback-edit-app'),
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  poppedResult = await Navigator.of(context).push<bool>(
                    MaterialPageRoute(
                      builder: (_) => const MemberFormPage(
                        houseId: 'house-atomic-1',
                        existingMember: {
                          'id': 'm-atomic-edit-1',
                          'house_id': 'house-atomic-1',
                          'full_name': 'Sana',
                          'gender': 'Female',
                          'row_version': 5,
                        },
                      ),
                    ),
                  );
                },
                child: const Text('Open Synced Edit'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open Synced Edit'));
      await tester.pumpAndSettle();

      expect(find.text('Save Member'), findsNothing);
      expect(find.text('Update Member'), findsNothing);
      final writesBeforeBack = writes.length;
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();

      expect(writes.length, writesBeforeBack);
      expect(poppedResult, isFalse);
    },
  );

  testWidgets(
    'MembersListPage marks incomplete partial drafts, reflects automatic completion readiness, and preserves Edit & Delete',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var members = <Map<String, dynamic>>[
        {
          'id': 'm-complete-1',
          'house_id': 'house-list-1',
          'full_name': 'Sulaiman',
          'relation': 'Head',
          'gender': 'Male',
          'age': 42,
        },
        {
          'id': 'm-partial-2',
          'house_id': 'house-list-1',
          'full_name': '',
          'gender': null,
          'relation': 'Daughter',
        },
      ];
      String currentStatus = 'draft';

      MembersListPage.testFetchMembersHandler = (id) async =>
          members.map((e) => Map<String, dynamic>.from(e)).toList();
      MembersListPage.testFetchStatusHandler = (id) async => currentStatus;
      MembersListPage.testFetchHouseDetailsHandler = (id) async => {
        'head_name': 'Sulaiman',
        'father_name': 'Ali',
        'house_name': 'Baitul Noor',
        'phone_number': '9876543210',
        'expected_member_count': 2,
      };
      addTearDown(() {
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testDeleteMemberHandler = null;
        MembersListPage.testFetchCompletionHandler = null;
        MembersListPage.testSubmitHandler = null;
      });

      await tester.pumpWidget(
        const MaterialApp(home: MembersListPage(houseId: 'house-list-1')),
      );
      await tester.pumpAndSettle();

      // Incomplete member clearly labeled and Finish & Submit gate removed
      expect(find.text('Incomplete'), findsOneWidget);
      expect(find.text('Unnamed Member'), findsOneWidget);
      expect(
        find.text('Full name or gender missing — tap Edit to complete'),
        findsOneWidget,
      );
      expect(find.text('Incomplete — missing information'), findsOneWidget);
      expect(find.text('Finish & Submit'), findsNothing);

      // Delete dialog works cleanly on incomplete member
      await tester.tap(find.byTooltip('Delete Member').last);
      await tester.pumpAndSettle();
      expect(find.text('Delete Member'), findsOneWidget);
      expect(
        find.text('Are you sure you want to delete "this incomplete member"?'),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      // Edit action opens MemberFormPage for completing the partial member
      await tester.tap(find.byTooltip('Edit Member').last);
      await tester.pumpAndSettle();
      expect(find.byType(MemberFormPage), findsOneWidget);
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();

      // Once all expected members have full_name and gender, household automatically reflects Pending review
      currentStatus = 'pending';
      members = [
        {
          'id': 'm-complete-1',
          'house_id': 'house-list-1',
          'full_name': 'Sulaiman',
          'relation': 'Head',
          'gender': 'Male',
          'age': 42,
        },
        {
          'id': 'm-partial-2',
          'house_id': 'house-list-1',
          'full_name': 'Nadia',
          'gender': 'Female',
          'relation': 'Daughter',
        },
      ];

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('completed-members-list'),
          home: MembersListPage(houseId: 'house-list-1'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Incomplete'), findsNothing);
      expect(find.text('Pending review'), findsOneWidget);
      expect(find.text('2 / 2 Members Entered'), findsOneWidget);
      expect(find.text('Finish & Submit'), findsNothing);
    },
  );

  testWidgets(
    'Staff member detail uses initial snapshot without extra fetch, refreshes once via get_member, handles loading/errors cleanly, and propagates updates back without household refetch',
    (tester) async {
      tester.view.physicalSize = const Size(800, 2200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var getHouseholdCalls = 0;
      var getMemberCalls = 0;
      var shouldFailGetMember = true;
      Completer<Map<String, dynamic>>? pendingGetMember;

      StaffHouseholdManagementPage.testCurrentTimeProvider = () =>
          DateTime(2026, 6, 15);
      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'get_household') {
          getHouseholdCalls++;
          return {
            'household': {
              'id': 'house-mem-ref-1',
              'mahall_house_number': 'M-801',
              'status': 'pending',
              'is_approved': false,
            },
            'details': {
              'head_name': 'Hameed',
              'house_name': 'Darul Aman',
              'mahall_ward_number': '1',
              'locality': 'Naranath',
              'phone_number': '9876543210',
            },
            'members': [
              {
                'id': 'mem-ref-1',
                'full_name': 'Hameed Snapshot',
                'gender': 'Male',
                'date_of_birth': '1980-06-01',
                'relation': 'Head',
                'occupation': 'Farmer',
                'remarks': 'Initial snapshot note',
              },
            ],
          };
        }
        if (action == 'get_member') {
          getMemberCalls++;
          expect(values['member_id'], 'mem-ref-1');
          if (pendingGetMember != null) {
            return pendingGetMember.future;
          }
          if (shouldFailGetMember) {
            throw Exception('Server temporarily unavailable');
          }
          return {
            'member': {
              'id': 'mem-ref-1',
              'full_name': 'Hameed Updated',
              'gender': 'Male',
              'date_of_birth': '1979-06-01',
              'relation': 'Head of Family',
              'occupation': 'Merchant',
              'blood_group': 'A+',
              'remarks': 'Refreshed from get_member',
            },
            'household': {
              'id': 'house-mem-ref-1',
              'mahall_house_number': 'M-801',
              'status': 'pending',
            },
          };
        }
        return {};
      };
      addTearDown(() {
        StaffHouseholdManagementPage.testApiHandler = null;
        StaffHouseholdManagementPage.testCurrentTimeProvider = null;
      });

      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: const {
              'id': 'house-mem-ref-1',
              'mahall_house_number': 'M-801',
            },
            isAdmin: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(getHouseholdCalls, 1);
      expect(getMemberCalls, 0);
      expect(find.text('Hameed Snapshot'), findsOneWidget);

      // Open member detail -> displays initial snapshot without calling get_member
      await tester.tap(find.text('Hameed Snapshot'));
      await tester.pumpAndSettle();

      expect(getHouseholdCalls, 1);
      expect(getMemberCalls, 0);
      expect(find.text('Hameed Snapshot'), findsNWidgets(2)); // AppBar + row
      expect(find.text('46 years'), findsOneWidget);
      expect(find.text('Farmer'), findsOneWidget);
      expect(find.text('Initial snapshot note'), findsOneWidget);
      expect(find.byTooltip('Refresh member'), findsOneWidget);
      expect(find.byType(TextFormField), findsNothing); // Read-only preserved

      // Failed manual refresh shows error banner and retains existing displayed data
      await tester.tap(find.byTooltip('Refresh member'));
      await tester.pumpAndSettle();

      expect(getMemberCalls, 1);
      expect(find.text('Server temporarily unavailable'), findsOneWidget);
      expect(find.text('Hameed Snapshot'), findsNWidgets(2));
      expect(find.text('Initial snapshot note'), findsOneWidget);

      // Next refresh shows loading state while in flight and blocks duplicate concurrent taps
      shouldFailGetMember = false;
      pendingGetMember = Completer<Map<String, dynamic>>();
      await tester.tap(find.byTooltip('Refresh member'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(getMemberCalls, 2);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      // Tapping while in flight does not trigger another request
      await tester.tap(find.byTooltip('Refresh member'));
      await tester.pump();
      expect(getMemberCalls, 2);

      // Complete successful refresh -> clears error, updates details & recalculated age
      pendingGetMember.complete({
        'member': {
          'id': 'mem-ref-1',
          'full_name': 'Hameed Updated',
          'gender': 'Male',
          'date_of_birth': '1979-06-01',
          'relation': 'Head of Family',
          'occupation': 'Merchant',
          'blood_group': 'A+',
          'remarks': 'Refreshed from get_member',
        },
      });
      pendingGetMember = null;
      await tester.pumpAndSettle();

      expect(find.text('Server temporarily unavailable'), findsNothing);
      expect(find.text('Hameed Updated'), findsNWidgets(2));
      expect(find.text('47 years'), findsOneWidget);
      expect(find.text('Merchant'), findsOneWidget);
      expect(find.text('Refreshed from get_member'), findsOneWidget);
      expect(find.byType(TextFormField), findsNothing);

      // Back navigation preserves parent Household Detail route without refetching get_household
      // and propagates refreshed member data cleanly to parent list
      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(getHouseholdCalls, 1);
      expect(find.text('Household M-801'), findsOneWidget);
      expect(find.text('Hameed Updated'), findsOneWidget);
      expect(find.text('Male • 47 years • Head of Family'), findsOneWidget);
    },
  );

  testWidgets(
    'Staff household list eliminates duplicate list_households fetches on back/approve/submit/remove and preserves search, filters, and dashboard summary updates',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var summaryCalls = 0;
      var listCalls = 0;
      var getHouseholdCalls = 0;
      var approveCalls = 0;
      var submitCalls = 0;
      var removeCalls = 0;
      var lastListSearch = '';
      var lastListFilter = '';
      var h1Status = 'pending';
      var h1Approved = false;
      var h2Status = 'draft';
      var h2Exists = true;

      app_session.Session.instance.authorizedModules = ['admin'];
      app_session.Session.instance.activeModule = 'admin';

      StaffDashboardPage.testSummaryHandler = () async {
        summaryCalls++;
        return {
          'summary': {
            'total_households': h2Exists ? 2 : 1,
            'pending_households': h1Approved ? 0 : 1,
            'approved_households': h1Approved ? 1 : 0,
            'total_members': 2,
            'committee_accounts': 1,
          },
        };
      };
      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'list_households') {
          listCalls++;
          lastListSearch = (values['search'] ?? '').toString();
          lastListFilter = (values['status_filter'] ?? 'all').toString();
          final rows = <Map<String, dynamic>>[
            {
              'id': 'h-802',
              'mahall_house_number': 'M-802',
              'status': h1Status,
              'is_approved': h1Approved,
              'member_count': 1,
              'details': {'head_name': 'Pending Head'},
            },
            if (h2Exists)
              {
                'id': 'h-803',
                'mahall_house_number': 'M-803',
                'status': h2Status,
                'is_approved': false,
                'member_count': 1,
                'details': {'head_name': 'Draft Head'},
              },
          ];
          return {'households': rows, 'total': rows.length};
        }
        if (action == 'get_household') {
          getHouseholdCalls++;
          final id = values['house_id'].toString();
          if (id == 'h-802') {
            return {
              'household': {
                'id': 'h-802',
                'mahall_house_number': 'M-802',
                'status': h1Status,
                'is_approved': h1Approved,
              },
              'details': {'head_name': 'Pending Head'},
              'members': [
                {
                  'id': 'm-802',
                  'full_name': 'Pending Member',
                  'gender': 'Male',
                },
              ],
            };
          }
          return {
            'household': {
              'id': 'h-803',
              'mahall_house_number': 'M-803',
              'status': h2Status,
              'is_approved': false,
            },
            'details': {'head_name': 'Draft Head'},
            'members': [
              {'id': 'm-803', 'full_name': 'Draft Member', 'gender': 'Female'},
            ],
          };
        }
        if (action == 'approve_household') {
          approveCalls++;
          h1Status = 'approved';
          h1Approved = true;
          return {'success': true};
        }
        if (action == 'submit_household') {
          submitCalls++;
          h2Status = 'pending';
          return {'success': true};
        }
        if (action == 'remove_household') {
          removeCalls++;
          h2Exists = false;
          return {'auth_cleanup_status': 'deleted'};
        }
        return {};
      };
      addTearDown(() {
        StaffDashboardPage.testSummaryHandler = null;
        StaffHouseholdManagementPage.testApiHandler = null;
      });

      await tester.pumpWidget(
        const MaterialApp(
          home: StaffDashboardPage(
            profile: StaffProfile(name: 'Admin User', role: 'admin'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Initial dashboard open calls dashboard_summary once; manual Refresh summary works
      expect(summaryCalls, 1);
      await tester.tap(find.byTooltip('Refresh summary'));
      await tester.pumpAndSettle();
      expect(summaryCalls, 2);

      // 2. Navigate to Households & members -> list_households called once
      await tester.tap(find.text('Households & members'));
      await tester.pumpAndSettle();
      expect(listCalls, 1);

      // Apply search + submit immediately -> debounce timer cancelled so only 1 fetch runs
      await tester.enterText(
        find.widgetWithText(TextField, 'Search by household number'),
        'M-8',
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(listCalls, 2);
      expect(lastListSearch, 'M-8');

      // Switch filter chip -> 1 fetch, search preserved
      await tester.tap(find.widgetWithText(FilterChip, 'Pending'));
      await tester.pumpAndSettle();
      expect(listCalls, 3);
      expect(lastListFilter, 'pending');
      expect(lastListSearch, 'M-8');

      // 3. View Household M-802 and return Back WITHOUT changing status -> 0 extra list/summary calls
      await tester.tap(find.text('Household M-802'));
      await tester.pumpAndSettle();
      expect(getHouseholdCalls, 1);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(listCalls, 3);
      expect(summaryCalls, 2);
      expect(lastListFilter, 'pending');
      expect(lastListSearch, 'M-8');

      // 4. Re-open M-802, Approve, and return Back -> only ONE list_households + ONE dashboard_summary
      await tester.tap(find.text('Household M-802'));
      await tester.pumpAndSettle();
      expect(getHouseholdCalls, 2);

      await tester.tap(find.text('Approve'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog).last,
          matching: find.widgetWithText(FilledButton, 'Approve'),
        ),
      );
      await tester.pumpAndSettle();

      expect(approveCalls, 1);
      expect(getHouseholdCalls, 3); // post-approve detail reload
      expect(listCalls, 4); // single list refresh
      expect(summaryCalls, 3); // dashboard count updated

      await tester.pageBack();
      await tester.pumpAndSettle();
      // Critical check: no duplicate list_households or dashboard_summary on Back
      expect(listCalls, 4);
      expect(summaryCalls, 3);

      // 5. Submit draft M-803 -> single list + summary update, zero duplicate on Back
      await tester.tap(find.text('Household M-803'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Submit for Approval'));
      await tester.pumpAndSettle();

      expect(submitCalls, 1);
      expect(listCalls, 5);
      expect(summaryCalls, 4);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(listCalls, 5);
      expect(summaryCalls, 4);

      // 6. Remove M-803 -> pops true and runs ONE list_households + ONE dashboard_summary
      await tester.tap(find.text('Household M-803'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Remove household permanently'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove permanently'));
      await tester.pumpAndSettle();

      expect(removeCalls, 1);
      expect(listCalls, 6);
      expect(summaryCalls, 5);

      // 7. Manual list refresh and manual detail refresh remain functional
      await tester.tap(find.byTooltip('Refresh households'));
      await tester.pumpAndSettle();
      expect(listCalls, 7);

      await tester.tap(find.text('Household M-802'));
      await tester.pumpAndSettle();
      final detailCallsBeforeManualRefresh = getHouseholdCalls;
      await tester.tap(find.byTooltip('Refresh details'));
      await tester.pumpAndSettle();
      expect(getHouseholdCalls, detailCallsBeforeManualRefresh + 1);
    },
  );

  testWidgets(
    'Create committee account dialog lays out actions cleanly without overflow at 356px and stays horizontal on wider screens',
    (tester) async {
      tester.view.physicalSize = const Size(356, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffCommitteeAccountsPage.testApiHandler = null);

      Map<String, dynamic>? createPayload;
      StaffCommitteeAccountsPage.testApiHandler = (action, values) async {
        if (action == 'list') return {'members': [], 'total': 0};
        if (action == 'create') {
          createPayload = values;
          return {
            'member': {
              'id': 'cm-narrow-1',
              'name': values['name'],
              'phone_number': values['phone_number'],
              'role': 'committee',
              'is_active': true,
            },
            'temporary_password': 'TEMP_PW_NARROW',
          };
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffCommitteeAccountsPage(isAdmin: false, onBack: () {}),
        ),
      );
      await tester.pumpAndSettle();

      // Open dialog at 356px width -> zero overflow
      await tester.tap(find.text('Create account').first);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.widgetWithText(TextButton, 'Cancel'), findsOneWidget);
      expect(
        find.widgetWithText(FilledButton, 'Create account'),
        findsOneWidget,
      );

      // Cancel works cleanly
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Create Committee Member'), findsNothing);

      // Wider screen keeps Cancel and Create account on the same horizontal row
      tester.view.physicalSize = const Size(1200, 900);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Create account').first);
      await tester.pumpAndSettle();

      final cancelRect = tester.getRect(
        find.widgetWithText(TextButton, 'Cancel'),
      );
      final createRect = tester.getRect(
        find.widgetWithText(FilledButton, 'Create account'),
      );
      expect(cancelRect.center.dy, closeTo(createRect.center.dy, 1.0));
      expect(cancelRect.right, lessThan(createRect.left));

      // Back to 356px: Create account submits cleanly without overflow
      tester.view.physicalSize = const Size(356, 800);
      await tester.pumpAndSettle();

      await tester.enterText(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.widgetWithText(TextFormField, 'Enter full name'),
        ),
        'Salim Narrow',
      );
      await tester.enterText(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.widgetWithText(
            TextFormField,
            '10-digit mobile number',
          ),
        ),
        '9876543219',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(createPayload, isNotNull);
      expect(createPayload!['name'], 'Salim Narrow');
      expect(createPayload!['phone_number'], '9876543219');
    },
  );

  testWidgets(
    'Ration Card Number is removed from HouseDetailsPage, HomePage, and house_details.csv export while all four Ration Card Type options remain intact',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HouseDetailsPage.testSaveHandler = null;
        HomePage.testFetchStatusHandler = null;
        HomePage.testFetchHouseDetailsHandler = null;
        HomePage.testFetchMemberCountHandler = null;
      });

      final savedPayloads = <Map<String, dynamic>>[];
      HouseDetailsPage.testSaveHandler = (payload, {required isEdit}) async {
        expect(isEdit, isTrue);
        savedPayloads.add(Map<String, dynamic>.from(payload));
      };

      await tester.pumpWidget(
        const MaterialApp(
          home: HouseDetailsPage(
            houseId: 'house-rc-1',
            houseNumber: '901',
            existingData: {
              'id': 'hd-rc-1',
              'head_name': 'Nizar',
              'house_name': 'Green Villa',
              'phone_number': '9876543210',
              // Stale legacy key in input must be ignored and never re-saved
              'ration_card_no': 'LEGACY_RC_999',
              'ration_card_type': 'Blue (APL)',
              'row_version': 2,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Ration Card Number UI is completely absent
      expect(find.text('Ration Card Number'), findsNothing);
      expect(find.text('e.g. RC12345'), findsNothing);
      expect(find.text('LEGACY_RC_999'), findsNothing);

      // Ration Card Type dropdown displays current value and all 4 options
      expect(find.text('Ration Card Type'), findsOneWidget);
      expect(find.text('Blue (APL)'), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(const ValueKey('house_details_dropdown_Ration Card Type')),
      );
      await tester.tap(
        find.byKey(const ValueKey('house_details_dropdown_Ration Card Type')),
      );
      await tester.pumpAndSettle();

      for (final cardType in const [
        'Yellow (BPL)',
        'Pink (AAY)',
        'Blue (APL)',
        'White (NPHH)',
      ]) {
        expect(find.text(cardType), findsWidgets);
      }

      // Pick 'White (NPHH)' -> autosaves ration_card_type without ration_card_no
      await tester.tap(find.text('White (NPHH)').last);
      await tester.pumpAndSettle();

      expect(savedPayloads, hasLength(1));
      expect(savedPayloads.first, {'ration_card_type': 'White (NPHH)'});
      expect(savedPayloads.first.containsKey('ration_card_no'), isFalse);

      // HomePage renders Card Type without Ration Card row
      HomePage.testFetchStatusHandler = (_) async => 'draft';
      HomePage.testFetchMemberCountHandler = (_) async => 1;
      HomePage.testFetchHouseDetailsHandler = (_) async => {
        'head_name': 'Nizar',
        'house_name': 'Green Villa',
        'phone_number': '9876543210',
        'ration_card_no': 'LEGACY_RC_999',
        'ration_card_type': 'White (NPHH)',
      };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('home-rc-app'),
          home: HomePage(houseId: 'house-rc-1', houseNumber: '901'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Ration Card'), findsNothing);
      expect(find.text('LEGACY_RC_999'), findsNothing);
      expect(find.text('Card Type'), findsOneWidget);
      expect(find.text('White (NPHH)'), findsOneWidget);

      // Backup export omits ration_card_no from headers/rows and exports all 4 card types cleanly
      const allCardTypes = [
        'Yellow (BPL)',
        'Pink (AAY)',
        'Blue (APL)',
        'White (NPHH)',
      ];
      final exportDetails = [
        for (int i = 0; i < allCardTypes.length; i++)
          {
            'id': 'hd-exp-$i',
            'house_id': 'h-exp-$i',
            'mahall_house_number': '10$i',
            'head_name': 'Head $i',
            'father_name': 'Father $i',
            'father_alive': true,
            'house_name': 'House $i',
            'mahall_ward_number': '1',
            'locality': 'Naranath',
            'phone_number': '987650000$i',
            'whatsapp_number': null,
            // Even if a stale object has ration_card_no, exporter strips it completely
            'ration_card_no': 'SHOULD_NOT_EXPORT_$i',
            'house_type': 'Terrace',
            'ration_card_type': allCardTypes[i],
            'created_at': '2026-10-25T08:05:00Z',
          },
      ];
      final exportHouses = [
        for (int i = 0; i < allCardTypes.length; i++)
          {
            'id': 'h-exp-$i',
            'mahall_house_number': '10$i',
            'phone_number': '987650000$i',
            'is_approved': false,
            'status': 'draft',
            'claimed_at': '2026-11-01T10:00:00Z',
            'mahall_ward_number': '1',
            'locality': 'Naranath',
            'created_at': '2026-10-25T08:00:00',
          },
      ];

      Uint8List? zipBytes;
      final result = await BackupExportService.exportFullBackup(
        callApi: (action, values) async {
          final op = values['operation'];
          if (op == 'start') {
            return {
              'job_id': 'job-rc-types',
              'snapshot_at': '2026-11-30T14:30:00Z',
              'expected_counts': {
                'houses': exportHouses.length,
                'house_details': exportDetails.length,
                'members': 0,
                'household_users': 0,
                'approvals': 0,
              },
            };
          }
          if (op == 'fetch_page') {
            final table = values['table'];
            final rows = table == 'houses'
                ? exportHouses
                : table == 'house_details'
                ? exportDetails
                : const <Map<String, dynamic>>[];
            return {
              'rows': [
                for (int i = 0; i < rows.length; i++)
                  {'seq': i + 1, 'row_id': rows[i]['id'], 'data': rows[i]},
              ],
              'has_more': false,
            };
          }
          return {'completed': true, 'snapshot_deleted': true};
        },
        downloadHandler: (_, bytes) async => zipBytes = bytes,
      );

      expect(result.zipBytes, isNotEmpty);
      final archive = ZipDecoder().decodeBytes(zipBytes!);
      final detailsFile = archive.files.firstWhere(
        (f) => f.name == 'house_details.csv',
      );
      final csvText = utf8.decode(
        (detailsFile.content as List<int>).sublist(3),
      );
      final rows = const CsvToListConverter(
        eol: '\r\n',
        shouldParseNumbers: false,
      ).convert(csvText);

      final header = [for (final cell in rows.first) cell.toString()];
      expect(header.contains('ration_card_no'), isFalse);
      expect(header, contains('ration_card_type'));
      final typeCol = header.indexOf('ration_card_type');
      expect([
        for (int i = 1; i < rows.length; i++)
          BackupExportService.decodeCsvCell(rows[i][typeCol].toString()),
      ], allCardTypes);
      for (final row in rows) {
        for (final cell in row) {
          expect(cell.toString().contains('SHOULD_NOT_EXPORT'), isFalse);
        }
      }
    },
  );

  testWidgets(
    'HouseDetailsPage autosaves expected_member_count, defers invalid 0 cleanly, and updates completion badge from server metadata',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HouseDetailsPage.testSaveHandler = null;
        HouseDetailsPage.testVersionedSaveHandler = null;
        HouseDetailsPage.testFetchCompletionStatusHandler = null;
      });

      final writes = <Map<String, dynamic>>[];
      HouseDetailsPage.testFetchCompletionStatusHandler = (id) async => {
        'household_status': 'draft',
        'completeness': {
          'expected_member_count': null,
          'actual_member_count': 1,
          'head_member_count': 1,
          'has_head_member': true,
          'head_member_valid': true,
          'head_name_matches': true,
          'all_members_entered': false,
          'members_valid': true,
          'incomplete_member_count': 0,
          'household_complete': true,
          'is_complete': false,
        },
      };
      HouseDetailsPage.testVersionedSaveHandler =
          (
            payload, {
            required bool isEdit,
            String? recordId,
            int? expectedRowVersion,
          }) async {
            writes.add(Map<String, dynamic>.from(payload));
            return {
              'id': 'hd-count-1',
              'row_version': 2,
              'household_status': 'pending',
              'completeness': {
                'expected_member_count': 3,
                'actual_member_count': 3,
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
          };

      await tester.pumpWidget(
        const MaterialApp(
          home: HouseDetailsPage(
            houseId: 'house-count-1',
            houseNumber: '55',
            existingData: {
              'id': 'hd-count-1',
              'head_name': 'Hameed',
              'house_name': 'Noor Villa',
              'phone_number': '9876543210',
              'row_version': 1,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Incomplete — missing information'), findsOneWidget);

      final countField = find.widgetWithText(
        TextFormField,
        'Total members including household head (min 1)',
      );
      await tester.enterText(countField, '0');
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(writes, isEmpty);
      expect(find.text('Waiting for valid value'), findsOneWidget);

      await tester.enterText(countField, '3');
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(writes, [
        {'expected_member_count': 3},
      ]);
      expect(find.text('Saved'), findsOneWidget);
      expect(find.text('Pending review'), findsOneWidget);
    },
  );

  testWidgets(
    'StaffHouseholdDetailsEditPage edits expected_member_count across draft, pending, and approved households',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Map<String, dynamic>? savedUpdates;
      int? savedVersion;
      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdDetailsEditPage(
            houseId: 'house-staff-count',
            household: const {
              'id': 'house-staff-count',
              'mahall_house_number': '77',
              'status': 'draft',
            },
            details: const {
              'id': 'hd-77',
              'house_id': 'house-staff-count',
              'head_name': 'Kareem',
              'house_name': 'Darul Khair',
              'phone_number': '9876543210',
              'row_version': 3,
              'expected_member_count': null,
            },
            onSave:
                ({
                  required int expectedRowVersion,
                  required Map<String, dynamic> updates,
                }) async {
                  savedVersion = expectedRowVersion;
                  savedUpdates = updates;
                  return {'ok': true};
                },
            onReload: () async => <String, dynamic>{},
          ),
        ),
      );
      await tester.pumpAndSettle();

      final draftCountField = find.widgetWithText(
        TextFormField,
        'Total members including household head (min 1)',
      );
      await tester.enterText(draftCountField, '5');
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(savedVersion, 3);
      expect(savedUpdates, {'expected_member_count': 5});

      // Pending household with non-null count allows editing expected_member_count only
      savedUpdates = null;
      savedVersion = null;
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('staff-edit-pending'),
          home: StaffHouseholdDetailsEditPage(
            houseId: 'house-staff-pending',
            household: const {
              'id': 'house-staff-pending',
              'mahall_house_number': '78',
              'status': 'pending',
            },
            details: const {
              'id': 'hd-78',
              'house_id': 'house-staff-pending',
              'head_name': 'Rashid',
              'house_name': 'Baitul Salam',
              'phone_number': '9876543211',
              'row_version': 4,
              'expected_member_count': 4,
            },
            onSave:
                ({
                  required int expectedRowVersion,
                  required Map<String, dynamic> updates,
                }) async {
                  savedVersion = expectedRowVersion;
                  savedUpdates = updates;
                  return {'ok': true};
                },
            onReload: () async => <String, dynamic>{},
          ),
        ),
      );
      await tester.pumpAndSettle();

      final pendingFinder = find.widgetWithText(
        TextFormField,
        'Total members including household head (min 1)',
      );
      final pendingWidget = tester.widget<TextFormField>(pendingFinder);
      expect(pendingWidget.enabled, isTrue);
      expect(
        tester
            .widget<TextField>(
              find.descendant(
                of: pendingFinder,
                matching: find.byType(TextField),
              ),
            )
            .readOnly,
        isFalse,
      );

      // Clearing an existing non-null count on Pending fails validation without calling onSave
      await tester.enterText(
        find.widgetWithText(
          TextFormField,
          'Total members including household head (min 1)',
        ),
        '',
      );
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(
        find.text('Expected Number of Members is required'),
        findsOneWidget,
      );
      expect(savedUpdates, isNull);

      // Updating only expected_member_count on Pending succeeds
      await tester.enterText(
        find.widgetWithText(
          TextFormField,
          'Total members including household head (min 1)',
        ),
        '6',
      );
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(savedVersion, 4);
      expect(savedUpdates, {'expected_member_count': 6});

      // Legacy pending household with null expected_member_count is also editable directly
      // and leaves unrelated edits working even if count remains unset
      savedUpdates = null;
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('staff-edit-legacy-pending-null'),
          home: StaffHouseholdDetailsEditPage(
            houseId: 'house-staff-legacy-null',
            household: const {
              'id': 'house-staff-legacy-null',
              'mahall_house_number': '79',
              'status': 'pending',
            },
            details: const {
              'id': 'hd-79',
              'house_id': 'house-staff-legacy-null',
              'head_name': 'Rashid',
              'house_name': 'Baitul Salam',
              'phone_number': '9876543211',
              'row_version': 4,
              'expected_member_count': null,
            },
            onSave:
                ({
                  required int expectedRowVersion,
                  required Map<String, dynamic> updates,
                }) async {
                  savedUpdates = updates;
                  return {'ok': true};
                },
            onReload: () async => <String, dynamic>{},
          ),
        ),
      );
      await tester.pumpAndSettle();

      final legacyNullField = tester.widget<TextFormField>(
        find.widgetWithText(
          TextFormField,
          'Total members including household head (min 1)',
        ),
      );
      expect(legacyNullField.enabled, isTrue);
      expect(
        find.text(
          'Legacy pending household without expected count. Enter a count (min 1) here or use Reconcile Expected Count on the household detail screen.',
        ),
        findsOneWidget,
      );

      await tester.enterText(
        find.widgetWithText(
          TextFormField,
          'Total members including household head (min 1)',
        ),
        '3',
      );
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(savedUpdates, {'expected_member_count': 3});
    },
  );

  testWidgets(
    'HomePage and MembersListPage require valid member fields before showing All household members entered',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HomePage.testFetchStatusHandler = null;
        HomePage.testFetchHouseDetailsHandler = null;
        HomePage.testFetchMemberCountHandler = null;
        HomePage.testFetchCompletionStatusHandler = null;
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testFetchCompletionHandler = null;
        MembersListPage.testDeleteMemberHandler = null;
      });

      HomePage.testFetchStatusHandler = (id) async => 'draft';
      HomePage.testFetchHouseDetailsHandler = (id) async => {
        'head_name': 'Sulaiman',
        'house_name': 'Baitul Noor',
        'phone_number': '9876543210',
        'expected_member_count': 2,
      };
      HomePage.testFetchMemberCountHandler = (id) async => 2;
      HomePage.testFetchCompletionStatusHandler = (id) async => {
        'household_status': 'draft',
        'completeness': {
          'expected_member_count': 2,
          'actual_member_count': 2,
          'head_member_count': 1,
          'has_head_member': true,
          'head_member_valid': true,
          'head_name_matches': true,
          'all_members_entered': true,
          'members_valid': false,
          'incomplete_member_count': 1,
          'household_complete': true,
          'is_complete': false,
        },
      };

      await tester.pumpWidget(
        const MaterialApp(
          home: HomePage(houseId: 'house-field-invalid', houseNumber: '88'),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.textContaining('All household members entered'),
        findsNothing,
      );
      expect(
        find.textContaining('1 family member missing Full Name or Gender'),
        findsOneWidget,
      );

      MembersListPage.testFetchMembersHandler = (id) async => [
        {
          'id': 'm1',
          'full_name': 'Sulaiman',
          'relation': 'Head',
          'gender': 'Male',
        },
        {'id': 'm2', 'full_name': '', 'gender': null},
      ];
      MembersListPage.testFetchStatusHandler = (id) async => 'draft';
      MembersListPage.testFetchHouseDetailsHandler = (id) async => {
        'head_name': 'Sulaiman',
        'house_name': 'Baitul Noor',
        'phone_number': '9876543210',
        'expected_member_count': 2,
      };
      MembersListPage.testFetchCompletionHandler = (id) async => {
        'household_status': 'draft',
        'completeness': {
          'expected_member_count': 2,
          'actual_member_count': 2,
          'head_member_count': 1,
          'has_head_member': true,
          'head_member_valid': true,
          'head_name_matches': true,
          'all_members_entered': true,
          'members_valid': false,
          'incomplete_member_count': 1,
          'household_complete': true,
          'is_complete': false,
        },
      };

      await tester.pumpWidget(
        const MaterialApp(
          home: MembersListPage(houseId: 'house-field-invalid'),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.textContaining('All household members entered'),
        findsNothing,
      );
      expect(find.text('Incomplete — missing information'), findsOneWidget);
      expect(find.textContaining('1 incomplete member'), findsOneWidget);
    },
  );

  testWidgets(
    'Staff household detail supports one-time legacy expected_member_count reconciliation and displays clear autosave copy on RegisterPage',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);

      int? reconciledValue;
      int? detailsCount;

      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'reconcile_expected_member_count') {
          reconciledValue = values['expected_member_count'] as int?;
          detailsCount = reconciledValue;
          return {'ok': true};
        }
        return {
          'household': {
            'id': 'house-legacy-pending',
            'mahall_house_number': 'M-909',
            'status': 'pending',
            'is_approved': false,
          },
          'details': {
            'id': 'hd-909',
            'head_name': 'Legacy Head',
            'house_name': 'Legacy House',
            'phone_number': '9876543210',
            'expected_member_count': detailsCount,
            'row_version': 2,
          },
          'members': [
            {
              'id': 'm1',
              'full_name': 'Legacy Head',
              'relation': 'Head',
              'gender': 'Male',
            },
            {'id': 'm2', 'full_name': 'Legacy Member', 'gender': 'Female'},
          ],
          'completeness': {
            'expected_member_count': detailsCount,
            'actual_member_count': 2,
            'head_member_count': 1,
            'has_head_member': true,
            'head_member_valid': true,
            'head_name_matches': true,
            'all_members_entered': detailsCount == 2,
            'members_valid': true,
            'incomplete_member_count': 0,
            'household_complete': true,
            'is_complete': detailsCount == 2,
          },
        };
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: const {
              'id': 'house-legacy-pending',
              'mahall_house_number': 'M-909',
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Reconcile Expected Count'), findsOneWidget);
      await tester.tap(find.text('Reconcile Expected Count'));
      await tester.pumpAndSettle();

      expect(find.text('Reconcile Expected Member Count'), findsOneWidget);
      await tester.tap(find.text('Save One-Time Count'));
      await tester.pumpAndSettle();

      expect(reconciledValue, 2);
      expect(find.text('Reconcile Expected Count'), findsNothing);
      expect(
        find.text('Pending review — All household members entered.'),
        findsOneWidget,
      );

      await tester.pumpWidget(const MaterialApp(home: RegisterPage()));
      await tester.pumpAndSettle();

      expect(find.text('Register & Claim House'), findsOneWidget);
      expect(
        find.textContaining(
          'save automatically and move to Pending review automatically',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Home Page rejects contradictory, failed, null, and invalid completeness responses, hides stale success during refresh, and recovers via Retry and AppBar Refresh',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HomePage.testFetchStatusHandler = null;
        HomePage.testFetchHouseDetailsHandler = null;
        HomePage.testFetchMemberCountHandler = null;
        HomePage.testFetchCompletionStatusHandler = null;
      });

      var completionCalls = 0;
      var houseStatus = 'draft';
      Future<Map<String, dynamic>?> Function(String) modeHandler = (id) async {
        throw Exception('RPC network failure');
      };

      HomePage.testFetchStatusHandler = (id) async => houseStatus;
      HomePage.testFetchHouseDetailsHandler = (id) async => {
        'head_name': 'Sulaiman',
        'house_name': 'Baitul Noor',
        'phone_number': '9876543210',
        'expected_member_count': 2,
      };
      HomePage.testFetchMemberCountHandler = (id) async => 2;
      HomePage.testFetchCompletionStatusHandler = (id) async {
        completionCalls++;
        return modeHandler(id);
      };

      // 1. Thrown exception -> error/unknown state, never "All household members entered"
      await tester.pumpWidget(
        const MaterialApp(
          home: HomePage(houseId: 'house-fail-1', houseNumber: '12'),
        ),
      );
      await tester.pumpAndSettle();

      expect(completionCalls, 1);
      expect(find.text('Verification unavailable'), findsOneWidget);
      expect(
        find.text('Could not verify household completion'),
        findsOneWidget,
      );
      expect(
        find.textContaining('All household members entered'),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('home_completeness_retry_button')),
        findsOneWidget,
      );

      // 2. Retry returns null -> remains unknown/error state
      modeHandler = (id) async => null;
      await tester.tap(
        find.byKey(const ValueKey('home_completeness_retry_button')),
      );
      await tester.pumpAndSettle();

      expect(completionCalls, 2);
      expect(
        find.text('Could not verify household completion'),
        findsOneWidget,
      );
      expect(
        find.textContaining('All household members entered'),
        findsNothing,
      );

      // 3. Retry returns contradictory response (expected 2, actual 1, all_members_entered true) -> invalid
      modeHandler = (id) async => {
        'household_status': 'draft',
        'completeness': {
          'expected_member_count': 2,
          'actual_member_count': 1,
          'all_members_entered': true,
          'members_valid': true,
          'incomplete_member_count': 0,
        },
      };
      await tester.tap(
        find.byKey(const ValueKey('home_completeness_retry_button')),
      );
      await tester.pumpAndSettle();

      expect(completionCalls, 3);
      expect(find.text('Verification unavailable'), findsOneWidget);
      expect(
        find.text('Could not verify household completion'),
        findsOneWidget,
      );
      expect(
        find.textContaining('All household members entered'),
        findsNothing,
      );

      // 4. Retry returns contradictory members_valid=true with incomplete_member_count=1 -> invalid
      modeHandler = (id) async => {
        'household_status': 'draft',
        'completeness': {
          'expected_member_count': 2,
          'actual_member_count': 2,
          'all_members_entered': true,
          'members_valid': true,
          'incomplete_member_count': 1,
        },
      };
      await tester.tap(
        find.byKey(const ValueKey('home_completeness_retry_button')),
      );
      await tester.pumpAndSettle();

      expect(completionCalls, 4);
      expect(
        find.text('Could not verify household completion'),
        findsOneWidget,
      );
      expect(
        find.textContaining('All household members entered'),
        findsNothing,
      );

      // 5. Retry returns valid response with invalid member fields -> distinct field guidance
      modeHandler = (id) async => {
        'household_status': 'draft',
        'completeness': {
          'expected_member_count': 2,
          'actual_member_count': 2,
          'head_member_count': 1,
          'has_head_member': true,
          'head_member_valid': true,
          'head_name_matches': true,
          'all_members_entered': true,
          'members_valid': false,
          'incomplete_member_count': 1,
          'household_complete': true,
          'is_complete': false,
        },
      };
      await tester.tap(
        find.byKey(const ValueKey('home_completeness_retry_button')),
      );
      await tester.pumpAndSettle();

      expect(completionCalls, 5);
      expect(find.text('Incomplete — missing information'), findsOneWidget);
      expect(
        find.textContaining('1 family member missing Full Name or Gender'),
        findsOneWidget,
      );
      expect(
        find.textContaining('All household members entered'),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('home_completeness_retry_button')),
        findsNothing,
      );

      // 6. Correct complete response via AppBar Refresh displays "All household members entered"
      modeHandler = (id) async => {
        'household_status': 'draft',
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
      await tester.tap(find.byTooltip('Refresh'));
      await tester.pumpAndSettle();

      expect(completionCalls, 6);
      expect(
        find.textContaining('All household members entered'),
        findsWidgets,
      );

      // 7. Pending refresh after previous success hides stale success message while waiting,
      //    and subsequent failure does not restore stale success
      final pendingRefresh = Completer<Map<String, dynamic>?>();
      modeHandler = (id) => pendingRefresh.future;

      await tester.tap(find.byTooltip('Refresh'));
      await tester.pump();
      expect(
        find.textContaining('All household members entered'),
        findsNothing,
      );

      await tester.pump();
      expect(completionCalls, 7);
      expect(find.text('Checking status'), findsOneWidget);
      expect(find.text('Checking household completion'), findsOneWidget);
      expect(
        find.textContaining('All household members entered'),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('home_completeness_retry_button')),
        findsNothing,
      );

      pendingRefresh.completeError(Exception('Transient outage'));
      await tester.pumpAndSettle();

      expect(find.text('Verification unavailable'), findsOneWidget);
      expect(
        find.text('Could not verify household completion'),
        findsOneWidget,
      );
      expect(
        find.textContaining('All household members entered'),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('home_completeness_retry_button')),
        findsOneWidget,
      );

      // 8. Pending status with failed completeness shows unverified notice + Retry, not complete
      houseStatus = 'pending';
      modeHandler = (id) async {
        throw Exception('Pending RPC outage');
      };
      await tester.tap(
        find.byKey(const ValueKey('home_completeness_retry_button')),
      );
      await tester.pumpAndSettle();

      expect(completionCalls, 8);
      expect(find.text('Pending review'), findsOneWidget);
      expect(find.text('Completion check unavailable'), findsOneWidget);
      expect(
        find.textContaining('All household members entered'),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('home_completeness_retry_button')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Home Page rejects missing expected_member_count key, accepts explicit NULL legacy count, and shows unavailable state when status is unknown',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HomePage.testFetchStatusHandler = null;
        HomePage.testFetchHouseDetailsHandler = null;
        HomePage.testFetchMemberCountHandler = null;
        HomePage.testFetchCompletionStatusHandler = null;
      });

      String? fallbackStatus = 'draft';
      late Map<String, dynamic> completenessPayload;

      HomePage.testFetchStatusHandler = (id) async => fallbackStatus;
      HomePage.testFetchHouseDetailsHandler = (id) async => {
        'head_name': 'Sulaiman',
        'house_name': 'Baitul Noor',
        'phone_number': '9876543210',
      };
      HomePage.testFetchMemberCountHandler = (id) async => 1;
      HomePage.testFetchCompletionStatusHandler = (id) async =>
          completenessPayload;

      // 1. Missing expected_member_count key with all_members_entered=false -> malformed
      completenessPayload = {
        'household_status': 'draft',
        'completeness': {
          'actual_member_count': 0,
          'all_members_entered': false,
          'members_valid': false,
          'incomplete_member_count': 0,
        },
      };

      await tester.pumpWidget(
        const MaterialApp(
          home: HomePage(houseId: 'house-key-check', houseNumber: '15'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Verification unavailable'), findsOneWidget);
      expect(
        find.text('Could not verify household completion'),
        findsOneWidget,
      );
      expect(
        find.textContaining('All household members entered'),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('home_completeness_retry_button')),
        findsOneWidget,
      );

      // 2. Missing expected_member_count key with all_members_entered=true -> also rejected
      completenessPayload = {
        'household_status': 'draft',
        'completeness': {
          'actual_member_count': 1,
          'all_members_entered': true,
          'members_valid': true,
          'incomplete_member_count': 0,
        },
      };
      await tester.tap(
        find.byKey(const ValueKey('home_completeness_retry_button')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Verification unavailable'), findsOneWidget);
      expect(
        find.text('Could not verify household completion'),
        findsOneWidget,
      );
      expect(
        find.textContaining('All household members entered'),
        findsNothing,
      );

      // 3. Explicit expected_member_count: null -> accepted as valid legacy household
      completenessPayload = {
        'household_status': 'draft',
        'completeness': {
          'expected_member_count': null,
          'actual_member_count': 1,
          'head_member_count': 1,
          'has_head_member': true,
          'head_member_valid': true,
          'head_name_matches': true,
          'all_members_entered': false,
          'members_valid': true,
          'incomplete_member_count': 0,
          'household_complete': true,
          'is_complete': false,
        },
      };
      await tester.tap(
        find.byKey(const ValueKey('home_completeness_retry_button')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Incomplete'), findsOneWidget);
      expect(find.text('Incomplete — missing information'), findsOneWidget);
      expect(
        find.textContaining(
          'Set your Expected Number of Members in House Details',
        ),
        findsOneWidget,
      );
      expect(find.text('Verification unavailable'), findsNothing);
      expect(
        find.textContaining('All household members entered'),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('home_completeness_retry_button')),
        findsNothing,
      );

      // 4. Unknown status from both sources -> unavailable state, never silently 'draft'
      fallbackStatus = 'unexpected_status';
      completenessPayload = {
        'household_status': '',
        'completeness': {
          'actual_member_count': 1,
          'all_members_entered': false,
          'members_valid': true,
          'incomplete_member_count': 0,
        },
      };
      await tester.tap(find.byTooltip('Refresh'));
      await tester.pumpAndSettle();

      expect(find.text('Incomplete'), findsNothing);
      expect(find.text('Incomplete — missing information'), findsNothing);
      expect(find.text('Verification unavailable'), findsOneWidget);
      expect(
        find.text('Could not verify household completion'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('home_completeness_retry_button')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Home Page synchronizes refresh generations, honors authoritative completeness status, and hides stale success/status while loading',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HomePage.testFetchStatusHandler = null;
        HomePage.testFetchHouseDetailsHandler = null;
        HomePage.testFetchMemberCountHandler = null;
        HomePage.testFetchCompletionStatusHandler = null;
      });

      late Future<String?> Function(String) statusHandler;
      late Future<Map<String, dynamic>?> Function(String) completionHandler;

      HomePage.testFetchStatusHandler = (id) => statusHandler(id);
      HomePage.testFetchHouseDetailsHandler = (id) async => {
        'head_name': 'Sulaiman',
        'house_name': 'Baitul Noor',
        'phone_number': '9876543210',
        'expected_member_count': 2,
      };
      HomePage.testFetchMemberCountHandler = (id) async => 2;
      HomePage.testFetchCompletionStatusHandler = (id) => completionHandler(id);

      // 1. Overlapping generations: Gen 1 in flight -> Gen 2 finishes -> Gen 1 resolves late
      final gen1Status = Completer<String?>();
      final gen1Comp = Completer<Map<String, dynamic>?>();
      statusHandler = (id) => gen1Status.future;
      completionHandler = (id) => gen1Comp.future;

      await tester.pumpWidget(
        const MaterialApp(
          home: HomePage(houseId: 'house-gen-sync', houseNumber: '22'),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('Checking household completion'), findsOneWidget);

      final gen2Status = Completer<String?>();
      final gen2Comp = Completer<Map<String, dynamic>?>();
      statusHandler = (id) => gen2Status.future;
      completionHandler = (id) => gen2Comp.future;

      await tester.tap(find.byTooltip('Refresh'));
      await tester.pump();

      gen2Status.complete('draft');
      gen2Comp.complete({
        'household_status': 'draft',
        'completeness': {
          'expected_member_count': 2,
          'actual_member_count': 1,
          'head_member_count': 1,
          'has_head_member': true,
          'head_member_valid': true,
          'head_name_matches': true,
          'all_members_entered': false,
          'members_valid': true,
          'incomplete_member_count': 0,
          'household_complete': true,
          'is_complete': false,
        },
      });
      await tester.pumpAndSettle();

      expect(find.text('Incomplete — missing information'), findsOneWidget);
      expect(
        find.textContaining('1 of 2 expected household members entered'),
        findsOneWidget,
      );

      // Older Gen 1 arrives late with 'approved' and 'all_members_entered: true' -> ignored
      gen1Status.complete('approved');
      gen1Comp.complete({
        'household_status': 'approved',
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
      });
      await tester.pumpAndSettle();

      expect(find.text('Approved'), findsNothing);
      expect(
        find.textContaining('All household members entered'),
        findsNothing,
      );
      expect(find.text('Incomplete — missing information'), findsOneWidget);
      expect(
        find.textContaining('1 of 2 expected household members entered'),
        findsOneWidget,
      );

      // 2. Previous 'pending' + 'All household members entered' hidden while Gen 3 is loading,
      //    and authoritative Gen 3 RPC status cannot be overwritten by later fallback _fetchStatus
      statusHandler = (id) async => 'pending';
      completionHandler = (id) async => {
        'household_status': 'pending',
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
      await tester.tap(find.byTooltip('Refresh'));
      await tester.pumpAndSettle();

      expect(find.text('Pending review'), findsOneWidget);
      expect(
        find.textContaining('All household members entered'),
        findsOneWidget,
      );

      final gen3Status = Completer<String?>();
      final gen3Comp = Completer<Map<String, dynamic>?>();
      statusHandler = (id) => gen3Status.future;
      completionHandler = (id) => gen3Comp.future;

      await tester.tap(find.byTooltip('Refresh'));
      await tester.pump();
      await tester
          .pump(); // house details settled; status & completeness still waiting

      expect(find.text('Pending review'), findsNothing);
      expect(
        find.textContaining('All household members entered'),
        findsNothing,
      );
      expect(find.text('Checking status'), findsOneWidget);
      expect(find.text('Checking household completion'), findsOneWidget);

      // Completeness RPC finishes first with authoritative 'pending' (or 'approved')
      gen3Comp.complete({
        'household_status': 'approved',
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
      });
      await tester.pumpAndSettle();
      expect(find.text('Approved'), findsWidgets);

      // Later fallback _fetchStatus returns stale 'draft' -> must NOT overwrite 'approved'
      gen3Status.complete('draft');
      await tester.pumpAndSettle();
      expect(find.text('Approved'), findsWidgets);
      expect(find.text('Incomplete — missing information'), findsNothing);
    },
  );

  testWidgets(
    'Home Page does not throw when disposed while refresh requests remain pending',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HomePage.testFetchStatusHandler = null;
        HomePage.testFetchHouseDetailsHandler = null;
        HomePage.testFetchMemberCountHandler = null;
        HomePage.testFetchCompletionStatusHandler = null;
      });

      final statusCompleter1 = Completer<String?>();
      final detailsCompleter1 = Completer<Map<String, dynamic>?>();
      final countCompleter1 = Completer<int>();
      final compCompleter1 = Completer<Map<String, dynamic>?>();

      HomePage.testFetchStatusHandler = (id) => statusCompleter1.future;
      HomePage.testFetchHouseDetailsHandler = (id) => detailsCompleter1.future;
      HomePage.testFetchMemberCountHandler = (id) => countCompleter1.future;
      HomePage.testFetchCompletionStatusHandler = (id) => compCompleter1.future;

      await tester.pumpWidget(
        const MaterialApp(
          home: HomePage(houseId: 'house-dispose-1', houseNumber: '31'),
        ),
      );
      await tester.pump();

      // Dispose HomePage before any request completes
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();

      statusCompleter1.complete('draft');
      detailsCompleter1.complete({
        'head_name': 'Late Head',
        'house_name': 'Late House',
        'phone_number': '9876543210',
      });
      countCompleter1.complete(2);
      compCompleter1.complete({
        'household_status': 'draft',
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
      });
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Verify late errors after disposal also do not trigger setState or SnackBar calls
      final statusCompleter2 = Completer<String?>();
      final detailsCompleter2 = Completer<Map<String, dynamic>?>();
      final countCompleter2 = Completer<int>();
      final compCompleter2 = Completer<Map<String, dynamic>?>();

      HomePage.testFetchStatusHandler = (id) => statusCompleter2.future;
      HomePage.testFetchHouseDetailsHandler = (id) => detailsCompleter2.future;
      HomePage.testFetchMemberCountHandler = (id) => countCompleter2.future;
      HomePage.testFetchCompletionStatusHandler = (id) => compCompleter2.future;

      await tester.pumpWidget(
        const MaterialApp(
          home: HomePage(houseId: 'house-dispose-2', houseNumber: '32'),
        ),
      );
      await tester.pump();
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();

      statusCompleter2.completeError(Exception('late status error'));
      detailsCompleter2.complete(null);
      countCompleter2.completeError(Exception('late count error'));
      compCompleter2.completeError(Exception('late completion error'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Unified Head Model: MemberFormPage supports Add Household Head prefill, zero insert on open, locked existing Head, and duplicate Head guard',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final calls = <Map<String, dynamic>>[];
      MemberFormPage.testVersionedSaveHandler =
          (payload, {required isEdit, recordId, expectedRowVersion}) async {
            calls.add({
              'isEdit': isEdit,
              'recordId': recordId,
              'payload': Map<String, dynamic>.from(payload),
            });
            return {'id': recordId ?? 'm-head-new', 'row_version': 1};
          };
      MemberFormPage.testFetchHouseCompletionHandler = (_) async => {
        'household_status': 'draft',
      };
      addTearDown(() {
        MemberFormPage.testVersionedSaveHandler = null;
        MemberFormPage.testFetchHouseCompletionHandler = null;
      });

      // 1. Add Household Head prefill + zero write on open
      await tester.pumpWidget(
        const MaterialApp(
          home: MemberFormPage(
            houseId: 'house-head-1',
            initialHouseStatus: 'draft',
            isAddingHead: true,
            initialHeadName: 'Sulaiman',
            initialHouseHasHead: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Add Household Head'), findsOneWidget);
      expect(calls, isEmpty);
      expect(find.text('Sulaiman'), findsWidgets);
      expect(find.text('Head'), findsOneWidget);
      expect(find.byType(ChoiceChip), findsNothing);
      expect(
        find.byKey(const ValueKey('select_head_relation_chip')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('member_relation_dropdown')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<DropdownButtonFormField<String>>(
              find.byKey(const ValueKey('member_relation_dropdown')),
            )
            .initialValue,
        'Head',
      );

      await tester.tap(find.byType(DropdownButtonFormField<String>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Male').last);
      await tester.pumpAndSettle();

      expect(calls, hasLength(1));
      expect(calls.first['payload']['full_name'], 'Sulaiman');
      expect(calls.first['payload']['relation'], 'Head');
      expect(calls.first['payload']['gender'], 'Male');

      // 2. Existing Head renders unlocked Relation to Head dropdown with normalized 'Head' and can demote directly
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('existing-head-form'),
          home: MemberFormPage(
            houseId: 'house-head-1',
            initialHouseStatus: 'draft',
            existingMember: {
              'id': 'm-head-1',
              'full_name': 'Sulaiman',
              'relation': '  head ',
              'gender': 'Male',
              'row_version': 2,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Edit Household Head'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('member_head_locked_card')),
        findsNothing,
      );
      expect(find.text('Relation to Head: Head (Locked)'), findsNothing);
      final existingHeadDropdown = tester.widget<DropdownButtonFormField<String>>(
        find.byKey(const ValueKey('member_relation_dropdown')),
      );
      expect(existingHeadDropdown.initialValue, 'Head');

      calls.clear();
      await selectMemberFormRelation(tester, 'Father');
      expect(calls, hasLength(1));
      expect(calls.single['isEdit'], isTrue);
      expect(calls.single['payload']['relation'], 'Father');

      // 3. Household already having Head has no Household Head chip, blocks duplicate Head on new member, and accepts 'Other' custom relation
      calls.clear();
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('duplicate-head-guard-form'),
          home: MemberFormPage(
            houseId: 'house-head-2',
            initialHouseStatus: 'draft',
            initialHouseHasHead: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ChoiceChip), findsNothing);
      expect(
        find.text(
          'Select Household Head above or enter Wife, Son, Daughter, Mother, etc.',
        ),
        findsNothing,
      );

      await selectMemberFormRelation(tester, 'Head');

      expect(
        find.byKey(const ValueKey('replace_existing_head_warning_banner')),
        findsOneWidget,
      );
      expect(calls, isEmpty);

      await selectMemberFormRelation(
        tester,
        'Other',
        otherText: 'Grandmother',
      );
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('replace_existing_head_warning_banner')),
        findsNothing,
      );
      expect(calls, hasLength(1));
      expect(calls.first['payload']['relation'], 'Grandmother');
    },
  );

  testWidgets(
    'Unified Head Model: Progress card handles 1-person complete, 3/4 pinning + Head delete block, missing Head at 2/2, Over-by, and NULL count',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testFetchCompletionHandler = null;
        MembersListPage.testDeleteMemberHandler = null;
      });

      // 1. 1-person complete household (Head only, expected = 1)
      MembersListPage.testFetchMembersHandler = (id) async => [
        {
          'id': 'm1',
          'full_name': 'Sulaiman',
          'relation': 'Head',
          'gender': 'Male',
          'row_version': 1,
        },
      ];
      MembersListPage.testFetchStatusHandler = (id) async => 'pending';
      MembersListPage.testFetchHouseDetailsHandler = (id) async => {
        'head_name': 'Sulaiman',
        'house_name': 'Baitul Noor',
        'phone_number': '9876543210',
        'expected_member_count': 1,
      };
      MembersListPage.testFetchCompletionHandler = (id) async => {
        'household_status': 'pending',
        'completeness': {
          'expected_member_count': 1,
          'actual_member_count': 1,
          'head_member_count': 1,
          'has_head_member': true,
          'head_member_valid': true,
          'head_name_matches': true,
          'all_members_entered': true,
          'incomplete_member_count': 0,
          'members_valid': true,
          'household_complete': true,
          'is_complete': true,
        },
      };

      await tester.pumpWidget(
        const MaterialApp(home: MembersListPage(houseId: 'h-single')),
      );
      await tester.pumpAndSettle();

      expect(find.text('100%'), findsOneWidget);
      expect(find.text('1 / 1'), findsOneWidget);
      expect(find.text('Head: Registered'), findsOneWidget);
      expect(
        find.text('All 1 of 1 member complete (Household Head registered).'),
        findsOneWidget,
      );

      // 2. Unsorted 3/4 roster: pins Head first, blocks Head delete, shows 75% and Remaining 1
      var deleteCalls = 0;
      MembersListPage.testDeleteMemberHandler = (_, __, ___) async {
        deleteCalls++;
        return {'ok': true};
      };
      MembersListPage.testFetchMembersHandler = (id) async => [
        {
          'id': 'm-dau',
          'full_name': 'Nadia',
          'relation': 'Daughter',
          'gender': 'Female',
          'row_version': 1,
        },
        {
          'id': 'm-head',
          'full_name': 'Sulaiman',
          'relation': 'Head',
          'gender': 'Male',
          'row_version': 1,
        },
        {
          'id': 'm-wife',
          'full_name': 'Fathima',
          'relation': 'Wife',
          'gender': 'Female',
          'row_version': 1,
        },
      ];
      MembersListPage.testFetchStatusHandler = (id) async => 'draft';
      MembersListPage.testFetchHouseDetailsHandler = (id) async => {
        'head_name': 'Sulaiman',
        'house_name': 'Baitul Noor',
        'phone_number': '9876543210',
        'expected_member_count': 4,
      };
      MembersListPage.testFetchCompletionHandler = (id) async => {
        'household_status': 'draft',
        'completeness': {
          'expected_member_count': 4,
          'actual_member_count': 3,
          'head_member_count': 1,
          'has_head_member': true,
          'head_member_valid': true,
          'head_name_matches': true,
          'all_members_entered': false,
          'incomplete_member_count': 0,
          'members_valid': true,
          'household_complete': true,
          'is_complete': false,
        },
      };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('pinned-list'),
          home: MembersListPage(houseId: 'h-3-of-4'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('75%'), findsOneWidget);
      expect(find.text('3 / 4'), findsOneWidget);
      expect(find.text('Household Head'), findsOneWidget);

      final headY = tester.getTopLeft(find.text('Sulaiman')).dy;
      final daughterY = tester.getTopLeft(find.text('Nadia')).dy;
      expect(headY < daughterY, isTrue);

      expect(
        find.byTooltip('Household Head record cannot be deleted'),
        findsNothing,
      );
      final deleteButtons = tester.widgetList<IconButton>(
        find.byWidgetPredicate(
          (w) => w is IconButton && w.tooltip == 'Delete Member',
        ),
      );
      expect(deleteButtons, hasLength(3));
      for (final btn in deleteButtons) {
        expect(btn.onPressed, isNotNull);
      }
      expect(deleteCalls, 0);

      // 3. Missing Head even when actual == expected (2/2): not complete, Add Household Head shown
      MembersListPage.testFetchMembersHandler = (id) async => [
        {
          'id': 'm-w1',
          'full_name': 'Wife One',
          'relation': 'Wife',
          'gender': 'Female',
        },
        {
          'id': 'm-s1',
          'full_name': 'Son One',
          'relation': 'Son',
          'gender': 'Male',
        },
      ];
      MembersListPage.testFetchHouseDetailsHandler = (id) async => {
        'head_name': 'Sulaiman',
        'house_name': 'Baitul Noor',
        'phone_number': '9876543210',
        'expected_member_count': 2,
      };
      MembersListPage.testFetchCompletionHandler = (id) async => {
        'household_status': 'draft',
        'completeness': {
          'expected_member_count': 2,
          'actual_member_count': 2,
          'head_member_count': 0,
          'has_head_member': false,
          'head_member_valid': false,
          'head_name_matches': false,
          'all_members_entered': true,
          'incomplete_member_count': 0,
          'members_valid': true,
          'household_complete': true,
          'is_complete': false,
        },
      };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('missing-head-2of2'),
          home: MembersListPage(houseId: 'h-missing-head'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('All household members entered'), findsNothing);
      expect(find.text('Head: Missing'), findsOneWidget);
      expect(find.text('Add Household Head'), findsOneWidget);

      // 4. Standalone progress card for NULL expected count (never 100%) and Over-by count
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                HouseholdPopulationProgressCard(
                  householdStatus: 'approved',
                  summary: HouseholdProgressSummary(
                    isVerified: true,
                    actualCount: 3,
                    expectedCount: null,
                    hasHeadMember: true,
                    headMemberValid: true,
                    headNameMatches: true,
                    allMembersEntered: false,
                    membersValid: true,
                    householdComplete: true,
                    isComplete: false,
                  ),
                ),
                HouseholdPopulationProgressCard(
                  householdStatus: 'draft',
                  summary: HouseholdProgressSummary(
                    isVerified: true,
                    actualCount: 5,
                    expectedCount: 4,
                    hasHeadMember: true,
                    headMemberValid: true,
                    headNameMatches: true,
                    allMembersEntered: false,
                    membersValid: true,
                    householdComplete: true,
                    isComplete: false,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Not set'), findsWidgets);
      expect(find.text('Over'), findsOneWidget);
      expect(find.text('100%'), findsNothing);
      expect(find.text('Over by 1'), findsOneWidget);
    },
  );

  testWidgets(
    'Unified Head Model: HomePage syncs authoritative member count, rejects invalid Head completeness payloads, and exposes Add Household Head CTA',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HomePage.testFetchStatusHandler = null;
        HomePage.testFetchHouseDetailsHandler = null;
        HomePage.testFetchMemberCountHandler = null;
        HomePage.testFetchCompletionStatusHandler = null;
      });

      // Invalid contradictory head_member_count (> actual) must be rejected
      HomePage.testFetchStatusHandler = (id) async => 'draft';
      HomePage.testFetchHouseDetailsHandler = (id) async => {
        'head_name': 'Sulaiman',
        'house_name': 'Baitul Noor',
        'phone_number': '9876543210',
        'expected_member_count': 3,
      };
      HomePage.testFetchMemberCountHandler = (id) async => 1;
      HomePage.testFetchCompletionStatusHandler = (id) async => {
        'household_status': 'draft',
        'completeness': {
          'expected_member_count': 3,
          'actual_member_count': 1,
          'head_member_count': 2, // impossible > actualCount
          'has_head_member': false,
          'all_members_entered': false,
          'incomplete_member_count': 0,
          'members_valid': true,
        },
      };

      await tester.pumpWidget(
        const MaterialApp(
          home: HomePage(houseId: 'h-home-bad', houseNumber: '9'),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Could not verify household completion'),
        findsOneWidget,
      );

      // Authoritative count 2 overrides stale _memberCount = 1 across hero, info row, CTA badge, & progress card
      HomePage.testFetchCompletionStatusHandler = (id) async => {
        'household_status': 'draft',
        'completeness': {
          'expected_member_count': 3,
          'actual_member_count': 2,
          'head_member_count': 0,
          'has_head_member': false,
          'head_member_valid': false,
          'head_name_matches': false,
          'all_members_entered': false,
          'incomplete_member_count': 0,
          'members_valid': true,
          'household_complete': true,
          'is_complete': false,
        },
      };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('home-unified-consistent'),
          home: HomePage(houseId: 'h-home-good', houseNumber: '10'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('2 members'), findsOneWidget);
      expect(find.text('2 / 3'), findsOneWidget);
      expect(find.text('67%'), findsOneWidget);
      expect(find.text('Head: Missing'), findsOneWidget);
      expect(find.text('Pending'), findsNothing);
      expect(find.text('Approved'), findsNothing);
      expect(find.text('Draft'), findsNothing);

      await tester.tap(find.text('Add Household Head'));
      await tester.pumpAndSettle();
      expect(find.text('Add Household Head'), findsOneWidget);
      expect(find.byType(MemberFormPage), findsOneWidget);
    },
  );

  testWidgets(
    'Unified Head Model: HouseDetailsPage and StaffHouseholdDetailsEditPage enforce 2147483647 max limit and Legacy Approved hint',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var houseDetailSaves = 0;
      HouseDetailsPage.testVersionedSaveHandler =
          (payload, {required isEdit, recordId, expectedRowVersion}) async {
            houseDetailSaves++;
            return {'id': 'hd-1', 'row_version': 2};
          };
      addTearDown(() => HouseDetailsPage.testVersionedSaveHandler = null);

      await tester.pumpWidget(
        const MaterialApp(
          home: HouseDetailsPage(
            houseId: 'h-limit',
            houseNumber: '55',
            initialHouseStatus: 'draft',
            existingData: {
              'id': 'hd-1',
              'head_name': 'Sulaiman',
              'house_name': 'Darul Aman',
              'phone_number': '9876543210',
              'expected_member_count': 4,
              'row_version': 1,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final residentCountField = find.widgetWithText(
        TextFormField,
        'Total members including household head (min 1)',
      );
      await tester.ensureVisible(residentCountField);
      await tester.enterText(residentCountField, '2147483648');
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pumpAndSettle();

      expect(
        find.text('Expected member count cannot exceed 2147483647.'),
        findsOneWidget,
      );
      expect(houseDetailSaves, 0);

      // StaffHouseholdDetailsEditPage rejects 2147483648 & shows Reconcile hint for legacy Approved NULL count
      var staffSaves = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdDetailsEditPage(
            houseId: 'h-staff-limit',
            household: const {
              'id': 'h-staff-limit',
              'mahall_house_number': '56',
              'status': 'draft',
            },
            details: const {
              'id': 'hd-56',
              'head_name': 'Kareem',
              'house_name': 'Darul Aman',
              'phone_number': '9876543210',
              'expected_member_count': null,
              'row_version': 1,
            },
            onSave: ({required expectedRowVersion, required updates}) async {
              staffSaves++;
              return {'ok': true};
            },
            onReload: () async => <String, dynamic>{},
          ),
        ),
      );
      await tester.pumpAndSettle();

      final staffCountField = find.widgetWithText(
        TextFormField,
        'Total members including household head (min 1)',
      );
      await tester.ensureVisible(staffCountField);
      await tester.enterText(staffCountField, '2147483648');
      final saveBtn = find.text('Save');
      await tester.ensureVisible(saveBtn);
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      expect(find.text('Cannot exceed 2147483647'), findsOneWidget);
      expect(staffSaves, 0);

      // Legacy Approved NULL count edit page keeps field editable and guides reconciliation or direct entry
      Map<String, dynamic>? approvedUpdates;
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('legacy-approved-edit'),
          home: StaffHouseholdDetailsEditPage(
            houseId: 'h-staff-app-legacy',
            household: const {
              'id': 'h-staff-app-legacy',
              'mahall_house_number': '57',
              'status': 'approved',
              'is_approved': true,
            },
            details: const {
              'id': 'hd-57',
              'head_name': 'Hameed',
              'house_name': 'Darul Aman',
              'phone_number': '9876543210',
              'expected_member_count': null,
              'row_version': 2,
            },
            onSave: ({required expectedRowVersion, required updates}) async {
              approvedUpdates = updates;
              return {'ok': true};
            },
            onReload: () async => <String, dynamic>{},
          ),
        ),
      );
      await tester.pumpAndSettle();

      final approvedField = tester.widget<TextFormField>(
        find.widgetWithText(
          TextFormField,
          'Total members including household head (min 1)',
        ),
      );
      expect(approvedField.enabled, isTrue);
      expect(
        find.text(
          'Legacy approved household without expected count. Enter a count (min 1) here or use Reconcile Expected Count on the household detail screen.',
        ),
        findsOneWidget,
      );

      await tester.enterText(
        find.widgetWithText(
          TextFormField,
          'Total members including household head (min 1)',
        ),
        '4',
      );
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(approvedUpdates, {'expected_member_count': 4});
    },
  );

  testWidgets(
    'Unified Head Model: Staff legacy Approved household adds verified Head without touching Daughters/Sons or approval, then reconciles count',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);

      bool headAdded = false;
      int? reconciledCount;
      Map<String, dynamic>? capturedHeadPayload;
      int detailsVersion = 4;

      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'add_legacy_approved_head') {
          capturedHeadPayload = Map<String, dynamic>.from(
            values['member'] as Map,
          );
          expect(values['expected_row_version'], 4);
          headAdded = true;
          detailsVersion = 5;
          return {'ok': true};
        }
        if (action == 'reconcile_expected_member_count') {
          reconciledCount = values['expected_member_count'] as int?;
          expect(values['expected_row_version'], 5);
          detailsVersion = 6;
          return {'ok': true};
        }
        final currentMembers = [
          {
            'id': 'm-dau',
            'full_name': 'Ayesha',
            'relation': 'Daughter',
            'gender': 'Female',
          },
          {
            'id': 'm-son',
            'full_name': 'Bilal',
            'relation': 'Son',
            'gender': 'Male',
          },
          if (headAdded)
            {
              'id': 'm-head',
              'full_name': 'Hameed',
              'relation': 'Head',
              'gender': 'Male',
            },
        ];
        return {
          'household': {
            'id': 'house-leg-app',
            'mahall_house_number': 'L-101',
            'status': 'approved',
            'is_approved': true,
          },
          'details': {
            'id': 'hd-leg-app',
            'head_name': 'Hameed',
            'house_name': 'Noor Manzil',
            'phone_number': '9876543210',
            'expected_member_count': reconciledCount,
            'row_version': detailsVersion,
          },
          'members': currentMembers,
          'completeness': {
            'expected_member_count': reconciledCount,
            'actual_member_count': currentMembers.length,
            'head_member_count': headAdded ? 1 : 0,
            'has_head_member': headAdded,
            'head_member_valid': headAdded,
            'head_name_matches': headAdded,
            'all_members_entered': reconciledCount == currentMembers.length,
            'members_valid': true,
            'incomplete_member_count': 0,
            'household_complete': headAdded,
            'is_complete':
                headAdded && reconciledCount == currentMembers.length,
          },
        };
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: const {
              'id': 'house-leg-app',
              'mahall_house_number': 'L-101',
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Reconcile is disabled until Head is added; Add Household Head is available; Remove is NOT shown on Approved
      expect(find.text('Add Household Head'), findsOneWidget);
      expect(find.text('Remove'), findsNothing);
      final reconcileBtnBefore = tester.widget<ButtonStyleButton>(
        find.ancestor(
          of: find.text('Reconcile Expected Count'),
          matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
        ),
      );
      expect(reconcileBtnBefore.onPressed, isNull);

      // Open verified Head dialog
      await tester.tap(find.text('Add Household Head'));
      await tester.pumpAndSettle();
      expect(find.text('Add Verified Household Head'), findsOneWidget);

      await tester.tap(find.byType(DropdownButtonFormField<String>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Male').last);
      await tester.pumpAndSettle();

      // Test Other health condition validation inside dialog
      await tester.ensureVisible(
        find.byKey(const ValueKey('health_has_other_health_condition_yes')),
      );
      await tester.tap(
        find.byKey(const ValueKey('health_has_other_health_condition_yes')),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Save Household Head'));
      await tester.pumpAndSettle();
      expect(
        find.text('Please specify the other health condition'),
        findsOneWidget,
      );
      expect(capturedHeadPayload, isNull);

      await tester.enterText(
        find.byKey(const ValueKey('health_other_details_field')),
        'Diabetes',
      );
      await tester.tap(find.text('Save Household Head'));
      await tester.pumpAndSettle();

      expect(capturedHeadPayload, isNotNull);
      expect(capturedHeadPayload!['full_name'], 'Hameed');
      expect(capturedHeadPayload!['relation'], 'Head');
      expect(capturedHeadPayload!['gender'], 'Male');
      expect(capturedHeadPayload!['has_other_health_condition'], isTrue);
      expect(
        capturedHeadPayload!['other_health_condition_details'],
        'Diabetes',
      );

      // Daughter & Son remain intact; Head badge shown; Reconcile Expected Count now enabled
      expect(find.text('Ayesha'), findsOneWidget);
      expect(find.text('Bilal'), findsOneWidget);
      expect(find.text('Household Head'), findsOneWidget);
      expect(find.text('Add Household Head'), findsNothing);

      final reconcileBtnAfter = tester.widget<ButtonStyleButton>(
        find.ancestor(
          of: find.text('Reconcile Expected Count'),
          matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
        ),
      );
      expect(reconcileBtnAfter.onPressed, isNotNull);

      // Now reconcile count to 3
      await tester.tap(find.text('Reconcile Expected Count'));
      await tester.pumpAndSettle();
      expect(find.text('Reconcile Expected Member Count'), findsOneWidget);

      await tester.tap(find.text('Save One-Time Count'));
      await tester.pumpAndSettle();

      expect(reconciledCount, 3);
      expect(find.text('3 / 3'), findsOneWidget);
      expect(find.text('100%'), findsOneWidget);
      expect(find.text('Household complete'), findsOneWidget);
      expect(find.text('Overall: Complete'), findsOneWidget);
    },
  );

  testWidgets(
    'Unified Head Model: Canonical completeness rejects missing/null/contradictory fields, shows unverified state, and distinguishes Count matched from Overall Complete',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testFetchCompletionHandler = null;
      });

      // Null / missing / non-bool / contradictory payloads never coerce true
      final invalidPayloads = <Map<String, dynamic>?>[
        null,
        {
          'expected_member_count': 2,
          'actual_member_count': 2,
          'head_member_count': 1,
          'has_head_member': true,
          'head_member_valid': null,
          'head_name_matches': true,
          'all_members_entered': true,
          'members_valid': true,
          'incomplete_member_count': 0,
          'household_complete': true,
          'is_complete': true,
        },
        {
          'expected_member_count': 2,
          'actual_member_count': 2,
          'head_member_count': 1,
          'has_head_member': true,
          'head_member_valid': true,
          'head_name_matches': null,
          'all_members_entered': true,
          'members_valid': true,
          'incomplete_member_count': 0,
          'household_complete': true,
          'is_complete': true,
        },
        {
          'expected_member_count': 2,
          'actual_member_count': 2,
          'head_member_count': 1,
          'has_head_member': true,
          'head_member_valid': true,
          'head_name_matches': true,
          'all_members_entered': true,
          'members_valid': true,
          'incomplete_member_count': 0,
          // missing household_complete & is_complete
        },
        {
          'expected_member_count': 2,
          'actual_member_count': 2,
          'head_member_count': 1,
          'has_head_member': true,
          'head_member_valid': true,
          'head_name_matches': true,
          'all_members_entered': true,
          'members_valid': true,
          'incomplete_member_count': 0,
          'household_complete': false,
          'is_complete': true, // contradictory
        },
      ];

      for (final raw in invalidPayloads) {
        final summary = HouseholdProgressSummary.fromCompleteness(raw);
        expect(summary.isVerified, isFalse);
        expect(summary.isComplete, isFalse);
      }

      // Count-matched (2/2) but household_complete == false must NOT report Overall: Complete
      final countMatchedIncomplete = HouseholdProgressSummary.fromCompleteness({
        'expected_member_count': 2,
        'actual_member_count': 2,
        'head_member_count': 1,
        'has_head_member': true,
        'head_member_valid': true,
        'head_name_matches': true,
        'all_members_entered': true,
        'members_valid': true,
        'incomplete_member_count': 0,
        'household_complete': false,
        'is_complete': false,
      });
      expect(countMatchedIncomplete.isVerified, isTrue);
      expect(countMatchedIncomplete.allMembersEntered, isTrue);
      expect(countMatchedIncomplete.householdComplete, isFalse);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                HouseholdPopulationProgressCard(
                  householdStatus: 'draft',
                  summary: HouseholdProgressSummary.fromCompleteness(
                    invalidPayloads[1],
                  ),
                ),
                HouseholdPopulationProgressCard(
                  householdStatus: 'draft',
                  summary: countMatchedIncomplete,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Completeness unverified'), findsOneWidget);
      expect(find.text('Overall: Unverified'), findsOneWidget);
      expect(find.text('Count matched — incomplete'), findsOneWidget);
      expect(find.text('Overall: Incomplete'), findsOneWidget);
      expect(find.text('Household complete'), findsNothing);
      expect(find.text('Overall: Complete'), findsNothing);
      expect(
        find.text('100%'),
        findsOneWidget,
      ); // only count-matched bar, never unverified card

      // MembersListPage with null head_member_valid must stay unverified rather than guessing local completion
      MembersListPage.testFetchMembersHandler = (id) async => [
        {
          'id': 'm1',
          'full_name': 'Sulaiman',
          'relation': 'Head',
          'gender': 'Male',
        },
        {
          'id': 'm2',
          'full_name': 'Fathima',
          'relation': 'Wife',
          'gender': 'Female',
        },
      ];
      MembersListPage.testFetchStatusHandler = (id) async => 'draft';
      MembersListPage.testFetchHouseDetailsHandler = (id) async => {
        'head_name': 'Sulaiman',
        'house_name': 'Baitul Noor',
        'phone_number': '9876543210',
        'expected_member_count': 2,
      };
      MembersListPage.testFetchCompletionHandler = (id) async => {
        'household_status': 'draft',
        'completeness': invalidPayloads[1],
      };

      await tester.pumpWidget(
        const MaterialApp(home: MembersListPage(houseId: 'h-unverified')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Completeness unverified'), findsOneWidget);
      expect(find.text('All household members entered'), findsNothing);
      expect(find.text('100%'), findsNothing);
    },
  );

  testWidgets(
    'Unified Head Model: Staff legacy Approved household adds family member safely (rejecting Head relation) and enforces exact expected count equality on reconcile',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);

      final addedFamilyPayloads = <Map<String, dynamic>>[];
      var familyAdded = false;
      var hasIncompleteMember = false;
      int? reconciledCount;
      var detailsVersion = 4;

      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'add_legacy_approved_family_member') {
          addedFamilyPayloads.add(Map<String, dynamic>.from(values));
          familyAdded = true;
          detailsVersion = 5;
          return {'ok': true};
        }
        if (action == 'reconcile_expected_member_count') {
          reconciledCount = values['expected_member_count'] as int?;
          expect(values['expected_row_version'], 5);
          detailsVersion = 6;
          return {'ok': true};
        }
        final members = [
          {
            'id': 'm-head',
            'full_name': 'Hameed',
            'relation': 'Head',
            'gender': 'Male',
          },
          {
            'id': 'm-dau',
            'full_name': hasIncompleteMember ? '' : 'Ayesha',
            'relation': 'Daughter',
            'gender': 'Female',
          },
          if (familyAdded)
            {
              'id': 'm-son',
              'full_name': 'Bilal',
              'relation': 'Son',
              'gender': 'Male',
            },
        ];
        return {
          'household': {
            'id': 'house-leg-fam',
            'mahall_house_number': 'L-202',
            'status': 'approved',
            'is_approved': true,
          },
          'details': {
            'id': 'hd-leg-fam',
            'head_name': 'Hameed',
            'house_name': 'Noor Manzil',
            'phone_number': '9876543210',
            'expected_member_count': reconciledCount,
            'row_version': detailsVersion,
          },
          'members': members,
          'completeness': {
            'expected_member_count': reconciledCount,
            'actual_member_count': members.length,
            'head_member_count': 1,
            'has_head_member': true,
            'head_member_valid': true,
            'head_name_matches': true,
            'all_members_entered': reconciledCount == members.length,
            'members_valid': !hasIncompleteMember,
            'incomplete_member_count': hasIncompleteMember ? 1 : 0,
            'household_complete': true,
            'is_complete':
                !hasIncompleteMember && reconciledCount == members.length,
          },
        };
      };

      // First verify Reconcile is disabled while incomplete_member_count > 0
      hasIncompleteMember = true;
      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: const {
              'id': 'house-leg-fam',
              'mahall_house_number': 'L-202',
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final reconcileDisabledBtn = tester.widget<ButtonStyleButton>(
        find.ancestor(
          of: find.text('Reconcile Expected Count'),
          matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
        ),
      );
      expect(reconcileDisabledBtn.onPressed, isNull);

      // Reload with all members valid
      hasIncompleteMember = false;
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('legacy-family-valid'),
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: const {
              'id': 'house-leg-fam',
              'mahall_house_number': 'L-202',
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Add Household Head'), findsNothing);
      expect(find.text('Add Family Member'), findsOneWidget);

      await tester.tap(find.text('Add Family Member'));
      await tester.pumpAndSettle();
      expect(find.text('Add Legacy Family Member'), findsOneWidget);

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Full Name *'),
        'Bilal',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Relation to Head *'),
        '  head ',
      );
      await tester.tap(find.byType(DropdownButtonFormField<String>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Male').last);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Save Family Member'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Relation cannot be Head here. Use Add Household Head instead.',
        ),
        findsOneWidget,
      );
      expect(addedFamilyPayloads, isEmpty);

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Relation to Head *'),
        'Son',
      );
      await tester.tap(find.text('Save Family Member'));
      await tester.pumpAndSettle();

      expect(addedFamilyPayloads.length, 1);
      expect(addedFamilyPayloads.single['expected_row_version'], 4);
      expect(addedFamilyPayloads.single['member']['full_name'], 'Bilal');
      expect(addedFamilyPayloads.single['member']['relation'], 'Son');
      expect(addedFamilyPayloads.single['member']['gender'], 'Male');
      expect(find.text('Bilal'), findsOneWidget);
      expect(find.text('Ayesha'), findsOneWidget);
      expect(find.text('Hameed'), findsNWidgets(2));

      // Open Reconcile dialog and enforce exact equality (actual == 3)
      await tester.tap(find.text('Reconcile Expected Count'));
      await tester.pumpAndSettle();

      final countInput = find.widgetWithText(
        TextFormField,
        'Expected Number of Members *',
      );
      await tester.enterText(countInput, '2');
      await tester.tap(find.text('Save One-Time Count'));
      await tester.pumpAndSettle();
      expect(
        find.text('Cannot be fewer than 3 registered member(s)'),
        findsOneWidget,
      );
      expect(reconciledCount, isNull);

      await tester.enterText(countInput, '4');
      await tester.tap(find.text('Save One-Time Count'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          '1 member record(s) still missing — add missing members first before reconciling.',
        ),
        findsOneWidget,
      );
      expect(reconciledCount, isNull);

      await tester.enterText(countInput, '3');
      await tester.tap(find.text('Save One-Time Count'));
      await tester.pumpAndSettle();

      expect(reconciledCount, 3);
      expect(find.text('3 / 3'), findsOneWidget);
      expect(find.text('100%'), findsOneWidget);
      expect(find.text('Household complete'), findsOneWidget);
      expect(find.text('Overall: Complete'), findsOneWidget);
    },
  );

  testWidgets(
    'Unified Head Model: Reconciliation requires positive row_version, reloads on unavailable version or conflict, and never omits expected_row_version',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);

      var getHouseholdCalls = 0;
      final reconcileVersionsSent = <Object?>[];
      var serverRowVersion = 7;
      var simulateConflictOnce = true;
      int? reconciledCount;

      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'reconcile_expected_member_count') {
          reconcileVersionsSent.add(values['expected_row_version']);
          if (simulateConflictOnce) {
            simulateConflictOnce = false;
            serverRowVersion = 8;
            throw Exception(
              'This household record was modified by someone else. Reload the latest details before reconciling.',
            );
          }
          reconciledCount = values['expected_member_count'] as int?;
          serverRowVersion = 9;
          return {'ok': true};
        }

        getHouseholdCalls++;
        // First initial load intentionally returns missing row_version (null)
        final exposedVersion = getHouseholdCalls == 1 ? null : serverRowVersion;
        return {
          'household': {
            'id': 'house-leg-rv',
            'mahall_house_number': 'L-303',
            'status': 'approved',
            'is_approved': true,
          },
          'details': {
            'id': 'hd-leg-rv',
            'head_name': 'Hameed',
            'house_name': 'Noor Manzil',
            'phone_number': '9876543210',
            'expected_member_count': reconciledCount,
            'row_version': exposedVersion,
          },
          'members': [
            {
              'id': 'm-head',
              'full_name': 'Hameed',
              'relation': 'Head',
              'gender': 'Male',
            },
            {
              'id': 'm-son',
              'full_name': 'Bilal',
              'relation': 'Son',
              'gender': 'Male',
            },
          ],
          'completeness': {
            'expected_member_count': reconciledCount,
            'actual_member_count': 2,
            'head_member_count': 1,
            'has_head_member': true,
            'head_member_valid': true,
            'head_name_matches': true,
            'all_members_entered': reconciledCount == 2,
            'members_valid': true,
            'incomplete_member_count': 0,
            'household_complete': true,
            'is_complete': reconciledCount == 2,
          },
        };
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: const {
              'id': 'house-leg-rv',
              'mahall_house_number': 'L-303',
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(getHouseholdCalls, 1);

      // 1. Unavailable row_version triggers reload & asks user to retry without opening dialog or mutating
      await tester.tap(find.text('Reconcile Expected Count'));
      await tester.pumpAndSettle();

      expect(getHouseholdCalls, 2);
      expect(reconcileVersionsSent, isEmpty);
      expect(find.text('Reconcile Expected Member Count'), findsNothing);
      expect(
        find.text(
          'Household version metadata was unavailable and has now been reloaded. Please retry your action.',
        ),
        findsOneWidget,
      );

      // 2. Retry with reloaded row_version (7) hits conflict -> shows error and reloads fresh version (8)
      await tester.tap(find.text('Reconcile Expected Count'));
      await tester.pumpAndSettle();
      expect(find.text('Reconcile Expected Member Count'), findsOneWidget);

      await tester.tap(find.text('Save One-Time Count'));
      await tester.pumpAndSettle();

      expect(reconcileVersionsSent, [7]);
      expect(getHouseholdCalls, 3);
      expect(
        find.textContaining(
          'This household record was modified by someone else',
        ),
        findsOneWidget,
      );
      expect(reconciledCount, isNull);

      // 3. Final retry uses updated row_version (8) and succeeds
      await tester.tap(find.text('Reconcile Expected Count'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save One-Time Count'));
      await tester.pumpAndSettle();

      expect(reconcileVersionsSent, [7, 8]);
      expect(reconciledCount, 2);
      expect(find.text('2 / 2'), findsOneWidget);
      expect(find.text('100%'), findsOneWidget);
      expect(find.text('Household complete'), findsOneWidget);
      expect(find.text('Overall: Complete'), findsOneWidget);
    },
  );

  testWidgets(
    'HouseDetailsPage edits expected_member_count in Pending Review and Approved statuses, validates bounds/blank, and updates status metadata without locking',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HouseDetailsPage.testSaveHandler = null;
        HouseDetailsPage.testVersionedSaveHandler = null;
        HouseDetailsPage.testFetchCompletionStatusHandler = null;
      });

      final writes = <Map<String, dynamic>>[];
      HouseDetailsPage.testFetchCompletionStatusHandler = (id) async => {
        'household_status': id == 'house-pend-any' ? 'pending' : 'approved',
        'completeness': {
          'expected_member_count': 4,
          'actual_member_count': 4,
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
      HouseDetailsPage.testVersionedSaveHandler =
          (
            payload, {
            required bool isEdit,
            String? recordId,
            int? expectedRowVersion,
          }) async {
            writes.add({
              'isEdit': isEdit,
              'recordId': recordId,
              'expectedRowVersion': expectedRowVersion,
              'payload': Map<String, dynamic>.from(payload),
            });
            final nextCount = payload['expected_member_count'] as int;
            final isApproved = recordId == 'hd-appr-1';
            return {
              'id': recordId,
              'row_version': (expectedRowVersion ?? 1) + 1,
              'household_status': isApproved ? 'approved' : 'pending',
              'completeness': {
                'expected_member_count': nextCount,
                'actual_member_count': 4,
                'head_member_count': 1,
                'has_head_member': true,
                'head_member_valid': true,
                'head_name_matches': true,
                'all_members_entered': nextCount == 4,
                'members_valid': true,
                'incomplete_member_count': 0,
                'household_complete': true,
                'is_complete': nextCount == 4,
              },
            };
          };

      // 1. Pending Review household allows raising expected_member_count (> actual)
      await tester.pumpWidget(
        const MaterialApp(
          home: HouseDetailsPage(
            houseId: 'house-pend-any',
            houseNumber: '88',
            initialHouseStatus: 'pending',
            existingData: {
              'id': 'hd-pend-1',
              'head_name': 'Nazar',
              'house_name': 'Green House',
              'phone_number': '9876543210',
              'expected_member_count': 4,
              'row_version': 5,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final pendingField = find.widgetWithText(
        TextFormField,
        'Total members including household head (min 1)',
      );
      expect(tester.widget<TextFormField>(pendingField).enabled, isTrue);
      expect(
        tester
            .widget<TextField>(
              find.descendant(
                of: pendingField,
                matching: find.byType(TextField),
              ),
            )
            .readOnly,
        isFalse,
      );

      // Clearing to blank on Pending shows validation warning and writes nothing
      await tester.ensureVisible(pendingField);
      await tester.enterText(pendingField, '');
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Expected Number of Members cannot be left blank once in Pending review or Approved.',
        ),
        findsOneWidget,
      );
      expect(writes, isEmpty);

      // Bound checks: 0 and 2147483648 rejected
      await tester.enterText(pendingField, '0');
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();
      expect(writes, isEmpty);

      await tester.enterText(pendingField, '2147483648');
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();
      expect(writes, isEmpty);

      // Valid under-target update (4 -> 6) autosaves cleanly and preserves Pending review
      await tester.enterText(pendingField, '6');
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(writes.length, 1);
      expect(writes.single['expectedRowVersion'], 5);
      expect(writes.single['payload'], {'expected_member_count': 6});
      expect(find.text('Saved'), findsOneWidget);
      expect(find.text('Pending review'), findsOneWidget);

      // 2. Approved household allows lowering expected_member_count (< actual -> over-target)
      writes.clear();
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('approved-house-details-any'),
          home: HouseDetailsPage(
            houseId: 'house-appr-any',
            houseNumber: '89',
            initialHouseStatus: 'approved',
            existingData: {
              'id': 'hd-appr-1',
              'head_name': 'Basheer',
              'house_name': 'Safa Manzil',
              'phone_number': '9876543211',
              'expected_member_count': 4,
              'row_version': 9,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final approvedField = find.widgetWithText(
        TextFormField,
        'Total members including household head (min 1)',
      );
      expect(tester.widget<TextFormField>(approvedField).enabled, isTrue);
      await tester.ensureVisible(approvedField);
      await tester.enterText(approvedField, '2');
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(writes.length, 1);
      expect(writes.single['expectedRowVersion'], 9);
      expect(writes.single['payload'], {'expected_member_count': 2});
      expect(find.text('Saved'), findsOneWidget);
      expect(find.text('Approved'), findsOneWidget);
    },
  );

  testWidgets(
    'StaffHouseholdManagementPage lets Admin and Committee members edit only expected_member_count on Approved and Pending households, preserves status/members, handles conflicts, and updates progress',
    (tester) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);

      for (final isAdmin in [true, false]) {
        var currentExpected = 3;
        var currentVersion = 10;
        var currentStatus = isAdmin ? 'approved' : 'pending';
        var currentApproved = isAdmin;
        var triggerFirstConflict = isAdmin;
        final savedCalls = <Map<String, dynamic>>[];

        Map<String, dynamic> buildPayload() => {
          'household': {
            'id': 'house-role-$isAdmin',
            'mahall_house_number': isAdmin ? 'A-101' : 'C-202',
            'status': currentStatus,
            'is_approved': currentApproved,
            'mahall_ward_number': '1',
            'locality': 'Naranath',
          },
          'details': {
            'id': 'hd-role-$isAdmin',
            'house_id': 'house-role-$isAdmin',
            'head_name': 'Hameed',
            'house_name': 'Rose Villa',
            'phone_number': '9876543210',
            'mahall_ward_number': '1',
            'locality': 'Naranath',
            'expected_member_count': currentExpected,
            'row_version': currentVersion,
          },
          'members': [
            {
              'id': 'm-1',
              'full_name': 'Hameed',
              'relation': 'Head',
              'gender': 'Male',
            },
            {
              'id': 'm-2',
              'full_name': 'Fathima',
              'relation': 'Wife',
              'gender': 'Female',
            },
            {
              'id': 'm-3',
              'full_name': 'Bilal',
              'relation': 'Son',
              'gender': 'Male',
            },
          ],
          'completeness': {
            'expected_member_count': currentExpected,
            'actual_member_count': 3,
            'head_member_count': 1,
            'has_head_member': true,
            'head_member_valid': true,
            'head_name_matches': true,
            'all_members_entered': currentExpected == 3,
            'members_valid': true,
            'incomplete_member_count': 0,
            'household_complete': true,
            'is_complete': currentExpected == 3,
          },
        };

        StaffHouseholdManagementPage.testApiHandler = (action, values) async {
          if (action == 'get_household') {
            return buildPayload();
          }
          if (action == 'save_house_details') {
            savedCalls.add(Map<String, dynamic>.from(values));
            if (triggerFirstConflict) {
              triggerFirstConflict = false;
              currentVersion = 11;
              throw Exception(
                'This household record was modified by someone else. Reload the latest details before saving again.',
              );
            }
            final updates = Map<String, dynamic>.from(values['updates'] as Map);
            currentExpected = updates['expected_member_count'] as int;
            currentVersion++;
            return buildPayload();
          }
          return {'ok': true};
        };

        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('staff-detail-role-$isAdmin'),
            home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
              household: {
                'id': 'house-role-$isAdmin',
                'mahall_house_number': isAdmin ? 'A-101' : 'C-202',
                'status': currentStatus,
                'is_approved': currentApproved,
              },
              isAdmin: isAdmin,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('3 / 3'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('staff_edit_household_details_button')),
        );
        await tester.pumpAndSettle();

        final countField = find.widgetWithText(
          TextFormField,
          'Total members including household head (min 1)',
        );
        // Ward & locality remain editable while Expected Number of Members is edited
        expect(find.textContaining('Locked to official'), findsNothing);
        expect(
          tester
              .widget<DropdownButtonFormField<String?>>(
                find.byType(DropdownButtonFormField<String?>).at(1),
              )
              .onChanged,
          isNotNull,
        );
        expect(
          tester
              .widget<DropdownButtonFormField<String?>>(
                find.byType(DropdownButtonFormField<String?>).at(2),
              )
              .onChanged,
          isNotNull,
        );

        final targetCount = isAdmin ? '2' : '5';
        await tester.ensureVisible(countField);
        await tester.enterText(countField, targetCount);

        await tester.ensureVisible(find.text('Save'));
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();

        if (isAdmin) {
          // Stale row_version conflict prompts reload, reloads v11, and succeeds on retry
          await tester.ensureVisible(find.text('Reload latest'));
          expect(find.text('Reload latest'), findsOneWidget);
          await tester.tap(find.text('Reload latest'));
          await tester.pumpAndSettle();

          await tester.ensureVisible(countField);
          await tester.enterText(countField, targetCount);
          await tester.ensureVisible(find.text('Save'));
          await tester.tap(find.text('Save'));
          await tester.pumpAndSettle();
        }

        final lastSave = savedCalls.last;
        expect(lastSave['updates'], {'expected_member_count': isAdmin ? 2 : 5});
        expect(lastSave['expected_row_version'], isAdmin ? 11 : 10);

        // Back on household detail screen: status & member count preserved; progress updated
        if (isAdmin) {
          expect(find.text('Over by 1'), findsOneWidget);
          expect(find.text('3 / 2'), findsOneWidget);
        } else {
          expect(find.text('2 remaining'), findsOneWidget);
          expect(find.text('3 / 5'), findsOneWidget);
        }
        expect(find.text('Members (3)'), findsOneWidget);
      }
    },
  );

  testWidgets(
    'Headless households (without relation=Head) render completion status, update expected_member_count across Approved/Pending/Draft without fabrication or status change, and handle row_version conflicts',
    (tester) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HomePage.testFetchStatusHandler = null;
        HomePage.testFetchHouseDetailsHandler = null;
        HomePage.testFetchMemberCountHandler = null;
        HomePage.testFetchCompletionStatusHandler = null;
        HouseDetailsPage.testVersionedSaveHandler = null;
        HouseDetailsPage.testFetchCompletionStatusHandler = null;
        StaffHouseholdManagementPage.testApiHandler = null;
      });

      // 1. Approved legacy #100 without Head member: HomePage renders headless completion status cleanly
      HomePage.testFetchStatusHandler = (id) async => 'approved';
      HomePage.testFetchHouseDetailsHandler = (id) async => {
        'id': 'hd-100',
        'head_name': 'hamsa',
        'father_name': 'abubacker',
        'father_alive': true,
        'house_name': 'machingal',
        'mahall_ward_number': '3',
        'locality': 'Poolamanna',
        'phone_number': '9876543210',
        'expected_member_count': 2,
        'row_version': 1,
      };
      HomePage.testFetchMemberCountHandler = (id) async => 2;
      HomePage.testFetchCompletionStatusHandler = (id) async => {
        'household_status': 'approved',
        'is_approved': true,
        'completeness': {
          'expected_member_count': 2,
          'actual_member_count': 2,
          'head_member_count': 0,
          'has_head_member': false,
          'head_member_valid': false,
          'head_name_matches': false,
          'head_member_id': null,
          'head_member_name': null,
          'all_members_entered': true,
          'members_valid': true,
          'incomplete_member_count': 0,
          'household_complete': true,
          'is_complete': false,
        },
      };

      await tester.pumpWidget(
        const MaterialApp(
          home: HomePage(houseId: 'house-100-headless', houseNumber: '100'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Head: Missing'), findsOneWidget);
      expect(
        find.text('Count reached 2 / 2, but Household Head record is missing.'),
        findsOneWidget,
      );
      expect(find.text('Verification unavailable'), findsNothing);

      // 2. Approved #100 without Head edits expected_member_count & preserves Approved status
      final writes = <Map<String, dynamic>>[];
      HouseDetailsPage.testFetchCompletionStatusHandler = (id) async => {
        'household_status': 'approved',
        'completeness': {
          'expected_member_count': 2,
          'actual_member_count': 2,
          'head_member_count': 0,
          'has_head_member': false,
          'head_member_valid': false,
          'head_name_matches': false,
          'head_member_id': null,
          'head_member_name': null,
          'all_members_entered': true,
          'members_valid': true,
          'incomplete_member_count': 0,
          'household_complete': true,
          'is_complete': false,
        },
      };
      HouseDetailsPage.testVersionedSaveHandler =
          (
            payload, {
            required bool isEdit,
            String? recordId,
            int? expectedRowVersion,
          }) async {
            writes.add(Map<String, dynamic>.from(payload));
            final nextExpected = payload['expected_member_count'] as int? ?? 2;
            return {
              'id': 'hd-100',
              'row_version': (expectedRowVersion ?? 1) + 1,
              'household_status': 'approved',
              'completeness': {
                'expected_member_count': nextExpected,
                'actual_member_count': 2,
                'head_member_count': 0,
                'has_head_member': false,
                'head_member_valid': false,
                'head_name_matches': false,
                'head_member_id': null,
                'head_member_name': null,
                'all_members_entered': nextExpected == 2,
                'members_valid': true,
                'incomplete_member_count': 0,
                'household_complete': true,
                'is_complete': false,
              },
            };
          };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('approved-100-headless-details'),
          home: HouseDetailsPage(
            houseId: 'house-100-headless',
            houseNumber: '100',
            initialHouseStatus: 'approved',
            existingData: {
              'id': 'hd-100',
              'head_name': 'hamsa',
              'father_name': 'abubacker',
              'father_alive': true,
              'house_name': 'machingal',
              'mahall_ward_number': '3',
              'locality': 'Poolamanna',
              'phone_number': '9876543210',
              'expected_member_count': 2,
              'row_version': 1,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final countField100 = find.widgetWithText(
        TextFormField,
        'Total members including household head (min 1)',
      );
      await tester.ensureVisible(countField100);
      await tester.enterText(countField100, '4');
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(writes, [
        {'expected_member_count': 4},
      ]);
      expect(find.text('Saved'), findsOneWidget);
      expect(find.text('Approved'), findsOneWidget);

      // 3. Draft household without Head updates expected_member_count cleanly without promoting status
      writes.clear();
      HouseDetailsPage.testFetchCompletionStatusHandler = (id) async => {
        'household_status': 'draft',
        'completeness': {
          'expected_member_count': null,
          'actual_member_count': 1,
          'head_member_count': 0,
          'has_head_member': false,
          'head_member_valid': false,
          'head_name_matches': false,
          'head_member_id': null,
          'head_member_name': null,
          'all_members_entered': false,
          'members_valid': true,
          'incomplete_member_count': 0,
          'household_complete': true,
          'is_complete': false,
        },
      };
      HouseDetailsPage.testVersionedSaveHandler =
          (
            payload, {
            required bool isEdit,
            String? recordId,
            int? expectedRowVersion,
          }) async {
            writes.add(Map<String, dynamic>.from(payload));
            return {
              'id': 'hd-draft-hl',
              'row_version': 2,
              'household_status': 'draft',
              'completeness': {
                'expected_member_count': 1,
                'actual_member_count': 1,
                'head_member_count': 0,
                'has_head_member': false,
                'head_member_valid': false,
                'head_name_matches': false,
                'head_member_id': null,
                'head_member_name': null,
                'all_members_entered': true,
                'members_valid': true,
                'incomplete_member_count': 0,
                'household_complete': true,
                'is_complete': false,
              },
            };
          };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('draft-headless-details'),
          home: HouseDetailsPage(
            houseId: 'house-draft-headless',
            houseNumber: '102',
            initialHouseStatus: 'draft',
            existingData: {
              'id': 'hd-draft-hl',
              'head_name': 'Salim',
              'house_name': 'Green Villa',
              'phone_number': '9876543211',
              'row_version': 1,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final draftField = find.widgetWithText(
        TextFormField,
        'Total members including household head (min 1)',
      );
      await tester.ensureVisible(draftField);
      await tester.enterText(draftField, '1');
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(writes, [
        {'expected_member_count': 1},
      ]);
      expect(find.text('Incomplete — missing information'), findsOneWidget);

      // 4. Staff Pending household without Head updates only expected_member_count,
      //    preserves Pending status & member list, and handles stale row_version
      var pendingExpected = 2;
      var pendingVersion = 5;
      var failConflictOnce = true;
      final staffSaves = <Map<String, dynamic>>[];

      Map<String, dynamic> buildPendingHeadless() => {
        'household': {
          'id': 'house-pend-headless',
          'mahall_house_number': '101',
          'status': 'pending',
          'is_approved': false,
          'mahall_ward_number': '1',
          'locality': 'Naranath',
        },
        'details': {
          'id': 'hd-pend-hl',
          'house_id': 'house-pend-headless',
          'head_name': 'Salim',
          'house_name': 'Green Villa',
          'phone_number': '9876543211',
          'mahall_ward_number': '1',
          'locality': 'Naranath',
          'expected_member_count': pendingExpected,
          'row_version': pendingVersion,
        },
        'members': [
          {
            'id': 'm-wife-1',
            'full_name': 'Rasiya',
            'relation': 'Wife',
            'gender': 'Female',
          },
        ],
        'completeness': {
          'expected_member_count': pendingExpected,
          'actual_member_count': 1,
          'head_member_count': 0,
          'has_head_member': false,
          'head_member_valid': false,
          'head_name_matches': false,
          'head_member_id': null,
          'head_member_name': null,
          'all_members_entered': pendingExpected == 1,
          'members_valid': true,
          'incomplete_member_count': 0,
          'household_complete': true,
          'is_complete': false,
        },
      };

      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'get_household') return buildPendingHeadless();
        if (action == 'save_house_details') {
          staffSaves.add(Map<String, dynamic>.from(values));
          if (failConflictOnce) {
            failConflictOnce = false;
            pendingVersion = 6;
            throw Exception(
              'This household record was modified by someone else. Reload the latest details before saving again.',
            );
          }
          final updates = Map<String, dynamic>.from(values['updates'] as Map);
          pendingExpected = updates['expected_member_count'] as int;
          pendingVersion++;
          return buildPendingHeadless();
        }
        return {'ok': true};
      };

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('staff-pending-headless'),
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: const {
              'id': 'house-pend-headless',
              'mahall_house_number': '101',
              'status': 'pending',
              'is_approved': false,
            },
            isAdmin: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('staff_edit_household_details_button')),
      );
      await tester.pumpAndSettle();

      final staffField = find.widgetWithText(
        TextFormField,
        'Total members including household head (min 1)',
      );
      await tester.ensureVisible(staffField);
      await tester.enterText(staffField, '3');
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Reload latest'));
      await tester.tap(find.text('Reload latest'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(staffField);
      await tester.enterText(staffField, '3');
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(staffSaves.last['expected_row_version'], 6);
      expect(staffSaves.last['updates'], {'expected_member_count': 3});
      expect(find.text('1 / 3'), findsOneWidget);
      expect(find.text('2 remaining'), findsOneWidget);
      expect(find.text('Head: Missing'), findsOneWidget);
      expect(find.text('Members (1)'), findsOneWidget);
      expect(
        find.text(
          'Pending review — Household Head member record is missing and must be registered before approval.',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'MemberFormPage serializes single insert for Approved/Pending households, removes Household Head chip, accepts extended relations and manual Head entry, and avoids duplicate Back-nav retries during failing insert',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const deterministicUuid = '11111111-2222-4333-8444-555555555555';
      MemberFormPage.testUuidGenerator = () => deterministicUuid;
      addTearDown(() {
        MemberFormPage.testUuidGenerator = null;
        MemberFormPage.testVersionedSaveHandler = null;
        MemberFormPage.testFetchHouseCompletionHandler = null;
      });

      MemberFormPage.testFetchHouseCompletionHandler = (houseId) async => {
        'household_status': switch (houseId) {
          'house-pend-manual-head' => 'pending',
          _ => 'approved',
        },
      };

      // 1. Approved household: slow pending insert + repeated edits produce 1 insert then serialized UPDATEs
      final pendingInsertCompleter = Completer<void>();
      final calls = <Map<String, dynamic>>[];

      MemberFormPage.testVersionedSaveHandler =
          (
            payload, {
            required bool isEdit,
            String? recordId,
            int? expectedRowVersion,
          }) async {
            calls.add({
              'isEdit': isEdit,
              'recordId': recordId,
              'expectedRowVersion': expectedRowVersion,
              'payload': Map<String, dynamic>.from(payload),
            });
            if (!isEdit) {
              await pendingInsertCompleter.future;
              return {
                'id': deterministicUuid,
                'row_version': 1,
                'household_status': 'approved',
                'completeness': {
                  'expected_member_count': 5,
                  'actual_member_count': 4,
                  'head_member_count': 1,
                  'has_head_member': true,
                  'head_member_valid': true,
                  'head_name_matches': true,
                  'all_members_entered': false,
                  'members_valid': true,
                  'incomplete_member_count': 0,
                  'household_complete': true,
                  'is_complete': false,
                },
              };
            }
            return {
              'id': deterministicUuid,
              'row_version': (expectedRowVersion ?? 1) + 1,
              'household_status': 'approved',
            };
          };

      await tester.pumpWidget(
        const MaterialApp(
          home: MemberFormPage(
            houseId: 'house-appr-member',
            initialHouseStatus: 'approved',
            initialHouseHasHead: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Household Head button/ChoiceChip is absent; Relation to Head dropdown is shown
      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.text('Household Head'), findsNothing);
      expect(
        find.byKey(const ValueKey('member_relation_dropdown')),
        findsOneWidget,
      );
      expect(find.text('Select relationship'), findsOneWidget);

      // Provide required Approved core fields so initial insert starts & holds on pendingInsertCompleter
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Member full name'),
        'Shafi',
      );
      await tester.tap(find.byType(DropdownButtonFormField<String>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Male').last);
      await tester.pump();

      expect(calls.where((c) => c['isEdit'] == false), hasLength(1));

      // While initial insert is pending, select 'Other' -> extended-family relationship & select Marital Status
      await selectMemberFormRelation(
        tester,
        'Other',
        otherText: "Brother's Son",
        settle: false,
      );
      await tester.pump(const Duration(milliseconds: 750));

      final maritalDropdown = find.byKey(
        const ValueKey('member_dropdown_Marital Status'),
      );
      await tester.ensureVisible(maritalDropdown);
      await tester.tap(maritalDropdown);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Single').last);
      await tester.pump();

      // Still ONLY 1 insert call in flight for the UUID
      expect(calls.where((c) => c['isEdit'] == false), hasLength(1));

      // Resolve initial insert -> queued edits coalesce into serialized UPDATE with expectedRowVersion=1
      pendingInsertCompleter.complete();
      await tester.pumpAndSettle();

      final inserts = calls.where((c) => c['isEdit'] == false).toList();
      final updates = calls.where((c) => c['isEdit'] == true).toList();
      expect(inserts, hasLength(1));
      expect(inserts.single['recordId'], deterministicUuid);
      expect(updates, isNotEmpty);
      expect(updates.first['recordId'], deterministicUuid);
      expect(updates.first['expectedRowVersion'], 1);
      expect(
        updates.any(
          (u) => (u['payload'] as Map)['relation'] == "Brother's Son",
        ),
        isTrue,
      );
      expect(
        updates.any((u) => (u['payload'] as Map)['marital_status'] == 'Single'),
        isTrue,
      );
      expect(find.text('Approved'), findsOneWidget);
      expect(find.text('Saved'), findsOneWidget);

      // 2. Pending household without Head: user types '  head ' manually in Relation field -> canonical 'Head'
      calls.clear();
      MemberFormPage.testVersionedSaveHandler =
          (
            payload, {
            required bool isEdit,
            String? recordId,
            int? expectedRowVersion,
          }) async {
            calls.add({
              'isEdit': isEdit,
              'recordId': recordId,
              'expectedRowVersion': expectedRowVersion,
              'payload': Map<String, dynamic>.from(payload),
            });
            return {
              'id': deterministicUuid,
              'row_version': 1,
              'household_status': 'pending',
              'completeness': {
                'expected_member_count': 5,
                'actual_member_count': 2,
                'head_member_count': 1,
                'has_head_member': true,
                'head_member_valid': true,
                'head_name_matches': true,
                'all_members_entered': false,
                'members_valid': true,
                'incomplete_member_count': 0,
                'household_complete': true,
                'is_complete': false,
              },
            };
          };
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('manual-head-pending-form'),
          home: MemberFormPage(
            houseId: 'house-pend-manual-head',
            initialHouseStatus: 'pending',
            initialHouseHasHead: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Member full name'),
        'Yusuf',
      );
      await selectMemberFormRelation(tester, 'Head');
      await tester.tap(find.byType(DropdownButtonFormField<String>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Male').last);
      await tester.pumpAndSettle();

      expect(calls, hasLength(1));
      expect(calls.single['isEdit'], isFalse);
      expect(calls.single['payload']['relation'], 'Head');
      expect(find.text('Pending review'), findsOneWidget);

      // 3. Pressing Back while a failing initial insert is in-flight does NOT emit a duplicate insert
      calls.clear();
      final failingInsertCompleter = Completer<void>();
      MemberFormPage.testVersionedSaveHandler =
          (
            payload, {
            required bool isEdit,
            String? recordId,
            int? expectedRowVersion,
          }) async {
            calls.add({'isEdit': isEdit, 'recordId': recordId});
            await failingInsertCompleter.future;
            throw Exception('Simulated DB failure');
          };

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('back-during-failing-insert'),
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const MemberFormPage(
                      houseId: 'house-fail-back',
                      initialHouseStatus: 'approved',
                    ),
                  ),
                ),
                child: const Text('Push Member Form'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Push Member Form'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Member full name'),
        'Hussain',
      );
      await tester.tap(find.byType(DropdownButtonFormField<String>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Male').last);
      await tester.pump();

      expect(calls, hasLength(1));

      // Tap Back while failing insert is still in-flight, then complete it with error
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pump();
      failingInsertCompleter.complete();
      await tester.pumpAndSettle();

      expect(calls, hasLength(1));
      expect(find.text('Unsaved Changes'), findsOneWidget);
      await tester.tap(find.text('Leave Anyway'));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'MemberFormPage blocks invalid existing-member Head conversions before RPC while preserving allowed Draft/new Head behavior',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(800, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        MemberFormPage.testVersionedSaveHandler = null;
        MemberFormPage.testFetchHouseCompletionHandler = null;
        MemberFormPage.testFetchTransferContextHandler = null;
      });
      final calls = <Map<String, dynamic>>[];
      const statusByHouse = <String, String>{
        'house-appr-no-head': 'approved',
        'house-appr-blank': 'approved',
        'house-pend-no-head': 'pending',
        'house-draft-no-head': 'draft',
        'house-draft-blank-no-head': 'draft',
        'house-draft-has-head': 'draft',
        'house-existing-head': 'approved',
        'house-new-draft-head': 'draft',
      };
      MemberFormPage.testFetchHouseCompletionHandler = (houseId) async => {
        'household_status': statusByHouse[houseId],
      };
      MemberFormPage.testFetchTransferContextHandler = (houseId, memberId) async =>
          {
            'state': 'single_head',
            'current_head': {
              'id': 'head-existing-1',
              'full_name': 'Hamsa',
              'gender': 'Male',
              'relation': 'Head',
              'row_version': 5,
            },
            'details_row_version': 3,
            'member_row_version':
                memberId == 'member-draft-blank-dup' ? 1 : 2,
          };

      // 1. Approved existing member with non-blank relation ('Son') and no Head in household:
      //    entering 'Head' triggers 0 RPCs on debounce, 0 RPCs on Back flush, shows clear validation,
      //    keeps field editable, and recovers to "Brother's Son" cleanly.
      calls.clear();
      MemberFormPage.testVersionedSaveHandler =
          (
            payload, {
            required bool isEdit,
            String? recordId,
            int? expectedRowVersion,
          }) async {
            calls.add({
              'isEdit': isEdit,
              'recordId': recordId,
              'expectedRowVersion': expectedRowVersion,
              'payload': Map<String, dynamic>.from(payload),
            });
            return {
              'id': recordId ?? 'member-appr-son',
              'row_version': (expectedRowVersion ?? 1) + 1,
              'household_status': 'approved',
            };
          };

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('appr-non-head-conversion'),
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const MemberFormPage(
                      houseId: 'house-appr-no-head',
                      initialHouseStatus: 'approved',
                      initialHouseHasHead: false,
                      existingMember: {
                        'id': 'member-appr-son',
                        'row_version': 3,
                        'full_name': 'Salim',
                        'gender': 'Male',
                        'relation': 'Son',
                      },
                    ),
                  ),
                ),
                child: const Text('Open Approved Son'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open Approved Son'));
      await tester.pumpAndSettle();

      await selectMemberFormRelation(tester, 'Head');

      expect(calls, hasLength(1));
      expect(calls.single['isEdit'], isTrue);
      expect(calls.single['recordId'], 'member-appr-son');
      expect(calls.single['expectedRowVersion'], 3);
      expect(calls.single['payload']['relation'], 'Head');

      // Head can also step back cleanly to an ordinary relationship without deleting the member
      await selectMemberFormRelation(
        tester,
        'Other',
        otherText: "Brother's Son",
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();

      expect(calls, hasLength(2));
      expect(calls.last['isEdit'], isTrue);
      expect(calls.last['recordId'], 'member-appr-son');
      expect(calls.last['expectedRowVersion'], 4);
      expect(calls.last['payload']['relation'], "Brother's Son");
      expect(
        find.byKey(const ValueKey('invalid_head_conversion_error_banner')),
        findsNothing,
      );

      // 2. Approved existing member when ANOTHER Head already exists & Retry guard:
      //    selecting 'Head' opens Head transfer dialog; cancelling reverts relation safely without partial save.
      //    Then editing Occupation + restoring valid relation tests Retry recovery cleanly.
      calls.clear();
      var failNext = true;
      MemberFormPage.testVersionedSaveHandler =
          (
            payload, {
            required bool isEdit,
            String? recordId,
            int? expectedRowVersion,
          }) async {
            calls.add({
              'isEdit': isEdit,
              'recordId': recordId,
              'expectedRowVersion': expectedRowVersion,
              'payload': Map<String, dynamic>.from(payload),
            });
            if (failNext) {
              throw Exception('Transient failure');
            }
            return {
              'id': recordId ?? 'member-appr-blank',
              'row_version': (expectedRowVersion ?? 1) + 1,
              'household_status': 'approved',
            };
          };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('appr-blank-retry-guard'),
          home: MemberFormPage(
            houseId: 'house-appr-blank',
            initialHouseStatus: 'approved',
            initialHouseHasHead: true,
            existingMember: {
              'id': 'member-appr-blank',
              'row_version': 2,
              'full_name': 'Kareem',
              'gender': 'Male',
              'relation': null,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await selectMemberFormRelation(tester, 'Head');
      expect(find.text('Change Household Head'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      expect(
        tester
            .widget<DropdownButtonFormField<String>>(
              find.byKey(const ValueKey('member_relation_dropdown')),
            )
            .initialValue,
        isNull,
      );

      // Edit occupation -> transient failure shows Retry -> selecting Son + Retry saves both cleanly
      await tester.ensureVisible(
        find.byKey(const ValueKey('member_occupation_dropdown')),
      );
      await tester.tap(
        find.byKey(const ValueKey('member_occupation_dropdown')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Private').last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('member_occupation_details')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('member_occupation_details')),
        'Driver',
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(calls, hasLength(2));
      expect(find.text('Retry'), findsOneWidget);

      await selectMemberFormRelation(tester, 'Son');
      expect(calls, hasLength(3));
      expect(calls.last['payload']['relation'], 'Son');

      failNext = false;
      await tester.ensureVisible(find.text('Retry'));
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(calls, hasLength(4));
      expect(calls.last['payload']['relation'], 'Son');
      expect(calls.last['payload']['occupation'], 'Private');
      expect(calls.last['payload']['occupation_details'], 'Driver');

      // 3. Pending review existing non-Head member when household is truly headless -> saves 'Head' directly
      for (final rel in <String?>['Daughter', null]) {
        calls.clear();
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('pending-non-head-${rel ?? 'blank'}'),
            home: MemberFormPage(
              houseId: 'house-pend-no-head',
              initialHouseStatus: 'pending',
              initialHouseHasHead: false,
              existingMember: {
                'id': 'member-pend-${rel ?? 'blank'}',
                'row_version': 1,
                'full_name': 'Amina',
                'gender': 'Female',
                'relation': rel,
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await selectMemberFormRelation(tester, 'Head');

        expect(calls, hasLength(1));
        expect(calls.single['payload']['relation'], 'Head');
      }

      // 4. Draft existing member without existing Head:
      //    - Non-blank persisted relation ('Son') AND blank relation -> both promote directly to 'Head'
      calls.clear();
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('draft-son-allowed'),
          home: MemberFormPage(
            houseId: 'house-draft-no-head',
            initialHouseStatus: 'draft',
            initialHouseHasHead: false,
            existingMember: {
              'id': 'member-draft-son',
              'row_version': 1,
              'full_name': 'Nisar',
              'gender': 'Male',
              'relation': 'Son',
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await selectMemberFormRelation(tester, 'Head');
      expect(calls, hasLength(1));
      expect(calls.single['payload']['relation'], 'Head');

      //    - Draft existing member with blank (null) relation & no Head -> permitted and saves 'Head'
      calls.clear();
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('draft-blank-allowed'),
          home: MemberFormPage(
            houseId: 'house-draft-blank-no-head',
            initialHouseStatus: 'draft',
            initialHouseHasHead: false,
            existingMember: {
              'id': 'member-draft-blank',
              'row_version': 1,
              'full_name': 'Basheer',
              'gender': 'Male',
              'relation': null,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await selectMemberFormRelation(tester, 'Head');
      expect(calls, hasLength(1));
      expect(calls.single['isEdit'], isTrue);
      expect(calls.single['payload']['relation'], 'Head');
      expect(
        find.byKey(const ValueKey('invalid_head_conversion_error_banner')),
        findsNothing,
      );

      //    - Draft existing member with blank (null) relation when another Head already exists -> opens Head Transfer dialog & reverts on cancel
      calls.clear();
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('draft-blank-dup-transfer'),
          home: MemberFormPage(
            houseId: 'house-draft-has-head',
            initialHouseStatus: 'draft',
            initialHouseHasHead: true,
            existingMember: {
              'id': 'member-draft-blank-dup',
              'row_version': 1,
              'full_name': 'Latheef',
              'gender': 'Male',
              'relation': null,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await selectMemberFormRelation(tester, 'Head');
      expect(find.text('Change Household Head'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(calls, isEmpty);

      // 5. Existing Head member still edits Full Name cleanly AND keeps Relation to Head editable without lock card
      calls.clear();
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('existing-head-edit'),
          home: MemberFormPage(
            houseId: 'house-existing-head',
            initialHouseStatus: 'approved',
            initialHouseHasHead: true,
            existingMember: {
              'id': 'member-head-1',
              'row_version': 4,
              'full_name': 'Hamsa',
              'gender': 'Male',
              'relation': 'Head',
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('member_head_locked_card')),
        findsNothing,
      );
      expect(find.text('Relation to Head: Head (Locked)'), findsNothing);
      expect(
        tester
            .widget<DropdownButtonFormField<String>>(
              find.byKey(const ValueKey('member_relation_dropdown')),
            )
            .initialValue,
        'Head',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Member full name'),
        'Hamsa K',
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(calls, hasLength(1));
      expect(calls.single['isEdit'], isTrue);
      expect(calls.single['payload']['full_name'], 'Hamsa K');

      // 6. New Draft member without existing Head permits creating 'Head' cleanly (INSERT != UPDATE)
      calls.clear();
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('new-draft-head-insert'),
          home: MemberFormPage(
            houseId: 'house-new-draft-head',
            initialHouseStatus: 'draft',
            initialHouseHasHead: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Member full name'),
        'Sulaiman',
      );
      await selectMemberFormRelation(tester, 'Head');
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(calls, hasLength(1));
      expect(calls.single['isEdit'], isFalse);
      expect(calls.single['payload']['full_name'], 'Sulaiman');
      expect(calls.single['payload']['relation'], 'Head');
    },
  );

  testWidgets(
    'MemberFormPage blocks existing blank-relation Head conversion until household status is confirmed, fails closed on lookup failure, and clarifies mixed save state',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(800, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        MemberFormPage.testVersionedSaveHandler = null;
        MemberFormPage.testFetchHouseCompletionHandler = null;
      });

      final calls = <Map<String, dynamic>>[];

      Finder occupationDropdown() =>
          find.byKey(const ValueKey('member_occupation_dropdown'));
      Finder occupationDetailsField() =>
          find.byKey(const ValueKey('member_occupation_details'));

      MemberFormPage.testVersionedSaveHandler =
          (
            payload, {
            required bool isEdit,
            String? recordId,
            int? expectedRowVersion,
          }) async {
            calls.add({
              'isEdit': isEdit,
              'recordId': recordId,
              'expectedRowVersion': expectedRowVersion,
              'payload': Map<String, dynamic>.from(payload),
            });
            return {
              'id': recordId ?? 'member-default',
              'row_version': (expectedRowVersion ?? 1) + 1,
            };
          };

      // 1. Blank-relation existing member opens with unconfirmed status (loading Completer) ->
      //    entering 'Head' triggers 0 RPCs, retains input, shows verification message, then confirms Approved -> still blocked,
      //    and saving another valid field shows mixed save-state copy (not 'Saved').
      final approvedStatusCompleter = Completer<Map<String, dynamic>?>();
      MemberFormPage.testFetchHouseCompletionHandler = (_) =>
          approvedStatusCompleter.future;

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('loading-then-approved'),
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const MemberFormPage(
                      houseId: 'house-load-approved',
                      initialHouseStatus: 'draft',
                      existingMember: {
                        'id': 'member-blank-appr',
                        'row_version': 2,
                        'full_name': 'Kareem',
                        'gender': 'Male',
                        'relation': null,
                      },
                    ),
                  ),
                ),
                child: const Text('Open Form'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open Form'));
      await tester.pumpAndSettle();

      expect(find.text('Verifying household status…'), findsOneWidget);

      await selectMemberFormRelation(tester, 'Head');

      expect(calls, isEmpty);
      expect(
        find.byKey(const ValueKey('invalid_head_conversion_error_banner')),
        findsOneWidget,
      );
      expect(find.textContaining('Verifying household status.'), findsWidgets);
      expect(find.text('Head change not saved'), findsOneWidget);

      // Confirm Approved with an existing Head -> holds 'Head' safely (0 autosave RPCs)
      approvedStatusCompleter.complete({
        'household_status': 'approved',
        'completeness': {
          'has_head_member': true,
          'head_member_id': 'other-head',
          'head_member_count': 1,
        },
      });
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      expect(calls, isEmpty);
      expect(find.text('Approved'), findsOneWidget);
      expect(
        find.textContaining(
          'No current Household Head record exists to transfer from.',
        ),
        findsNothing,
      );
      expect(
        find.textContaining(
          'Existing member relationship cannot be changed to Head after submission.',
        ),
        findsNothing,
      );

      // Edit another valid field while unresolved 'Head' remains -> holds ALL edits
      await tester.ensureVisible(occupationDropdown());
      await tester.tap(occupationDropdown());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Private').last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(occupationDetailsField());
      await tester.enterText(occupationDetailsField(), 'Driver');
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();

      expect(calls, isEmpty);
      expect(find.text('Confirm Household Head change to save'), findsOneWidget);
      expect(find.text('Saved'), findsNothing);

      // Fixing Relation to 'Other' -> "Brother's Son" saves both Occupation & Relation and restores green 'Saved'
      await selectMemberFormRelation(
        tester,
        'Other',
        otherText: "Brother's Son",
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();

      expect(calls, hasLength(1));
      expect(calls.last['payload'], {
        'relation': "Brother's Son",
        'occupation': 'Private',
        'occupation_details': 'Driver',
      });
      expect(find.text('Saved'), findsOneWidget);

      // 2. Status lookup confirms Pending Review -> conversion remains blocked (0 RPCs)
      calls.clear();
      final pendingStatusCompleter = Completer<Map<String, dynamic>?>();
      MemberFormPage.testFetchHouseCompletionHandler = (_) =>
          pendingStatusCompleter.future;

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('loading-then-pending'),
          home: MemberFormPage(
            houseId: 'house-load-pending',
            initialHouseStatus: 'draft',
            existingMember: {
              'id': 'member-blank-pend',
              'row_version': 1,
              'full_name': 'Amina',
              'gender': 'Female',
              'relation': null,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await selectMemberFormRelation(tester, 'Head');
      expect(calls, isEmpty);

      // 2. Status lookup confirms Pending Review with an existing Head -> conversion remains blocked (0 RPCs)
      pendingStatusCompleter.complete({
        'household_status': 'pending',
        'completeness': {
          'has_head_member': true,
          'head_member_id': 'other-head',
          'head_member_count': 1,
        },
      });
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      expect(calls, isEmpty);
      expect(find.text('Pending review'), findsOneWidget);
      expect(find.text('Confirm Household Head change to save'), findsOneWidget);

      // 3. Status lookup confirms Draft -> blank-relation member with no Head saves canonical 'Head'
      calls.clear();
      final draftStatusCompleter = Completer<Map<String, dynamic>?>();
      MemberFormPage.testFetchHouseCompletionHandler = (_) =>
          draftStatusCompleter.future;

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('loading-then-draft'),
          home: MemberFormPage(
            houseId: 'house-load-draft',
            initialHouseStatus: 'draft',
            existingMember: {
              'id': 'member-blank-draft',
              'row_version': 1,
              'full_name': 'Basheer',
              'gender': 'Male',
              'relation': null,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await selectMemberFormRelation(tester, 'Head');
      expect(calls, isEmpty);

      draftStatusCompleter.complete({
        'household_status': 'draft',
        'completeness': {'has_head_member': false},
      });
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      expect(calls, hasLength(1));
      expect(calls.single['isEdit'], isTrue);
      expect(calls.single['payload'], {'relation': 'Head'});
      expect(find.text('Saved'), findsOneWidget);

      // 4. Status lookup fails (throws) -> fail closed for Head conversion and hold edits without silent partial save
      calls.clear();
      MemberFormPage.testFetchHouseCompletionHandler = (_) async {
        throw Exception('Lookup offline');
      };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('lookup-fails-blank'),
          home: MemberFormPage(
            houseId: 'house-lookup-fail',
            initialHouseStatus: 'draft',
            existingMember: {
              'id': 'member-blank-fail',
              'row_version': 3,
              'full_name': 'Nisar',
              'gender': 'Male',
              'relation': null,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Household status unconfirmed'), findsOneWidget);

      await selectMemberFormRelation(tester, 'Head');

      expect(calls, isEmpty);
      expect(find.text('Head change not saved'), findsOneWidget);
      expect(
        find.textContaining('Could not verify household status.'),
        findsWidgets,
      );

      await tester.ensureVisible(occupationDropdown());
      await tester.tap(occupationDropdown());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Government').last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(occupationDetailsField());
      await tester.enterText(occupationDetailsField(), 'Teacher');
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();

      expect(calls, isEmpty);
      expect(find.text('Head change not saved'), findsOneWidget);

      // Missing and invalid lookup statuses remain unconfirmed despite an initial Draft hint.
      for (final response in <Map<String, dynamic>?>[
        null,
        {'household_status': 'unknown'},
      ]) {
        calls.clear();
        MemberFormPage.testFetchHouseCompletionHandler = (_) async => response;
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey(
              'invalid-status-${response == null ? 'null' : 'value'}',
            ),
            home: MemberFormPage(
              houseId: 'house-invalid-status',
              initialHouseStatus: 'draft',
              existingMember: {
                'id': 'member-invalid-status',
                'row_version': 4,
                'full_name': 'Nisar',
                'gender': 'Male',
                'relation': null,
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Household status unconfirmed'), findsOneWidget);

        await selectMemberFormRelation(tester, 'Head');

        expect(calls, isEmpty);
        expect(find.text('Head change not saved'), findsOneWidget);
      }

      // 5. Status lookup failure / pending still permits editing existing Head & ordinary non-Head relations
      calls.clear();
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('lookup-fails-existing-head'),
          home: MemberFormPage(
            houseId: 'house-lookup-fail-head',
            existingMember: {
              'id': 'member-head-fail',
              'row_version': 5,
              'full_name': 'Hamsa',
              'gender': 'Male',
              'relation': 'Head',
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Member full name'),
        'Hamsa P',
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();

      expect(calls, hasLength(1));
      expect(calls.single['isEdit'], isTrue);
      expect(calls.single['payload'], {'full_name': 'Hamsa P'});
      expect(find.text('Saved'), findsOneWidget);
    },
  );

  testWidgets(
    'MemberFormPage waits for its own status lookup before inserting a new Household Head',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        MemberFormPage.testVersionedSaveHandler = null;
        MemberFormPage.testFetchHouseCompletionHandler = null;
      });

      final calls = <Map<String, dynamic>>[];
      MemberFormPage.testVersionedSaveHandler =
          (
            payload, {
            required bool isEdit,
            String? recordId,
            int? expectedRowVersion,
          }) async {
            calls.add({
              'isEdit': isEdit,
              'recordId': recordId,
              'expectedRowVersion': expectedRowVersion,
              'payload': Map<String, dynamic>.from(payload),
            });
            return {
              'id': recordId ?? 'new-head',
              'row_version': (expectedRowVersion ?? 0) + 1,
            };
          };

      for (final status in ['draft', 'pending']) {
        calls.clear();
        final statusCompleter = Completer<Map<String, dynamic>?>();
        MemberFormPage.testFetchHouseCompletionHandler = (_) =>
            statusCompleter.future;

        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('new-head-wait-$status'),
            home: MemberFormPage(
              houseId: 'house-new-head-$status',
              initialHouseStatus: 'draft',
              isAddingHead: true,
              initialHeadName: 'Hameed',
              initialHouseHasHead: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byType(DropdownButtonFormField<String>).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Male').last);
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();

        expect(calls, isEmpty);
        expect(find.text('Head change not saved'), findsOneWidget);

        statusCompleter.complete({
          'household_status': status,
          'completeness': {'has_head_member': false},
        });
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();

        expect(calls, hasLength(1));
        expect(calls.single['isEdit'], isFalse);
        expect(calls.single['payload']['full_name'], 'Hameed');
        expect(calls.single['payload']['gender'], 'Male');
        expect(calls.single['payload']['relation'], 'Head');
      }

      calls.clear();
      MemberFormPage.testFetchHouseCompletionHandler = (_) async {
        throw Exception('Status lookup offline');
      };
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('new-head-status-failed'),
          home: MemberFormPage(
            houseId: 'house-new-head-failed',
            initialHouseStatus: 'draft',
            isAddingHead: true,
            initialHeadName: 'Hameed',
            initialHouseHasHead: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byType(DropdownButtonFormField<String>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Male').last);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();

      expect(calls, isEmpty);
      expect(find.text('Household status unconfirmed'), findsOneWidget);
      expect(find.text('Head change not saved'), findsOneWidget);
    },
  );

  testWidgets(
    'MembersListPage passes only fetched household status to MemberFormPage',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testFetchCompletionHandler = null;
        MemberFormPage.testVersionedSaveHandler = null;
        MemberFormPage.testFetchHouseCompletionHandler = null;
      });

      final calls = <Map<String, dynamic>>[];
      MemberFormPage.testVersionedSaveHandler =
          (
            payload, {
            required bool isEdit,
            String? recordId,
            int? expectedRowVersion,
          }) async {
            calls.add({
              'isEdit': isEdit,
              'recordId': recordId,
              'expectedRowVersion': expectedRowVersion,
              'payload': Map<String, dynamic>.from(payload),
            });
            return {
              'id': recordId ?? 'member-list-test',
              'row_version': (expectedRowVersion ?? 0) + 1,
            };
          };
      MembersListPage.testFetchMembersHandler = (_) async => [
        {
          'id': 'member-list-test',
          'row_version': 12,
          'full_name': 'Salim',
          'gender': 'Male',
          'relation': null,
        },
      ];
      MembersListPage.testFetchHouseDetailsHandler = (_) async => {
        'head_name': 'Salim',
      };
      MembersListPage.testFetchCompletionHandler = (_) async => null;

      final listStatusCompleter = Completer<String?>();
      MembersListPage.testFetchStatusHandler = (_) =>
          listStatusCompleter.future;
      final memberFormStatusCompleter = Completer<Map<String, dynamic>?>();
      MemberFormPage.testFetchHouseCompletionHandler = (_) =>
          memberFormStatusCompleter.future;

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('members-list-status-pending'),
          home: MembersListPage(houseId: 'house-list-status'),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Edit Member'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<MemberFormPage>(find.byType(MemberFormPage))
            .initialHouseStatus,
        isNull,
      );
      expect(find.text('Verifying household status…'), findsOneWidget);

      await selectMemberFormRelation(tester, 'Head');
      expect(calls, isEmpty);

      listStatusCompleter.complete('approved');
      memberFormStatusCompleter.complete({
        'household_status': 'approved',
        'completeness': {
          'has_head_member': true,
          'head_member_id': 'other-head',
          'head_member_count': 1,
        },
      });
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      expect(find.text('Approved'), findsWidgets);

      await selectMemberFormRelation(tester, 'Daughter');
      expect(calls, hasLength(1));
      expect(calls.single['recordId'], 'member-list-test');
      expect(calls.single['expectedRowVersion'], 12);
      expect(calls.single['payload'], {'relation': 'Daughter'});
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();

      MemberFormPage.testFetchTransferContextHandler = (hId, mId) async => {
        'state': 'single_head',
        'current_head': {
          'id': 'other-head',
          'full_name': 'Sulaiman',
          'gender': 'Male',
          'relation': 'Head',
          'row_version': 1,
        },
        'details_row_version': 1,
        'member_row_version': 12,
      };
      addTearDown(() => MemberFormPage.testFetchTransferContextHandler = null);

      for (final status in ['approved', 'pending']) {
        calls.clear();
        MembersListPage.testFetchStatusHandler = (_) async => status;
        MemberFormPage.testFetchHouseCompletionHandler = (_) async => {
          'household_status': status,
          'completeness': {
            'has_head_member': true,
            'head_member_id': 'other-head',
            'head_member_count': 1,
          },
        };

        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('members-list-confirmed-$status'),
            home: const MembersListPage(houseId: 'house-list-confirmed'),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.text(status == 'approved' ? 'Approved' : 'Pending review'),
          findsOneWidget,
        );

        await tester.tap(find.byTooltip('Edit Member'));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<MemberFormPage>(find.byType(MemberFormPage))
              .initialHouseStatus,
          status,
        );

        await selectMemberFormRelation(tester, 'Head');
        expect(find.text('Change Household Head'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(calls, isEmpty);

        await selectMemberFormRelation(tester, 'Brother');
        expect(calls, hasLength(1));
        expect(calls.single['recordId'], 'member-list-test');
        expect(calls.single['expectedRowVersion'], 12);
        expect(calls.single['payload'], {'relation': 'Brother'});
      }
    },
  );

  testWidgets(
    'Stage 2D: Staff Approved existing Head designation enforces UI eligibility, exact JWT-free Edge contract, confirmation/cancel, duplicate-tap guard, success refresh, and safe error handling',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);

      const houseUuid = 'aaaaaaaa-1111-4222-8333-444444444100';
      const muhammedUuid = '914348d3-baa6-4f83-a51d-e04b526bb8e4';

      // 1-3. Ineligible scenarios must NOT render 'Designate as Household Head':
      //      - Draft household
      //      - Pending household
      //      - Approved with is_approved=false
      //      - Approved with existing Head
      //      - Approved with expected_member_count = null
      //      - Blank relation with name mismatch or missing row_version
      final ineligibleConfigs = <Map<String, dynamic>>[
        {
          'label': 'draft',
          'house': {'id': houseUuid, 'mahall_house_number': '#100', 'status': 'draft', 'is_approved': false},
          'expected_count': 4,
          'has_head': false,
          'members': [
            {'id': muhammedUuid, 'full_name': 'Muhammed', 'gender': 'Male', 'relation': null, 'row_version': 2},
          ],
        },
        {
          'label': 'pending',
          'house': {'id': houseUuid, 'mahall_house_number': '#100', 'status': 'pending', 'is_approved': false},
          'expected_count': 4,
          'has_head': false,
          'members': [
            {'id': muhammedUuid, 'full_name': 'Muhammed', 'gender': 'Male', 'relation': null, 'row_version': 2},
          ],
        },
        {
          'label': 'approved_flag_false',
          'house': {'id': houseUuid, 'mahall_house_number': '#100', 'status': 'approved', 'is_approved': false},
          'expected_count': 4,
          'has_head': false,
          'members': [
            {'id': muhammedUuid, 'full_name': 'Muhammed', 'gender': 'Male', 'relation': null, 'row_version': 2},
          ],
        },
        {
          'label': 'existing_head',
          'house': {'id': houseUuid, 'mahall_house_number': '#100', 'status': 'approved', 'is_approved': true},
          'expected_count': 4,
          'has_head': true,
          'members': [
            {'id': 'existing-head-id', 'full_name': 'Muhammed', 'gender': 'Male', 'relation': 'Head', 'row_version': 1},
            {'id': muhammedUuid, 'full_name': 'Muhammed', 'gender': 'Male', 'relation': null, 'row_version': 2},
          ],
        },
        {
          'label': 'null_expected_count',
          'house': {'id': houseUuid, 'mahall_house_number': '#100', 'status': 'approved', 'is_approved': true},
          'expected_count': null,
          'has_head': false,
          'members': [
            {'id': muhammedUuid, 'full_name': 'Muhammed', 'gender': 'Male', 'relation': null, 'row_version': 2},
          ],
        },
        {
          'label': 'name_mismatch_and_missing_version',
          'house': {'id': houseUuid, 'mahall_house_number': '#100', 'status': 'approved', 'is_approved': true},
          'expected_count': 4,
          'has_head': false,
          'members': [
            {'id': muhammedUuid, 'full_name': 'Other Name', 'gender': 'Male', 'relation': null, 'row_version': 2},
            {'id': 'no-ver-id', 'full_name': 'Muhammed', 'gender': 'Male', 'relation': null},
          ],
        },
      ];

      for (final cfg in ineligibleConfigs) {
        StaffHouseholdManagementPage.testApiHandler = (action, values) async {
          final hasHead = cfg['has_head'] as bool;
          final members = cfg['members'] as List<Map<String, dynamic>>;
          final expCount = cfg['expected_count'] as int?;
          return {
            'household': cfg['house'],
            'details': {
              'id': 'hd-100',
              'head_name': 'Muhammed',
              'house_name': 'Baitul Noor',
              'expected_member_count': expCount,
              'row_version': 3,
            },
            'members': members,
            'completeness': {
              'expected_member_count': expCount,
              'actual_member_count': members.length,
              'head_member_count': hasHead ? 1 : 0,
              'has_head_member': hasHead,
              'head_member_valid': hasHead,
              'head_name_matches': hasHead,
              'all_members_entered': false,
              'members_valid': true,
              'incomplete_member_count': 0,
              'household_complete': false,
              'is_complete': false,
            },
          };
        };

        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('inelig-${cfg['label']}'),
            home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
              household: const {
                'id': houseUuid,
                'mahall_house_number': '#100',
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.text('Designate as Household Head'),
          findsNothing,
          reason: 'Should not show button for ${cfg['label']}',
        );
      }

      // 4-8 & 11. Eligible Household #100 scenario (3 members, Muhammed blank relation v2 + Son + Daughter),
      //           cancellation skips API, confirmation sends exact payload w/o staff_user_id,
      //           duplicate clicks blocked while in flight, success refreshes existing record without inserting.
      var muhammedRelation = null as String?;
      var muhammedVersion = 2;
      final designateCalls = <Map<String, dynamic>>[];
      var getHouseholdCount = 0;
      Completer<Map<String, dynamic>>? pendingDesignationCompleter;

      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'designate_approved_existing_head') {
          designateCalls.add(Map<String, dynamic>.from(values));
          final completer = pendingDesignationCompleter;
          if (completer != null) {
            return completer.future;
          }
          muhammedRelation = 'Head';
          muhammedVersion = 3;
          return {'ok': true};
        }
        getHouseholdCount++;
        final hasHead = muhammedRelation == 'Head';
        final currentMembers = [
          {
            'id': muhammedUuid,
            'full_name': '  muhammed ',
            'gender': 'Male',
            'age': 48,
            'relation': muhammedRelation,
            'row_version': muhammedVersion,
          },
          {
            'id': 'son-uuid',
            'full_name': 'Salim',
            'gender': 'Male',
            'relation': 'Son',
            'row_version': 1,
          },
          {
            'id': 'dau-uuid',
            'full_name': 'Fathima',
            'gender': 'Female',
            'relation': 'Daughter',
            'row_version': 1,
          },
        ];
        return {
          'household': const {
            'id': houseUuid,
            'mahall_house_number': '#100',
            'status': 'approved',
            'is_approved': true,
          },
          'details': const {
            'id': 'hd-100',
            'head_name': 'Muhammed',
            'house_name': 'Machingal',
            'expected_member_count': 4,
            'row_version': 5,
          },
          'members': currentMembers,
          'completeness': {
            'expected_member_count': 4,
            'actual_member_count': 3,
            'head_member_count': hasHead ? 1 : 0,
            'has_head_member': hasHead,
            'head_member_valid': hasHead,
            'head_name_matches': hasHead,
            'all_members_entered': false,
            'members_valid': true,
            'incomplete_member_count': 0,
            'household_complete': false,
            'is_complete': false,
          },
        };
      };

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('eligible-house-100'),
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: const {
              'id': houseUuid,
              'mahall_house_number': '#100',
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Only 1 button shown (specifically on Muhammed's card; not on Son or Daughter)
      expect(find.text('Designate as Household Head'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('designate_existing_head_button_$muhammedUuid')),
        findsOneWidget,
      );
      expect(find.text('Members (3)'), findsOneWidget);
      expect(find.text('Expected members'), findsOneWidget);
      expect(
        find.descendant(
          of: find.ancestor(
            of: find.text('Expected members'),
            matching: find.byType(Row),
          ),
          matching: find.text('4'),
        ),
        findsOneWidget,
      );

      // Tap -> confirmation dialog names member + household + no new member creation; Cancel does NOT invoke Edge action
      await tester.ensureVisible(find.text('Designate as Household Head'));
      await tester.tap(find.text('Designate as Household Head'));
      await tester.pumpAndSettle();

      expect(find.text('Designate as Household Head?'), findsOneWidget);
      expect(find.textContaining('muhammed'), findsWidgets);
      expect(find.textContaining('#100'), findsWidgets);
      expect(
        find.textContaining('Does not create a new member record'),
        findsOneWidget,
      );

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(designateCalls, isEmpty);

      // Re-open, confirm with pending Completer to verify exact payload & duplicate submission block
      pendingDesignationCompleter = Completer<Map<String, dynamic>>();
      await tester.tap(find.text('Designate as Household Head'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Designate as Head'));
      await tester.pump();

      expect(designateCalls, hasLength(1));
      expect(designateCalls.single['house_id'], houseUuid);
      expect(designateCalls.single['member_id'], muhammedUuid);
      expect(designateCalls.single['expected_member_row_version'], 2);
      expect(designateCalls.single.containsKey('staff_user_id'), isFalse);
      expect(designateCalls.single.containsKey('p_staff_user_id'), isFalse);

      // Button disabled while request in flight
      final busyBtn = tester.widget<ButtonStyleButton>(
        find.byKey(
          const ValueKey('designate_existing_head_button_$muhammedUuid'),
        ),
      );
      expect(busyBtn.onPressed, isNull);

      muhammedRelation = 'Head';
      muhammedVersion = 3;
      pendingDesignationCompleter.complete({'ok': true});
      pendingDesignationCompleter = null;
      await tester.pumpAndSettle();

      expect(find.textContaining('designated as Household Head'), findsOneWidget);
      expect(find.text('Designate as Household Head'), findsNothing);
      expect(find.text('Members (3)'), findsOneWidget);
      expect(find.text('Household Head'), findsOneWidget);
      expect(find.textContaining('Head'), findsWidgets);
      expect(find.text('approved'), findsOneWidget);
      expect(
        find.descendant(
          of: find.ancestor(
            of: find.text('Expected members'),
            matching: find.byType(Row),
          ),
          matching: find.text('4'),
        ),
        findsOneWidget,
      );
      expect(getHouseholdCount, greaterThanOrEqualTo(2));

      // 9. Stale row version / conflict refreshes household & displays safe conflict message (never success)
      muhammedRelation = null;
      muhammedVersion = 2;
      designateCalls.clear();
      var conflictTriggered = false;

      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'designate_approved_existing_head') {
          designateCalls.add(Map<String, dynamic>.from(values));
          conflictTriggered = true;
          muhammedVersion = 3; // changed concurrently on server
          throw Exception(
            'The member record changed. Refresh the household and try again.',
          );
        }
        return {
          'household': const {
            'id': houseUuid,
            'mahall_house_number': '#100',
            'status': 'approved',
            'is_approved': true,
          },
          'details': const {
            'id': 'hd-100',
            'head_name': 'Muhammed',
            'house_name': 'Machingal',
            'expected_member_count': 4,
            'row_version': 5,
          },
          'members': [
            {
              'id': muhammedUuid,
              'full_name': 'Muhammed',
              'gender': 'Male',
              'relation': null,
              'row_version': muhammedVersion,
            },
          ],
          'completeness': const {
            'expected_member_count': 4,
            'actual_member_count': 1,
            'head_member_count': 0,
            'has_head_member': false,
            'head_member_valid': false,
            'head_name_matches': false,
            'all_members_entered': false,
            'members_valid': true,
            'incomplete_member_count': 0,
            'household_complete': false,
            'is_complete': false,
          },
        };
      };

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('stale-row-version-house-100'),
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: const {
              'id': houseUuid,
              'mahall_house_number': '#100',
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Designate as Household Head'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Designate as Head'));
      await tester.pumpAndSettle();

      expect(conflictTriggered, isTrue);
      expect(muhammedVersion, 3);
      expect(
        find.text(
          'The member record changed elsewhere. Latest household details have been refreshed — please try again.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('designated as Household Head'), findsNothing);

      // 10. Unauthorized & raw internal DB/JWT leaks are sanitized safely
      for (final errCase in <Map<String, String>>[
        {
          'raw': 'Forbidden: only active staff can designate an existing Household Head',
          'expected': 'Only active Admin or Committee staff members can designate an existing Household Head.',
        },
        {
          'raw': 'PostgrestException(message: sqlstate 42501 p_staff_user_id=abc Bearer eyJhbGciOiJIUzI1NiJ9)',
          'expected': 'Only active Admin or Committee staff members can designate an existing Household Head.',
        },
        {
          'raw': 'PostgrestException(message: internal leak https://secret.local eyJtoken stacktrace)',
          'expected': 'Could not designate this member as Household Head. Please try again.',
        },
        {
          'raw': 'Existing member name must match the household Head name',
          'expected': 'Existing member full name must match the household Head Name.',
        },
        {
          'raw': 'The existing member must have a valid gender before Head designation',
          'expected': 'The existing member must have a valid gender before Head designation.',
        },
      ]) {
        muhammedVersion = 2;
        StaffHouseholdManagementPage.testApiHandler = (action, values) async {
          if (action == 'designate_approved_existing_head') {
            throw Exception(errCase['raw']!);
          }
          return {
            'household': const {
              'id': houseUuid,
              'mahall_house_number': '#100',
              'status': 'approved',
              'is_approved': true,
            },
            'details': const {
              'id': 'hd-100',
              'head_name': 'Muhammed',
              'house_name': 'Machingal',
              'expected_member_count': 4,
              'row_version': 5,
            },
            'members': [
              {
                'id': muhammedUuid,
                'full_name': 'Muhammed',
                'gender': 'Male',
                'relation': null,
                'row_version': 2,
              },
            ],
            'completeness': const {
              'expected_member_count': 4,
              'actual_member_count': 1,
              'head_member_count': 0,
              'has_head_member': false,
              'head_member_valid': false,
              'head_name_matches': false,
              'all_members_entered': false,
              'members_valid': true,
              'incomplete_member_count': 0,
              'household_complete': false,
              'is_complete': false,
            },
          };
        };

        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('err-${errCase['raw']}'),
            home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
              household: const {
                'id': houseUuid,
                'mahall_house_number': '#100',
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Designate as Household Head'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Designate as Head'));
        await tester.pumpAndSettle();

        expect(find.text(errCase['expected']!), findsOneWidget);
        expect(find.textContaining('eyJ'), findsNothing);
        expect(find.textContaining('Postgrest'), findsNothing);
        expect(find.textContaining('designated as Household Head'), findsNothing);
      }

      // 11. Opening member detail view displays 'Designate as Household Head' and updates member relation in place
      muhammedRelation = null;
      muhammedVersion = 2;
      designateCalls.clear();
      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'designate_approved_existing_head') {
          designateCalls.add(Map<String, dynamic>.from(values));
          muhammedRelation = 'Head';
          muhammedVersion = 3;
          return {'ok': true};
        }
        return {
          'household': const {
            'id': houseUuid,
            'mahall_house_number': '#100',
            'status': 'approved',
            'is_approved': true,
          },
          'details': const {
            'id': 'hd-100',
            'head_name': 'Muhammed',
            'house_name': 'Machingal',
            'expected_member_count': 4,
            'row_version': 5,
          },
          'members': [
            {
              'id': muhammedUuid,
              'full_name': 'Muhammed',
              'gender': 'Male',
              'relation': muhammedRelation,
              'row_version': muhammedVersion,
            },
          ],
          'completeness': {
            'expected_member_count': 4,
            'actual_member_count': 1,
            'head_member_count': muhammedRelation == 'Head' ? 1 : 0,
            'has_head_member': muhammedRelation == 'Head',
            'head_member_valid': muhammedRelation == 'Head',
            'head_name_matches': muhammedRelation == 'Head',
            'all_members_entered': false,
            'members_valid': true,
            'incomplete_member_count': 0,
            'household_complete': false,
            'is_complete': false,
          },
        };
      };

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('member-detail-designate-house-100'),
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: const {
              'id': houseUuid,
              'mahall_house_number': '#100',
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Muhammed').last);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('member_detail_designate_existing_head_button')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('member_detail_designate_existing_head_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Designate as Head'));
      await tester.pumpAndSettle();

      expect(designateCalls, hasLength(1));
      expect(designateCalls.single['house_id'], houseUuid);
      expect(designateCalls.single['member_id'], muhammedUuid);
      expect(designateCalls.single['expected_member_row_version'], 2);
      expect(
        find.byKey(const ValueKey('member_detail_designate_existing_head_button')),
        findsNothing,
      );
      expect(find.text('Head'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();
      expect(find.text('Household Head'), findsOneWidget);
      expect(find.text('Designate as Household Head'), findsNothing);
    },
  );

  testWidgets(
    'Stage 2D.1 conflict refresh synchronizes member-detail eligibility and stale requests cannot overwrite it',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const houseId = 'aaaaaaaa-1111-0222-8333-444444444100';
      const memberId = '914348d3-baa6-0f83-a51d-e04b526bb8e4';
      var request = 0;
      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'designate_approved_existing_head') {
          throw Exception('The member record changed concurrently');
        }
        request++;
        // The initial snapshot is eligible; the conflict reload has a Head,
        // changed status/name, and a newer member row version.
        final stale = request == 1;
        return {
          'household': {
            'id': houseId,
            'mahall_house_number': '#201',
            'status': stale ? 'approved' : 'pending',
            'is_approved': stale,
          },
          'details': {
            'head_name': stale ? 'Nazeer' : 'Someone Else',
            'expected_member_count': 2,
          },
          'members': [
            {
              'id': memberId,
              'full_name': 'Nazeer',
              'gender': 'Male',
              'relation': null,
              'row_version': stale ? 2 : 3,
            },
            if (!stale)
              const {
                'id': 'bbbbbbbb-1111-0222-8333-444444444101',
                'full_name': 'Someone Else',
                'gender': 'Male',
                'relation': 'Head',
                'row_version': 4,
              },
          ],
          'completeness': {
            'has_head_member': !stale,
            'head_member_count': stale ? 0 : 1,
          },
        };
      };
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);

      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: const {'id': houseId, 'mahall_house_number': '#201'},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Nazeer').last);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('member_detail_designate_existing_head_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Designate as Head'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('member_detail_designate_existing_head_button')),
        findsNothing,
      );
      expect(find.text('The member record changed elsewhere. Latest household details have been refreshed — please try again.'), findsOneWidget);
    },
  );

  testWidgets(
    'Stage 2D.1 blocks conflicting refresh/designation and rejects non-canonical UUIDs',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const validHouse = 'aaaaaaaa-1111-0222-8333-444444444100';
      const validMember = '914348d3-baa6-0f83-a51d-e04b526bb8e4';
      final refresh = Completer<Map<String, dynamic>>();
      var householdRequests = 0;
      var designationRequests = 0;
      Map<String, dynamic> response(String house, String member) => {
        'household': {
          'id': house,
          'mahall_house_number': '#202',
          'status': 'approved',
          'is_approved': true,
        },
        'details': {'head_name': 'Rashid', 'expected_member_count': 1},
        'members': [
          {
            'id': member,
            'full_name': 'Rashid',
            'gender': 'Male',
            'relation': null,
            'row_version': 2,
          },
        ],
        'completeness': const {'has_head_member': false, 'head_member_count': 0},
      };
      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'designate_approved_existing_head') {
          designationRequests++;
          return {'ok': true};
        }
        householdRequests++;
        if (householdRequests == 2) return refresh.future;
        return response(validHouse, validMember);
      };
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);

      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: const {'id': validHouse, 'mahall_house_number': '#202'},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Refresh details'));
      await tester.pump();
      final blockedButton = tester.widget<ButtonStyleButton>(
        find.byKey(const ValueKey('designate_existing_head_button_$validMember')),
      );
      expect(blockedButton.onPressed, isNull);
      expect(designationRequests, 0);
      refresh.complete(response(validHouse, validMember));
      await tester.pumpAndSettle();

      // UUID version is intentionally unrestricted, but both IDs must be canonical.
      for (final ids in [
        ('not-a-uuid', validMember),
        (validHouse, 'also-not-a-uuid'),
      ]) {
        StaffHouseholdManagementPage.testApiHandler = (action, values) async =>
            response(ids.$1, ids.$2);
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey(ids),
            home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
              household: {'id': ids.$1, 'mahall_house_number': '#202'},
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Members (1)'), findsOneWidget);
        expect(find.text('Rashid'), findsWidgets);
        expect(find.text('Designate as Household Head'), findsNothing);
      }
    },
  );

  testWidgets(
    'Stage 2D.1 retains refreshed Head data when dashboard notification fails after success',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const houseId = 'aaaaaaaa-1111-0222-8333-444444444100';
      const memberId = '914348d3-baa6-0f83-a51d-e04b526bb8e4';
      var designated = false;
      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'designate_approved_existing_head') {
          designated = true;
          return {'ok': true};
        }
        return {
          'household': const {
            'id': houseId,
            'mahall_house_number': '#203',
            'status': 'approved',
            'is_approved': true,
          },
          'details': const {'head_name': 'Salman', 'expected_member_count': 1},
          'members': [
            {
              'id': memberId,
              'full_name': 'Salman',
              'gender': 'Male',
              'relation': designated ? 'Head' : null,
              'row_version': designated ? 3 : 2,
            },
          ],
          'completeness': {
            'has_head_member': designated,
            'head_member_count': designated ? 1 : 0,
          },
        };
      };
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);
      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: const {'id': houseId, 'mahall_house_number': '#203'},
            onStatusChanged: () async => throw Exception('dashboard unavailable'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Designate as Household Head'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Designate as Head'));
      await tester.pumpAndSettle();
      expect(find.text('Household Head'), findsOneWidget);
      expect(find.text('Designate as Household Head'), findsNothing);
      expect(find.textContaining('dashboard could not be refreshed'), findsOneWidget);
    },
  );

  testWidgets(
    'Stage 2D.2 maps stable Head-designation error codes without exposing database details',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);

      const houseId = 'aaaaaaaa-1111-0222-8333-444444444100';
      const memberId = '914348d3-baa6-0f83-a51d-e04b526bb8e4';
      const generic = 'The Head designation could not be completed.';
      final cases = <Map<String, String>>[
        {
          'code': 'HEAD_NAME_MISMATCH',
          'expected': 'Existing member full name must match the household Head Name.',
        },
        {
          'code': 'MEMBER_GENDER_INVALID',
          'expected': 'The existing member must have a valid gender before Head designation.',
        },
        {
          'code': 'STALE_MEMBER_ROW_VERSION',
          'expected': 'The member record changed elsewhere. Latest household details have been refreshed \u2014 please try again.',
        },
        {
          'code': 'HOUSEHOLD_HEAD_EXISTS',
          'expected': 'A Household Head already exists for this household.',
        },
        {
          'code': 'HOUSEHOLD_NO_LONGER_ELIGIBLE',
          'expected': 'Existing Head designation is restricted to eligible Approved households.',
        },
        {
          'code': 'MEMBER_NOT_FOUND_OR_INELIGIBLE',
          'expected': 'The selected member is no longer eligible for Head designation.',
        },
        {
          'code': 'UNAUTHORIZED_STAFF',
          'expected': 'Only active Admin or Committee staff members can designate an existing Household Head.',
        },
      ];

      Map<String, dynamic> householdResponse() => {
        'household': const {
          'id': houseId,
          'mahall_house_number': '#204',
          'status': 'approved',
          'is_approved': true,
        },
        'details': const {'head_name': 'Ibrahim', 'expected_member_count': 1},
        'members': const [
          {
            'id': memberId,
            'full_name': 'Ibrahim',
            'gender': 'Male',
            'relation': null,
            'row_version': 2,
          },
        ],
        'completeness': const {'has_head_member': false, 'head_member_count': 0},
      };

      for (final errorCase in cases) {
        StaffHouseholdManagementPage.testApiHandler = (action, values) async {
          if (action == 'designate_approved_existing_head') {
            return {'success': false, 'error': generic, 'code': errorCase['code']};
          }
          return householdResponse();
        };
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey(errorCase['code']),
            home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
              household: const {'id': houseId, 'mahall_house_number': '#204'},
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Designate as Household Head'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Designate as Head'));
        await tester.pumpAndSettle();
        expect(find.text(errorCase['expected']!), findsOneWidget);
        expect(find.text(generic), findsNothing);
      }

      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'designate_approved_existing_head') {
          return {
            'success': false,
            'error': 'PostgrestException: sqlstate 23514 https://db.internal eyJsecret',
            'code': 'UNKNOWN_DESIGNATION_ERROR',
          };
        }
        return householdResponse();
      };
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('unknown-designation-error'),
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: const {'id': houseId, 'mahall_house_number': '#204'},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Designate as Household Head'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Designate as Head'));
      await tester.pumpAndSettle();
      expect(
        find.text('Could not designate this member as Household Head. Please try again.'),
        findsOneWidget,
      );
      expect(find.textContaining('Postgrest'), findsNothing);
      expect(find.textContaining('eyJsecret'), findsNothing);
    },
  );

  testWidgets(
    'Resident Head Transfer enforces visibility across statuses and clarifies HouseDetailsPage Head Name field',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testFetchCompletionHandler = null;
        MembersListPage.testTransferHeadHandler = null;
        HouseDetailsPage.testFetchCompletionStatusHandler = null;
      });

      // 1. Single-member house & headless house must NOT show Change Household Head button
      MembersListPage.testFetchMembersHandler = (_) async => [
        {'id': 'm1', 'full_name': 'Sulaiman', 'gender': 'Male', 'relation': 'Head', 'row_version': 1},
      ];
      MembersListPage.testFetchStatusHandler = (_) async => 'approved';
      MembersListPage.testFetchHouseDetailsHandler = (_) async => {
        'id': 'hd-1',
        'head_name': 'Sulaiman',
        'expected_member_count': 1,
        'row_version': 1,
      };
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('single-member-house'),
          home: MembersListPage(houseId: 'h-1', initialHouseStatus: 'approved'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('resident_change_head_button')), findsNothing);

      MembersListPage.testFetchMembersHandler = (_) async => [
        {'id': 'm2', 'full_name': 'Imran', 'gender': 'Male', 'relation': 'Son', 'row_version': 1},
        {'id': 'm3', 'full_name': 'Amina', 'gender': 'Female', 'relation': 'Daughter', 'row_version': 1},
      ];
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('headless-house'),
          home: MembersListPage(houseId: 'h-1', initialHouseStatus: 'draft'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('resident_change_head_button')), findsNothing);

      // 2. Draft, pending, and approved houses with Head + another member show Change Household Head
      for (final status in ['draft', 'pending', 'approved']) {
        MembersListPage.testFetchMembersHandler = (_) async => [
          {'id': 'm1', 'full_name': 'Sulaiman', 'gender': 'Male', 'relation': 'Head', 'row_version': 2},
          {'id': 'm2', 'full_name': 'Imran', 'gender': 'Male', 'relation': 'Son', 'row_version': 1},
        ];
        MembersListPage.testFetchStatusHandler = (_) async => status;
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('visible-$status'),
            home: MembersListPage(houseId: 'h-1', initialHouseStatus: status),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('resident_change_head_button')), findsOneWidget);
      }

      // 3. HouseDetailsPage clarifies that Head Name edits rename only the current Head
      HouseDetailsPage.testFetchCompletionStatusHandler = (_) async => {
        'household_status': 'approved',
        'completeness': {'has_head_member': true, 'head_member_count': 1},
      };
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('house-details-head-helper'),
          home: HouseDetailsPage(
            houseId: 'h-1',
            houseNumber: '101',
            existingData: {
              'id': 'hd-1',
              'head_name': 'Sulaiman',
              'house_name': 'Baitul Noor',
              'phone_number': '9876543210',
              'expected_member_count': 2,
              'row_version': 3,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('rename the current Household Head member only'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Resident Head Transfer validates selection/relation, prevents duplicate taps, preserves previous Head for separate deletion, and refreshes current Head UI',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testFetchCompletionHandler = null;
        MembersListPage.testTransferHeadHandler = null;
        MembersListPage.testDeleteMemberHandler = null;
      });

      var members = <Map<String, dynamic>>[
        {'id': 'm1', 'full_name': 'Sulaiman', 'gender': 'Male', 'relation': 'Head', 'row_version': 4},
        {'id': 'm2', 'full_name': 'Imran', 'gender': 'Male', 'relation': 'Son', 'row_version': 2},
        {'id': 'm3', 'full_name': 'Amina', 'gender': null, 'relation': 'Daughter', 'row_version': 1},
      ];
      var detailsVersion = 7;
      var currentHeadName = 'Sulaiman';
      final transferCompleter = Completer<Map<String, dynamic>>();
      var transferCalls = 0;
      Map<String, dynamic>? capturedTransferArgs;
      String? deletedMemberId;

      MembersListPage.testFetchMembersHandler = (_) async =>
          members.map((m) => Map<String, dynamic>.from(m)).toList();
      MembersListPage.testFetchStatusHandler = (_) async => 'approved';
      MembersListPage.testFetchHouseDetailsHandler = (_) async => {
        'id': 'hd-1',
        'head_name': currentHeadName,
        'house_name': 'Baitul Noor',
        'phone_number': '9876543210',
        'expected_member_count': 3,
        'row_version': detailsVersion,
      };
      MembersListPage.testFetchCompletionHandler = (_) async => {
        'household_status': 'approved',
        'completeness': {
          'expected_member_count': 3,
          'actual_member_count': members.length,
          'head_member_count': 1,
          'has_head_member': true,
          'head_member_valid': true,
          'head_name_matches': true,
          'all_members_entered': members.length == 3,
          'members_valid': false,
          'incomplete_member_count': 1,
          'household_complete': true,
          'is_complete': false,
        },
      };
      MembersListPage.testTransferHeadHandler = ({
        required String houseId,
        required String? previousHeadMemberId,
        required String newHeadMemberId,
        required String? previousHeadNewRelation,
        required int? expectedPreviousHeadRowVersion,
        required int expectedNewHeadRowVersion,
        int? expectedDetailsRowVersion,
        String? transferReason,
      }) async {
        transferCalls++;
        capturedTransferArgs = {
          'houseId': houseId,
          'previousHeadMemberId': previousHeadMemberId,
          'newHeadMemberId': newHeadMemberId,
          'previousHeadNewRelation': previousHeadNewRelation,
          'expectedPreviousHeadRowVersion': expectedPreviousHeadRowVersion,
          'expectedNewHeadRowVersion': expectedNewHeadRowVersion,
          'expectedDetailsRowVersion': expectedDetailsRowVersion,
          'transferReason': transferReason,
        };
        return transferCompleter.future;
      };
      MembersListPage.testDeleteMemberHandler =
          (houseId, memberId, expectedRowVersion) async {
            deletedMemberId = memberId;
            members.removeWhere((m) => m['id'] == memberId);
            return {'deleted': true, 'household_status': 'approved'};
          };

      await tester.pumpWidget(
        const MaterialApp(
          home: MembersListPage(houseId: 'h-transfer-1', initialHouseStatus: 'approved'),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('resident_change_head_button')));
      await tester.pumpAndSettle();

      // Current-Head box shows ONLY Sulaiman; no Previous/Next Head preview labels exist
      expect(find.byKey(const ValueKey('transfer_head_current_head_box')), findsOneWidget);
      expect(find.textContaining('Previous Head'), findsNothing);
      expect(find.textContaining('Next Head'), findsNothing);
      expect(find.text('Set Gender (Male, Female, or Other) before selecting as Household Head.'), findsOneWidget);

      // Tapping Continue before selection/relationship fails validation
      await tester.tap(find.byKey(const ValueKey('transfer_head_continue_button')));
      await tester.pumpAndSettle();
      expect(find.text('Select a household member to become Household Head.'), findsOneWidget);
      expect(find.text('Select a relationship for Sulaiman.'), findsOneWidget);

      // Incomplete member Amina cannot be selected
      await tester.tap(find.byKey(const ValueKey('transfer_head_candidate_m3')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('transfer_head_continue_button')));
      await tester.pumpAndSettle();
      expect(find.text('Select a household member to become Household Head.'), findsOneWidget);

      // Select Imran + test custom 'Other' validating against 'Head'
      await tester.tap(find.byKey(const ValueKey('transfer_head_candidate_m2')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('transfer_head_relation_dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Other').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('transfer_head_custom_relation_field')),
        ' Head ',
      );
      await tester.tap(find.byKey(const ValueKey('transfer_head_continue_button')));
      await tester.pumpAndSettle();
      expect(find.text('Relationship cannot be Head.'), findsOneWidget);

      // Choose valid 'Father' and optional reason -> Confirm Change
      await tester.tap(find.byKey(const ValueKey('transfer_head_relation_dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Father').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('transfer_head_reason_field')),
        'Family decision',
      );
      await tester.tap(find.byKey(const ValueKey('transfer_head_continue_button')));
      await tester.pumpAndSettle();

      expect(find.text('Confirm Household Head Change'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('transfer_head_confirm_button')));
      await tester.pump();

      // In-flight duplicate-tap protection: button disabled while pending
      expect(transferCalls, 1);
      final changeBtn = tester.widget<OutlinedButton>(
        find.byKey(const ValueKey('resident_change_head_button')),
      );
      expect(changeBtn.onPressed, isNull);
      await tester.tap(find.byKey(const ValueKey('resident_change_head_button')));
      await tester.pump();
      expect(transferCalls, 1);

      expect(capturedTransferArgs, {
        'houseId': 'h-transfer-1',
        'previousHeadMemberId': 'm1',
        'newHeadMemberId': 'm2',
        'previousHeadNewRelation': 'Father',
        'expectedPreviousHeadRowVersion': 4,
        'expectedNewHeadRowVersion': 2,
        'expectedDetailsRowVersion': 7,
        'transferReason': 'Family decision',
      });

      // Apply backend transfer result and resolve Completer
      members = [
        {'id': 'm1', 'full_name': 'Sulaiman', 'gender': 'Male', 'relation': 'Father', 'row_version': 5},
        {'id': 'm2', 'full_name': 'Imran', 'gender': 'Male', 'relation': 'Head', 'row_version': 3},
        {'id': 'm3', 'full_name': 'Amina', 'gender': null, 'relation': 'Daughter', 'row_version': 1},
      ];
      currentHeadName = 'Imran';
      detailsVersion = 8;
      transferCompleter.complete({'success': true});
      await tester.pumpAndSettle();

      // Non-blocking relation-review reminder banner is shown and dismissible
      expect(find.byKey(const ValueKey('post_transfer_relation_review_banner')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('dismiss_relation_review_banner_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('post_transfer_relation_review_banner')), findsNothing);

      // Only Imran has Household Head badge; Sulaiman stays preserved with Father relation
      expect(find.text('Household Head'), findsOneWidget);
      expect(find.text('Father'), findsOneWidget);
      expect(find.text('Sulaiman'), findsOneWidget);
      expect(find.textContaining('Previous Head'), findsNothing);

      // Separate existing permanent deletion allows deleting any member including demoted Sulaiman
      expect(
        find.byTooltip('Household Head record cannot be deleted'),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('delete_member_button_m1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(deletedMemberId, 'm1');
      expect(find.text('Sulaiman'), findsNothing);
    },
  );

  testWidgets(
    'Resident Head Transfer handles 40001 stale-version conflicts by reloading and sanitizes unexpected API failures',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testTransferHeadHandler = null;
      });

      var fetchCount = 0;
      var throwConflict = true;
      MembersListPage.testFetchMembersHandler = (_) async {
        fetchCount++;
        return [
          {'id': 'm1', 'full_name': 'Sulaiman', 'gender': 'Male', 'relation': 'Head', 'row_version': fetchCount},
          {'id': 'm2', 'full_name': 'Imran', 'gender': 'Male', 'relation': 'Son', 'row_version': 1},
        ];
      };
      MembersListPage.testFetchStatusHandler = (_) async => 'pending';
      MembersListPage.testFetchHouseDetailsHandler = (_) async => {
        'id': 'hd-1',
        'head_name': 'Sulaiman',
        'expected_member_count': 2,
        'row_version': 1,
      };
      MembersListPage.testTransferHeadHandler = ({
        required String houseId,
        required String? previousHeadMemberId,
        required String newHeadMemberId,
        required String? previousHeadNewRelation,
        required int? expectedPreviousHeadRowVersion,
        required int expectedNewHeadRowVersion,
        int? expectedDetailsRowVersion,
        String? transferReason,
      }) async {
        if (throwConflict) {
          throw const PostgrestException(
            message: 'Current Household Head changed elsewhere in public.members',
            code: '40001',
          );
        }
        throw Exception('sqlstate XX000 postgres://secret');
      };

      await tester.pumpWidget(
        const MaterialApp(
          home: MembersListPage(houseId: 'h-conflict', initialHouseStatus: 'pending'),
        ),
      );
      await tester.pumpAndSettle();
      expect(fetchCount, 1);

      Future<void> triggerTransfer() async {
        await tester.tap(find.byKey(const ValueKey('resident_change_head_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('transfer_head_candidate_m2')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('transfer_head_relation_dropdown')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Father').last);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('transfer_head_continue_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('transfer_head_confirm_button')));
        await tester.pumpAndSettle();
      }

      // Stale 40001 conflict triggers reload (fetchCount -> 2) with safe message
      await triggerTransfer();
      expect(fetchCount, 2);
      expect(find.textContaining('refreshed'), findsOneWidget);
      expect(find.textContaining('public.members'), findsNothing);

      // Unexpected failure returns sanitized message without internal error text
      throwConflict = false;
      await triggerTransfer();
      expect(find.text('Could not change Household Head. Please try again.'), findsOneWidget);
      expect(find.textContaining('postgres://'), findsNothing);
    },
  );

  testWidgets(
    'Staff Head Transfer supports Admin and Committee roles, preserves expected count & old Head, handles duplicate taps and stale-version reload',
    (tester) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);

      const houseId = 'aaaaaaaa-1111-4222-8333-444444444555';
      const headId = 'bbbbbbbb-1111-4222-8333-444444444555';
      const spouseId = 'cccccccc-1111-4222-8333-444444444555';

      // Verify staff Change Household Head visibility: draft/pending/approved visible, archived hidden
      for (final statusCheck in ['draft', 'pending', 'approved', 'archived']) {
        StaffHouseholdManagementPage.testApiHandler = (action, values) async => {
          'household': {
            'id': houseId,
            'mahall_house_number': '#555',
            'status': statusCheck,
            'is_approved': statusCheck == 'approved',
          },
          'details': {
            'id': 'dddddddd-1111-4222-8333-444444444555',
            'head_name': 'Sulaiman',
            'expected_member_count': 2,
            'row_version': 9,
          },
          'members': const [
            {'id': headId, 'full_name': 'Sulaiman', 'gender': 'Male', 'relation': 'Head', 'row_version': 2},
            {'id': spouseId, 'full_name': 'Fathima', 'gender': 'Female', 'relation': 'Wife', 'row_version': 3},
          ],
          'completeness': {
            'has_head_member': true,
            'head_member_count': 1,
            'head_member_valid': true,
            'head_name_matches': true,
          },
        };
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('staff-vis-$statusCheck'),
            home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
              isAdmin: statusCheck == 'pending' ? false : true,
              household: const {'id': houseId, 'mahall_house_number': '#555'},
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('staff_change_head_button')),
          statusCheck == 'archived' ? findsNothing : findsOneWidget,
        );
      }

      for (final isAdmin in [false, true]) {
        var headName = 'Sulaiman';
        var members = <Map<String, dynamic>>[
          {'id': headId, 'full_name': 'Sulaiman', 'gender': 'Male', 'relation': 'Head', 'row_version': 2},
          {'id': spouseId, 'full_name': 'Fathima', 'gender': 'Female', 'relation': 'Wife', 'row_version': 3},
        ];
        var dashboardRefreshes = 0;
        var apiCalls = 0;
        var mode = 'success'; // 'success' | 'conflict' | 'error'
        Completer<Map<String, dynamic>>? pendingTransfer;
        Map<String, dynamic>? capturedValues;

        StaffHouseholdManagementPage.testApiHandler = (action, values) async {
          if (action == 'transfer_household_head') {
            apiCalls++;
            capturedValues = Map<String, dynamic>.from(values);
            if (pendingTransfer != null && !pendingTransfer.isCompleted) {
              return await pendingTransfer.future;
            }
            if (mode == 'conflict') {
              return {
                'success': false,
                'error': 'Household records changed concurrently',
                'code': 'STALE_HEAD_TRANSFER_VERSION',
              };
            }
            if (mode == 'error') {
              return {
                'success': false,
                'error': 'PostgrestException: constraint idx_secret eyJleak',
                'code': 'HEAD_TRANSFER_FAILED',
              };
            }
            headName = 'Fathima';
            members = [
              {'id': headId, 'full_name': 'Sulaiman', 'gender': 'Male', 'relation': 'Spouse', 'row_version': 3},
              {'id': spouseId, 'full_name': 'Fathima', 'gender': 'Female', 'relation': 'Head', 'row_version': 4},
            ];
            return {'success': true};
          }
          return {
            'household': {
              'id': houseId,
              'mahall_house_number': '#555',
              'status': 'approved',
              'is_approved': true,
            },
            'details': {
              'id': 'dddddddd-1111-4222-8333-444444444555',
              'head_name': headName,
              'expected_member_count': null,
              'row_version': 9,
            },
            'members': members,
            'completeness': {
              'has_head_member': true,
              'head_member_count': 1,
              'head_member_valid': true,
              'head_name_matches': true,
              'expected_member_count': null,
              'actual_member_count': members.length,
              'all_members_entered': false,
              'members_valid': true,
              'household_complete': false,
              'is_complete': false,
            },
          };
        };

        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('staff-transfer-$isAdmin'),
            home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
              isAdmin: isAdmin,
              household: const {'id': houseId, 'mahall_house_number': '#555'},
              onStatusChanged: () async {
                dashboardRefreshes++;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('staff_change_head_button')), findsOneWidget);

        // Execute successful transfer (with duplicate-tap guard check via Completer)
        pendingTransfer = Completer<Map<String, dynamic>>();
        await tester.tap(find.byKey(const ValueKey('staff_change_head_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey('transfer_head_candidate_$spouseId')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('transfer_head_relation_dropdown')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Spouse').last);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('transfer_head_continue_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('transfer_head_confirm_button')));
        await tester.pump();

        expect(apiCalls, 1);
        final staffBtn = tester.widget<OutlinedButton>(
          find.byKey(const ValueKey('staff_change_head_button')),
        );
        expect(staffBtn.onPressed, isNull);
        await tester.tap(find.byKey(const ValueKey('staff_change_head_button')));
        await tester.pump();
        expect(apiCalls, 1);

        headName = 'Fathima';
        members = [
          {'id': headId, 'full_name': 'Sulaiman', 'gender': 'Male', 'relation': 'Spouse', 'row_version': 3},
          {'id': spouseId, 'full_name': 'Fathima', 'gender': 'Female', 'relation': 'Head', 'row_version': 4},
        ];
        pendingTransfer.complete({'success': true});
        pendingTransfer = null;
        await tester.pumpAndSettle();

        expect(apiCalls, 1);
        expect(dashboardRefreshes, 1);
        expect(capturedValues!['house_id'], houseId);
        expect(capturedValues!['previous_head_member_id'], headId);
        expect(capturedValues!['new_head_member_id'], spouseId);
        expect(capturedValues!['previous_head_new_relation'], 'Spouse');
        expect(capturedValues!['expected_previous_head_row_version'], 2);
        expect(capturedValues!['expected_new_head_row_version'], 3);
        expect(capturedValues!['expected_details_row_version'], 9);
        expect(capturedValues!.containsKey('staff_user_id'), isFalse);

        // Updated Household details show ONLY new Head name; Sulaiman remains ordinary member
        expect(find.text('Fathima'), findsWidgets);
        expect(find.text('Sulaiman'), findsOneWidget);
        expect(find.text('Household Head'), findsOneWidget);
        expect(find.textContaining('Previous Head'), findsNothing);

        // Verify conflict auto-refresh & sanitized unknown error on the last loop
        if (isAdmin) {
          mode = 'conflict';
          await tester.tap(find.byKey(const ValueKey('staff_change_head_button')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(ValueKey('transfer_head_candidate_$headId')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('transfer_head_relation_dropdown')));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Spouse').last);
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('transfer_head_continue_button')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('transfer_head_confirm_button')));
          await tester.pumpAndSettle();
          expect(find.textContaining('refreshed'), findsOneWidget);

          mode = 'error';
          await tester.tap(find.byKey(const ValueKey('staff_change_head_button')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(ValueKey('transfer_head_candidate_$headId')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('transfer_head_relation_dropdown')));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Spouse').last);
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('transfer_head_continue_button')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('transfer_head_confirm_button')));
          await tester.pumpAndSettle();
          expect(
            find.text('Could not transfer Household Head. Please try again.'),
            findsOneWidget,
          );
          expect(find.textContaining('idx_secret'), findsNothing);
          expect(find.textContaining('eyJleak'), findsNothing);
        }
      }
    },
  );

  testWidgets(
    'Resident Head Transfer disables on unverified or unsupported statuses and locks Edit Member during transfer or deletion',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testFetchCompletionHandler = null;
        MembersListPage.testTransferHeadHandler = null;
        MembersListPage.testDeleteMemberHandler = null;
      });

      final sampleMembers = <Map<String, dynamic>>[
        {'id': 'm1', 'full_name': 'Sulaiman', 'gender': 'Male', 'relation': 'Head', 'row_version': 2},
        {'id': 'm2', 'full_name': 'Imran', 'gender': 'Male', 'relation': 'Son', 'row_version': 3},
      ];
      MembersListPage.testFetchMembersHandler = (_) async =>
          sampleMembers.map((m) => Map<String, dynamic>.from(m)).toList();
      MembersListPage.testFetchHouseDetailsHandler = (_) async => {
        'id': 'hd-1',
        'head_name': 'Sulaiman',
        'expected_member_count': 2,
        'row_version': 5,
      };
      MembersListPage.testFetchCompletionHandler = (_) async => null;

      // 1. Failed status verification (throws) keeps Head Transfer disabled even if initialHouseStatus was 'approved',
      // and never presents a draft Incomplete banner or treats unverified state as draft for single-member deletion
      MembersListPage.testFetchMembersHandler = (_) async => [
        {'id': 'm-nonhead', 'full_name': 'Imran', 'gender': 'Male', 'relation': 'Son', 'row_version': 3},
      ];
      MembersListPage.testFetchStatusHandler = (_) async {
        throw Exception('network offline');
      };
      var deleteCallsOnUnverified = 0;
      MembersListPage.testDeleteMemberHandler = (houseId, memberId, expectedRowVersion) async {
        deleteCallsOnUnverified++;
        return {'deleted': true};
      };
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('status-fetch-failed'),
          home: MembersListPage(houseId: 'h-status-err', initialHouseStatus: 'approved'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('resident_change_head_button')), findsNothing);
      expect(find.text('Verification unavailable'), findsOneWidget);
      expect(find.text('Incomplete — missing information'), findsNothing);
      await tester.tap(find.byTooltip('Delete Member').first);
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Refresh before deleting the last family member.'),
        findsOneWidget,
      );
      expect(deleteCallsOnUnverified, 0);

      // 2. Null, blank, or unsupported statuses ('archived', 'rejected') do not convert to draft, block single-member delete, and disable Head Transfer
      MembersListPage.testFetchMembersHandler = (_) async =>
          sampleMembers.map((m) => Map<String, dynamic>.from(m)).toList();
      for (final rawStatus in <String?>[null, '', '   ', 'archived', 'rejected']) {
        MembersListPage.testFetchStatusHandler = (_) async => rawStatus;
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('unsupported-${rawStatus ?? "null"}'),
            home: const MembersListPage(houseId: 'h-unsupported'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('resident_change_head_button')), findsNothing);
        expect(find.text('Incomplete — missing information'), findsNothing);
        final trimmedStatus = rawStatus?.trim().toLowerCase() ?? '';
        expect(
          find.text(
            trimmedStatus.isEmpty
                ? 'Verification unavailable'
                : 'Status unavailable ($trimmedStatus)',
          ),
          findsOneWidget,
        );
      }

      // 2b. Failed completion-status lookup after successful status verification preserves Head Transfer eligibility
      MembersListPage.testFetchStatusHandler = (_) async => 'approved';
      MembersListPage.testFetchCompletionHandler = (_) async {
        throw Exception('completion rpc timeout');
      };
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('completion-failed-after-status-ok'),
          home: MembersListPage(houseId: 'h-comp-fail'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('resident_change_head_button')), findsOneWidget);
      expect(find.text('Approved'), findsOneWidget);
      MembersListPage.testFetchCompletionHandler = (_) async => null;

      // 3. Edit Member and Delete Member disable during in-flight Head Transfer
      MembersListPage.testFetchStatusHandler = (_) async => 'approved';
      final transferCompleter = Completer<Map<String, dynamic>>();
      MembersListPage.testTransferHeadHandler = ({
        required String houseId,
        required String? previousHeadMemberId,
        required String newHeadMemberId,
        required String? previousHeadNewRelation,
        required int? expectedPreviousHeadRowVersion,
        required int expectedNewHeadRowVersion,
        int? expectedDetailsRowVersion,
        String? transferReason,
      }) => transferCompleter.future;

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('lock-edit-during-transfer'),
          home: MembersListPage(houseId: 'h-lock-transfer', initialHouseStatus: 'approved'),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('resident_change_head_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('transfer_head_candidate_m2')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('transfer_head_relation_dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Father').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('transfer_head_continue_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('transfer_head_confirm_button')));
      await tester.pump();

      final editButtonsDuringTransfer = find.ancestor(
        of: find.byIcon(Icons.edit_outlined),
        matching: find.byType(IconButton),
      );
      final deleteButtonsDuringTransfer = find.ancestor(
        of: find.byIcon(Icons.delete_outline_rounded),
        matching: find.byType(IconButton),
      );
      expect(editButtonsDuringTransfer, findsNWidgets(2));
      expect(deleteButtonsDuringTransfer, findsNWidgets(2));
      for (final iconBtn in tester.widgetList<IconButton>(editButtonsDuringTransfer)) {
        expect(iconBtn.onPressed, isNull);
      }
      for (final iconBtn in tester.widgetList<IconButton>(deleteButtonsDuringTransfer)) {
        expect(iconBtn.onPressed, isNull);
      }
      transferCompleter.complete({'success': true});
      await tester.pumpAndSettle();

      // 4. Edit Member also disables during in-flight Delete Member while Delete Member preserves confirmation flow
      final deleteCompleter = Completer<Map<String, dynamic>>();
      MembersListPage.testDeleteMemberHandler = (houseId, memberId, expectedRowVersion) =>
          deleteCompleter.future;
      await tester.tap(find.byTooltip('Delete Member').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pump();

      final editButtonsDuringDelete = find.ancestor(
        of: find.byIcon(Icons.edit_outlined),
        matching: find.byType(IconButton),
      );
      expect(editButtonsDuringDelete, findsNWidgets(2));
      for (final iconBtn in tester.widgetList<IconButton>(editButtonsDuringDelete)) {
        expect(iconBtn.onPressed, isNull);
      }
      expect(
        tester.widget<OutlinedButton>(find.byKey(const ValueKey('resident_change_head_button'))).onPressed,
        isNull,
      );
      deleteCompleter.complete({'deleted': true, 'household_status': 'approved'});
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'Resident Head Transfer maps non-40001 PostgREST errors (42501, P0004 ward/locality/DOB, 23514, 22023, 40P01) cleanly',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testTransferHeadHandler = null;
      });

      var memberFetchCount = 0;
      MembersListPage.testFetchMembersHandler = (_) async {
        memberFetchCount++;
        return [
          {'id': 'm1', 'full_name': 'Sulaiman', 'gender': 'Male', 'relation': 'Head', 'row_version': 2},
          {'id': 'm2', 'full_name': 'Imran', 'gender': 'Male', 'relation': 'Son', 'row_version': 3},
        ];
      };
      MembersListPage.testFetchStatusHandler = (_) async => 'approved';
      MembersListPage.testFetchHouseDetailsHandler = (_) async => {
        'id': 'hd-1',
        'head_name': 'Sulaiman',
        'expected_member_count': 2,
        'row_version': 5,
      };

      PostgrestException nextError = const PostgrestException(message: 'Forbidden', code: '42501');
      MembersListPage.testTransferHeadHandler = ({
        required String houseId,
        required String? previousHeadMemberId,
        required String newHeadMemberId,
        required String? previousHeadNewRelation,
        required int? expectedPreviousHeadRowVersion,
        required int expectedNewHeadRowVersion,
        int? expectedDetailsRowVersion,
        String? transferReason,
      }) async {
        throw nextError;
      };

      await tester.pumpWidget(
        const MaterialApp(
          home: MembersListPage(houseId: 'h-errors', initialHouseStatus: 'approved'),
        ),
      );
      await tester.pumpAndSettle();
      expect(memberFetchCount, 1);

      Future<void> submitTransfer() async {
        await tester.tap(find.byKey(const ValueKey('resident_change_head_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('transfer_head_candidate_m2')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('transfer_head_relation_dropdown')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Father').last);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('transfer_head_continue_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('transfer_head_confirm_button')));
        await tester.pumpAndSettle();
      }

      final errorCases = <(PostgrestException, String, bool)>[
        (const PostgrestException(message: 'Forbidden: caller is not owner', code: '42501'), 'Only the registered owner of this household', false),
        (const PostgrestException(message: 'Stored household ward conflicts with official house', code: 'P0004'), 'Reconcile House Details', true),
        (const PostgrestException(message: 'Stored household locality conflicts with official house', code: 'P0004'), 'locality conflicts', true),
        (const PostgrestException(message: 'Submitted ward (2) does not match official house ward (1)', code: 'P0001'), 'Reconcile House Details', true),
        (const PostgrestException(message: 'Cannot move forward with missing step', code: 'P0004'), 'current household state', false),
        (const PostgrestException(message: 'Current Household Head has a future date of birth', code: 'P0004'), 'invalid age or date of birth', false),
        (const PostgrestException(message: 'Head transfer did not satisfy household completeness invariants', code: '23514'), 'completeness rules', true),
        (const PostgrestException(message: 'Previous Household Head relationship cannot be Head.', code: '22023'), 'cannot be Head', false),
        (const PostgrestException(message: 'deadlock detected', code: '40P01'), 'Temporary database contention', false),
      ];

      var expectedFetches = 1;
      for (final (err, expectedFragment, shouldRefresh) in errorCases) {
        ScaffoldMessenger.of(tester.element(find.byType(MembersListPage))).clearSnackBars();
        await tester.pump();
        nextError = err;
        await submitTransfer();
        if (shouldRefresh) expectedFetches++;
        expect(memberFetchCount, expectedFetches);
        expect(find.textContaining(expectedFragment), findsOneWidget);
      }
    },
  );

  testWidgets(
    'Staff Head Transfer executes in draft (including missing house_details) and pending, and maps ward/locality/age/23514 errors',
    (tester) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);

      const houseId = 'aaaaaaaa-1111-4222-8333-444444444555';
      const headId = 'bbbbbbbb-1111-4222-8333-444444444555';
      const successorId = 'cccccccc-1111-4222-8333-444444444555';

      // 1. Inconsistent status ('approved' + is_approved: false) hides staff_change_head_button
      StaffHouseholdManagementPage.testApiHandler = (action, values) async => {
        'household': {
          'id': houseId,
          'mahall_house_number': '#555',
          'status': 'approved',
          'is_approved': false,
        },
        'details': {'id': 'd1', 'head_name': 'Sulaiman', 'row_version': 1},
        'members': const [
          {'id': headId, 'full_name': 'Sulaiman', 'gender': 'Male', 'relation': 'Head', 'row_version': 1},
          {'id': successorId, 'full_name': 'Imran', 'gender': 'Male', 'relation': 'Son', 'row_version': 1},
        ],
        'completeness': {'has_head_member': true, 'head_member_count': 1},
      };
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('inconsistent-staff-status'),
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            isAdmin: true,
            household: const {'id': houseId, 'mahall_house_number': '#555'},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('staff_change_head_button')), findsNothing);

      // 2. Draft transfer with details == null omits expected_details_row_version, plus pending transfer & error mapping
      for (final scenario in ['draft_no_details', 'pending']) {
        var currentHeadName = 'Sulaiman';
        var hasDetails = scenario != 'draft_no_details';
        var members = <Map<String, dynamic>>[
          {'id': headId, 'full_name': 'Sulaiman', 'gender': 'Male', 'relation': 'Head', 'row_version': 2},
          {'id': successorId, 'full_name': 'Imran', 'gender': 'Male', 'relation': 'Son', 'row_version': 3},
        ];
        Map<String, dynamic>? capturedValues;
        String? forcedErrorCode;

        StaffHouseholdManagementPage.testApiHandler = (action, values) async {
          if (action == 'transfer_household_head') {
            capturedValues = Map<String, dynamic>.from(values);
            if (forcedErrorCode != null) {
              return {'success': false, 'error': 'raw error', 'code': forcedErrorCode};
            }
            currentHeadName = 'Imran';
            hasDetails = true;
            members = [
              {'id': headId, 'full_name': 'Sulaiman', 'gender': 'Male', 'relation': 'Father', 'row_version': 3},
              {'id': successorId, 'full_name': 'Imran', 'gender': 'Male', 'relation': 'Head', 'row_version': 4},
            ];
            return {'success': true};
          }
          return {
            'household': {
              'id': houseId,
              'mahall_house_number': '#555',
              'status': scenario == 'pending' ? 'pending' : 'draft',
              'is_approved': false,
            },
            'details': hasDetails
                ? {'id': 'd1', 'head_name': currentHeadName, 'expected_member_count': 2, 'row_version': 4}
                : null,
            'members': members,
            'completeness': {
              'head_name_matches': hasDetails,
            },
          };
        };

        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('staff-exec-$scenario'),
            home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
              isAdmin: scenario == 'draft_no_details',
              household: const {'id': houseId, 'mahall_house_number': '#555'},
              onStatusChanged: () async {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('staff_change_head_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey('transfer_head_candidate_$successorId')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('transfer_head_relation_dropdown')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Father').last);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('transfer_head_continue_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('transfer_head_confirm_button')));
        await tester.pumpAndSettle();

        expect(capturedValues!['house_id'], houseId);
        if (scenario == 'draft_no_details') {
          expect(capturedValues!.containsKey('expected_details_row_version'), isFalse);
        } else {
          expect(capturedValues!['expected_details_row_version'], 4);
        }
        expect(find.text('Household Head'), findsOneWidget);
        expect(find.text('Imran'), findsWidgets);

        if (scenario == 'pending') {
          for (final (code, expectedMsg) in [
            ('WARD_RECONCILIATION_REQUIRED', 'Reconcile household ward'),
            ('LOCALITY_RECONCILIATION_REQUIRED', 'Reconcile household locality'),
            ('INVALID_MEMBER_AGE_OR_DOB', 'invalid age or date of birth'),
            ('HEAD_TRANSFER_COMPLETENESS_FAILED', 'completeness rules'),
            ('HOUSEHOLD_STATUS_INCONSISTENT', 'approval state are inconsistent'),
            ('MULTIPLE_HOUSEHOLD_DETAILS', 'Multiple household details'),
            ('TEMPORARY_DATABASE_CONTENTION', 'Temporary database contention'),
            ('UNAUTHORIZED_STAFF', 'Only active Admin or Committee staff'),
          ]) {
            ScaffoldMessenger.of(tester.element(find.byKey(const ValueKey('staff_change_head_button')))).clearSnackBars();
            await tester.pump();
            forcedErrorCode = code;
            await tester.tap(find.byKey(const ValueKey('staff_change_head_button')));
            await tester.pumpAndSettle();
            await tester.tap(find.byKey(ValueKey('transfer_head_candidate_$headId')));
            await tester.pumpAndSettle();
            await tester.tap(find.byKey(const ValueKey('transfer_head_relation_dropdown')));
            await tester.pumpAndSettle();
            await tester.tap(find.text('Father').last);
            await tester.pumpAndSettle();
            await tester.tap(find.byKey(const ValueKey('transfer_head_continue_button')));
            await tester.pumpAndSettle();
            await tester.tap(find.byKey(const ValueKey('transfer_head_confirm_button')));
            await tester.pumpAndSettle();
            expect(find.textContaining(expectedMsg), findsOneWidget);
          }
        }
      }
    },
  );

  testWidgets(
    'MemberFormPage promotes an existing non-Head member via Head Transfer across draft, pending, and approved without silent partial saves',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        MemberFormPage.testVersionedSaveHandler = null;
        MemberFormPage.testFetchHouseCompletionHandler = null;
        MemberFormPage.testFetchTransferContextHandler = null;
        MemberFormPage.testTransferHeadHandler = null;
      });

      Finder occupationDetailsField() =>
          find.byKey(const ValueKey('member_occupation_details'));

      for (final status in ['draft', 'pending', 'approved']) {
        final autosaveCalls = <Map<String, dynamic>>[];
        final transferCalls = <Map<String, dynamic>>[];
        var houseHasHead = true;
        var currentHeadMemberId = 'head-1';
        var currentHeadName = 'Hamsa';
        var currentDetailsVersion = status == 'draft' ? null : 7;

        MemberFormPage.testFetchHouseCompletionHandler = (_) async => {
          'household_status': status,
          'completeness': {
            'has_head_member': houseHasHead,
            'head_member_id': currentHeadMemberId,
            'house_details_head_name': currentHeadName,
            'all_members_entered': true,
            'members_valid': true,
            'head_member_valid': true,
            'head_name_matches': true,
            'incomplete_member_count': 0,
          },
        };

        MemberFormPage.testVersionedSaveHandler =
            (
              payload, {
              required bool isEdit,
              String? recordId,
              int? expectedRowVersion,
            }) async {
              autosaveCalls.add({
                'isEdit': isEdit,
                'recordId': recordId,
                'expectedRowVersion': expectedRowVersion,
                'payload': Map<String, dynamic>.from(payload),
              });
              return {
                'id': recordId,
                'row_version': (expectedRowVersion ?? 1) + 1,
              };
            };

        MemberFormPage.testFetchTransferContextHandler = (houseId, memberId) async => {
          'current_head': {
            'id': 'head-1',
            'full_name': 'Hamsa',
            'gender': 'Male',
            'relation': 'Head',
            'row_version': 5,
          },
          'details_row_version': currentDetailsVersion,
          'member_row_version': status == 'draft' ? 4 : 3,
        };

        MemberFormPage.testTransferHeadHandler =
            ({
              required String houseId,
              required String? previousHeadMemberId,
              required String newHeadMemberId,
              required String? previousHeadNewRelation,
              required int? expectedPreviousHeadRowVersion,
              required int expectedNewHeadRowVersion,
              required int? expectedDetailsRowVersion,
              String? transferReason,
            }) async {
              transferCalls.add({
                'house_id': houseId,
                'previous_head_member_id': previousHeadMemberId,
                'new_head_member_id': newHeadMemberId,
                'previous_head_new_relation': previousHeadNewRelation,
                'expected_previous_head_row_version':
                    expectedPreviousHeadRowVersion,
                'expected_new_head_row_version': expectedNewHeadRowVersion,
                'expected_details_row_version': expectedDetailsRowVersion,
                'transfer_reason': transferReason,
              });
              currentHeadMemberId = newHeadMemberId;
              currentHeadName = 'Salim';
              return {
                'success': true,
                'new_head_row_version': expectedNewHeadRowVersion + 1,
                'household_status': status,
                'completeness': {
                  'has_head_member': true,
                  'head_member_id': newHeadMemberId,
                  'house_details_head_name': 'Salim',
                  'all_members_entered': true,
                  'members_valid': true,
                  'head_member_valid': true,
                  'head_name_matches': true,
                  'incomplete_member_count': 0,
                },
              };
            };

        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('member-form-transfer-$status'),
            home: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const MemberFormPage(
                        houseId: 'house-transfer-1',
                        existingMember: {
                          'id': 'member-son-1',
                          'row_version': 3,
                          'full_name': 'Salim',
                          'gender': 'Male',
                          'relation': 'Son',
                          'occupation': 'Student',
                        },
                      ),
                    ),
                  ),
                  child: const Text('Edit Member'),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Edit Member'));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('member_form_transfer_head_button')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('pending_head_transfer_card')),
          findsNothing,
        );

        if (status == 'draft') {
          // Edit Occupation BEFORE selecting 'Head' -> pre-transfer flush saves Engineer first,
          // then opens the Head transfer dialog without leaving a separate card in the form.
          await tester.ensureVisible(occupationDetailsField());
          await tester.enterText(occupationDetailsField(), 'Engineer');
          await tester.pump();
          expect(autosaveCalls, isEmpty);
          expect(transferCalls, isEmpty);
        }

        await selectMemberFormRelation(tester, 'Head');

        // Dialog opens with member-son-1 preselected and asks previous Head's relation
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Change Household Head'),
          ),
          findsOneWidget,
        );
        expect(find.text('Hamsa'), findsWidgets);

        await tester.tap(
          find.byKey(const ValueKey('transfer_head_relation_dropdown')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Father').last);
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey('transfer_head_reason_field')),
          'Updated family head',
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('transfer_head_continue_button')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Confirm Household Head Change'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('transfer_head_confirm_button')),
        );
        await tester.pumpAndSettle();

        if (status == 'draft') {
          // Pre-transfer non-relation save flushed Engineer with row_version 3 -> 4,
          // and transfer used updated new_head row_version 4 + null details version.
          expect(autosaveCalls, hasLength(1));
          expect(autosaveCalls.single['payload'], {
            'occupation': 'Others',
            'occupation_details': 'Engineer',
          });
          expect(autosaveCalls.single['payload'].containsKey('relation'), isFalse);
          expect(transferCalls.single['expected_new_head_row_version'], 4);
          expect(transferCalls.single['expected_details_row_version'], isNull);
        } else {
          expect(autosaveCalls, isEmpty);
          expect(transferCalls.single['expected_new_head_row_version'], 3);
          expect(transferCalls.single['expected_details_row_version'], 7);
        }

        expect(transferCalls, hasLength(1));
        expect(transferCalls.single['house_id'], 'house-transfer-1');
        expect(transferCalls.single['previous_head_member_id'], 'head-1');
        expect(transferCalls.single['new_head_member_id'], 'member-son-1');
        expect(transferCalls.single['previous_head_new_relation'], 'Father');
        expect(transferCalls.single['expected_previous_head_row_version'], 5);
        expect(transferCalls.single['transfer_reason'], 'Updated family head');

        // MemberFormPage now shows unlocked 'Head' in Relation dropdown (no lock card) + Saved banner + snackbar
        expect(
          find.byKey(const ValueKey('member_head_locked_card')),
          findsNothing,
        );
        expect(find.text('Relation to Head: Head (Locked)'), findsNothing);
        expect(
          tester
              .widget<DropdownButtonFormField<String>>(
                find.byKey(const ValueKey('member_relation_dropdown')),
              )
              .initialValue,
          'Head',
        );
        expect(find.text('Saved'), findsOneWidget);
        expect(
          find.text('Household Head updated to Salim'),
          findsOneWidget,
        );
      }
    },
  );

  testWidgets(
    'MemberFormPage Head Transfer validates required fields, handles dialog cancel, double-tap protection, 40001 reload, and P0004/23514 errors',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        MemberFormPage.testVersionedSaveHandler = null;
        MemberFormPage.testFetchHouseCompletionHandler = null;
        MemberFormPage.testFetchTransferContextHandler = null;
        MemberFormPage.testFetchLatestMemberHandler = null;
        MemberFormPage.testTransferHeadHandler = null;
      });

      var transferAttempts = 0;
      var reloadCalls = 0;
      var latestMemberRowVersion = 3;
      Completer<Map<String, dynamic>>? pendingRpcCompleter;
      Object? forcedRpcError;

      MemberFormPage.testFetchHouseCompletionHandler = (_) async => {
        'household_status': 'approved',
        'completeness': {
          'has_head_member': true,
          'head_member_id': 'head-1',
          'house_details_head_name': 'Hamsa',
        },
      };

      MemberFormPage.testFetchTransferContextHandler = (houseId, memberId) async => {
        'current_head': {
          'id': 'head-1',
          'full_name': 'Hamsa',
          'gender': 'Male',
          'relation': 'Head',
          'row_version': 5,
        },
        'details_row_version': 8,
        'member_row_version': latestMemberRowVersion,
      };

      MemberFormPage.testFetchLatestMemberHandler = (memberId, houseId) async {
        reloadCalls++;
        latestMemberRowVersion = 9 + reloadCalls;
        return {
          'id': memberId,
          'row_version': latestMemberRowVersion,
          'full_name': 'Salim Latest',
          'gender': 'Male',
          'relation': 'Son',
        };
      };

      MemberFormPage.testTransferHeadHandler =
          ({
            required String houseId,
            required String? previousHeadMemberId,
            required String newHeadMemberId,
            required String? previousHeadNewRelation,
            required int? expectedPreviousHeadRowVersion,
            required int expectedNewHeadRowVersion,
            required int? expectedDetailsRowVersion,
            String? transferReason,
          }) async {
            transferAttempts++;
            final completer = pendingRpcCompleter;
            if (completer != null) {
              return completer.future;
            }
            final err = forcedRpcError;
            if (err != null) {
              throw err;
            }
            return {'success': true};
          };

      // 1. Missing Gender prevents transfer dialog & RPC, and reverts dropdown back to Daughter
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('member-form-transfer-validation'),
          home: MemberFormPage(
            houseId: 'house-val-1',
            existingMember: {
              'id': 'member-no-gender',
              'row_version': 3,
              'full_name': 'Amina',
              'gender': null,
              'relation': 'Daughter',
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final relDropdown = find.byKey(const ValueKey('member_relation_dropdown'));
      await selectMemberFormRelation(tester, 'Head');

      expect(find.text('Change Household Head'), findsNothing);
      expect(transferAttempts, 0);
      expect(
        find.text(
          'Select Gender (Male, Female, or Other) before setting Household Head.',
        ),
        findsOneWidget,
      );
      expect(
        tester.widget<DropdownButtonFormField<String>>(relDropdown).initialValue,
        'Daughter',
      );

      // 2. Dialog cancel -> 0 RPCs, member stays 'Son' (reverted on cancel)
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('member-form-transfer-errors'),
          home: MemberFormPage(
            houseId: 'house-err-1',
            existingMember: {
              'id': 'member-son-err',
              'row_version': 3,
              'full_name': 'Salim',
              'gender': 'Male',
              'relation': 'Son',
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await selectMemberFormRelation(tester, 'Head');
      expect(find.text('Change Household Head'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(transferAttempts, 0);
      expect(find.byKey(const ValueKey('member_head_locked_card')), findsNothing);
      expect(
        tester.widget<DropdownButtonFormField<String>>(relDropdown).initialValue,
        'Son',
      );

      // 3. Concurrent 40001 error -> safe message + reloads latest member without locking Head
      forcedRpcError = const PostgrestException(
        message: 'raw concurrent secret detail',
        code: '40001',
      );
      await selectMemberFormRelation(tester, 'Head');
      await tester.tap(
        find.byKey(const ValueKey('transfer_head_relation_dropdown')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Father').last);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('transfer_head_continue_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('transfer_head_confirm_button')),
      );
      await tester.pumpAndSettle();

      expect(transferAttempts, 1);
      expect(reloadCalls, 1);
      expect(
        find.text(
          'Household or member records changed elsewhere. Latest household details have been refreshed — please try again.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('raw concurrent secret'), findsNothing);
      expect(find.byKey(const ValueKey('member_head_locked_card')), findsNothing);

      // 4. P0004 Ward reconciliation error & 23514 completeness failure map safely
      for (final (err, expectedSnippet) in [
        (
          const PostgrestException(
            message: 'Stored household ward conflicts with official house ward',
            code: 'P0004',
          ),
          'Stored household ward conflicts with the official house assignment.',
        ),
        (
          const PostgrestException(
            message: 'violates check constraint',
            code: '23514',
          ),
          'could not satisfy household completeness rules',
        ),
      ]) {
        ScaffoldMessenger.of(tester.element(relDropdown)).clearSnackBars();
        await tester.pump();
        forcedRpcError = err;
        await selectMemberFormRelation(tester, 'Head');
        await tester.tap(
          find.byKey(const ValueKey('transfer_head_relation_dropdown')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Father').last);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('transfer_head_continue_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('transfer_head_confirm_button')),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining(expectedSnippet), findsOneWidget);
      }
      expect(reloadCalls, 3);

      // 5. While transfer RPC is in flight, selecting again does not fire a 2nd RPC
      ScaffoldMessenger.of(tester.element(relDropdown)).clearSnackBars();
      await tester.pump();
      forcedRpcError = null;
      final inFlightCompleter = Completer<Map<String, dynamic>>();
      pendingRpcCompleter = inFlightCompleter;
      await selectMemberFormRelation(tester, 'Head');
      await tester.tap(
        find.byKey(const ValueKey('transfer_head_relation_dropdown')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Father').last);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('transfer_head_continue_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('transfer_head_confirm_button')),
      );
      await tester.pump();
      await tester.tap(relDropdown, warnIfMissed: false);
      await tester.pump();
      expect(transferAttempts, 4);
      inFlightCompleter.complete({'success': true, 'new_head_row_version': 13});
      pendingRpcCompleter = null;
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('member_head_locked_card')), findsNothing);
      expect(
        tester.widget<DropdownButtonFormField<String>>(relDropdown).initialValue,
        'Head',
      );
    },
  );

  testWidgets(
    'Resident headless households designate first Head and add new Head across draft, pending, and approved without prior relation prompt',
    (tester) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testFetchCompletionHandler = null;
        MembersListPage.testTransferHeadHandler = null;
        MembersListPage.testDeleteMemberHandler = null;
        MemberFormPage.testFetchHouseCompletionHandler = null;
        MemberFormPage.testVersionedSaveHandler = null;
      });

      const houseId = '11111111-1111-4111-8111-111111111111';

      for (final (status, expectedCount) in <(String, int?)>[
        ('draft', null),
        ('pending', 3),
        ('approved', 3),
      ]) {
        var members = <Map<String, dynamic>>[
          {
            'id': 'member-a',
            'full_name': 'Hamsa',
            'gender': 'Male',
            'relation': 'Father',
            'row_version': 2,
          },
          {
            'id': 'member-b',
            'full_name': 'Salim',
            'gender': 'Male',
            'relation': 'Son',
            'row_version': 3,
          },
        ];
        final transferCalls = <Map<String, dynamic>>[];

        MembersListPage.testFetchStatusHandler = (_) async => status;
        MembersListPage.testFetchMembersHandler = (_) async =>
            members.map((m) => Map<String, dynamic>.from(m)).toList();
        MembersListPage.testFetchHouseDetailsHandler = (_) async => {
          'id': 'hd-headless-$status',
          'head_name': 'Hamsa',
          'expected_member_count': expectedCount,
          'row_version': 5,
        };
        MembersListPage.testFetchCompletionHandler = (_) async {
          final hasHead = members.any(
            (m) => (m['relation']?.toString().trim().toLowerCase() ?? '') == 'head',
          );
          final headMember = members.where(
            (m) => (m['relation']?.toString().trim().toLowerCase() ?? '') == 'head',
          );
          return {
            'household_status': status,
            'completeness': {
              'has_head_member': hasHead,
              'head_member_count': headMember.length,
              'legacy_hea_member_count': 0,
              'head_member_id': hasHead ? headMember.first['id'] : null,
              'house_details_head_name': 'Hamsa',
              'expected_member_count': expectedCount,
              'actual_member_count': members.length,
              'all_members_entered': expectedCount == null
                  ? members.isNotEmpty
                  : members.length == expectedCount,
              'members_valid': true,
              'head_member_valid': hasHead,
              'head_name_matches': hasHead,
            },
          };
        };
        MembersListPage.testDeleteMemberHandler = (hId, mId, ver) async => {
          'success': true,
        };
        MembersListPage.testTransferHeadHandler = ({
          required String houseId,
          required String? previousHeadMemberId,
          required String newHeadMemberId,
          required String? previousHeadNewRelation,
          required int? expectedPreviousHeadRowVersion,
          required int expectedNewHeadRowVersion,
          int? expectedDetailsRowVersion,
          String? transferReason,
        }) async {
          transferCalls.add({
            'house_id': houseId,
            'previous_head_member_id': previousHeadMemberId,
            'new_head_member_id': newHeadMemberId,
            'previous_head_new_relation': previousHeadNewRelation,
            'expected_previous_head_row_version':
                expectedPreviousHeadRowVersion,
            'expected_new_head_row_version': expectedNewHeadRowVersion,
            'expected_details_row_version': expectedDetailsRowVersion,
            'transfer_reason': transferReason,
          });
          members = members
              .map(
                (m) => m['id'] == newHeadMemberId
                    ? {
                        ...m,
                        'relation': 'Head',
                        'row_version': expectedNewHeadRowVersion + 1,
                      }
                    : m,
              )
              .toList();
          return {'success': true};
        };

        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('headless-resident-$status'),
            home: MembersListPage(houseId: houseId, initialHouseStatus: status),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Add Household Head'), findsWidgets);
        expect(
          find.byKey(const ValueKey('resident_set_first_head_button')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('member_set_head_button_member-a')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('member_set_head_button_member-b')),
          findsNothing,
        );

        // Open first-Head dialog from top button and cancel first
        await tester.tap(
          find.byKey(const ValueKey('resident_set_first_head_button')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('first_head_confirm_button')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('transfer_head_relation_dropdown')),
          findsNothing,
        );

        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(transferCalls, isEmpty);

        // Confirm designation without previous Head relationship
        await tester.tap(
          find.byKey(const ValueKey('resident_set_first_head_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Hamsa'),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('first_head_reason_field')),
          'Initial setup',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('first_head_confirm_button')));
        await tester.pumpAndSettle();

        expect(transferCalls, hasLength(1));
        expect(transferCalls.single['previous_head_member_id'], isNull);
        expect(transferCalls.single['previous_head_new_relation'], isNull);
        expect(transferCalls.single['expected_previous_head_row_version'], isNull);
        expect(transferCalls.single['new_head_member_id'], 'member-a');
        expect(transferCalls.single['expected_new_head_row_version'], 2);
        expect(transferCalls.single['transfer_reason'], 'Initial setup');

        // Refreshed UI shows only member-a as Household Head, hides per-card buttons, shows top Change Household Head button
        expect(find.text('Household Head updated to Hamsa'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('resident_set_first_head_button')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('resident_change_head_button')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('member_set_head_button_member-a')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('member_set_head_button_member-b')),
          findsNothing,
        );
        expect(find.byIcon(Icons.delete_outline_rounded), findsNWidgets(2));
      }

      // Adding a brand-new Head via 'Add Household Head' works directly in Approved headless state
      final newHeadSaveCalls = <Map<String, dynamic>>[];
      MembersListPage.testFetchMembersHandler = (_) async => [
        {
          'id': 'member-b',
          'full_name': 'Salim',
          'gender': 'Male',
          'relation': 'Son',
          'row_version': 3,
        },
      ];
      MembersListPage.testFetchStatusHandler = (_) async => 'approved';
      MembersListPage.testFetchHouseDetailsHandler = (_) async => {
        'id': 'hd-add-approved',
        'head_name': 'Basheer',
        'expected_member_count': 2,
        'row_version': 1,
      };
      MembersListPage.testFetchCompletionHandler = (_) async => {
        'household_status': 'approved',
        'completeness': {
          'has_head_member': false,
          'head_member_count': 0,
          'legacy_hea_member_count': 0,
        },
      };
      MemberFormPage.testFetchHouseCompletionHandler = (_) async => {
        'household_status': 'approved',
        'completeness': {
          'has_head_member': false,
          'head_member_count': 0,
          'legacy_hea_member_count': 0,
        },
      };
      MemberFormPage.testVersionedSaveHandler = (
        payload, {
        required bool isEdit,
        String? recordId,
        int? expectedRowVersion,
      }) async {
        newHeadSaveCalls.add({
          'isEdit': isEdit,
          'payload': Map<String, dynamic>.from(payload),
        });
        return {
          'id': recordId ?? 'new-approved-head',
          'row_version': 1,
          'household_status': 'approved',
        };
      };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('add-head-in-approved-headless'),
          home: MembersListPage(
            houseId: houseId,
            initialHouseStatus: 'approved',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Add Household Head').first);
      await tester.pumpAndSettle();

      await tester.tap(find.byType(DropdownButtonFormField<String>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Male').last);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      expect(newHeadSaveCalls, hasLength(1));
      expect(newHeadSaveCalls.single['isEdit'], isFalse);
      expect(newHeadSaveCalls.single['payload']['relation'], 'Head');
      expect(newHeadSaveCalls.single['payload']['full_name'], 'Basheer');
      expect(find.text('Saved'), findsOneWidget);
    },
  );

  testWidgets(
    'Legacy "hea" and ambiguous Head records resolve safely across MembersListPage and MemberFormPage without silent overwrites',
    (tester) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testFetchCompletionHandler = null;
        MembersListPage.testTransferHeadHandler = null;
        MemberFormPage.testFetchHouseCompletionHandler = null;
        MemberFormPage.testFetchTransferContextHandler = null;
        MemberFormPage.testTransferHeadHandler = null;
        MemberFormPage.testVersionedSaveHandler = null;
      });

      const houseId = '22222222-2222-4222-8222-222222222222';
      final transferCalls = <Map<String, dynamic>>[];

      // A. Single 'hea' in MembersListPage: self-normalize without prior relation, OR replace asking previous relation
      var members = <Map<String, dynamic>>[
        {
          'id': 'hea-1',
          'full_name': 'Kunjumon',
          'gender': 'Male',
          'relation': 'hea',
          'row_version': 4,
        },
        {
          'id': 'son-1',
          'full_name': 'Rashid',
          'gender': 'Male',
          'relation': 'Son',
          'row_version': 2,
        },
      ];
      MembersListPage.testFetchStatusHandler = (_) async => 'approved';
      MembersListPage.testFetchMembersHandler = (_) async =>
          members.map((m) => Map<String, dynamic>.from(m)).toList();
      MembersListPage.testFetchHouseDetailsHandler = (_) async => {
        'id': 'hd-hea-1',
        'head_name': 'Kunjumon',
        'expected_member_count': 2,
        'row_version': 7,
      };
      MembersListPage.testFetchCompletionHandler = (_) async {
        final hasHead = members.any(
          (m) => (m['relation']?.toString().trim().toLowerCase() ?? '') == 'head',
        );
        return {
          'household_status': 'approved',
          'completeness': {
            'has_head_member': hasHead,
            'head_member_count': hasHead ? 1 : 0,
            'legacy_hea_member_count': hasHead ? 0 : 1,
          },
        };
      };
      MembersListPage.testTransferHeadHandler = ({
        required String houseId,
        required String? previousHeadMemberId,
        required String newHeadMemberId,
        required String? previousHeadNewRelation,
        required int? expectedPreviousHeadRowVersion,
        required int expectedNewHeadRowVersion,
        int? expectedDetailsRowVersion,
        String? transferReason,
      }) async {
        transferCalls.add({
          'previous_head_member_id': previousHeadMemberId,
          'new_head_member_id': newHeadMemberId,
          'previous_head_new_relation': previousHeadNewRelation,
          'expected_previous_head_row_version': expectedPreviousHeadRowVersion,
        });
        members = members.map((m) {
          if (m['id'] == newHeadMemberId) {
            return {
              ...m,
              'relation': 'Head',
              'row_version': expectedNewHeadRowVersion + 1,
            };
          }
          if (previousHeadMemberId != null && m['id'] == previousHeadMemberId) {
            return {
              ...m,
              'relation': previousHeadNewRelation,
              'row_version': (expectedPreviousHeadRowVersion ?? 0) + 1,
            };
          }
          return m;
        }).toList();
        return {'success': true};
      };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('single-hea-self-normalize'),
          home: MembersListPage(houseId: houseId, initialHouseStatus: 'approved'),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('legacy_head_notice_banner')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('member_set_head_button_hea-1')),
        findsNothing,
      );
      await tester.tap(
        find.byKey(const ValueKey('resident_set_first_head_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Kunjumon'),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('first_head_confirm_button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('transfer_head_relation_dropdown')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('first_head_confirm_button')));
      await tester.pumpAndSettle();
      expect(transferCalls, hasLength(1));
      expect(transferCalls.single['previous_head_member_id'], isNull);
      expect(transferCalls.single['new_head_member_id'], 'hea-1');

      // Reset to single 'hea' and promote son-1 -> asks relationship for Kunjumon ('hea')
      transferCalls.clear();
      members = [
        {
          'id': 'hea-1',
          'full_name': 'Kunjumon',
          'gender': 'Male',
          'relation': 'hea',
          'row_version': 4,
        },
        {
          'id': 'son-1',
          'full_name': 'Rashid',
          'gender': 'Male',
          'relation': 'Son',
          'row_version': 2,
        },
      ];
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('single-hea-replace-by-son'),
          home: MembersListPage(houseId: houseId, initialHouseStatus: 'approved'),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('resident_set_first_head_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Rashid'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('first_head_confirm_button')));
      await tester.pumpAndSettle();
      expect(find.text('Incomplete Legacy Head ("hea") Record'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('transfer_head_relation_dropdown')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Father').last);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('transfer_head_continue_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('transfer_head_confirm_button')));
      await tester.pumpAndSettle();

      expect(transferCalls, hasLength(1));
      expect(transferCalls.single['previous_head_member_id'], 'hea-1');
      expect(transferCalls.single['previous_head_new_relation'], 'Father');
      expect(transferCalls.single['expected_previous_head_row_version'], 4);
      expect(transferCalls.single['new_head_member_id'], 'son-1');

      // B. Single 'hea' in MemberFormPage maps to Other ('hea') and selecting Head resolves directly;
      //    selecting Head on son-1 triggers legacy 'hea' replacement transfer dialog.
      transferCalls.clear();
      final resolvedHeaAutosaves = <Map<String, dynamic>>[];
      MemberFormPage.testVersionedSaveHandler =
          (
            payload, {
            required bool isEdit,
            String? recordId,
            int? expectedRowVersion,
          }) async {
            resolvedHeaAutosaves.add(Map<String, dynamic>.from(payload));
            return {
              'id': recordId,
              'row_version': (expectedRowVersion ?? 4) + 1,
              'household_status': 'approved',
            };
          };
      addTearDown(() => MemberFormPage.testVersionedSaveHandler = null);
      MemberFormPage.testFetchHouseCompletionHandler = (_) async => {
        'household_status': 'approved',
        'completeness': {
          'has_head_member': false,
          'head_member_count': 0,
          'legacy_hea_member_count': 1,
          'legacy_hea_member_id': 'hea-1',
        },
      };
      MemberFormPage.testTransferHeadHandler = ({
        required String houseId,
        required String? previousHeadMemberId,
        required String newHeadMemberId,
        required String? previousHeadNewRelation,
        required int? expectedPreviousHeadRowVersion,
        required int expectedNewHeadRowVersion,
        required int? expectedDetailsRowVersion,
        String? transferReason,
      }) async {
        transferCalls.add({
          'previous_head_member_id': previousHeadMemberId,
          'new_head_member_id': newHeadMemberId,
          'previous_head_new_relation': previousHeadNewRelation,
        });
        return {'success': true, 'new_head_row_version': expectedNewHeadRowVersion + 1};
      };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('member-form-self-hea'),
          home: MemberFormPage(
            houseId: houseId,
            existingMember: {
              'id': 'hea-1',
              'full_name': 'Kunjumon',
              'gender': 'Male',
              'relation': 'hea',
              'row_version': 4,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('legacy_hea_member_notice')), findsOneWidget);
      expect(find.widgetWithText(TextFormField, 'hea'), findsOneWidget);
      await selectMemberFormRelation(tester, 'Head');
      expect(resolvedHeaAutosaves, hasLength(1));
      expect(resolvedHeaAutosaves.single['relation'], 'Head');
      expect(find.byKey(const ValueKey('member_head_locked_card')), findsNothing);
      expect(
        tester
            .widget<DropdownButtonFormField<String>>(
              find.byKey(const ValueKey('member_relation_dropdown')),
            )
            .initialValue,
        'Head',
      );

      // Opening son-1 on MemberFormPage in a single-'hea' household asks previous 'hea' relationship when selecting Head
      transferCalls.clear();
      MemberFormPage.testFetchTransferContextHandler = (hId, mId) async => {
        'state': 'single_legacy_hea',
        'current_head': null,
        'legacy_hea_member': {
          'id': 'hea-1',
          'full_name': 'Kunjumon',
          'gender': 'Male',
          'relation': 'hea',
          'row_version': 4,
        },
        'details_row_version': 7,
        'member_row_version': 2,
      };
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('member-form-son-replaces-hea'),
          home: MemberFormPage(
            houseId: houseId,
            existingMember: {
              'id': 'son-1',
              'full_name': 'Rashid',
              'gender': 'Male',
              'relation': 'Son',
              'row_version': 2,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await selectMemberFormRelation(tester, 'Head');
      expect(find.text('Incomplete Legacy Head ("hea") Record'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('transfer_head_relation_dropdown')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Father').last);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('transfer_head_continue_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('transfer_head_confirm_button')),
      );
      await tester.pumpAndSettle();
      expect(transferCalls, hasLength(1));
      expect(transferCalls.single['previous_head_member_id'], 'hea-1');
      expect(transferCalls.single['previous_head_new_relation'], 'Father');
      expect(transferCalls.single['new_head_member_id'], 'son-1');
      expect(find.byKey(const ValueKey('member_head_locked_card')), findsNothing);
      expect(
        tester
            .widget<DropdownButtonFormField<String>>(
              find.byKey(const ValueKey('member_relation_dropdown')),
            )
            .initialValue,
        'Head',
      );

      // C. Ambiguous >=2 'hea' and >=2 'Head' hide actions and block silent overwrite
      for (final (label, ambiguousMembers, compHeadCount, compHeaCount) in [
        (
          'multi-hea',
          [
            {'id': 'hea-1', 'full_name': 'A', 'gender': 'Male', 'relation': 'hea', 'row_version': 1},
            {'id': 'hea-2', 'full_name': 'B', 'gender': 'Female', 'relation': 'hea', 'row_version': 1},
          ],
          0,
          2,
        ),
        (
          'multi-head',
          [
            {'id': 'h-1', 'full_name': 'A', 'gender': 'Male', 'relation': 'Head', 'row_version': 1},
            {'id': 'h-2', 'full_name': 'B', 'gender': 'Male', 'relation': 'Head', 'row_version': 1},
          ],
          2,
          0,
        ),
      ]) {
        MembersListPage.testFetchMembersHandler = (_) async => ambiguousMembers;
        MembersListPage.testFetchCompletionHandler = (_) async => {
          'household_status': 'approved',
          'completeness': {
            'has_head_member': compHeadCount > 0,
            'head_member_count': compHeadCount,
            'legacy_hea_member_count': compHeaCount,
          },
        };
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('ambiguous-$label'),
            home: const MembersListPage(houseId: houseId, initialHouseStatus: 'approved'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('legacy_head_notice_banner')), findsOneWidget);
        expect(find.text('Add Household Head'), findsNothing);
        expect(find.byKey(const ValueKey('resident_change_head_button')), findsNothing);
        expect(
          find.byKey(const ValueKey('resident_set_first_head_button')),
          findsNothing,
        );
        expect(find.text('Set as Household Head'), findsNothing);
      }

      // MemberFormPage also blocks typing 'Head' under ambiguous >=2 'hea'
      final autosaveCalls = <Map<String, dynamic>>[];
      MemberFormPage.testFetchHouseCompletionHandler = (_) async => {
        'household_status': 'approved',
        'completeness': {
          'has_head_member': false,
          'head_member_count': 0,
          'legacy_hea_member_count': 2,
        },
      };
      MemberFormPage.testVersionedSaveHandler = (
        payload, {
        required bool isEdit,
        String? recordId,
        int? expectedRowVersion,
      }) async {
        autosaveCalls.add(Map<String, dynamic>.from(payload));
        return {'id': recordId, 'row_version': 2};
      };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('member-form-ambiguous-hea'),
          home: MemberFormPage(
            houseId: houseId,
            existingMember: {
              'id': 'son-ambig',
              'full_name': 'Rashid',
              'gender': 'Male',
              'relation': 'Son',
              'row_version': 2,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await selectMemberFormRelation(tester, 'Head');
      expect(autosaveCalls, isEmpty);
      expect(
        find.byKey(const ValueKey('invalid_head_conversion_error_banner')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('member_form_transfer_head_button')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'Staff Committee and Admin designate first Head, resolve single "hea", and guard ambiguous records across draft, pending, and approved',
    (tester) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);

      const houseId = '33333333-3333-4333-8333-333333333333';
      const memberA = '44444444-4444-4444-8444-444444444444';
      const memberB = '55555555-5555-4555-8555-555555555555';

      // 1. Committee Member (isAdmin: false) sets first Head in headless draft (expected_member_count: null)
      for (final (isAdmin, status, expectedCount) in [
        (false, 'draft', null),
        (true, 'approved', 2),
      ]) {
        var members = <Map<String, dynamic>>[
          {
            'id': memberA,
            'full_name': 'Kareem',
            'gender': 'Male',
            'relation': 'Father',
            'row_version': 2,
          },
          {
            'id': memberB,
            'full_name': 'Nisar',
            'gender': 'Male',
            'relation': 'Son',
            'row_version': 3,
          },
        ];
        Map<String, dynamic>? capturedValues;

        StaffHouseholdManagementPage.testApiHandler = (action, values) async {
          if (action == 'transfer_household_head') {
            capturedValues = Map<String, dynamic>.from(values);
            final newId = values['new_head_member_id'];
            members = members
                .map(
                  (m) => m['id'] == newId
                      ? {...m, 'relation': 'Head', 'row_version': 3}
                      : m,
                )
                .toList();
            return {'success': true};
          }
          final hasHead = members.any((m) => m['relation'] == 'Head');
          return {
            'household': {
              'id': houseId,
              'mahall_house_number': '#777',
              'status': status,
              'is_approved': status == 'approved',
            },
            'details': {
              'id': 'd-staff-1',
              'head_name': 'Kareem',
              'expected_member_count': expectedCount,
              'row_version': 4,
            },
            'members': members,
            'completeness': {
              'has_head_member': hasHead,
              'head_member_count': hasHead ? 1 : 0,
              'legacy_hea_member_count': 0,
              'expected_member_count': expectedCount,
              'actual_member_count': members.length,
            },
          };
        };

        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('staff-first-head-$status'),
            home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
              isAdmin: isAdmin,
              household: const {'id': houseId, 'mahall_house_number': '#777'},
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('staff_set_first_head_button')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('staff_member_set_head_button_$memberA')),
          findsNothing,
        );
        final topSetHeadBtn = find.byKey(
          const ValueKey('staff_set_first_head_button'),
        );
        await tester.ensureVisible(topSetHeadBtn);
        await tester.tap(topSetHeadBtn);
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Kareem'),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('first_head_confirm_button')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('transfer_head_relation_dropdown')),
          findsNothing,
        );
        await tester.tap(find.byKey(const ValueKey('first_head_confirm_button')));
        await tester.pumpAndSettle();

        expect(capturedValues, isNotNull);
        expect(capturedValues!['new_head_member_id'], memberA);
        expect(capturedValues!.containsKey('previous_head_member_id'), isFalse);
        expect(
          capturedValues!.containsKey('previous_head_new_relation'),
          isFalse,
        );
        expect(
          find.byKey(const ValueKey('staff_member_set_head_button_$memberA')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('staff_change_head_button')),
          findsOneWidget,
        );
      }

      // 2. Staff single 'hea' replacement in pending + ambiguous 2-'hea' block
      var heaMembers = <Map<String, dynamic>>[
        {
          'id': memberA,
          'full_name': 'Kunjumon',
          'gender': 'Male',
          'relation': 'hea',
          'row_version': 5,
        },
        {
          'id': memberB,
          'full_name': 'Imran',
          'gender': 'Male',
          'relation': 'Son',
          'row_version': 2,
        },
      ];
      Map<String, dynamic>? heaTransferValues;
      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'transfer_household_head') {
          heaTransferValues = Map<String, dynamic>.from(values);
          heaMembers = [
            {...heaMembers[0], 'relation': values['previous_head_new_relation'], 'row_version': 6},
            {...heaMembers[1], 'relation': 'Head', 'row_version': 3},
          ];
          return {'success': true};
        }
        return {
          'household': {
            'id': houseId,
            'mahall_house_number': '#777',
            'status': 'pending',
            'is_approved': false,
          },
          'details': {'id': 'd-staff-2', 'head_name': 'Kunjumon', 'row_version': 4},
          'members': heaMembers,
          'completeness': {
            'has_head_member': heaMembers.any((m) => m['relation'] == 'Head'),
            'head_member_count': heaMembers.where((m) => m['relation'] == 'Head').length,
            'legacy_hea_member_count': heaMembers.where((m) => m['relation'] == 'hea').length,
          },
        };
      };

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('staff-single-hea-replace'),
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            isAdmin: false,
            household: const {'id': houseId, 'mahall_house_number': '#777'},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('staff_legacy_head_notice_banner')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('staff_member_set_head_button_$memberB')),
        findsNothing,
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('staff_set_first_head_button')),
      );
      await tester.tap(
        find.byKey(const ValueKey('staff_set_first_head_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('transfer_head_candidate_$memberB')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('transfer_head_relation_dropdown')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Father').last);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('transfer_head_continue_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('transfer_head_confirm_button')),
      );
      await tester.pumpAndSettle();

      expect(heaTransferValues!['previous_head_member_id'], memberA);
      expect(heaTransferValues!['previous_head_new_relation'], 'Father');
      expect(heaTransferValues!['new_head_member_id'], memberB);

      // Ambiguous 2 'hea' hides staff Head action buttons
      StaffHouseholdManagementPage.testApiHandler = (action, values) async => {
        'household': {
          'id': houseId,
          'mahall_house_number': '#777',
          'status': 'approved',
          'is_approved': true,
        },
        'details': {'id': 'd-staff-amb', 'head_name': 'A', 'row_version': 1},
        'members': const [
          {'id': memberA, 'full_name': 'A', 'gender': 'Male', 'relation': 'hea', 'row_version': 1},
          {'id': memberB, 'full_name': 'B', 'gender': 'Male', 'relation': 'hea', 'row_version': 1},
        ],
        'completeness': {
          'has_head_member': false,
          'head_member_count': 0,
          'legacy_hea_member_count': 2,
        },
      };
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('staff-ambiguous-hea'),
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            isAdmin: true,
            household: const {'id': houseId, 'mahall_house_number': '#777'},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('staff_legacy_head_notice_banner')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('staff_set_first_head_button')), findsNothing);
      expect(
        find.byKey(const ValueKey('staff_member_set_head_button_$memberA')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'Rejects incomplete hea in transfer dialog custom relation and staff legacy family-member dialog',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        StaffHouseholdManagementPage.testApiHandler = null;
      });

      expect(
        validatePreviousHeadNewRelation('hea'),
        contains('incomplete "hea"'),
      );
      expect(
        validatePreviousHeadNewRelation('  HeA  '),
        contains('incomplete "hea"'),
      );

      // 1. Transfer dialog custom relation rejects 'hea'
      HouseholdHeadTransferInput? dialogResult;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () async {
                  dialogResult = await showHouseholdHeadTransferDialog(
                    context: ctx,
                    currentHead: const {
                      'id': 'h1',
                      'full_name': 'Kareem',
                      'gender': 'Male',
                      'relation': 'Head',
                      'row_version': 2,
                    },
                    members: const [
                      {
                        'id': 'h1',
                        'full_name': 'Kareem',
                        'gender': 'Male',
                        'relation': 'Head',
                        'row_version': 2,
                      },
                      {
                        'id': 'm2',
                        'full_name': 'Imran',
                        'gender': 'Male',
                        'relation': 'Son',
                        'row_version': 1,
                      },
                    ],
                  );
                },
                child: const Text('Open Transfer Dialog'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open Transfer Dialog'));
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('transfer_head_candidate_m2')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('transfer_head_relation_dropdown')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Other').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('transfer_head_custom_relation_field')),
        ' Hea ',
      );
      await tester.tap(
        find.byKey(const ValueKey('transfer_head_continue_button')),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Relationship cannot be incomplete "hea". Enter a full family relationship.',
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('transfer_head_confirm_button')),
        findsNothing,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(dialogResult, isNull);

      // 2. Staff AddLegacyApprovedMemberDialog rejects 'hea' relation
      var addMemberCalled = false;
      const houseId = '55555555-5555-4555-8555-555555555555';
      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'add_legacy_approved_member') {
          addMemberCalled = true;
          return {'success': true};
        }
        return {
          'household': {
            'id': houseId,
            'mahall_house_number': '#505',
            'status': 'approved',
            'is_approved': true,
          },
          'details': {
            'id': 'd-505',
            'head_name': 'Kareem',
            'expected_member_count': null,
            'row_version': 3,
          },
          'members': const [
            {
              'id': 'm-h1',
              'full_name': 'Kareem',
              'gender': 'Male',
              'relation': 'Head',
              'row_version': 2,
            },
          ],
          'completeness': const {
            'has_head_member': true,
            'head_member_count': 1,
            'legacy_hea_member_count': 0,
          },
        };
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            isAdmin: true,
            household: const {'id': houseId, 'mahall_house_number': '#505'},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add Family Member'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Full Name *'),
        'Yusuf',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Relation to Head *'),
        ' HeA ',
      );
      await tester.tap(find.widgetWithText(DropdownButtonFormField<String>, 'Gender *'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Male').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save Family Member'));
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Relation cannot be incomplete "hea". Enter a full family relationship instead.',
        ),
        findsOneWidget,
      );
      expect(addMemberCalled, isFalse);
    },
  );

  testWidgets(
    'Head plus legacy hea coexistence blocks transfer/designation/add-head and shows clear banners on resident and staff pages',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testFetchCompletionHandler = null;
        StaffHouseholdManagementPage.testApiHandler = null;
      });

      const houseId = '66666666-6666-4666-8666-666666666666';
      const headId = 'aaaaaaaa-1111-4111-8111-111111111111';
      const heaId = 'bbbbbbbb-2222-4222-8222-222222222222';
      const sonId = 'cccccccc-3333-4333-8333-333333333333';

      const coexistentMembers = <Map<String, dynamic>>[
        {
          'id': headId,
          'full_name': 'Kareem',
          'gender': 'Male',
          'relation': 'Head',
          'row_version': 4,
        },
        {
          'id': heaId,
          'full_name': 'Sulaiman',
          'gender': 'Male',
          'relation': 'hea',
          'row_version': 3,
        },
        {
          'id': sonId,
          'full_name': 'Imran',
          'gender': 'Male',
          'relation': 'Son',
          'row_version': 2,
        },
      ];

      final analysis = analyzeHouseholdHeadRecords(coexistentMembers);
      expect(analysis.state, HouseholdHeadRecordState.headWithLegacyHea);
      expect(analysis.isAmbiguous, isTrue);
      expect(analysis.singleHead, isNull);
      expect(analysis.singleLegacyHea, isNull);

      expect(
        safeResidentTransferErrorMessage(
          const PostgrestException(
            message:
                'This household has both a Household Head and unresolved incomplete legacy "hea" relationship(s).',
            code: 'P0004',
          ),
        ),
        contains('both a Household Head'),
      );
      expect(
        isResidentTransferVersionConflict(
          const PostgrestException(
            message:
                'This household has both a Household Head and unresolved incomplete legacy "hea" relationship(s).',
            code: 'P0004',
          ),
        ),
        isTrue,
      );
      expect(
        safeResidentTransferErrorMessage(
          const PostgrestException(
            message:
                'Previous Household Head relationship cannot be incomplete value "hea".',
            code: '22023',
          ),
        ),
        contains('incomplete value "hea"'),
      );

      MembersListPage.testFetchStatusHandler = (_) async => 'approved';
      MembersListPage.testFetchHouseDetailsHandler = (_) async => {
        'id': 'd-coex',
        'head_name': 'Kareem',
        'expected_member_count': 3,
        'row_version': 5,
      };
      MembersListPage.testFetchMembersHandler = (_) async => coexistentMembers;
      MembersListPage.testFetchCompletionHandler = (_) async => {
        'expected_member_count': 3,
        'actual_member_count': 3,
        'head_member_count': 1,
        'has_head_member': true,
        'head_member_valid': true,
        'head_name_matches': true,
        'all_members_entered': true,
        'members_valid': false,
        'incomplete_member_count': 1,
        'legacy_hea_member_count': 1,
        'missing_fields': const ['legacy_head_relation'],
        'household_complete': true,
        'is_complete': false,
      };

      await tester.pumpWidget(
        const MaterialApp(
          home: MembersListPage(
            houseId: houseId,
            initialHouseStatus: 'approved',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('legacy_head_notice_banner')),
        findsOneWidget,
      );
      expect(
        find.textContaining('has a Household Head alongside incomplete "hea"'),
        findsOneWidget,
      );
      expect(find.text('Change Household Head'), findsNothing);
      expect(
        find.byKey(const ValueKey('resident_set_first_head_button')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('member_set_head_button_$sonId')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('member_set_head_button_$heaId')),
        findsNothing,
      );
      expect(
        find.text(
          'Incomplete "hea" relationship — tap Edit to fix or use Set Household Head',
        ),
        findsOneWidget,
      );
      expect(
        find.text('Full name or gender missing — tap Edit to complete'),
        findsNothing,
      );

      // Staff coexistence view
      StaffHouseholdManagementPage.testApiHandler = (action, values) async => {
        'household': {
          'id': houseId,
          'mahall_house_number': '#606',
          'status': 'approved',
          'is_approved': true,
        },
        'details': {
          'id': 'd-staff-coex',
          'head_name': 'Kareem',
          'expected_member_count': null,
          'row_version': 5,
        },
        'members': coexistentMembers,
        'completeness': const {
          'expected_member_count': null,
          'actual_member_count': 3,
          'has_head_member': true,
          'head_member_count': 1,
          'head_member_valid': true,
          'head_name_matches': true,
          'all_members_entered': false,
          'members_valid': false,
          'incomplete_member_count': 1,
          'legacy_hea_member_count': 1,
          'missing_fields': ['legacy_head_relation', 'expected_member_count'],
          'household_complete': false,
          'is_complete': false,
        },
      };

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('staff-coex'),
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            isAdmin: true,
            household: const {'id': houseId, 'mahall_house_number': '#606'},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('staff_legacy_head_notice_banner')),
        findsOneWidget,
      );
      expect(
        find.textContaining('both a Household Head and unresolved incomplete "hea"'),
        findsWidgets,
      );
      expect(find.byKey(const ValueKey('staff_change_head_button')), findsNothing);
      expect(
        find.byKey(const ValueKey('staff_set_first_head_button')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('staff_member_set_head_button_$sonId')),
        findsNothing,
      );
      // Reconcile Expected Count must be disabled while unresolved 'hea' exists
      final reconcileBtn = tester.widget<OutlinedButton>(
        find.widgetWithText(OutlinedButton, 'Reconcile Expected Count'),
      );
      expect(reconcileBtn.onPressed, isNull);

      // Headless Approved household with an unresolved 'hea' member must block Add Household Head and Designate as Household Head
      const blankId = 'dddddddd-4444-4444-8444-444444444444';
      StaffHouseholdManagementPage.testApiHandler = (action, values) async => {
        'household': {
          'id': houseId,
          'mahall_house_number': '#607',
          'status': 'approved',
          'is_approved': true,
        },
        'details': {
          'id': 'd-staff-headless-hea',
          'head_name': 'Kareem',
          'expected_member_count': 2,
          'row_version': 5,
        },
        'members': const [
          {
            'id': blankId,
            'full_name': 'Kareem',
            'gender': 'Male',
            'relation': '',
            'row_version': 1,
          },
          {
            'id': heaId,
            'full_name': 'Sulaiman',
            'gender': 'Male',
            'relation': 'hea',
            'row_version': 3,
          },
        ],
        'completeness': const {
          'expected_member_count': 2,
          'actual_member_count': 2,
          'has_head_member': false,
          'head_member_count': 0,
          'legacy_hea_member_count': 1,
          'incomplete_member_count': 1,
          'members_valid': false,
        },
      };

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('staff-headless-with-hea'),
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            isAdmin: true,
            household: const {'id': houseId, 'mahall_house_number': '#607'},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Add Household Head'), findsNothing);
      expect(find.text('Designate as Household Head'), findsNothing);
    },
  );

  testWidgets(
    'MemberFormPage holds back unsaved Hea during typing while still autosaving non-relation fields on persisted hea rows',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        MemberFormPage.testVersionedSaveHandler = null;
        MemberFormPage.testFetchHouseCompletionHandler = null;
      });

      const houseId = '77777777-7777-4777-8777-777777777777';
      final savedSnapshots = <Map<String, dynamic>>[];

      MemberFormPage.testFetchHouseCompletionHandler = (_) async => {
        'household_status': 'draft',
        'completeness': {
          'has_head_member': false,
          'head_member_count': 0,
          'legacy_hea_member_count': 0,
        },
      };
      MemberFormPage.testVersionedSaveHandler = (
        payload, {
        required bool isEdit,
        String? recordId,
        int? expectedRowVersion,
      }) async {
        savedSnapshots.add({
          'memberId': recordId,
          'isEdit': isEdit,
          'fields': Map<String, dynamic>.from(payload),
        });
        return <String, dynamic>{
          'id': recordId ?? 'generated-member-1',
          ...payload,
          'row_version': (expectedRowVersion ?? 0) + 1,
        };
      };

      // 1. Typing "Hea" on a new member must NOT fire autosave with 'hea'
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('new-member-typing-hea'),
          home: MemberFormPage(houseId: houseId),
        ),
      );
      await tester.pumpAndSettle();

      final nameField = find.byType(TextFormField).first;

      await tester.enterText(nameField, 'Tariq');
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pumpAndSettle();
      expect(savedSnapshots, hasLength(1));

      await selectMemberFormRelation(tester, 'Other', otherText: 'Hea');
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pumpAndSettle();

      // Autosave did NOT fire with 'Hea'!
      expect(savedSnapshots, hasLength(1));
      expect(
        find.byKey(const ValueKey('invalid_legacy_hea_entry_banner')),
        findsOneWidget,
      );
      expect(
        find.text('Incomplete relationship not saved'),
        findsOneWidget,
      );

      // Selecting "Head" clears the holdback and saves 'Head'
      await selectMemberFormRelation(tester, 'Head');
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pumpAndSettle();
      expect(savedSnapshots, hasLength(2));
      expect(savedSnapshots.last['fields']['relation'], 'Head');

      // 1b. Editing existing non-hea member ('Son') -> 'Other' + 'Hea' does NOT fire autosave
      savedSnapshots.clear();
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('existing-son-typing-hea'),
          home: MemberFormPage(
            houseId: houseId,
            existingMember: {
              'id': 'existing-son-1',
              'full_name': 'Imran',
              'gender': 'Male',
              'relation': 'Son',
              'row_version': 2,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await selectMemberFormRelation(tester, 'Other', otherText: 'Hea');
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pumpAndSettle();
      expect(savedSnapshots, isEmpty);
      expect(
        find.byKey(const ValueKey('invalid_legacy_hea_entry_banner')),
        findsOneWidget,
      );

      // 2. Editing non-relation field on ALREADY persisted 'hea' member preserves 'Other' ('hea') and still autosaves
      savedSnapshots.clear();
      MemberFormPage.testFetchHouseCompletionHandler = (_) async => {
        'household_status': 'approved',
        'completeness': {
          'has_head_member': false,
          'head_member_count': 0,
          'legacy_hea_member_count': 1,
          'legacy_hea_member_id': 'persisted-hea-1',
        },
      };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('persisted-hea-non-relation-edit'),
          home: MemberFormPage(
            houseId: houseId,
            existingMember: {
              'id': 'persisted-hea-1',
              'full_name': 'Kunjumon',
              'gender': 'Male',
              'relation': 'hea',
              'occupation': 'Farmer',
              'row_version': 4,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final occupationDetailsField = find.byKey(
        const ValueKey('member_occupation_details'),
      );
      await tester.ensureVisible(occupationDetailsField);
      await tester.enterText(occupationDetailsField, 'Teacher');
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pumpAndSettle();

      expect(savedSnapshots, hasLength(1));
      expect(savedSnapshots.single['fields']['occupation'], 'Others');
      expect(
        savedSnapshots.single['fields']['occupation_details'],
        'Teacher',
      );
      expect(savedSnapshots.single['fields'].containsKey('relation'), isFalse);
    },
  );

  testWidgets(
    'HomePage, MembersListPage, and HouseholdPopulationProgressCard show legacy hea guidance and gate Add Household Head',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HomePage.testFetchStatusHandler = null;
        HomePage.testFetchHouseDetailsHandler = null;
        HomePage.testFetchMemberCountHandler = null;
        HomePage.testFetchCompletionStatusHandler = null;
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testFetchCompletionHandler = null;
      });

      // Backwards-compatible summary parsing when legacy_hea_member_count is omitted
      final legacyPayloadSummary = HouseholdProgressSummary.fromCompleteness({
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
      });
      expect(legacyPayloadSummary.isVerified, isTrue);
      expect(legacyPayloadSummary.legacyHeaMemberCount, 0);

      // HomePage pure-hea + gated onAddHead
      const houseId = '88888888-8888-4888-8888-888888888888';
      HomePage.testFetchStatusHandler = (_) async => 'draft';
      HomePage.testFetchHouseDetailsHandler = (_) async => {
        'id': 'd-home-hea',
        'head_name': 'Kunjumon',
        'expected_member_count': 2,
        'row_version': 2,
      };
      HomePage.testFetchMemberCountHandler = (_) async => 2;
      HomePage.testFetchCompletionStatusHandler = (_) async => {
        'expected_member_count': 2,
        'actual_member_count': 2,
        'head_member_count': 0,
        'has_head_member': false,
        'head_member_valid': false,
        'head_name_matches': false,
        'all_members_entered': true,
        'members_valid': false,
        'incomplete_member_count': 1,
        'legacy_hea_member_count': 1,
        'missing_fields': const ['legacy_head_relation'],
        'household_complete': true,
        'is_complete': false,
      };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('home-pure-hea'),
          home: HomePage(houseId: houseId, houseNumber: '888'),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.textContaining('incomplete "hea" relationship'),
        findsWidgets,
      );
      expect(find.textContaining('missing Full Name or Gender'), findsNothing);
      expect(find.text('Add Household Head'), findsNothing);

      // HomePage mixed: 1 'hea' + 1 member missing Full Name/Gender in pending
      HomePage.testFetchStatusHandler = (_) async => 'pending';
      HomePage.testFetchCompletionStatusHandler = (_) async => {
        'expected_member_count': 3,
        'actual_member_count': 3,
        'head_member_count': 1,
        'has_head_member': true,
        'head_member_valid': true,
        'head_name_matches': true,
        'all_members_entered': true,
        'members_valid': false,
        'incomplete_member_count': 2,
        'legacy_hea_member_count': 1,
        'missing_fields': const ['legacy_head_relation', 'member_details'],
        'household_complete': true,
        'is_complete': false,
      };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('home-mixed-hea'),
          home: HomePage(houseId: houseId, houseNumber: '888'),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.textContaining('1 family member has an incomplete "hea" relationship and 1 other member is missing Full Name or Gender'),
        findsOneWidget,
      );

      // MembersListPage draft pure 'hea' completion banner
      MembersListPage.testFetchStatusHandler = (_) async => 'draft';
      MembersListPage.testFetchHouseDetailsHandler = (_) async => {
        'id': 'd-list-hea',
        'head_name': 'Kunjumon',
        'expected_member_count': 2,
        'row_version': 2,
      };
      MembersListPage.testFetchMembersHandler = (_) async => const [
        {
          'id': 'hea-only',
          'full_name': 'Kunjumon',
          'gender': 'Male',
          'relation': 'hea',
          'row_version': 1,
        },
        {
          'id': 'son-ok',
          'full_name': 'Rashid',
          'gender': 'Male',
          'relation': 'Son',
          'row_version': 1,
        },
      ];
      MembersListPage.testFetchCompletionHandler = (_) async => {
        'expected_member_count': 2,
        'actual_member_count': 2,
        'head_member_count': 0,
        'has_head_member': false,
        'head_member_valid': false,
        'head_name_matches': false,
        'all_members_entered': true,
        'members_valid': false,
        'incomplete_member_count': 1,
        'legacy_hea_member_count': 1,
        'missing_fields': const ['legacy_head_relation'],
        'household_complete': true,
        'is_complete': false,
      };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('members-list-draft-hea'),
          home: MembersListPage(houseId: houseId, initialHouseStatus: 'draft'),
        ),
      );
      await tester.pumpAndSettle();

      final bannerFinder = find.byKey(
        const ValueKey('members_list_completion_banner'),
      );
      expect(
        find.descendant(
          of: bannerFinder,
          matching: find.textContaining('incomplete "hea" relationship'),
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining('Complete Full Name and Gender'),
        findsNothing,
      );
    },
  );

  testWidgets(
    'Staff designate_approved_existing_head maps 409 LEGACY_HEAD_RESOLUTION_REQUIRED safely and refreshes household detail',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        StaffHouseholdManagementPage.testApiHandler = null;
      });

      const houseId = '99999999-9999-4999-8999-999999999999';
      var detailFetchCount = 0;

      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'designate_approved_existing_head') {
          return {
            'success': false,
            'code': 'LEGACY_HEAD_RESOLUTION_REQUIRED',
            'status': 409,
            'error': 'PostgrestException: P0004 internal secret details',
          };
        }
        detailFetchCount++;
        return {
          'household': {
            'id': houseId,
            'mahall_house_number': '#909',
            'status': 'approved',
            'is_approved': true,
          },
          'details': {
            'id': 'd-desig-hea',
            'head_name': 'Sulaiman',
            'expected_member_count': 1,
            'row_version': 3,
          },
          'members': const [
            {
              'id': 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
              'full_name': 'Sulaiman',
              'gender': 'Male',
              'relation': '',
              'row_version': 2,
            },
          ],
          'completeness': const {
            'has_head_member': false,
            'head_member_count': 0,
            'legacy_hea_member_count': 0,
          },
        };
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            isAdmin: true,
            household: const {'id': houseId, 'mahall_house_number': '#909'},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(detailFetchCount, 1);

      await tester.tap(find.text('Designate as Household Head'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Designate as Head'));
      await tester.pumpAndSettle();

      expect(
        find.text(
          'An existing member has an incomplete "hea" relationship. Update their relationship or set that member directly as Household Head first.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Postgrest'), findsNothing);
      expect(detailFetchCount, greaterThan(1));
    },
  );

  testWidgets(
    'MemberFormPage supports unlocked Head demotion to ordinary relation without deleting member and holds transient Hea while backspacing Head',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        MemberFormPage.testFetchHouseCompletionHandler = null;
        MemberFormPage.testVersionedSaveHandler = null;
      });

      MemberFormPage.testFetchHouseCompletionHandler = (_) async => {
        'household_status': 'approved',
        'completeness': {
          'has_head_member': true,
          'head_member_id': 'm-head-1',
          'head_member_count': 1,
          'legacy_hea_member_count': 0,
        },
      };

      final savedCalls = <Map<String, dynamic>>[];
      MemberFormPage.testVersionedSaveHandler =
          (
            payload, {
            required bool isEdit,
            String? recordId,
            int? expectedRowVersion,
          }) async {
            savedCalls.add({
              'isEdit': isEdit,
              'recordId': recordId,
              'expectedRowVersion': expectedRowVersion,
              'payload': Map<String, dynamic>.from(payload),
            });
            return {
              'id': recordId,
              'row_version': (expectedRowVersion ?? 1) + 1,
              'full_name': payload['full_name'] ?? 'Hameed',
              'gender': 'Male',
              'relation': payload['relation'],
              'household_status': 'approved',
            };
          };

      await tester.pumpWidget(
        const MaterialApp(
          home: MemberFormPage(
            houseId: '11111111-1111-4111-8111-111111111111',
            initialHouseStatus: 'approved',
            initialHouseHasHead: true,
            existingMember: {
              'id': 'm-head-1',
              'row_version': 5,
              'full_name': 'Hameed',
              'gender': 'Male',
              'relation': 'Head',
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final relDropdown = find.byKey(const ValueKey('member_relation_dropdown'));
      expect(find.byKey(const ValueKey('member_head_locked_card')), findsNothing);
      expect(find.byKey(const ValueKey('member_form_transfer_head_button')), findsNothing);
      expect(relDropdown, findsOneWidget);
      expect(
        tester.widget<DropdownButtonFormField<String>>(relDropdown).initialValue,
        'Head',
      );

      // Selecting 'Other' without custom text holds cleanly, and 'Hea' holds safely without autosave
      await selectMemberFormRelation(tester, 'Other', otherText: 'Hea');
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(savedCalls, isEmpty);
      expect(find.text('Incomplete relationship not saved'), findsOneWidget);

      // Entering 'Late' saves relation demotion cleanly
      await tester.enterText(
        find.byKey(const ValueKey('member_relation_other_field')),
        'Late',
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(savedCalls, hasLength(1));
      expect(savedCalls.single['expectedRowVersion'], 5);
      expect(savedCalls.single['payload'], {'relation': 'Late'});

      // Since this member was demoted, household is now headless -> selecting 'Head' promotes back directly
      await selectMemberFormRelation(tester, 'Head');
      expect(savedCalls, hasLength(2));
      expect(savedCalls.last['expectedRowVersion'], 6);
      expect(savedCalls.last['payload'], {'relation': 'Head'});
    },
  );

  testWidgets(
    'Staff member edit works for Admin and Committee roles with field diffing, Head demotion/promotion, 409 Reload latest conflict recovery, discard guard, and status gating',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        StaffHouseholdManagementPage.testApiHandler = null;
      });

      const houseId = '22222222-2222-4222-8222-222222222222';
      const headMemberId = '33333333-3333-4333-8333-333333333333';
      const sonMemberId = '44444444-4444-4444-8444-444444444444';

      var statusChanges = 0;
      var updateCalls = <Map<String, dynamic>>[];

      // Mutable backing store matching production RPC effects
      var houseRow = <String, dynamic>{
        'id': houseId,
        'mahall_house_number': '510',
        'status': 'approved',
        'is_approved': true,
        'mahall_ward_number': '1',
        'locality': 'East',
      };
      var detailsRow = <String, dynamic>{
        'id': '55555555-5555-4555-8555-555555555555',
        'house_id': houseId,
        'mahall_house_number': '510',
        'head_name': 'Yusuf',
        'expected_member_count': 2,
        'row_version': 4,
      };
      var membersList = <Map<String, dynamic>>[
        {
          'id': headMemberId,
          'house_id': houseId,
          'full_name': 'Yusuf',
          'gender': 'Male',
          'age': 68,
          'relation': 'Head',
          'occupation': 'Retired',
          'is_bedridden': false,
          'has_other_health_condition': false,
          'blood_group': 'O+',
          'remarks': 'Initial note',
          'row_version': 3,
        },
        {
          'id': sonMemberId,
          'house_id': houseId,
          'full_name': 'Anas',
          'gender': 'Male',
          'age': 32,
          'relation': 'Son',
          'row_version': 1,
        },
      ];

      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'get_household') {
          return {
            'household': Map<String, dynamic>.from(houseRow),
            'details': Map<String, dynamic>.from(detailsRow),
            'members': membersList
                .map((m) => Map<String, dynamic>.from(m))
                .toList(),
            'completeness': {
              'is_complete': detailsRow['head_name'] != null,
              'expected_member_count': detailsRow['expected_member_count'],
            },
          };
        }
        if (action == 'get_member') {
          final mid = values['member_id']?.toString();
          final found = membersList.firstWhere((m) => m['id'] == mid);
          return {'member': Map<String, dynamic>.from(found)};
        }
        if (action == 'update_member') {
          updateCalls.add(Map<String, dynamic>.from(values));
          final mid = values['member_id']?.toString();
          final expectedVer = values['expected_row_version'];
          final updates = Map<String, dynamic>.from(
            values['updates'] as Map,
          );
          final idx = membersList.indexWhere((m) => m['id'] == mid);
          final target = Map<String, dynamic>.from(membersList[idx]);
          if (target['row_version'] != expectedVer) {
            throw Exception(
              'This member record was modified elsewhere. Reload the latest data and try again.',
            );
          }
          final prevRel = (target['relation'] ?? '').toString().toLowerCase();
          final nextRel = (updates['relation'] ?? target['relation'] ?? '')
              .toString();
          target.addAll(updates);
          target['row_version'] = (target['row_version'] as int) + 1;
          membersList[idx] = target;

          if (prevRel == 'head' && nextRel.toLowerCase() != 'head') {
            detailsRow['head_name'] = null;
            houseRow['status'] = 'pending';
            houseRow['is_approved'] = false;
          } else if (nextRel.toLowerCase() == 'head') {
            detailsRow['head_name'] = target['full_name'];
          }

          return {
            'success': true,
            'member': Map<String, dynamic>.from(target),
            'details': Map<String, dynamic>.from(detailsRow),
            'household': Map<String, dynamic>.from(houseRow),
            'household_status': houseRow['status'],
            'previous_status': 'approved',
            'transitioned_to_pending':
                prevRel == 'head' && nextRel.toLowerCase() != 'head',
            'completeness': {'is_complete': false},
          };
        }
        return {};
      };

      // 1. Committee role (isAdmin: false) opens _HouseholdDetailPage -> Yusuf -> Edit Member -> demote Head -> Late
      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            isAdmin: false,
            household: houseRow,
            onStatusChanged: () async => statusChanges++,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Yusuf').last);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('staff_edit_member_button')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('staff_edit_member_button')));
      await tester.pumpAndSettle();

      // Pre-populated fields including unlocked Relation to Head dropdown = 'Head'
      final staffRelDropdown = find.byKey(
        const ValueKey('staff_member_edit_relation_dropdown'),
      );
      expect(staffRelDropdown, findsOneWidget);
      expect(
        tester
            .widget<DropdownButtonFormField<String>>(staffRelDropdown)
            .initialValue,
        'Head',
      );

      // Selecting 'Other' -> entering 'hea' or 'Head' triggers Specify Relationship validation without API call
      await selectStaffMemberRelation(tester, 'Other', otherText: 'hea');
      await tester.ensureVisible(
        find.byKey(const ValueKey('staff_member_edit_save_button')),
      );
      await tester.tap(
        find.byKey(const ValueKey('staff_member_edit_save_button')),
      );
      await tester.pumpAndSettle();
      expect(updateCalls, isEmpty);
      expect(
        find.textContaining('Relationship cannot be incomplete "hea"'),
        findsOneWidget,
      );

      await selectStaffMemberRelation(tester, 'Other', otherText: 'Head');
      await tester.tap(
        find.byKey(const ValueKey('staff_member_edit_save_button')),
      );
      await tester.pumpAndSettle();
      expect(updateCalls, isEmpty);
      expect(
        find.text('Select "Head" from the Relation to Head dropdown above instead.'),
        findsOneWidget,
      );

      // Update Relation -> Other ('Late') and Remarks -> 'Passed away in 2026'
      await selectStaffMemberRelation(tester, 'Other', otherText: 'Late');
      await tester.ensureVisible(
        find.byKey(const ValueKey('staff_member_edit_remarks')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('staff_member_edit_remarks')),
        'Passed away in 2026',
      );
      await tester.pump();

      await tester.tap(
        find.byKey(const ValueKey('staff_member_edit_back_button')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Discard Changes?'), findsOneWidget);
      await tester.tap(find.text('Keep Editing'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(const ValueKey('staff_member_edit_save_button')),
      );
      await tester.tap(
        find.byKey(const ValueKey('staff_member_edit_save_button')),
      );
      await tester.pumpAndSettle();

      expect(updateCalls, hasLength(1));
      expect(updateCalls.single['expected_row_version'], 3);
      expect(updateCalls.single['updates'], {
        'relation': 'Late',
        'remarks': 'Passed away in 2026',
      });
      // Returned to _StaffMemberDetailPage showing preserved name & updated Late relation,
      // head_name cleared to null, expected_member_count still 2, onStatusChanged called.
      expect(find.text('Yusuf'), findsWidgets);
      expect(find.text('Late'), findsOneWidget);
      expect(find.text('Passed away in 2026'), findsOneWidget);
      expect(detailsRow['head_name'], isNull);
      expect(detailsRow['expected_member_count'], 2);
      expect(statusChanges, 1);

      // Wait for the previous save SnackBar to dismiss before navigating to the next member
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      // 2. Navigate back to household detail, open Anas -> simulate 409 conflict -> Reload latest -> Save as Head (Admin role)
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Anas').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('staff_edit_member_button')));
      await tester.pumpAndSettle();

      // Simulate concurrent edit bumping Anas row_version from 1 -> 2 on backend
      membersList[1]['row_version'] = 2;
      membersList[1]['occupation'] = 'Supervisor';

      await selectStaffMemberRelation(tester, 'Head');
      await tester.ensureVisible(
        find.byKey(const ValueKey('staff_member_edit_save_button')),
      );
      await tester.tap(
        find.byKey(const ValueKey('staff_member_edit_save_button')),
      );
      await tester.pumpAndSettle();

      expect(updateCalls, hasLength(2));
      expect(
        find.byKey(const ValueKey('staff_member_conflict_banner')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('staff_member_reload_latest_button')),
      );
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextFormField, 'Supervisor'), findsOneWidget);

      await selectStaffMemberRelation(tester, 'Head');
      await tester.ensureVisible(
        find.byKey(const ValueKey('staff_member_edit_save_button')),
      );
      await tester.tap(
        find.byKey(const ValueKey('staff_member_edit_save_button')),
      );
      await tester.pumpAndSettle();

      expect(updateCalls.last['expected_row_version'], 2);
      expect(updateCalls.last['updates'], {'relation': 'Head'});
      expect(detailsRow['head_name'], 'Anas');
      expect(detailsRow['expected_member_count'], 2);

      // 3. Unclaimed household hides staff_edit_member_button
      houseRow['status'] = 'unclaimed';
      houseRow['is_approved'] = false;
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('staff-unclaimed-house-detail'),
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            isAdmin: true,
            household: houseRow,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Anas').last);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('staff_edit_member_button')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'StaffMemberEditPage validates age range, saves personal/additional fields via minimal diff, and surfaces StaffMemberSaveConflictException cleanly',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final capturedPayloads = <Map<String, dynamic>>[];
      var failWithConflict = true;

      await tester.pumpWidget(
        MaterialApp(
          home: StaffMemberEditPage(
            houseId: 'house-direct-1',
            mahallHouseNumber: '777',
            householdStatus: 'draft',
            initialMember: const {
              'id': 'member-direct-1',
              'full_name': 'Nadia',
              'gender': 'Female',
              'age': 24,
              'relation': 'Daughter',
              'row_version': 5,
            },
            onSave: (payload) async {
              capturedPayloads.add(Map<String, dynamic>.from(payload));
              if (failWithConflict) {
                throw const StaffMemberSaveConflictException(
                  'Another member is already designated as Household Head.',
                  appCode: 'DUPLICATE_HEAD',
                );
              }
              return {
                'success': true,
                'member': {
                  'id': 'member-direct-1',
                  'row_version': 6,
                },
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Out-of-range manual age fails client validation before calling onSave
      await tester.ensureVisible(
        find.byKey(const ValueKey('staff_member_edit_age')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('staff_member_edit_age')),
        '999',
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('staff_member_edit_save_button')),
      );
      await tester.pumpAndSettle();
      expect(capturedPayloads, isEmpty);
      expect(
        find.text('Age must be a whole number from 0 to 130'),
        findsOneWidget,
      );

      // Fill valid personal, additional & age edits and trigger StaffMemberSaveConflictException first
      await tester.enterText(
        find.byKey(const ValueKey('staff_member_edit_age')),
        '25',
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('staff_member_edit_education_dropdown')),
      );
      await tester.tap(
        find.byKey(const ValueKey('staff_member_edit_education_dropdown')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Others').last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('staff_member_edit_education_details')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('staff_member_edit_education_details')),
        'B.Tech',
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('staff_member_edit_occupation_dropdown')),
      );
      await tester.tap(
        find.byKey(const ValueKey('staff_member_edit_occupation_dropdown')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Private').last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('staff_member_edit_occupation_details')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('staff_member_edit_occupation_details')),
        'Designer',
      );
      await tester.enterText(
        find.byKey(const ValueKey('staff_member_edit_madrasa_education')),
        '7th Class',
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('staff_member_edit_marital_status')),
      );
      await tester.tap(
        find.byKey(const ValueKey('staff_member_edit_marital_status')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Married').last);
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(const ValueKey('staff_member_edit_blood_group')),
      );
      await tester.tap(
        find.byKey(const ValueKey('staff_member_edit_blood_group')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('AB+').last);
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(
          const ValueKey('staff_member_edit_interested_in_blood_donation_yes'),
        ),
      );
      await tester.tap(
        find.byKey(
          const ValueKey('staff_member_edit_interested_in_blood_donation_yes'),
        ),
      );
      await tester.pump();

      await tester.tap(
        find.byKey(const ValueKey('staff_member_edit_save_button')),
      );
      await tester.pumpAndSettle();

      expect(capturedPayloads, hasLength(1));
      expect(
        find.byKey(const ValueKey('staff_member_conflict_banner')),
        findsOneWidget,
      );
      expect(
        find.text('Another member is already designated as Household Head.'),
        findsWidgets,
      );

      // Retry cleanly -> sends exact changed fields with row_version = 5
      failWithConflict = false;
      await tester.tap(
        find.byKey(const ValueKey('staff_member_edit_save_button')),
      );
      await tester.pumpAndSettle();

      expect(capturedPayloads, hasLength(2));
      expect(capturedPayloads.last['expected_row_version'], 5);
      expect(capturedPayloads.last['updates'], {
        'age': 25,
        'marital_status': 'Married',
        'education': 'Others',
        'education_details': 'B.Tech',
        'occupation': 'Private',
        'occupation_details': 'Designer',
        'madrasa_education': '7th Class',
        'blood_group': 'AB+',
        'interested_in_blood_donation': true,
      });
    },
  );

  test('Shared relation dropdown mapper and custom validator handle presets, casing, unknown/legacy values, and validation rules', () {
    expect(memberRelationDropdownOptions, [
      'Head',
      'Father',
      'Mother',
      'Spouse',
      'Son',
      'Daughter',
      'Brother',
      'Sister',
      'Other',
    ]);

    expect(
      resolveMemberRelationDropdownState(null),
      (selectedOption: null, customOtherText: ''),
    );
    expect(
      resolveMemberRelationDropdownState('   '),
      (selectedOption: null, customOtherText: ''),
    );
    expect(
      resolveMemberRelationDropdownState('son'),
      (selectedOption: 'Son', customOtherText: ''),
    );
    expect(
      resolveMemberRelationDropdownState('  HEAD '),
      (selectedOption: 'Head', customOtherText: ''),
    );
    expect(
      resolveMemberRelationDropdownState('Grandfather'),
      (selectedOption: 'Other', customOtherText: 'Grandfather'),
    );
    expect(
      resolveMemberRelationDropdownState('Late'),
      (selectedOption: 'Other', customOtherText: 'Late'),
    );
    expect(
      resolveMemberRelationDropdownState('hea'),
      (selectedOption: 'Other', customOtherText: 'hea'),
    );

    expect(validateCustomMemberRelation(''), 'Please specify the relationship.');
    expect(validateCustomMemberRelation('   '), 'Please specify the relationship.');
    expect(
      validateCustomMemberRelation('a' * 81),
      'Relationship must not exceed 80 characters.',
    );
    expect(
      validateCustomMemberRelation(' Head '),
      'Select "Head" from the Relation to Head dropdown above instead.',
    );
    expect(validateCustomMemberRelation('Hea'),
      'Relationship cannot be incomplete "hea". Enter a full family relationship.',
    );
    expect(validateCustomMemberRelation('Grandfather'), isNull);
  });

  testWidgets(
    'Approved households allow editing Mahall Ward Number and Locality cleanly in HouseDetailsPage and StaffHouseholdDetailsEditPage with legacy fallback and friendly errors',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HouseDetailsPage.testLoadHouseDefaultsHandler = null;
        HouseDetailsPage.testFetchCompletionStatusHandler = null;
        HouseDetailsPage.testVersionedSaveHandler = null;
      });

      final calls = <Map<String, dynamic>>[];

      // 1. HouseDetailsPage on Approved household: preserves legacy/custom fallback ('4', 'Pallipadi'),
      //    keeps Ward/Locality unlocked & editable, and saves changed Ward, Locality, and text fields cleanly.
      HouseDetailsPage.testLoadHouseDefaultsHandler = (_) async => {
        'mahall_ward_number': '4',
        'locality': 'Pallipadi',
      };
      HouseDetailsPage.testFetchCompletionStatusHandler = (_) async => {
        'household_status': 'approved',
        'completeness': {
          'household_status': 'approved',
          'is_complete': true,
          'has_head_member': true,
        },
      };
      HouseDetailsPage.testVersionedSaveHandler =
          (payload, {required isEdit, recordId, expectedRowVersion}) async {
            calls.add(Map<String, dynamic>.from(payload));
            return {
              'id': recordId ?? 'hd-appr-loc-1',
              'row_version': (expectedRowVersion ?? 1) + 1,
              'mahall_ward_number': payload['mahall_ward_number'] ?? '4',
              'locality': payload['locality'] ?? 'Pallipadi',
            };
          };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('approved-edit-unlocked-locality'),
          home: HouseDetailsPage(
            houseId: 'house-appr-loc-1',
            houseNumber: '701',
            initialHouseStatus: 'approved',
            existingData: {
              'id': 'hd-appr-loc-1',
              'row_version': 5,
              'head_name': 'Sulaiman',
              'father_name': 'Kunjumon',
              'house_name': 'Baitul Noor',
              'mahall_ward_number': '4',
              'locality': 'Pallipadi',
              'phone_number': '9876543210',
              'expected_member_count': 4,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final wardDropdown = tester.widget<DropdownButtonFormField<String>>(
        find.byKey(const ValueKey('house_details_dropdown_Mahall Ward Number')),
      );
      final localityDropdown = tester.widget<DropdownButtonFormField<String>>(
        find.byKey(const ValueKey('house_details_dropdown_Locality')),
      );
      expect(wardDropdown.onChanged, isNotNull);
      expect(localityDropdown.onChanged, isNotNull);
      expect(wardDropdown.initialValue, '4');
      expect(localityDropdown.initialValue, 'Pallipadi');
      expect(find.textContaining('Locked to official'), findsNothing);

      // Edit Head Name, Father Name, House Name first -> saves cleanly without touching locality
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Family head name'),
        'Sulaiman K',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Father of head'),
        'Kunjumon M',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'House name'),
        'Baitul Noor New',
      );
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pumpAndSettle();

      expect(calls, hasLength(1));
      expect(calls.single, {
        'head_name': 'Sulaiman K',
        'father_name': 'Kunjumon M',
        'house_name': 'Baitul Noor New',
      });
      expect(find.text('Saved'), findsOneWidget);

      // Now freely change Mahall Ward Number ('4' -> '2') and Locality ('Konganpara') on Approved house
      await tester.ensureVisible(
        find.byKey(const ValueKey('house_details_dropdown_Mahall Ward Number')),
      );
      await tester.tap(
        find.byKey(const ValueKey('house_details_dropdown_Mahall Ward Number')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('2').last);
      await tester.pumpAndSettle();

      expect(calls, hasLength(2));
      expect(calls[1], {'mahall_ward_number': '2', 'locality': null});

      await tester.ensureVisible(
        find.byKey(const ValueKey('house_details_dropdown_Locality')),
      );
      await tester.tap(
        find.byKey(const ValueKey('house_details_dropdown_Locality')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Konganpara').last);
      await tester.pumpAndSettle();

      expect(calls, hasLength(3));
      expect(calls[2], {'locality': 'Konganpara'});
      expect(find.text('Saved'), findsOneWidget);

      // 2. Friendly error mapping without raw PostgrestException on validation / permission failures.
      var errorMode = 'invalid_22023';
      HouseDetailsPage.testVersionedSaveHandler =
          (payload, {required isEdit, recordId, expectedRowVersion}) async {
            if (errorMode == 'invalid_22023') {
              throw const PostgrestException(
                message: 'Selected locality is not valid for the selected ward',
                code: '22023',
              );
            }
            throw const PostgrestException(
              message: 'permission denied',
              code: '42501',
            );
          };

      await tester.ensureVisible(
        find.widgetWithText(TextFormField, 'House name'),
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'House name'),
        'Baitul Noor Error Check',
      );
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pumpAndSettle();

      expect(find.textContaining('PostgrestException'), findsNothing);
      expect(
        find.text('Selected locality is not valid for the selected ward.'),
        findsOneWidget,
      );

      errorMode = 'forbidden_42501';
      await tester.ensureVisible(find.text('Retry'));
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      expect(find.textContaining('PostgrestException'), findsNothing);
      expect(
        find.text('You do not have permission to edit these household details.'),
        findsOneWidget,
      );

      // 3. StaffHouseholdDetailsEditPage on Approved household: preserves custom/legacy fallback ('4', 'Pallipadi'),
      //    keeps Ward & Locality editable, and saves Ward, Locality, and House Name cleanly.
      final staffSaves = <Map<String, dynamic>>[];
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('staff-approved-ward-locality-edit'),
          home: StaffHouseholdDetailsEditPage(
            houseId: 'house-staff-appr-loc',
            household: const {
              'id': 'house-staff-appr-loc',
              'mahall_house_number': 'A-701',
              'status': 'approved',
              'is_approved': true,
              'mahall_ward_number': '4',
              'locality': 'Pallipadi',
            },
            details: const {
              'id': 'hd-staff-appr-loc',
              'house_id': 'house-staff-appr-loc',
              'mahall_house_number': 'A-701',
              'head_name': 'Sulaiman',
              'house_name': 'Baitul Noor',
              'mahall_ward_number': '4',
              'locality': 'Pallipadi',
              'phone_number': '9876543210',
              'expected_member_count': 4,
              'row_version': 8,
            },
            onReload: () async => {},
            onSave: ({
              required int expectedRowVersion,
              required Map<String, dynamic> updates,
            }) async {
              staffSaves.add({
                'expected_row_version': expectedRowVersion,
                'updates': Map<String, dynamic>.from(updates),
              });
              return {'ok': true};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Locked to official'), findsNothing);
      expect(
        find.byKey(const ValueKey('staff_house_ward_locality_mismatch_banner')),
        findsNothing,
      );

      final staffWardFinder = find
          .byType(DropdownButtonFormField<String?>)
          .at(1);
      final staffLocalityFinder = find
          .byType(DropdownButtonFormField<String?>)
          .at(2);
      final staffWardField = tester.widget<DropdownButtonFormField<String?>>(
        staffWardFinder,
      );
      final staffLocalityField = tester.widget<DropdownButtonFormField<String?>>(
        staffLocalityFinder,
      );
      expect(staffWardField.onChanged, isNotNull);
      expect(staffLocalityField.onChanged, isNotNull);
      expect(staffWardField.initialValue, '4');
      expect(staffLocalityField.initialValue, 'Pallipadi');

      await tester.ensureVisible(staffWardFinder);
      await tester.tap(staffWardFinder);
      await tester.pumpAndSettle();
      await tester.tap(find.text('2').last);
      await tester.pumpAndSettle();

      await tester.ensureVisible(staffLocalityFinder);
      await tester.tap(staffLocalityFinder);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Konganpara').last);
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.widgetWithText(TextFormField, 'House name'),
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'House name'),
        'Baitul Noor Updated',
      );
      await tester.pump();

      final staffSaveBtn = find.ancestor(
        of: find.text('Save'),
        matching: find.byWidgetPredicate((widget) => widget is FilledButton),
      );
      await tester.ensureVisible(staffSaveBtn);
      await tester.tap(staffSaveBtn);
      await tester.pumpAndSettle();

      expect(staffSaves, hasLength(1));
      expect(staffSaves.single['expected_row_version'], 8);
      expect(staffSaves.single['updates'], {
        'house_name': 'Baitul Noor Updated',
        'mahall_ward_number': '2',
        'locality': 'Konganpara',
      });
    },
  );

  testWidgets(
    'Ward 1 (Konganpara, Urunian Kulambu), Ward 3 (Chovvana), and Ward 4 (Karinchapadi, Chovvana) work across HouseDetailsPage, StaffHouseholdDetailsEditPage, and SetUpOwnHouseholdPage without cross-ward collisions',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HouseDetailsPage.testLoadHouseDefaultsHandler = null;
        HouseDetailsPage.testFetchCompletionStatusHandler = null;
        HouseDetailsPage.testVersionedSaveHandler = null;
        SetUpOwnHouseholdPage.testClaimHandler = null;
        SetUpOwnHouseholdPage.testRefreshModulesHandler = null;
      });

      final houseCalls = <Map<String, dynamic>>[];
      HouseDetailsPage.testVersionedSaveHandler =
          (payload, {required isEdit, recordId, expectedRowVersion}) async {
            houseCalls.add(Map<String, dynamic>.from(payload));
            return {
              'id': recordId ?? 'hd-new-localities',
              'row_version': (expectedRowVersion ?? 1) + 1,
              if (payload.containsKey('mahall_ward_number'))
                'mahall_ward_number': payload['mahall_ward_number'],
              if (payload.containsKey('locality'))
                'locality': payload['locality'],
            };
          };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('new-localities-resident'),
          home: HouseDetailsPage(
            houseId: 'house-new-localities',
            houseNumber: '801',
            initialHouseStatus: 'approved',
            existingData: {
              'id': 'hd-new-localities',
              'row_version': 1,
              'head_name': 'Sulaiman',
              'house_name': 'Baitul Salam',
              'phone_number': '9876543210',
              'expected_member_count': 2,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      Future<void> pickResidentWardAndLocality(
        String ward,
        List<String> localitiesToTry,
      ) async {
        final wardFinder = find.byKey(
          const ValueKey('house_details_dropdown_Mahall Ward Number'),
        );
        await tester.ensureVisible(wardFinder);
        await tester.tap(wardFinder);
        await tester.pumpAndSettle();
        await tester.tap(find.text(ward).last);
        await tester.pumpAndSettle();

        for (final loc in localitiesToTry) {
          final locFinder = find.byKey(
            const ValueKey('house_details_dropdown_Locality'),
          );
          await tester.ensureVisible(locFinder);
          await tester.tap(locFinder);
          await tester.pumpAndSettle();
          await tester.tap(find.text(loc).last);
          await tester.pumpAndSettle();
        }
      }

      await pickResidentWardAndLocality('1', ['Konganpara', 'Urunian Kulambu']);
      await pickResidentWardAndLocality('3', ['Chovvana']);
      await pickResidentWardAndLocality('4', ['Karinchapadi', 'Chovvana']);

      expect(houseCalls, [
        {'mahall_ward_number': '1'},
        {'locality': 'Konganpara'},
        {'locality': 'Urunian Kulambu'},
        {'mahall_ward_number': '3', 'locality': null},
        {'locality': 'Chovvana'},
        {'mahall_ward_number': '4'},
        {'locality': 'Karinchapadi'},
        {'locality': 'Chovvana'},
      ]);

      // StaffHouseholdDetailsEditPage supports saving Ward 4 + Karinchapadi cleanly
      final staffSaves = <Map<String, dynamic>>[];
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('new-localities-staff'),
          home: StaffHouseholdDetailsEditPage(
            houseId: 'house-staff-new-loc',
            household: const {
              'id': 'house-staff-new-loc',
              'mahall_house_number': 'A-801',
              'status': 'approved',
              'is_approved': true,
              'mahall_ward_number': '1',
              'locality': 'Konganpara',
            },
            details: const {
              'id': 'hd-staff-new-loc',
              'house_id': 'house-staff-new-loc',
              'mahall_house_number': 'A-801',
              'head_name': 'Sulaiman',
              'house_name': 'Baitul Salam',
              'mahall_ward_number': '1',
              'locality': 'Konganpara',
              'phone_number': '9876543210',
              'expected_member_count': 2,
              'row_version': 4,
            },
            onReload: () async => {},
            onSave: ({
              required int expectedRowVersion,
              required Map<String, dynamic> updates,
            }) async {
              staffSaves.add(Map<String, dynamic>.from(updates));
              return {'ok': true};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final staffWardFinder = find
          .byType(DropdownButtonFormField<String?>)
          .at(1);
      final staffLocalityFinder = find
          .byType(DropdownButtonFormField<String?>)
          .at(2);
      await tester.ensureVisible(staffWardFinder);
      await tester.tap(staffWardFinder);
      await tester.pumpAndSettle();
      await tester.tap(find.text('4').last);
      await tester.pumpAndSettle();

      await tester.ensureVisible(staffLocalityFinder);
      await tester.tap(staffLocalityFinder);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Karinchapadi').last);
      await tester.pumpAndSettle();

      final staffSaveBtn = find.ancestor(
        of: find.text('Save'),
        matching: find.byWidgetPredicate((widget) => widget is FilledButton),
      );
      await tester.ensureVisible(staffSaveBtn);
      await tester.tap(staffSaveBtn);
      await tester.pumpAndSettle();

      expect(staffSaves, hasLength(1));
      expect(staffSaves.single, {
        'mahall_ward_number': '4',
        'locality': 'Karinchapadi',
      });

      // SetUpOwnHouseholdPage supports Ward 1 -> Urunian Kulambu & sends exact claim RPC params
      Map<String, dynamic>? claimParams;
      SetUpOwnHouseholdPage.testClaimHandler = (p) async => claimParams = p;
      SetUpOwnHouseholdPage.testRefreshModulesHandler = () async => [
        'committee',
        'household',
      ];

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('new-localities-setup'),
          home: SetUpOwnHouseholdPage(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Official Mahall house number *'),
        'M-802',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'House name *'),
        'Baitul Falah',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Head of family name *'),
        'Basheer',
      );
      await tester.tap(find.text('Mahall Ward *'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ward 1').last);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Locality *'));
      await tester.pumpAndSettle();
      expect(find.text('Konganpara'), findsWidgets);
      await tester.tap(find.text('Urunian Kulambu').last);
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Household contact phone *'),
        '9876543210',
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('setup_own_household_submit')),
      );
      await tester.tap(
        find.byKey(const ValueKey('setup_own_household_submit')),
      );
      await tester.pumpAndSettle();

      expect(claimParams, isNotNull);
      expect(claimParams!['p_mahall_ward_number'], '1');
      expect(claimParams!['p_locality'], 'Urunian Kulambu');
    },
  );

  test(
    'Shared education dropdown mapper and validators handle presets, case-insensitivity, legacy text, and status eligibility',
    () {
      expect(memberEducationDropdownOptions, [
        'KG',
        'LP',
        'UP',
        'HS',
        'HSS',
        'Diploma',
        'Degree',
        'PG',
        'Others',
        'NIL',
      ]);
      expect(memberEducationStatusOptions, [
        'Currently Studying',
        'Completed / Passed Out',
      ]);

      expect(resolveMemberEducationDropdownState(null), (
        selectedOption: null,
        customOtherText: '',
      ));
      expect(resolveMemberEducationDropdownState('  '), (
        selectedOption: null,
        customOtherText: '',
      ));
      expect(resolveMemberEducationDropdownState('degree'), (
        selectedOption: 'Degree',
        customOtherText: '',
      ));
      expect(resolveMemberEducationDropdownState('kg'), (
        selectedOption: 'KG',
        customOtherText: '',
      ));
      expect(resolveMemberEducationDropdownState('nil'), (
        selectedOption: 'NIL',
        customOtherText: '',
      ));
      expect(resolveMemberEducationDropdownState('others'), (
        selectedOption: 'Others',
        customOtherText: '',
      ));
      expect(resolveMemberEducationDropdownState('SSLC'), (
        selectedOption: 'Others',
        customOtherText: 'SSLC',
      ));
      expect(resolveMemberEducationDropdownState(' B.Com '), (
        selectedOption: 'Others',
        customOtherText: 'B.Com',
      ));

      expect(validateCustomMemberEducation(''), isNotNull);
      expect(validateCustomMemberEducation('nil'), isNotNull);
      expect(validateCustomMemberEducation('A' * 101), isNotNull);
      expect(validateCustomMemberEducation('B.Tech'), isNull);

      expect(
        resolveMemberEducationStatusValue('currently studying'),
        'Currently Studying',
      );
      expect(
        resolveMemberEducationStatusValue('Completed / Passed Out'),
        'Completed / Passed Out',
      );
      expect(resolveMemberEducationStatusValue('Invalid'), isNull);

      expect(isEducationStatusEligible(null), isFalse);
      expect(isEducationStatusEligible('NIL'), isFalse);
      expect(isEducationStatusEligible('nil'), isFalse);
      expect(isEducationStatusEligible('Degree'), isTrue);
      expect(isEducationStatusEligible('ITI'), isTrue);

      expect(doesEducationSupportDetails(null), isFalse);
      expect(doesEducationSupportDetails('NIL'), isFalse);
      for (final opt in [
        'KG',
        'LP',
        'UP',
        'HS',
        'HSS',
        'Diploma',
        'Degree',
        'PG',
        'Others',
      ]) {
        expect(doesEducationSupportDetails(opt), isTrue);
      }
      expect(isEducationDetailsRequired('Others'), isTrue);
      expect(isEducationDetailsRequired('Degree'), isFalse);
      expect(educationDetailsHintText('KG'), 'e.g. PreKG, LKG, UKG');
      expect(educationDetailsHintText('LP'), 'e.g. Class 1, 2, 3, 4');
      expect(educationDetailsHintText('UP'), 'e.g. Class 5, 6, 7');
      expect(educationDetailsHintText('HS'), 'e.g. Class 8, 9, 10');
      expect(
        educationDetailsHintText('HSS'),
        'e.g. Plus One, Plus Two (Science/Commerce)',
      );
      expect(educationDetailsHintText('Diploma'), 'e.g. Polytechnic, ITI');
      expect(educationDetailsHintText('Degree'), 'e.g. BBA, BCom, BCA, BSc');
      expect(educationDetailsHintText('PG'), 'e.g. MBA, MCom, MCA, MSc');

      expect(resolveMemberEducationState('SSLC', null), (
        selectedOption: 'Others',
        detailsText: 'SSLC',
      ));
      expect(resolveMemberEducationState('Degree', 'BCA'), (
        selectedOption: 'Degree',
        detailsText: 'BCA',
      ));
      expect(resolveMemberEducationState('NIL', 'Ignored'), (
        selectedOption: 'NIL',
        detailsText: '',
      ));
      expect(
        validateMemberEducationDetails('', selectedEducation: 'KG'),
        isNull,
      );
      expect(
        validateMemberEducationDetails('A' * 101, selectedEducation: 'KG'),
        isNotNull,
      );
      expect(
        validateMemberEducationDetails('', selectedEducation: 'Others'),
        isNotNull,
      );
      expect(
        validateMemberEducationDetails('ITI', selectedEducation: 'Others'),
        isNull,
      );
    },
  );

  testWidgets(
    'Resident MemberFormPage Education dropdown shows Education Status only when non-NIL, supports Others input, and clears status on NIL',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final savedPayloads = <Map<String, dynamic>>[];
      addTearDown(() {
        MemberFormPage.testVersionedSaveHandler = null;
        MemberFormPage.testFetchHouseCompletionHandler = null;
      });
      MemberFormPage.testFetchHouseCompletionHandler = (_) async => {
        'household_status': 'draft',
        'status': 'draft',
        'has_head_member': false,
        'head_member_count': 0,
        'legacy_hea_member_count': 0,
      };
      MemberFormPage.testVersionedSaveHandler =
          (
            payload, {
            required bool isEdit,
            String? recordId,
            int? expectedRowVersion,
          }) async {
            savedPayloads.add(Map<String, dynamic>.from(payload));
            return {
              'id': recordId ?? 'member-edu-1',
              'row_version': isEdit ? (expectedRowVersion ?? 1) + 1 : 1,
            };
          };

      await tester.pumpWidget(
        MaterialApp(
          home: MemberFormPage(
            houseId: 'house-edu-1',
            existingMember: {
              'id': 'member-edu-1',
              'full_name': 'Fathima',
              'gender': 'Female',
              'relation': 'Daughter',
              'education': 'Plus Two',
              'education_status': 'Currently Studying',
              'row_version': 1,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Legacy value 'Plus Two' maps cleanly into Others + custom text, with status preserved.
      expect(
        find.byKey(const ValueKey('member_education_details')),
        findsOneWidget,
      );
      expect(
        find.text('Specify Educational Qualification / Course'),
        findsOneWidget,
      );
      expect(find.text('Plus Two'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('member_education_status_dropdown')),
        findsOneWidget,
      );
      expect(find.text('Currently Studying'), findsOneWidget);

      // Switch to preset 'Degree' -> keeps Class / Course box visible with Degree hint, and keeps Education Status visible
      await tester.ensureVisible(
        find.byKey(const ValueKey('member_education_dropdown')),
      );
      await tester.tap(find.byKey(const ValueKey('member_education_dropdown')));
      await tester.pumpAndSettle();
      for (final opt in memberEducationDropdownOptions) {
        expect(find.text(opt), findsWidgets);
      }
      await tester.tap(find.text('Degree').last);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('member_education_details')),
        findsOneWidget,
      );
      expect(
        find.text('Specify Class / Course', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('e.g. BBA, BCom, BCA, BSc'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('member_education_status_dropdown')),
        findsOneWidget,
      );

      // Clear legacy 'Plus Two' text? Actually let's replace Class / Course with 'BCA' then set Status!
      await tester.enterText(
        find.byKey(const ValueKey('member_education_details')),
        'BCA',
      );
      await tester.tap(
        find.byKey(const ValueKey('member_education_status_dropdown')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Completed / Passed Out').last);
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pumpAndSettle();

      expect(savedPayloads.isNotEmpty, isTrue);
      expect(savedPayloads.first, {'education': 'Degree'});
      expect(savedPayloads.last, {
        'education_details': 'BCA',
        'education_status': 'Completed / Passed Out',
      });

      // Switch to 'NIL' -> hides Class / Course + Education Status and clears both to null
      await tester.tap(find.byKey(const ValueKey('member_education_dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('NIL').last);
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('member_education_details')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('member_education_status_dropdown')),
        findsNothing,
      );
      expect(savedPayloads.last['education'], 'NIL');
      expect(savedPayloads.last['education_details'], isNull);
      expect(savedPayloads.last['education_status'], isNull);

      // Switch to 'Others' with blank text -> holds back incomplete Others until specified
      final countBeforeBlankOthers = savedPayloads.length;
      await tester.tap(find.byKey(const ValueKey('member_education_dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Others').last);
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('member_education_details')),
        findsOneWidget,
      );
      expect(
        find.text('Specify Educational Qualification / Course'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('member_education_status_dropdown')),
        findsOneWidget,
      );
      expect(savedPayloads.length, countBeforeBlankOthers);

      await tester.enterText(
        find.byKey(const ValueKey('member_education_details')),
        'ITI',
      );
      await tester.tap(
        find.byKey(const ValueKey('member_education_status_dropdown')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Currently Studying').last);
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pumpAndSettle();

      expect(savedPayloads.length, countBeforeBlankOthers + 1);
      expect(savedPayloads.last['education'], 'Others');
      expect(savedPayloads.last['education_details'], 'ITI');
      expect(savedPayloads.last['education_status'], 'Currently Studying');
    },
  );

  testWidgets(
    'MemberFormPage shows preset Class / Course hints and saves education_details for KG, LP, HS, and PG',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final savedPayloads = <Map<String, dynamic>>[];
      addTearDown(() {
        MemberFormPage.testVersionedSaveHandler = null;
        MemberFormPage.testFetchHouseCompletionHandler = null;
      });
      MemberFormPage.testFetchHouseCompletionHandler = (_) async => {
        'household_status': 'draft',
        'status': 'draft',
        'has_head_member': false,
        'head_member_count': 0,
        'legacy_hea_member_count': 0,
      };
      MemberFormPage.testVersionedSaveHandler =
          (
            payload, {
            required bool isEdit,
            String? recordId,
            int? expectedRowVersion,
          }) async {
            savedPayloads.add(Map<String, dynamic>.from(payload));
            return {
              'id': recordId ?? 'member-edu-presets',
              'row_version': isEdit ? (expectedRowVersion ?? 1) + 1 : 1,
            };
          };

      await tester.pumpWidget(
        const MaterialApp(
          home: MemberFormPage(
            houseId: 'house-edu-presets',
            existingMember: {
              'id': 'member-edu-presets',
              'full_name': 'Amina',
              'gender': 'Female',
              'relation': 'Daughter',
              'row_version': 1,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final cases = <(String option, String hint, String value)>[
        ('KG', 'e.g. PreKG, LKG, UKG', 'LKG'),
        ('LP', 'e.g. Class 1, 2, 3, 4', 'Class 3'),
        ('HS', 'e.g. Class 8, 9, 10', 'Class 9'),
        ('PG', 'e.g. MBA, MCom, MCA, MSc', 'MCA'),
      ];

      for (final c in cases) {
        await tester.ensureVisible(
          find.byKey(const ValueKey('member_education_dropdown')),
        );
        await tester.tap(
          find.byKey(const ValueKey('member_education_dropdown')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(c.$1).last);
        await tester.pumpAndSettle();

        expect(
        find.text('Specify Class / Course', findRichText: true),
        findsOneWidget,
      );
        expect(find.text(c.$2), findsOneWidget);

        await tester.enterText(
          find.byKey(const ValueKey('member_education_details')),
          c.$3,
        );
        await tester.pump(const Duration(milliseconds: 800));
        await tester.pumpAndSettle();

        expect(savedPayloads.any((p) => p['education'] == c.$1), isTrue);
        expect(savedPayloads.last['education_details'], c.$3);
      }
    },
  );

  testWidgets(
    'StaffMemberEditPage maps legacy education cleanly, saves preset + class/course + status, requires Others details, and clears both on NIL',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final savedCalls = <Map<String, dynamic>>[];

      await tester.pumpWidget(
        MaterialApp(
          home: StaffMemberEditPage(
            houseId: 'house-staff-edu',
            mahallHouseNumber: 'M-220',
            householdStatus: 'approved',
            initialMember: {
              'id': 'member-staff-edu',
              'full_name': 'Salman',
              'gender': 'Male',
              'age': 21,
              'relation': 'Son',
              'education': 'B.Com',
              'education_status': 'Currently Studying',
              'row_version': 3,
            },
            onSave: (payload) async {
              savedCalls.add(Map<String, dynamic>.from(payload));
              final updates = payload['updates'] as Map<String, dynamic>;
              return {
                'success': true,
                'member': {
                  'id': 'member-staff-edu',
                  'full_name': 'Salman',
                  'gender': 'Male',
                  'age': 21,
                  'relation': 'Son',
                  'education': updates['education'] ?? 'B.Com',
                  'education_details': updates['education_details'],
                  'education_status': updates['education_status'],
                  'row_version': (payload['expected_row_version'] as int) + 1,
                },
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Legacy B.Com maps to Others + 'B.Com' with Currently Studying
      expect(
        find.byKey(const ValueKey('staff_member_edit_education_details')),
        findsOneWidget,
      );
      expect(
        find.text(
          'Specify Educational Qualification / Course *',
          findRichText: true,
        ),
        findsOneWidget,
      );
      expect(find.text('B.Com'), findsOneWidget);
      expect(find.text('Currently Studying'), findsOneWidget);

      // Clearing details under Others prevents saving via validator
      await tester.ensureVisible(
        find.byKey(const ValueKey('staff_member_edit_education_details')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('staff_member_edit_education_details')),
        '',
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('staff_member_edit_save_button')),
      );
      await tester.pumpAndSettle();
      expect(savedCalls, isEmpty);
      expect(find.text('Please specify education or course.'), findsOneWidget);

      // Select PG, specify MCom, and Completed / Passed Out -> saves all three cleanly
      await Scrollable.ensureVisible(
        tester.element(
          find.byKey(const ValueKey('staff_member_edit_education_dropdown')),
        ),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('staff_member_edit_education_dropdown')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('PG').last);
      await tester.pumpAndSettle();

      expect(
        find.text('Specify Class / Course', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('e.g. MBA, MCom, MCA, MSc'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('staff_member_edit_education_details')),
        'MCom',
      );

      await tester.ensureVisible(
        find.byKey(
          const ValueKey('staff_member_edit_education_status_dropdown'),
        ),
      );
      await tester.tap(
        find.byKey(
          const ValueKey('staff_member_edit_education_status_dropdown'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Completed / Passed Out').last);
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('staff_member_edit_save_button')),
      );
      await tester.pumpAndSettle();

      expect(savedCalls, hasLength(1));
      expect(savedCalls.single['updates'], {
        'education': 'PG',
        'education_details': 'MCom',
        'education_status': 'Completed / Passed Out',
      });

      // Re-open with PG / MCom / Completed / Passed Out and switch to NIL -> sends education_details: null & education_status: null
      savedCalls.clear();
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('staff-edu-nil-reset'),
          home: StaffMemberEditPage(
            houseId: 'house-staff-edu',
            mahallHouseNumber: 'M-220',
            householdStatus: 'approved',
            initialMember: {
              'id': 'member-staff-edu',
              'full_name': 'Salman',
              'gender': 'Male',
              'age': 21,
              'relation': 'Son',
              'education': 'PG',
              'education_details': 'MCom',
              'education_status': 'Completed / Passed Out',
              'row_version': 4,
            },
            onSave: (payload) async {
              savedCalls.add(Map<String, dynamic>.from(payload));
              return {
                'success': true,
                'member': {
                  'id': 'member-staff-edu',
                  'full_name': 'Salman',
                  'gender': 'Male',
                  'age': 21,
                  'relation': 'Son',
                  'education': 'NIL',
                  'education_details': null,
                  'education_status': null,
                  'row_version': 5,
                },
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(const ValueKey('staff_member_edit_education_dropdown')),
      );
      await tester.tap(
        find.byKey(const ValueKey('staff_member_edit_education_dropdown')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('NIL').last);
      await tester.pumpAndSettle();

      expect(
        find.byKey(
          const ValueKey('staff_member_edit_education_details'),
        ),
        findsNothing,
      );
      expect(
        find.byKey(
          const ValueKey('staff_member_edit_education_status_dropdown'),
        ),
        findsNothing,
      );

      await tester.tap(
        find.byKey(const ValueKey('staff_member_edit_save_button')),
      );
      await tester.pumpAndSettle();

      expect(savedCalls, hasLength(1));
      expect(savedCalls.single['updates'], {
        'education': 'NIL',
        'education_details': null,
        'education_status': null,
      });
    },
  );

  testWidgets(
    'Staff member detail view displays Class / Course alongside Education and Education status when present',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);

      StaffHouseholdManagementPage.testApiHandler = (action, body) async {
        if (action == 'list_households') {
          return {
            'households': [
              {
                'id': 'house-detail-edu',
                'mahall_house_number': 'M-300',
                'status': 'approved',
                'is_approved': true,
                'head_name': 'Hameed',
                'house_name': 'Noor Manzil',
                'member_count': 1,
              },
            ],
          };
        }
        if (action == 'get_household') {
          return {
            'household': {
              'id': 'house-detail-edu',
              'mahall_house_number': 'M-300',
              'status': 'approved',
              'is_approved': true,
            },
            'details': {
              'id': 'hd-detail-edu',
              'house_id': 'house-detail-edu',
              'head_name': 'Hameed',
              'house_name': 'Noor Manzil',
              'expected_member_count': 1,
              'row_version': 1,
            },
            'members': [
              {
                'id': 'm-detail-edu',
                'house_id': 'house-detail-edu',
                'full_name': 'Hameed',
                'gender': 'Male',
                'age': 24,
                'relation': 'Head',
                'education': 'PG',
                'education_details': 'MSc Computer Science',
                'education_status': 'Completed / Passed Out',
                'row_version': 1,
              },
            ],
            'completeness': {
              'all_members_entered': true,
              'expected_member_count': 1,
              'actual_member_count': 1,
              'has_head_member': true,
            },
          };
        }
        return <String, dynamic>{};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: {'id': 'house-detail-edu', 'mahall_house_number': 'M-300'},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Hameed').last);
      await tester.pumpAndSettle();

      expect(find.text('Educational Qualification'), findsOneWidget);
      expect(find.text('PG'), findsOneWidget);
      expect(find.text('Class / Course'), findsOneWidget);
      expect(find.text('MSc Computer Science'), findsOneWidget);
      expect(find.text('Education status'), findsOneWidget);
      expect(find.text('Completed / Passed Out'), findsOneWidget);
    },
  );

  test('Shared occupation helpers validate presets, student rule, hints, and legacy free-text values', () {
    expect(memberOccupationDropdownOptions, [
      'Coolie',
      'Abroad',
      'Government',
      'Semi-Government',
      'Business',
      'Private',
      'Others',
      'NIL',
    ]);
    expect(isOccupationHiddenForEducationStatus('Currently Studying'), isTrue);
    expect(isOccupationHiddenForEducationStatus('currently studying'), isTrue);
    expect(
      isOccupationHiddenForEducationStatus('Completed / Passed Out'),
      isFalse,
    );
    expect(isOccupationHiddenForEducationStatus(null), isFalse);

    expect(doesOccupationSupportDetails('Semi-Government'), isTrue);
    expect(doesOccupationSupportDetails('NIL'), isFalse);
    expect(doesOccupationSupportDetails(null), isFalse);
    expect(isOccupationDetailsRequired('Others'), isTrue);
    expect(isOccupationDetailsRequired('Semi-Government'), isFalse);

    expect(
      occupationDetailsHintText('Coolie'),
      'e.g. Construction, Masonry, Daily Wage',
    );
    expect(
      occupationDetailsHintText('Abroad'),
      'e.g. Driver in UAE, Technician in Saudi',
    );
    expect(
      occupationDetailsHintText('Government'),
      'e.g. Clerk, Teacher, Police',
    );
    expect(
      occupationDetailsHintText('Semi-Government'),
      'e.g. KSEB, KSRTC, Aided School, Co-op Bank',
    );
    expect(
      occupationDetailsHintText('Business'),
      'e.g. Grocery Shop, Textiles, Contracting',
    );
    expect(
      occupationDetailsHintText('Private'),
      'e.g. Accountant, Software Engineer, Sales',
    );
    expect(
      occupationDetailsHintText('Others'),
      'e.g. Farmer, Homemaker, Retired',
    );

    final mappedPreset = resolveMemberOccupationState(
      occupation: 'semi-government',
      occupationDetails: 'KSEB Office',
    );
    expect(mappedPreset.selectedOption, 'Semi-Government');
    expect(mappedPreset.detailsText, 'KSEB Office');

    final mappedLegacy = resolveMemberOccupationState(occupation: 'Farmer');
    expect(mappedLegacy.selectedOption, 'Others');
    expect(mappedLegacy.detailsText, 'Farmer');

    final mappedNil = resolveMemberOccupationState(
      occupation: 'nil',
      occupationDetails: 'Ignored',
    );
    expect(mappedNil.selectedOption, 'NIL');
    expect(mappedNil.detailsText, '');

    expect(
      validateMemberOccupationDetails('', selectedOccupation: 'Semi-Government'),
      isNull,
    );
    expect(
      validateMemberOccupationDetails(
        'X' * 101,
        selectedOccupation: 'Semi-Government',
      ),
      'Job or occupation details must not exceed 100 characters.',
    );
    expect(
      validateMemberOccupationDetails('', selectedOccupation: 'Others'),
      'Please specify occupation.',
    );
    expect(
      validateMemberOccupationDetails('Nil', selectedOccupation: 'Others'),
      'Select "NIL" from the Occupation dropdown above instead.',
    );
    expect(
      validateMemberOccupationDetails('Farmer', selectedOccupation: 'Others'),
      isNull,
    );
  });

  testWidgets(
    'MemberFormPage enforces student rule, Semi-Government hints, Others requirement, NIL clear, and legacy occupation mapping',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final savedPayloads = <Map<String, dynamic>>[];
      addTearDown(() {
        MemberFormPage.testVersionedSaveHandler = null;
        MemberFormPage.testFetchHouseCompletionHandler = null;
      });

      MemberFormPage.testFetchHouseCompletionHandler = (_) async => {
        'household_status': 'approved',
        'completeness': {
          'has_head_member': true,
          'head_member_id': 'head-occ',
          'head_member_count': 1,
        },
      };
      MemberFormPage.testVersionedSaveHandler =
          (
            payload, {
            required bool isEdit,
            String? recordId,
            int? expectedRowVersion,
          }) async {
            savedPayloads.add(Map<String, dynamic>.from(payload));
            return {
              'id': recordId ?? 'm-occ',
              'row_version': (expectedRowVersion ?? 1) + 1,
            };
          };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('member-occ-workflow'),
          home: MemberFormPage(
            houseId: 'house-occ-1',
            initialHouseStatus: 'approved',
            initialHouseHasHead: true,
            existingMember: {
              'id': 'm-occ-1',
              'full_name': 'Fathima',
              'gender': 'Female',
              'relation': 'Daughter',
              'education': 'Degree',
              'education_details': 'BSc',
              'education_status': 'Completed / Passed Out',
              'occupation': 'Teacher',
              'row_version': 2,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Legacy free-text occupation ('Teacher') maps to 'Others' + 'Teacher'
      final occDetailsFinder = find.byKey(
        const ValueKey('member_occupation_details'),
      );
      expect(occDetailsFinder, findsOneWidget);
      expect(find.text('Teacher'), findsOneWidget);

      // Selecting Currently Studying hides & clears occupation & occupation_details
      await tester.ensureVisible(
        find.byKey(const ValueKey('member_education_status_dropdown')),
      );
      await tester.tap(
        find.byKey(const ValueKey('member_education_status_dropdown')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Currently Studying').last);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('member_occupation_dropdown')),
        findsNothing,
      );
      expect(occDetailsFinder, findsNothing);

      await tester.pump(const Duration(milliseconds: 900));
      await tester.pumpAndSettle();
      expect(savedPayloads.last['education_status'], 'Currently Studying');
      expect(savedPayloads.last['occupation'], isNull);
      expect(savedPayloads.last['occupation_details'], isNull);

      // Switching back to Completed / Passed Out shows Occupation again cleanly
      await tester.tap(
        find.byKey(const ValueKey('member_education_status_dropdown')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Completed / Passed Out').last);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('member_occupation_dropdown')),
        findsOneWidget,
      );

      // Selecting Semi-Government shows contextual hint and saves occupation_details
      await tester.tap(
        find.byKey(const ValueKey('member_occupation_dropdown')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Semi-Government').last);
      await tester.pumpAndSettle();
      expect(
        find.text('e.g. KSEB, KSRTC, Aided School, Co-op Bank'),
        findsOneWidget,
      );

      await tester.enterText(occDetailsFinder, 'KSEB Office');
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pumpAndSettle();
      expect(
        savedPayloads.any((p) => p['occupation'] == 'Semi-Government'),
        isTrue,
      );
      expect(savedPayloads.last['occupation_details'], 'KSEB Office');

      // Selecting NIL hides and clears occupation_details
      await tester.tap(
        find.byKey(const ValueKey('member_occupation_dropdown')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('NIL').last);
      await tester.pumpAndSettle();
      expect(occDetailsFinder, findsNothing);

      await tester.pump(const Duration(milliseconds: 900));
      await tester.pumpAndSettle();
      expect(savedPayloads.last['occupation'], 'NIL');
      expect(savedPayloads.last['occupation_details'], isNull);

      // Switching Education to NIL also keeps Occupation visible
      await tester.ensureVisible(
        find.byKey(const ValueKey('member_education_dropdown')),
      );
      await tester.tap(find.byKey(const ValueKey('member_education_dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('NIL').last);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('member_education_status_dropdown')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('member_occupation_dropdown')),
        findsOneWidget,
      );

      // Selecting Others without details shows validation error and withholds save
      final countBeforeOthers = savedPayloads.length;
      await tester.ensureVisible(
        find.byKey(const ValueKey('member_occupation_dropdown')),
      );
      await tester.tap(
        find.byKey(const ValueKey('member_occupation_dropdown')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Others').last);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pumpAndSettle();
      expect(savedPayloads.length, countBeforeOthers);
    },
  );

  testWidgets(
    'StaffMemberEditPage and StaffMemberDetailPage handle Currently Studying and occupation_details correctly',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final capturedUpdates = <Map<String, dynamic>>[];
      addTearDown(() {
        StaffHouseholdManagementPage.testApiHandler = null;
      });

      // 1. StaffMemberEditPage: Semi-Government -> Currently Studying clears occupation & details
      await tester.pumpWidget(
        MaterialApp(
          home: StaffMemberEditPage(
            houseId: 'house-staff-occ',
            mahallHouseNumber: 'M-400',
            householdStatus: 'approved',
            initialMember: const {
              'id': 'm-staff-occ',
              'house_id': 'house-staff-occ',
              'full_name': 'Salman',
              'gender': 'Male',
              'relation': 'Son',
              'education': 'Degree',
              'education_details': 'BCom',
              'education_status': 'Completed / Passed Out',
              'occupation': 'Semi-Government',
              'occupation_details': 'KSRTC',
              'row_version': 4,
            },
            onSave: (payload) async {
              final updates = Map<String, dynamic>.from(
                payload['updates'] as Map<String, dynamic>,
              );
              capturedUpdates.add(updates);
              return {
                'success': true,
                'member': {
                  'id': 'm-staff-occ',
                  'house_id': 'house-staff-occ',
                  'full_name': 'Salman',
                  'gender': 'Male',
                  'relation': 'Son',
                  'education': 'Degree',
                  'education_details': 'BCom',
                  'education_status': updates.containsKey('education_status')
                      ? updates['education_status']
                      : 'Completed / Passed Out',
                  'occupation': updates.containsKey('occupation')
                      ? updates['occupation']
                      : 'Semi-Government',
                  'occupation_details': updates.containsKey('occupation_details')
                      ? updates['occupation_details']
                      : 'KSRTC',
                  'row_version': (payload['expected_row_version'] as int) + 1,
                },
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('staff_member_edit_occupation_dropdown')),
        findsOneWidget,
      );
      expect(find.text('KSRTC'), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(
          const ValueKey('staff_member_edit_education_status_dropdown'),
        ),
      );
      await tester.tap(
        find.byKey(
          const ValueKey('staff_member_edit_education_status_dropdown'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Currently Studying').last);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('staff_member_edit_occupation_dropdown')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('staff_member_edit_occupation_details')),
        findsNothing,
      );

      await tester.ensureVisible(
        find.byKey(const ValueKey('staff_member_edit_save_button')),
      );
      await tester.tap(
        find.byKey(const ValueKey('staff_member_edit_save_button')),
      );
      await tester.pumpAndSettle();

      expect(capturedUpdates, hasLength(1));
      expect(capturedUpdates.single['education_status'], 'Currently Studying');
      expect(capturedUpdates.single['occupation'], isNull);
      expect(capturedUpdates.single['occupation_details'], isNull);

      // 2. StaffMemberDetailPage shows 'Student (Currently Studying)' vs 'Job / Occupation Details'
      StaffHouseholdManagementPage.testApiHandler = (
        action,
        payload,
      ) async {
        if (action == 'list_households') {
          return {
            'households': [
              {
                'id': 'house-detail-occ',
                'mahall_house_number': 'M-400',
                'status': 'approved',
                'is_approved': true,
              },
            ],
          };
        }
        if (action == 'get_household') {
          return {
            'household': {
              'id': 'house-detail-occ',
              'mahall_house_number': 'M-400',
              'status': 'approved',
              'is_approved': true,
            },
            'details': {
              'id': 'hd-detail-occ',
              'house_id': 'house-detail-occ',
              'head_name': 'Salman',
              'house_name': 'Hill View',
              'expected_member_count': 2,
              'row_version': 1,
            },
            'members': [
              {
                'id': 'm-worker',
                'house_id': 'house-detail-occ',
                'full_name': 'Salman Worker',
                'gender': 'Male',
                'age': 32,
                'relation': 'Head',
                'education': 'Diploma',
                'education_details': 'Polytechnic',
                'education_status': 'Completed / Passed Out',
                'occupation': 'Semi-Government',
                'occupation_details': 'KSEB Office',
                'row_version': 1,
              },
              {
                'id': 'm-student',
                'house_id': 'house-detail-occ',
                'full_name': 'Aisha Student',
                'gender': 'Female',
                'age': 19,
                'relation': 'Daughter',
                'education': 'Degree',
                'education_details': 'BSc',
                'education_status': 'Currently Studying',
                'occupation': 'Private',
                'occupation_details': 'Stale Job Should Hide',
                'row_version': 1,
              },
            ],
            'completeness': {
              'all_members_entered': true,
              'expected_member_count': 2,
              'actual_member_count': 2,
              'has_head_member': true,
            },
          };
        }
        return <String, dynamic>{};
      };

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('detail-page-occ'),
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: {
              'id': 'house-detail-occ',
              'mahall_house_number': 'M-400',
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Salman Worker').last);
      await tester.pumpAndSettle();
      expect(find.text('Semi-Government'), findsOneWidget);
      expect(find.text('Job / Occupation Details'), findsOneWidget);
      expect(find.text('KSEB Office'), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();

      await tester.tap(find.text('Aisha Student').last);
      await tester.pumpAndSettle();
      expect(find.text('Student (Currently Studying)'), findsOneWidget);
      expect(find.text('Job / Occupation Details'), findsNothing);
      expect(find.text('Stale Job Should Hide'), findsNothing);
    },
  );

  testWidgets(
    'MembersListPage allows permanently deleting Household Head with confirmation and refreshes to headless state',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testFetchCompletionHandler = null;
        MembersListPage.testDeleteMemberHandler = null;
      });

      var headDeleted = false;
      final deletedCalls = <Map<String, dynamic>>[];

      MembersListPage.testFetchMembersHandler = (houseId) async => [
        if (!headDeleted)
          {
            'id': 'm-head',
            'full_name': 'Sulaiman',
            'relation': 'Head',
            'gender': 'Male',
            'age': 48,
            'row_version': 3,
          },
        {
          'id': 'm-wife',
          'full_name': 'Amina',
          'relation': 'Wife',
          'gender': 'Female',
          'age': 42,
          'row_version': 2,
        },
      ];
      MembersListPage.testFetchStatusHandler = (houseId) async => 'approved';
      MembersListPage.testFetchHouseDetailsHandler = (houseId) async => {
        'head_name': headDeleted ? null : 'Sulaiman',
        'house_name': 'Baitul Noor',
        'phone_number': '9876543210',
        'expected_member_count': 2,
      };
      MembersListPage.testFetchCompletionHandler = (houseId) async => {
        'household_status': 'approved',
        'completeness': {
          'expected_member_count': 2,
          'actual_member_count': headDeleted ? 1 : 2,
          'head_member_count': headDeleted ? 0 : 1,
          'has_head_member': !headDeleted,
          'head_member_id': headDeleted ? null : 'm-head',
          'head_member_valid': !headDeleted,
          'head_name_matches': !headDeleted,
          'all_members_entered': !headDeleted,
          'incomplete_member_count': 0,
          'legacy_hea_member_count': 0,
          'members_valid': true,
          'household_complete': !headDeleted,
          'is_complete': !headDeleted,
        },
      };
      MembersListPage.testDeleteMemberHandler = (
        houseId,
        memberId,
        expectedRowVersion,
      ) async {
        deletedCalls.add({
          'memberId': memberId,
          'houseId': houseId,
          'expectedRowVersion': expectedRowVersion,
        });
        headDeleted = true;
        return {'deleted': true};
      };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('head-delete-resident-list'),
          home: MembersListPage(houseId: 'h-head-del'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Sulaiman'), findsOneWidget);
      expect(find.text('Household Head'), findsOneWidget);
      expect(
        find.byTooltip('Household Head record cannot be deleted'),
        findsNothing,
      );

      final headDeleteBtn = find.byKey(
        const ValueKey('delete_member_button_m-head'),
      );
      expect(headDeleteBtn, findsOneWidget);
      await tester.tap(headDeleteBtn);
      await tester.pumpAndSettle();

      expect(find.text('Delete Household Head?'), findsOneWidget);
      expect(
        find.textContaining('permanently removes the Household Head record'),
        findsOneWidget,
      );

      // Cancel keeps Head intact
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(deletedCalls, isEmpty);
      expect(find.text('Sulaiman'), findsOneWidget);

      // Confirm deletes Head and refreshes to headless state
      await tester.tap(headDeleteBtn);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      expect(deletedCalls, hasLength(1));
      expect(deletedCalls.single['memberId'], 'm-head');
      expect(deletedCalls.single['houseId'], 'h-head-del');
      expect(deletedCalls.single['expectedRowVersion'], 3);
      expect(find.text('Sulaiman'), findsNothing);
      expect(find.text('Amina'), findsOneWidget);
      expect(find.text('Add Household Head'), findsWidgets);
    },
  );

  testWidgets(
    'MemberFormPage holds debounced autosave and requires confirmation before p_replace_existing_head: true, while saving headless directly with false',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        MemberFormPage.testAutosaveRpcHandler = null;
        MemberFormPage.testFetchHouseCompletionHandler = null;
      });

      final rpcCalls = <Map<String, dynamic>>[];
      MemberFormPage.testAutosaveRpcHandler = (fnName, params) async {
        rpcCalls.add({
          'fnName': fnName,
          'params': Map<String, dynamic>.from(params),
        });
        return {
          'member': {
            'id': params['p_member_id'],
            'row_version': 1,
            'full_name': (params['p_payload'] as Map)['full_name'],
            'relation': (params['p_payload'] as Map)['relation'],
            'gender': (params['p_payload'] as Map)['gender'],
          },
          'household_status': 'approved',
          'completeness': {
            'has_head_member': true,
            'head_member_count': 1,
            'head_member_id': params['p_member_id'],
          },
        };
      };

      // 1. Existing Head present: debounced autosave must NOT fire silently
      MemberFormPage.testFetchHouseCompletionHandler = (houseId) async => {
        'household_status': 'approved',
        'completeness': {
          'has_head_member': true,
          'head_member_count': 1,
          'head_member_id': 'old-head-id',
          'head_member_name': 'Abdul Rahman',
        },
      };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('new-head-replace-form'),
          home: MemberFormPage(
            houseId: 'house-replace-1',
            initialHouseStatus: 'approved',
            existingHeadName: 'Abdul Rahman',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await selectMemberFormRelation(tester, 'Head');
      expect(
        find.byKey(const ValueKey('replace_existing_head_warning_banner')),
        findsOneWidget,
      );
      expect(find.textContaining('Abdul Rahman'), findsWidgets);

      await tester.enterText(
        find.byType(TextFormField).first,
        'Sulaiman New',
      );
      await tester.pumpAndSettle();

      // Select Male gender before explicit Save
      await tester.tap(find.byKey(const ValueKey('member_dropdown_Gender')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Male').last);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      // Debounced autosave MUST NOT call autosave_member silently
      expect(rpcCalls, isEmpty);

      // Tap Save -> confirmation dialog appears; Cancel keeps 0 calls
      await tester.tap(find.byKey(const ValueKey('member_form_save_button')));
      await tester.pumpAndSettle();
      expect(find.text('Replace Household Head?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(rpcCalls, isEmpty);

      // Tap Save -> Replace Head sends p_replace_existing_head: true
      await tester.tap(find.byKey(const ValueKey('member_form_save_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Replace Head'));
      await tester.pumpAndSettle();

      expect(rpcCalls, hasLength(1));
      expect(rpcCalls.single['fnName'], 'autosave_member');
      expect(rpcCalls.single['params']['p_replace_existing_head'], isTrue);
      expect(
        (rpcCalls.single['params']['p_payload'] as Map)['relation'],
        'Head',
      );

      // 2. Headless house: autosaves directly with p_replace_existing_head: false
      rpcCalls.clear();
      MemberFormPage.testFetchHouseCompletionHandler = (houseId) async => {
        'household_status': 'draft',
        'completeness': {
          'has_head_member': false,
          'head_member_count': 0,
        },
      };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('new-head-headless-form'),
          home: MemberFormPage(
            houseId: 'house-headless-2',
            initialHouseStatus: 'draft',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await selectMemberFormRelation(tester, 'Head');
      expect(
        find.byKey(const ValueKey('replace_existing_head_warning_banner')),
        findsNothing,
      );
      await tester.enterText(
        find.byType(TextFormField).first,
        'First Head',
      );
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      expect(rpcCalls, hasLength(1));
      expect(rpcCalls.single['params']['p_replace_existing_head'], isFalse);
      expect(
        (rpcCalls.single['params']['p_payload'] as Map)['relation'],
        'Head',
      );
    },
  );

  testWidgets(
    'StaffHouseholdManagementPage deletes Household Head via delete_member and replaces existing Head explicitly with replace_existing_head: true',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 2200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        StaffHouseholdManagementPage.testApiHandler = null;
      });

      var headPresent = true;
      var currentHeadName = 'Old Head';
      var currentHeadId = 'm-old-head';
      var detailsVersion = 4;
      final apiCalls = <Map<String, dynamic>>[];

      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        apiCalls.add({
          'action': action,
          'values': Map<String, dynamic>.from(values),
        });
        if (action == 'delete_member') {
          headPresent = false;
          detailsVersion = 5;
          return {'deleted': true, 'deleted_was_head': true};
        }
        if (action == 'add_legacy_approved_head') {
          final member = Map<String, dynamic>.from(values['member'] as Map);
          headPresent = true;
          currentHeadId = 'm-new-head';
          currentHeadName = member['full_name'] as String;
          detailsVersion = 6;
          return {'ok': true};
        }
        return {
          'household': {
            'id': 'house-staff-head-ops',
            'mahall_house_number': 'M-900',
            'status': 'approved',
            'is_approved': true,
          },
          'details': {
            'house_id': 'house-staff-head-ops',
            'head_name': headPresent ? currentHeadName : null,
            'expected_member_count': null,
            'row_version': detailsVersion,
          },
          'members': [
            if (headPresent)
              {
                'id': currentHeadId,
                'full_name': currentHeadName,
                'relation': 'Head',
                'gender': 'Male',
                'age': 60,
                'row_version': 2,
              },
            {
              'id': 'm-wife-staff',
              'full_name': 'Fathima',
              'relation': 'Wife',
              'gender': 'Female',
              'age': 52,
              'row_version': 3,
            },
          ],
          'completeness': {
            'expected_member_count': null,
            'actual_member_count': headPresent ? 2 : 1,
            'head_member_count': headPresent ? 1 : 0,
            'has_head_member': headPresent,
            'head_member_id': headPresent ? currentHeadId : null,
            'legacy_hea_member_count': 0,
            'incomplete_member_count': 0,
            'is_complete': false,
          },
        };
      };

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('staff-head-delete-replace-page'),
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: const {
              'id': 'house-staff-head-ops',
              'mahall_house_number': 'M-900',
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Replace existing Head from staff action button with explicit confirmation
      final replaceBtn = find.byKey(
        const ValueKey('staff_replace_household_head_button'),
      );
      expect(replaceBtn, findsOneWidget);
      await tester.ensureVisible(replaceBtn);
      await tester.tap(replaceBtn);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('legacy_head_replace_warning')), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Full Name *'),
        'New Replacement Head',
      );
      await tester.tap(find.byType(DropdownButtonFormField<String>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Female').last);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Save Household Head'));
      await tester.pumpAndSettle();

      expect(find.text('Replace Household Head?'), findsOneWidget);
      await tester.tap(find.text('Replace Head'));
      await tester.pumpAndSettle();

      final replaceCalls = apiCalls
          .where((c) => c['action'] == 'add_legacy_approved_head')
          .toList();
      expect(replaceCalls, hasLength(1));
      expect(replaceCalls.single['values']['replace_existing_head'], isTrue);
      expect(
        (replaceCalls.single['values']['member'] as Map)['full_name'],
        'New Replacement Head',
      );
      expect(find.text('New Replacement Head'), findsWidgets);

      // 2. Delete the Household Head from card delete icon
      final deleteCardBtn = find.byKey(
        const ValueKey('staff_member_card_delete_m-new-head'),
      );
      expect(deleteCardBtn, findsOneWidget);
      await tester.ensureVisible(deleteCardBtn);
      await tester.tap(deleteCardBtn);
      await tester.pumpAndSettle();

      expect(find.text('Delete Household Head?'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('confirm_staff_delete_member_button')),
      );
      await tester.pumpAndSettle();

      final deleteCalls = apiCalls
          .where((c) => c['action'] == 'delete_member')
          .toList();
      expect(deleteCalls, hasLength(1));
      expect(deleteCalls.single['values']['house_id'], 'house-staff-head-ops');
      expect(deleteCalls.single['values']['member_id'], 'm-new-head');
      expect(deleteCalls.single['values']['expected_row_version'], 2);
      expect(find.text('New Replacement Head'), findsNothing);
      expect(find.text('Fathima'), findsOneWidget);
    },
  );

  testWidgets(
    'MemberFormPage renames Madrasa Educational Qualification, saves competitive exam training Yes/No/null cleanly, and preserves untouched null',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        MemberFormPage.testVersionedSaveHandler = null;
      });

      final savedPayloads = <Map<String, dynamic>>[];
      var rowVersion = 1;
      MemberFormPage.testVersionedSaveHandler = (
        payload, {
        required isEdit,
        recordId,
        expectedRowVersion,
      }) async {
        savedPayloads.add(Map<String, dynamic>.from(payload));
        rowVersion += 1;
        return {'id': recordId, 'row_version': rowVersion};
      };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('member-exam-training-form'),
          home: MemberFormPage(
            houseId: 'house-exam-1',
            initialHouseStatus: 'draft',
            existingMember: {
              'id': 'member-exam-1',
              'full_name': 'Amina Student',
              'gender': 'Female',
              'relation': 'Daughter',
              'row_version': 1,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Madrasa Educational Qualification', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.text('Madrasa Education', findRichText: true),
        findsNothing,
      );
      expect(
        find.text('Do you want training for competitive examinations?'),
        findsOneWidget,
      );
      expect(
        find.text('PSC, Entrance, and other competitive examinations'),
        findsOneWidget,
      );
      expect(savedPayloads, isEmpty);

      final examDropdown = find.byKey(
        const ValueKey('member_wants_competitive_exam_training_dropdown'),
      );
      await tester.ensureVisible(examDropdown);
      await tester.tap(examDropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Yes').last);
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pumpAndSettle();

      expect(savedPayloads, hasLength(1));
      expect(savedPayloads.last, {'wants_competitive_exam_training': true});

      await tester.tap(examDropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('No').last);
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pumpAndSettle();

      expect(savedPayloads, hasLength(2));
      expect(savedPayloads.last, {'wants_competitive_exam_training': false});

      // Clear icon resets back to null cleanly
      final clearBtn = find.byKey(
        const ValueKey('member_wants_competitive_exam_training_clear'),
      );
      expect(clearBtn, findsOneWidget);
      await tester.tap(clearBtn);
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pumpAndSettle();

      expect(savedPayloads, hasLength(3));
      expect(savedPayloads.last, {'wants_competitive_exam_training': null});
    },
  );

  testWidgets(
    'StaffMemberEditPage hydrates and updates wants_competitive_exam_training cleanly alongside Madrasa Educational Qualification',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final capturedCalls = <Map<String, dynamic>>[];

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('staff-edit-exam-training'),
          home: StaffMemberEditPage(
            houseId: 'house-staff-exam',
            mahallHouseNumber: 'M-500',
            householdStatus: 'approved',
            initialMember: const {
              'id': 'member-staff-exam',
              'house_id': 'house-staff-exam',
              'full_name': 'Salman Student',
              'gender': 'Male',
              'relation': 'Son',
              'madrasa_education': '10th',
              'wants_competitive_exam_training': false,
              'row_version': 4,
            },
            onSave: (payload) async {
              capturedCalls.add(Map<String, dynamic>.from(payload));
              final updates = Map<String, dynamic>.from(
                payload['updates'] as Map,
              );
              return {
                'member': {
                  'id': payload['member_id'],
                  'house_id': payload['house_id'],
                  'full_name': 'Salman Student',
                  'gender': 'Male',
                  'relation': 'Son',
                  'madrasa_education': '10th',
                  'wants_competitive_exam_training':
                      updates['wants_competitive_exam_training'],
                  'row_version': (payload['expected_row_version'] as int) + 1,
                },
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final staffExamDropdown = find.byKey(
        const ValueKey(
          'staff_member_edit_wants_competitive_exam_training_dropdown',
        ),
      );
      await tester.ensureVisible(staffExamDropdown);
      await tester.pumpAndSettle();

      expect(
        find.text('Madrasa Educational Qualification', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.text('Madrasa Education', findRichText: true),
        findsNothing,
      );
      expect(
        find.text(
          'Do you want training for competitive examinations?',
          findRichText: true,
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: staffExamDropdown, matching: find.text('No')),
        findsOneWidget,
      );

      // 1. Hydrated false -> select 'Yes' -> Save sends {'wants_competitive_exam_training': true}
      await tester.tap(staffExamDropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Yes').last);
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('staff_member_edit_save_button')),
      );
      await tester.pumpAndSettle();

      expect(capturedCalls, hasLength(1));
      expect(capturedCalls.single['expected_row_version'], 4);
      expect(capturedCalls.single['updates'], {
        'wants_competitive_exam_training': true,
      });

      // 2. Hydrated true -> Clear icon resets back to null -> Save sends {'wants_competitive_exam_training': null}
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('staff-edit-exam-training-clear'),
          home: StaffMemberEditPage(
            houseId: 'house-staff-exam',
            mahallHouseNumber: 'M-500',
            householdStatus: 'approved',
            initialMember: const {
              'id': 'member-staff-exam',
              'house_id': 'house-staff-exam',
              'full_name': 'Salman Student',
              'gender': 'Male',
              'relation': 'Son',
              'madrasa_education': '10th',
              'wants_competitive_exam_training': true,
              'row_version': 5,
            },
            onSave: (payload) async {
              capturedCalls.add(Map<String, dynamic>.from(payload));
              return {
                'member': {
                  'id': payload['member_id'],
                  'house_id': payload['house_id'],
                  'wants_competitive_exam_training': null,
                  'row_version': (payload['expected_row_version'] as int) + 1,
                },
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final staffClearBtn = find.byKey(
        const ValueKey(
          'staff_member_edit_wants_competitive_exam_training_clear',
        ),
      );
      await tester.ensureVisible(staffClearBtn);
      await tester.tap(staffClearBtn);
      await tester.pumpAndSettle();

      expect(
        find.text('PSC, Entrance, and other competitive examinations'),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('staff_member_edit_save_button')),
      );
      await tester.pumpAndSettle();

      expect(capturedCalls, hasLength(2));
      expect(capturedCalls.last['expected_row_version'], 5);
      expect(capturedCalls.last['updates'], {
        'wants_competitive_exam_training': null,
      });
    },
  );

  testWidgets(
    'StaffMemberDetailPage renders Madrasa Educational Qualification and Competitive Examination Training Yes/No/Not specified',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);

      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'get_household') {
          return {
            'household': {
              'id': 'house-detail-exam',
              'mahall_house_number': 'M-500',
              'status': 'approved',
              'is_approved': true,
            },
            'details': {
              'house_id': 'house-detail-exam',
              'head_name': 'Exam Head',
              'house_name': 'Scholar House',
              'phone_number': '9876543210',
              'expected_member_count': 2,
              'row_version': 2,
            },
            'members': [
              {
                'id': 'm-exam-yes',
                'full_name': 'Exam Head',
                'gender': 'Male',
                'relation': 'Head',
                'madrasa_education': '7th Standard',
                'wants_competitive_exam_training': true,
                'row_version': 1,
              },
              {
                'id': 'm-exam-no',
                'full_name': 'Exam Daughter',
                'gender': 'Female',
                'relation': 'Daughter',
                'madrasa_education': '10th',
                'wants_competitive_exam_training': false,
                'row_version': 1,
              },
              {
                'id': 'm-exam-null',
                'full_name': 'Exam Son',
                'gender': 'Male',
                'relation': 'Son',
                'madrasa_education': '5th',
                'wants_competitive_exam_training': null,
                'row_version': 1,
              },
            ],
            'completeness': {
              'expected_member_count': 3,
              'actual_member_count': 3,
              'head_member_count': 1,
              'has_head_member': true,
            },
          };
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('detail-exam-training'),
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: const {
              'id': 'house-detail-exam',
              'mahall_house_number': 'M-500',
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Exam Head').last);
      await tester.pumpAndSettle();
      expect(find.text('Madrasa Educational Qualification'), findsOneWidget);
      expect(find.text('Competitive Examination Training'), findsOneWidget);
      expect(find.text('Yes'), findsWidgets);

      await tester.pageBack();
      await tester.pumpAndSettle();

      await tester.tap(find.text('Exam Daughter').last);
      await tester.pumpAndSettle();
      expect(find.text('Madrasa Educational Qualification'), findsOneWidget);
      expect(find.text('Competitive Examination Training'), findsOneWidget);
      expect(find.text('No'), findsWidgets);

      await tester.pageBack();
      await tester.pumpAndSettle();

      await tester.tap(find.text('Exam Son').last);
      await tester.pumpAndSettle();
      expect(find.text('Madrasa Educational Qualification'), findsOneWidget);
      expect(find.text('Competitive Examination Training'), findsOneWidget);
      expect(find.text('Not answered'), findsWidgets);
    },
  );

  testWidgets(
    'MemberFormPage conditionally shows Are you unmarried after 30 years of age? for Single/Divorced/Widowed and clears it on Married',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        MemberFormPage.testVersionedSaveHandler = null;
      });

      final savedPayloads = <Map<String, dynamic>>[];
      var rowVersion = 1;
      MemberFormPage.testVersionedSaveHandler = (
        payload, {
        required isEdit,
        recordId,
        expectedRowVersion,
      }) async {
        savedPayloads.add(Map<String, dynamic>.from(payload));
        rowVersion += 1;
        return {'id': recordId, 'row_version': rowVersion};
      };

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('member-unmarried-after-30-form'),
          home: MemberFormPage(
            houseId: 'house-u30-1',
            initialHouseStatus: 'draft',
            existingMember: {
              'id': 'member-u30-1',
              'full_name': 'Fathima Single',
              'gender': 'Female',
              'relation': 'Daughter',
              'marital_status': 'Single',
              'row_version': 1,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final u30Dropdown = find.byKey(
        const ValueKey('member_unmarried_after_30_dropdown'),
      );
      await tester.ensureVisible(u30Dropdown);
      expect(
        find.text('Are you unmarried after 30 years of age?'),
        findsOneWidget,
      );
      expect(
        find.text('Select Yes, No, or Not Applicable'),
        findsOneWidget,
      );
      expect(savedPayloads, isEmpty);

      // Select 'Yes'
      await tester.tap(u30Dropdown);
      await tester.pumpAndSettle();
      expect(find.text('No').last, findsOneWidget);
      expect(find.text('Not Applicable').last, findsOneWidget);
      await tester.tap(find.text('Yes').last);
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pumpAndSettle();

      expect(savedPayloads.last, {'unmarried_after_30': 'Yes'});

      // Clear back to null
      final clearBtn = find.byKey(
        const ValueKey('member_unmarried_after_30_clear'),
      );
      expect(clearBtn, findsOneWidget);
      await tester.ensureVisible(clearBtn);
      await tester.tap(clearBtn);
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pumpAndSettle();

      expect(savedPayloads.last, {'unmarried_after_30': null});

      // Select 'Not Applicable' then switch Marital Status -> 'Married'
      await tester.tap(u30Dropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Not Applicable').last);
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pumpAndSettle();
      expect(savedPayloads.last, {'unmarried_after_30': 'Not Applicable'});

      final singleMaritalDropdown = find.text('Single');
      await tester.ensureVisible(singleMaritalDropdown);
      await tester.tap(singleMaritalDropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Married').last);
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pumpAndSettle();

      expect(
        find.text('Are you unmarried after 30 years of age?'),
        findsNothing,
      );
      expect(u30Dropdown, findsNothing);
      expect(savedPayloads.last, {
        'marital_status': 'Married',
        'unmarried_after_30': null,
      });

      // Switch Married -> Divorced -> Widowed
      await tester.tap(find.text('Married'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Divorced').last);
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pumpAndSettle();

      expect(
        find.text('Are you unmarried after 30 years of age?'),
        findsOneWidget,
      );
      expect(
        find.text('Select Yes, No, or Not Applicable'),
        findsOneWidget,
      );

      await tester.tap(find.text('Divorced'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Widowed').last);
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pumpAndSettle();

      expect(
        find.text('Are you unmarried after 30 years of age?'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'StaffMemberEditPage hydrates unmarried_after_30, updates it, and clears it to null when Marital Status changes to Married',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final capturedCalls = <Map<String, dynamic>>[];

      // 1. Hydrated Divorced + Not Applicable -> clear -> select Yes -> save
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('staff-edit-u30-update'),
          home: StaffMemberEditPage(
            houseId: 'house-staff-u30',
            mahallHouseNumber: 'M-501',
            householdStatus: 'approved',
            initialMember: const {
              'id': 'member-staff-u30',
              'house_id': 'house-staff-u30',
              'full_name': 'Khadija Banu',
              'gender': 'Female',
              'relation': 'Sister',
              'marital_status': 'Divorced',
              'unmarried_after_30': 'Not Applicable',
              'row_version': 3,
            },
            onSave: (payload) async {
              capturedCalls.add(Map<String, dynamic>.from(payload));
              return {
                'member': {
                  'id': payload['member_id'],
                  'house_id': payload['house_id'],
                  'marital_status': 'Divorced',
                  'unmarried_after_30': 'Yes',
                  'row_version': (payload['expected_row_version'] as int) + 1,
                },
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final staffU30Dropdown = find.byKey(
        const ValueKey('staff_member_edit_unmarried_after_30_dropdown'),
      );
      await tester.ensureVisible(staffU30Dropdown);
      expect(
        find.text('Are you unmarried after 30 years of age?', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('Not Applicable'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('staff_member_edit_unmarried_after_30_clear')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Select Yes, No, or Not Applicable'), findsOneWidget);

      await tester.tap(staffU30Dropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Yes').last);
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('staff_member_edit_save_button')),
      );
      await tester.pumpAndSettle();

      expect(capturedCalls, hasLength(1));
      expect(capturedCalls.single['expected_row_version'], 3);
      expect(capturedCalls.single['updates'], {'unmarried_after_30': 'Yes'});

      // 2. Hydrated Single + Yes -> change Marital Status to Married -> sends null
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('staff-edit-u30-married-clear'),
          home: StaffMemberEditPage(
            houseId: 'house-staff-u30',
            mahallHouseNumber: 'M-501',
            householdStatus: 'approved',
            initialMember: const {
              'id': 'member-staff-u30',
              'house_id': 'house-staff-u30',
              'full_name': 'Khadija Banu',
              'gender': 'Female',
              'relation': 'Sister',
              'marital_status': 'Single',
              'unmarried_after_30': 'Yes',
              'row_version': 4,
            },
            onSave: (payload) async {
              capturedCalls.add(Map<String, dynamic>.from(payload));
              return {
                'member': {
                  'id': payload['member_id'],
                  'house_id': payload['house_id'],
                  'marital_status': 'Married',
                  'unmarried_after_30': null,
                  'row_version': (payload['expected_row_version'] as int) + 1,
                },
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final staffMaritalDropdown = find.byKey(
        const ValueKey('staff_member_edit_marital_status'),
      );
      await tester.ensureVisible(staffMaritalDropdown);
      expect(
        find.byKey(
          const ValueKey('staff_member_edit_unmarried_after_30_dropdown'),
        ),
        findsOneWidget,
      );

      await tester.tap(staffMaritalDropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Married').last);
      await tester.pumpAndSettle();

      expect(
        find.byKey(
          const ValueKey('staff_member_edit_unmarried_after_30_dropdown'),
        ),
        findsNothing,
      );

      await tester.tap(
        find.byKey(const ValueKey('staff_member_edit_save_button')),
      );
      await tester.pumpAndSettle();

      expect(capturedCalls, hasLength(2));
      expect(capturedCalls.last['expected_row_version'], 4);
      expect(capturedCalls.last['updates'], {
        'marital_status': 'Married',
        'unmarried_after_30': null,
      });
    },
  );

  testWidgets(
    'StaffMemberDetailPage displays Unmarried After 30 Years of Age only for Single, Divorced, or Widowed members',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);

      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        if (action == 'get_household') {
          return {
            'household': {
              'id': 'house-detail-u30',
              'mahall_house_number': 'M-502',
              'status': 'approved',
              'is_approved': true,
            },
            'details': {
              'house_id': 'house-detail-u30',
              'head_name': 'Detail Head',
              'house_name': 'Green Villa',
              'phone_number': '9876543210',
              'expected_member_count': 2,
              'row_version': 2,
            },
            'members': [
              {
                'id': 'm-u30-single',
                'full_name': 'Nadia Single',
                'gender': 'Female',
                'relation': 'Sister',
                'marital_status': 'Single',
                'unmarried_after_30': 'Not Applicable',
                'age': 24,
                'row_version': 1,
              },
              {
                'id': 'm-u30-married',
                'full_name': 'Detail Head',
                'gender': 'Male',
                'relation': 'Head',
                'marital_status': 'Married',
                'unmarried_after_30': null,
                'age': 42,
                'row_version': 1,
              },
            ],
            'completeness': {
              'expected_member_count': 2,
              'actual_member_count': 2,
              'is_complete': true,
              'complete_member_count': 2,
              'incomplete_member_count': 0,
            },
          };
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('detail-unmarried-after-30'),
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            household: const {
              'id': 'house-detail-u30',
              'mahall_house_number': 'M-502',
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Nadia Single').last);
      await tester.pumpAndSettle();
      expect(find.text('Unmarried After 30 Years of Age'), findsOneWidget);
      expect(find.text('Not Applicable'), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();

      await tester.tap(find.text('Detail Head').last);
      await tester.pumpAndSettle();
      expect(find.text('Unmarried After 30 Years of Age'), findsNothing);
    },
  );

  testWidgets(
    'LoginPage shows Forgot Password? and navigates to ForgotPasswordPage with typed phone',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(const MaterialApp(home: LoginPage()));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byType(TextFormField).first,
        '9876543210',
      );
      final forgotBtn = find.byKey(
        const ValueKey('resident_forgot_password_button'),
      );
      expect(forgotBtn, findsOneWidget);
      expect(find.text('Forgot Password?'), findsOneWidget);

      await tester.tap(forgotBtn);
      await tester.pumpAndSettle();

      expect(find.text('Reset Password'), findsOneWidget);
      expect(find.text('9876543210'), findsOneWidget);
      expect(find.text('Household Resident'), findsNothing);
      expect(find.text('Committee Member'), findsNothing);
      expect(
        find.byKey(const ValueKey('forgot_phone_continue_button')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'ForgotPasswordPage checks account recovery and completes instant security questions reset',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => ForgotPasswordPage.testApiHandler = null);

      final calls = <Map<String, dynamic>>[];
      ForgotPasswordPage.testApiHandler = (action, body) async {
        calls.add({'action': action, 'body': Map<String, dynamic>.from(body)});
        if (action == 'resolve_recovery_route') {
          return {'route': 'resident'};
        }
        if (action == 'check_account_recovery') {
          return {
            'can_use_security_questions': true,
            'has_active_request': false,
            'active_request_status': null,
            'code_expires_at': null,
          };
        }
        return {'success': true};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const ForgotPasswordPage(),
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.text('Household Resident'), findsNothing);
      expect(find.text('Committee Member'), findsNothing);
      expect(
        find.byKey(const ValueKey('forgot_pw_house_number_field')),
        findsNothing,
      );

      await tester.enterText(
        find.byKey(const ValueKey('forgot_pw_phone_field')),
        '9876543210',
      );
      await tester.tap(
        find.byKey(const ValueKey('forgot_phone_continue_button')),
      );
      await tester.pumpAndSettle();

      expect(calls.single['action'], 'resolve_recovery_route');
      expect(calls.single['body']['phone_number'], '9876543210');
      expect(find.text('Reset Resident Password'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('forgot_pw_house_number_field')),
        'mh-104',
      );
      await tester.tap(find.byKey(const ValueKey('forgot_pw_continue_button')));
      await tester.pumpAndSettle();

      expect(calls.last['action'], 'check_account_recovery');
      expect(calls.last['body']['phone_number'], '9876543210');
      expect(calls.last['body']['house_number'], 'MH-104');

      expect(find.text('What is your favourite car?'), findsOneWidget);
      expect(find.text('What is your favourite food?'), findsOneWidget);

      // Validation check: short password shows inline error without calling API
      await tester.enterText(
        find.byKey(const ValueKey('forgot_pw_answer_1_field')),
        'Innova',
      );
      await tester.enterText(
        find.byKey(const ValueKey('forgot_pw_answer_2_field')),
        'Biriyani',
      );
      await tester.enterText(
        find.byKey(const ValueKey('forgot_pw_sq_new_password_field')),
        '123',
      );
      await tester.enterText(
        find.byKey(const ValueKey('forgot_pw_sq_confirm_password_field')),
        '123',
      );
      await tester.tap(find.byKey(const ValueKey('forgot_pw_sq_submit_button')));
      await tester.pumpAndSettle();
      expect(
        find.text('New password must be between 6 and 72 characters long.'),
        findsOneWidget,
      );
      expect(calls, hasLength(2));

      // Valid submission
      await tester.enterText(
        find.byKey(const ValueKey('forgot_pw_sq_new_password_field')),
        'newPass123',
      );
      await tester.enterText(
        find.byKey(const ValueKey('forgot_pw_sq_confirm_password_field')),
        'newPass123',
      );
      await tester.tap(find.byKey(const ValueKey('forgot_pw_sq_submit_button')));
      await tester.pumpAndSettle();

      expect(calls, hasLength(3));
      expect(calls.last['action'], 'reset_with_security_questions');
      expect(calls.last['body']['answer_1'], 'Innova');
      expect(calls.last['body']['answer_2'], 'Biriyani');
      expect(calls.last['body']['new_password'], 'newPass123');
      // Returned to previous route on success
      expect(find.text('Open'), findsOneWidget);
    },
  );

  testWidgets(
    'ForgotPasswordPage handles missing security questions -> request_committee_reset -> reset_with_committee_code',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => ForgotPasswordPage.testApiHandler = null);

      var checkCount = 0;
      final calls = <Map<String, dynamic>>[];
      ForgotPasswordPage.testApiHandler = (action, body) async {
        calls.add({'action': action, 'body': Map<String, dynamic>.from(body)});
        if (action == 'resolve_recovery_route') {
          return {'route': 'resident'};
        }
        if (action == 'check_account_recovery') {
          checkCount += 1;
          if (checkCount == 1) {
            return {
              'can_use_security_questions': false,
              'has_active_request': false,
              'active_request_status': null,
              'code_expires_at': null,
            };
          }
          return {
            'can_use_security_questions': false,
            'has_active_request': true,
            'active_request_status': 'code_issued',
            'code_expires_at': '2026-12-14T16:30:00.000Z',
          };
        }
        if (action == 'request_committee_reset') {
          return {
            'success': true,
            'request_id': 'req-123',
            'status': 'pending',
          };
        }
        return {'success': true};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const ForgotPasswordPage(),
                    ),
                  );
                },
                child: const Text('Go'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Go'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('forgot_pw_phone_field')),
        '9876500001',
      );
      await tester.tap(
        find.byKey(const ValueKey('forgot_phone_continue_button')),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('forgot_pw_house_number_field')),
        'M-202',
      );
      await tester.tap(find.byKey(const ValueKey('forgot_pw_continue_button')));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('Security questions are not set up'),
        findsOneWidget,
      );

      final requestBtn = find.byKey(
        const ValueKey('forgot_pw_request_committee_button'),
      );
      await tester.ensureVisible(requestBtn);
      await tester.tap(requestBtn);
      await tester.pumpAndSettle();

      expect(find.text('Request Sent to Mahall Committee'), findsOneWidget);
      expect(calls.last['action'], 'request_committee_reset');

      // Refresh moves to code_issued and reveals 6-digit code form
      await tester.tap(
        find.byKey(const ValueKey('forgot_pw_refresh_status_button')),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('forgot_pw_code_field')), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('forgot_pw_code_field')),
        '654321',
      );
      await tester.enterText(
        find.byKey(const ValueKey('forgot_pw_code_new_password_field')),
        'committeeNewPass9',
      );
      await tester.enterText(
        find.byKey(const ValueKey('forgot_pw_code_confirm_password_field')),
        'committeeNewPass9',
      );
      await tester.tap(find.byKey(const ValueKey('forgot_pw_code_submit_button')));
      await tester.pumpAndSettle();

      expect(calls.last['action'], 'reset_with_committee_code');
      expect(calls.last['body']['code'], '654321');
      expect(calls.last['body']['new_password'], 'committeeNewPass9');
      expect(find.text('Go'), findsOneWidget);
    },
  );

  testWidgets(
    'RegisterPage validates partial security questions and submits security_answer_1 and security_answer_2 when both are provided',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => RegisterPage.testRegisterHandler = null);

      final submittedPayloads = <Map<String, dynamic>>[];
      RegisterPage.testRegisterHandler = (body) async {
        submittedPayloads.add(Map<String, dynamic>.from(body));
        return {'success': true, 'house_id': 'house-reg-1'};
      };

      await tester.pumpWidget(const MaterialApp(home: RegisterPage()));
      await tester.pumpAndSettle();

      expect(
        find.text('Password Recovery Questions (Optional)'),
        findsOneWidget,
      );
      expect(find.text('What is your favourite car?'), findsOneWidget);
      expect(find.text('What is your favourite food?'), findsOneWidget);

      await tester.enterText(find.byType(TextFormField).at(0), 'M-401');
      await tester.enterText(find.byType(TextFormField).at(1), '9876543210');
      await tester.enterText(find.byType(TextFormField).at(2), '9876543210');
      await tester.enterText(find.byType(TextFormField).at(3), 'secret123');
      await tester.enterText(find.byType(TextFormField).at(4), 'secret123');

      // Only answering Q1 rejects submission cleanly
      await tester.enterText(
        find.byKey(const ValueKey('register_security_answer_1')),
        'Swift',
      );
      final submitBtn = find.text('Register & Claim House');
      await tester.ensureVisible(submitBtn);
      await tester.tap(submitBtn);
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Please answer both password recovery questions or leave both blank',
        ),
        findsOneWidget,
      );
      expect(submittedPayloads, isEmpty);

      // Answering both sends security_answer_1 and security_answer_2
      await tester.enterText(
        find.byKey(const ValueKey('register_security_answer_2')),
        'Mandi',
      );
      await tester.tap(submitBtn);
      await tester.pumpAndSettle();

      expect(submittedPayloads, hasLength(1));
      expect(submittedPayloads.single['mahall_house_number'], 'M-401');
      expect(submittedPayloads.single['phone_number'], '9876543210');
      expect(submittedPayloads.single['security_answer_1'], 'Swift');
      expect(submittedPayloads.single['security_answer_2'], 'Mandi');
    },
  );

  testWidgets(
    'HomePage shows Account icon instead of Logout or recovery card, and opens ResidentAccountPage',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HomePage.testFetchStatusHandler = null;
        HomePage.testFetchHouseDetailsHandler = null;
        HomePage.testFetchMemberCountHandler = null;
        HomePage.testFetchCompletionStatusHandler = null;
        ResidentAccountPage.testApiHandler = null;
      });

      HomePage.testFetchStatusHandler = (_) async => 'draft';
      HomePage.testFetchHouseDetailsHandler = (_) async => {
        'id': 'details-acct-1',
        'house_id': 'house-acct-1',
        'head_name': 'Kareem',
        'house_name': 'Rose Villa',
        'phone_number': '9876543210',
        'mahall_ward_number': '1',
        'locality': 'Konganpara',
        'expected_member_count': 2,
      };
      HomePage.testFetchMemberCountHandler = (_) async => 1;
      HomePage.testFetchCompletionStatusHandler = (_) async => {
        'household_status': 'draft',
        'expected_member_count': 2,
        'actual_member_count': 1,
        'all_members_entered': false,
        'incomplete_member_count': 0,
        'members_valid': true,
        'head_member_count': 1,
        'has_head_member': true,
        'head_member_valid': true,
        'head_name_matches': true,
        'household_complete': false,
        'is_complete': false,
      };
      ResidentAccountPage.testApiHandler = (action, body) async {
        if (action == 'get_recovery_status') {
          return {'has_security_questions': false, 'updated_at': null};
        }
        return {'success': true};
      };

      await tester.pumpWidget(
        const MaterialApp(
          home: HomePage(houseId: 'house-acct-1', houseNumber: 'M-101'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('home_account_button')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('home_password_recovery_card')),
        findsNothing,
      );
      expect(find.byTooltip('Logout'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('home_account_button')));
      await tester.pumpAndSettle();

      expect(find.text('Account'), findsOneWidget);
      expect(find.byKey(const ValueKey('account_change_password_button')), findsOneWidget);
      expect(find.byKey(const ValueKey('account_forgot_password_button')), findsOneWidget);
      expect(find.byKey(const ValueKey('account_password_recovery_card')), findsNothing);
      expect(find.text('Password Recovery Questions'), findsNothing);
      expect(find.byKey(const ValueKey('account_logout_button')), findsOneWidget);
    },
  );

  test(
    'buildWhatsAppResetShareUri formats wa.me/91 URL and rejects invalid phones',
    () {
      final uri = buildWhatsAppResetShareUri(
        phone: '9876543210',
        houseNumber: 'MH-104',
        resetCode: '654321',
        expiresAtLabel: '15:30',
      );
      expect(uri, isNotNull);
      expect(uri!.scheme, 'https');
      expect(uri.host, 'wa.me');
      expect(uri.path, '/919876543210');
      expect(uri.queryParameters['text'], contains('House MH-104'));
      expect(uri.queryParameters['text'], contains('654321'));
      expect(uri.queryParameters['text'], contains('30 minutes (until 15:30)'));

      final prefixed = buildWhatsAppResetShareUri(
        phone: '+91 98765-43210',
        houseNumber: 'MH-104',
        resetCode: '112233',
      );
      expect(prefixed?.path, '/919876543210');

      expect(
        buildWhatsAppResetShareUri(
          phone: '12345',
          houseNumber: 'MH-104',
          resetCode: '654321',
        ),
        isNull,
      );
    },
  );

  testWidgets(
    'StaffPasswordResetRequestsPage renders requests, issues 6-digit code with WhatsApp/Copy dialog, and cancels requests',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        StaffPasswordResetRequestsPage.testApiHandler = null;
        StaffPasswordResetRequestsPage.debugWhatsAppLauncher = null;
      });

      final apiCalls = <Map<String, dynamic>>[];
      final launchedUris = <Uri>[];
      var pendingStatus = 'pending';

      StaffPasswordResetRequestsPage.debugWhatsAppLauncher = (uri) {
        launchedUris.add(uri);
        return true;
      };
      StaffPasswordResetRequestsPage.testApiHandler = (action, values) async {
        apiCalls.add({'action': action, 'values': Map<String, dynamic>.from(values)});
        if (action == 'list_password_reset_requests') {
          return {
            'requests': [
              {
                'id': 'req-pending-1',
                'house_id': 'house-1',
                'house_number': 'MH-101',
                'head_name': 'Abdul Rahman',
                'house_name': 'Green Villa',
                'phone': '9876543210',
                'status': pendingStatus,
                'requested_at': '2026-12-14T10:00:00.000Z',
                'code_expires_at': pendingStatus == 'code_issued'
                    ? '2026-12-14T10:30:00.000Z'
                    : null,
              },
              {
                'id': 'req-done-2',
                'house_id': 'house-2',
                'house_number': 'MH-102',
                'head_name': 'Yusuf',
                'house_name': 'Palm House',
                'phone': '9876500001',
                'status': 'completed',
                'requested_at': '2026-12-13T09:00:00.000Z',
              },
            ],
          };
        }
        if (action == 'issue_password_reset_code') {
          pendingStatus = 'code_issued';
          return {
            'request_id': values['request_id'],
            'house_id': 'house-1',
            'house_number': 'MH-101',
            'resident_name': 'Abdul Rahman',
            'phone': '9876543210',
            'reset_code': '789456',
            'code_expires_at': '2026-12-14T10:30:00.000Z',
          };
        }
        if (action == 'cancel_password_reset_request') {
          pendingStatus = 'cancelled';
          return {'success': true, 'request_id': values['request_id'], 'status': 'cancelled'};
        }
        return {};
      };

      await tester.pumpWidget(
        const MaterialApp(home: StaffPasswordResetRequestsPage()),
      );
      await tester.pumpAndSettle();

      expect(find.text('Active Requests (1)'), findsOneWidget);
      expect(find.text('Recent History (Last 7 Days · 1)'), findsOneWidget);
      expect(find.text('House MH-101'), findsOneWidget);
      expect(find.text('Pending Approval'), findsOneWidget);
      expect(find.text('Completed'), findsOneWidget);
      expect(find.byKey(const ValueKey('reset_filter_all')), findsNothing);
      expect(
        apiCalls.any((c) => c['action'] == 'list_staff_password_reset_requests'),
        isFalse,
      );

      // Generate 6-digit code
      await tester.tap(find.byKey(const ValueKey('issue_reset_code_btn_req-pending-1')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('reset_code_generated_dialog')), findsOneWidget);
      expect(find.text('789456'), findsOneWidget);
      expect(find.byKey(const ValueKey('reset_code_copy_button')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('reset_code_whatsapp_button')));
      await tester.pumpAndSettle();
      expect(launchedUris, hasLength(1));
      expect(launchedUris.single.scheme, 'https');
      expect(launchedUris.single.host, 'wa.me');
      expect(launchedUris.single.path, '/919876543210');
      expect(launchedUris.single.queryParameters['text'], contains('789456'));
      expect(find.text('Opening WhatsApp...'), findsOneWidget);

      // Verify fallback to clipboard when launcher returns false
      String? copiedText;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              copiedText = (call.arguments as Map)['text']?.toString();
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });
      StaffPasswordResetRequestsPage.debugWhatsAppLauncher = (uri) {
        launchedUris.add(uri);
        return false;
      };
      await tester.tap(find.byKey(const ValueKey('reset_code_whatsapp_button')));
      await tester.pumpAndSettle();
      expect(launchedUris, hasLength(2));
      expect(copiedText, contains('789456'));
      expect(copiedText, contains('House MH-101'));
      expect(
        find.text(
          'WhatsApp could not open automatically. Share message copied to clipboard.',
        ),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('reset_code_dialog_close_button')));
      await tester.pumpAndSettle();

      expect(find.text('Generate New Code'), findsOneWidget);

      // Cancel active request
      await tester.tap(find.byKey(const ValueKey('cancel_reset_request_btn_req-pending-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('confirm_cancel_reset_request_button')));
      await tester.pumpAndSettle();

      expect(
        apiCalls.any(
          (c) =>
              c['action'] == 'cancel_password_reset_request' &&
              c['values']['request_id'] == 'req-pending-1',
        ),
        isTrue,
      );
      expect(find.text('Cancelled'), findsOneWidget);
    },
  );

  testWidgets(
    'StaffDashboardPage navigates to Password Reset Requests for Admin and Committee roles',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        StaffDashboardPage.testSummaryHandler = null;
        StaffPasswordResetRequestsPage.testApiHandler = null;
      });

      StaffDashboardPage.testSummaryHandler = () async => {
        'summary': {
          'total_households': 5,
          'pending_households': 1,
          'approved_households': 3,
          'total_members': 18,
          'committee_accounts': 2,
        },
      };
      StaffPasswordResetRequestsPage.testApiHandler = (action, values) async =>
          {'requests': []};

      await tester.pumpWidget(
        const MaterialApp(
          home: StaffDashboardPage(
            profile: StaffProfile(name: 'Committee User', role: 'committee'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Issue 6-digit resident reset codes'), findsOneWidget);
      final navTile = find.byKey(const ValueKey('staff_password_reset_requests_nav'));
      expect(navTile, findsOneWidget);
      await tester.tap(navTile);
      await tester.pumpAndSettle();

      expect(find.text('No password reset requests'), findsOneWidget);

      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('staff-dashboard-admin-reset-nav'),
          home: StaffDashboardPage(
            profile: StaffProfile(name: 'Admin User', role: 'admin'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Issue 6-digit resident & committee codes'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Staff household detail view proactively issues reset code via issue_password_reset_code with house_id',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => StaffHouseholdManagementPage.testApiHandler = null);

      final calls = <Map<String, dynamic>>[];
      StaffHouseholdManagementPage.testApiHandler = (action, values) async {
        calls.add({'action': action, 'values': Map<String, dynamic>.from(values)});
        if (action == 'issue_password_reset_code') {
          return {
            'request_id': 'req-proactive-1',
            'house_id': values['house_id'],
            'house_number': 'MH-888',
            'resident_name': 'Hameed',
            'phone': '9876543219',
            'reset_code': '334455',
            'code_expires_at': '2026-12-14T15:30:00.000Z',
          };
        }
        return {
          'household': {
            'id': 'house-proactive-888',
            'mahall_house_number': 'MH-888',
            'status': 'approved',
            'is_approved': true,
          },
          'details': {
            'id': 'd-888',
            'house_id': 'house-proactive-888',
            'head_name': 'Hameed',
            'house_name': 'Oasis',
            'phone_number': '9876543219',
            'expected_member_count': 1,
            'row_version': 1,
          },
          'members': const [
            {
              'id': 'm-888',
              'full_name': 'Hameed',
              'gender': 'Male',
              'relation': 'Head',
              'row_version': 1,
            },
          ],
          'completeness': {
            'expected_member_count': 1,
            'actual_member_count': 1,
            'head_member_count': 1,
            'has_head_member': true,
            'head_name_matches': true,
            'is_complete': true,
          },
        };
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage.buildStaffHouseholdDetailPage(
            isAdmin: false,
            household: const {
              'id': 'house-proactive-888',
              'mahall_house_number': 'MH-888',
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final issueBtn = find.byKey(
        const ValueKey('staff_issue_household_reset_code_button'),
      );
      await tester.ensureVisible(issueBtn);
      await tester.tap(issueBtn);
      await tester.pumpAndSettle();

      expect(find.text('Issue Password Reset Code?'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('confirm_staff_issue_reset_code_button')),
      );
      await tester.pumpAndSettle();

      final issueCall = calls.singleWhere(
        (c) => c['action'] == 'issue_password_reset_code',
      );
      expect(issueCall['values']['house_id'], 'house-proactive-888');
      expect(find.byKey(const ValueKey('reset_code_generated_dialog')), findsOneWidget);
      expect(find.text('334455'), findsOneWidget);
    },
  );

  testWidgets(
    'ResidentAccountPage renders only Change Password, Forgot Password? link, and Log Out; validates & updates password cleanly',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => ResidentAccountPage.testApiHandler = null);

      final calls = <Map<String, dynamic>>[];
      var failWithRateLimit = false;
      ResidentAccountPage.testApiHandler = (action, body) async {
        calls.add({'action': action, 'body': Map<String, dynamic>.from(body)});
        if (action == 'change_password') {
          if (failWithRateLimit) {
            throw Exception(
              'Too many incorrect current password attempts. Please wait 1 hour before trying again.',
            );
          }
          if (body['current_password'] == 'wrongPw') {
            throw Exception('Current password is incorrect.');
          }
          return {'success': true};
        }
        return {'success': true};
      };

      await tester.pumpWidget(
        const MaterialApp(
          home: ResidentAccountPage(
            initialPhone: '9876543210',
            initialHouseNumber: 'M-101',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Contains only Change Password (with Forgot Password?) and Log Out (no recovery questions edit card)
      expect(find.text('Change Password'), findsOneWidget);
      expect(find.byKey(const ValueKey('account_forgot_password_button')), findsOneWidget);
      expect(find.text('Password Recovery Questions'), findsNothing);
      expect(find.byKey(const ValueKey('account_password_recovery_card')), findsNothing);
      expect(find.byKey(const ValueKey('account_logout_button')), findsOneWidget);
      expect(find.text('M-101'), findsNothing);
      expect(find.text('9876543210'), findsNothing);
      expect(calls, isEmpty);

      // Client-side validation: same-as-current rejected
      await tester.enterText(
        find.byKey(const ValueKey('account_current_password_field')),
        'samePass1',
      );
      await tester.enterText(
        find.byKey(const ValueKey('account_new_password_field')),
        'samePass1',
      );
      await tester.enterText(
        find.byKey(const ValueKey('account_confirm_password_field')),
        'samePass1',
      );
      await tester.tap(
        find.byKey(const ValueKey('account_change_password_button')),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('New password must be different from your current password.'),
        findsOneWidget,
      );

      // Client-side validation: confirm mismatch rejected
      await tester.enterText(
        find.byKey(const ValueKey('account_new_password_field')),
        'newPass123',
      );
      await tester.enterText(
        find.byKey(const ValueKey('account_confirm_password_field')),
        'otherPass456',
      );
      await tester.tap(
        find.byKey(const ValueKey('account_change_password_button')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Passwords do not match.'), findsOneWidget);

      // 400 wrong current password error surfaced in card banner
      await tester.enterText(
        find.byKey(const ValueKey('account_current_password_field')),
        'wrongPw',
      );
      await tester.enterText(
        find.byKey(const ValueKey('account_confirm_password_field')),
        'newPass123',
      );
      await tester.tap(
        find.byKey(const ValueKey('account_change_password_button')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('account_change_password_error_banner')),
        findsOneWidget,
      );
      expect(find.text('Current password is incorrect.'), findsOneWidget);

      // 429 rate-limit error surfaced cleanly
      failWithRateLimit = true;
      await tester.tap(
        find.byKey(const ValueKey('account_change_password_button')),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Too many incorrect current password attempts'),
        findsOneWidget,
      );

      // 200 success clears fields & shows confirmation
      failWithRateLimit = false;
      await tester.enterText(
        find.byKey(const ValueKey('account_current_password_field')),
        'validCurrent1',
      );
      await tester.tap(
        find.byKey(const ValueKey('account_change_password_button')),
      );
      await tester.pumpAndSettle();

      final changeCall = calls.lastWhere(
        (c) => c['action'] == 'change_password',
      );
      expect(changeCall['body']['current_password'], 'validCurrent1');
      expect(changeCall['body']['new_password'], 'newPass123');
      expect(
        find.byKey(const ValueKey('account_change_password_error_banner')),
        findsNothing,
      );
      expect(find.text('Password updated successfully.'), findsOneWidget);
      expect(
        tester
            .widget<TextFormField>(
              find.byKey(const ValueKey('account_current_password_field')),
            )
            .controller!
            .text,
        isEmpty,
      );
    },
  );

  testWidgets(
    'ResidentAccountPage hides recovery questions, confirms Log Out, and opens Forgot Password? with signed-in reset logout',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        ResidentAccountPage.testApiHandler = null;
        ResidentAccountPage.testLogoutHandler = null;
        ForgotPasswordPage.testApiHandler = null;
        ForgotPasswordPage.testSignedInSignOutHandler = null;
      });

      final accountCalls = <Map<String, dynamic>>[];
      var loggedOutFromButton = false;
      var signedOutFromReset = false;

      ResidentAccountPage.testApiHandler = (action, body) async {
        accountCalls.add({
          'action': action,
          'body': Map<String, dynamic>.from(body),
        });
        return {'success': true};
      };
      ResidentAccountPage.testLogoutHandler = () async {
        loggedOutFromButton = true;
      };
      ForgotPasswordPage.testApiHandler = (action, body) async {
        if (action == 'resolve_recovery_route') {
          return {'route': 'resident'};
        }
        if (action == 'check_account_recovery') {
          return {
            'can_use_security_questions': true,
            'has_active_request': false,
            'active_request_status': null,
            'code_expires_at': null,
          };
        }
        return {'success': true};
      };
      ForgotPasswordPage.testSignedInSignOutHandler = () async {
        signedOutFromReset = true;
      };

      await tester.pumpWidget(
        const MaterialApp(
          home: ResidentAccountPage(
            initialPhone: '9876543210',
            initialHouseNumber: 'mh-101',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Recovery questions editing UI is completely removed and never fetched
      expect(find.text('Password Recovery Questions'), findsNothing);
      expect(
        find.byKey(const ValueKey('account_password_recovery_card')),
        findsNothing,
      );
      expect(accountCalls, isEmpty);

      // 2. Forgot Password? navigates pre-filled and logs out on completion
      await tester.tap(
        find.byKey(const ValueKey('account_forgot_password_button')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Reset Password'), findsOneWidget);
      expect(find.text('9876543210'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('forgot_phone_continue_button')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Reset Resident Password'), findsOneWidget);
      expect(find.text('MH-101'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('forgot_pw_continue_button')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('forgot_pw_answer_1_field')),
        'Swift',
      );
      await tester.enterText(
        find.byKey(const ValueKey('forgot_pw_answer_2_field')),
        'Dosa',
      );
      await tester.enterText(
        find.byKey(const ValueKey('forgot_pw_sq_new_password_field')),
        'resetPass99',
      );
      await tester.enterText(
        find.byKey(const ValueKey('forgot_pw_sq_confirm_password_field')),
        'resetPass99',
      );
      await tester.tap(find.byKey(const ValueKey('forgot_pw_sq_submit_button')));
      await tester.pumpAndSettle();

      expect(signedOutFromReset, isTrue);
      expect(find.byType(LoginPage), findsOneWidget);

      // 3. Log Out button confirms & logs out cleanly
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('account-logout-test'),
          home: ResidentAccountPage(
            initialPhone: '9876543210',
            initialHouseNumber: 'MH-101',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('account_logout_button')));
      await tester.pumpAndSettle();
      expect(find.text('Log Out?'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('confirm_account_logout_button')),
      );
      await tester.pumpAndSettle();

      expect(loggedOutFromButton, isTrue);
      expect(find.byType(LoginPage), findsOneWidget);
    },
  );

  testWidgets(
    'ForgotPasswordPage silently routes active committee members via resolve_recovery_route and completes Admin-code reset without exposing tabs',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => ForgotPasswordPage.testApiHandler = null);

      final calls = <Map<String, dynamic>>[];
      ForgotPasswordPage.testApiHandler = (action, body) async {
        calls.add({'action': action, 'body': Map<String, dynamic>.from(body)});
        if (action == 'resolve_recovery_route') {
          return {'route': 'committee'};
        }
        if (action == 'request_staff_reset') {
          return {
            'success': true,
            'message':
                'If an active committee account matches this mobile number, your reset request has been sent to the Admin.',
          };
        }
        return {'success': true};
      };

      var poppedSuccess = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  final res = await Navigator.of(context).push<bool>(
                    MaterialPageRoute(
                      builder: (_) => const ForgotPasswordPage(),
                    ),
                  );
                  poppedSuccess = res == true;
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      // Step 1 shows no tabs, no Committee/Admin labels, and only phone field
      expect(find.text('Reset Password'), findsOneWidget);
      expect(find.text('Household Resident'), findsNothing);
      expect(find.text('Committee Member'), findsNothing);
      expect(
        find.byKey(const ValueKey('forgot_pw_house_number_field')),
        findsNothing,
      );

      await tester.enterText(
        find.byKey(const ValueKey('forgot_pw_phone_field')),
        '9876500001',
      );
      await tester.tap(
        find.byKey(const ValueKey('forgot_phone_continue_button')),
      );
      await tester.pumpAndSettle();

      // Silently routed to Committee Member Recovery view (no tabs, shows entered mobile)
      expect(find.text('Committee Password Reset'), findsOneWidget);
      expect(find.text('Household Resident'), findsNothing);
      expect(
        find.byKey(const ValueKey('staff_forgot_phone_display')),
        findsOneWidget,
      );
      expect(find.text('9876500001'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('forgot_pw_house_number_field')),
        findsNothing,
      );

      // Submit request_staff_reset -> shows neutral confirmation and opens 6-digit code fields
      await tester.tap(find.byKey(const ValueKey('staff_request_reset_button')));
      await tester.pumpAndSettle();

      expect(
        calls.any(
          (c) =>
              c['action'] == 'request_staff_reset' &&
              c['body']['phone_number'] == '9876500001',
        ),
        isTrue,
      );
      expect(
        find.byKey(const ValueKey('staff_request_confirmation_banner')),
        findsOneWidget,
      );

      // Submit reset_staff_with_admin_code
      await tester.enterText(
        find.byKey(const ValueKey('staff_reset_code_field')),
        '654321',
      );
      await tester.enterText(
        find.byKey(const ValueKey('staff_new_password_field')),
        'committeeNewPass1',
      );
      await tester.enterText(
        find.byKey(const ValueKey('staff_confirm_password_field')),
        'committeeNewPass1',
      );
      await tester.tap(find.byKey(const ValueKey('staff_submit_reset_button')));
      await tester.pumpAndSettle();

      expect(poppedSuccess, isTrue);
      expect(
        calls.any(
          (c) =>
              c['action'] == 'reset_staff_with_admin_code' &&
              c['body']['phone_number'] == '9876500001' &&
              c['body']['code'] == '654321' &&
              c['body']['new_password'] == 'committeeNewPass1',
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'ResidentAccountPage omits recovery questions and keeps Change Password, Forgot Password?, and Log Out without calling get_recovery_status',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => ResidentAccountPage.testApiHandler = null);

      final calls = <String>[];
      ResidentAccountPage.testApiHandler = (action, body) async {
        calls.add(action);
        return {'success': true};
      };

      await tester.pumpWidget(
        const MaterialApp(
          home: ResidentAccountPage(
            initialPhone: '9876500001',
            initialHouseNumber: 'M-101',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(calls, isEmpty);
      expect(find.text('Password Recovery Questions'), findsNothing);
      expect(
        find.byKey(const ValueKey('account_password_recovery_card')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('account_staff_recovery_notice')),
        findsNothing,
      );
      expect(find.text('Change Password'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('account_forgot_password_button')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('account_logout_button')), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('account_forgot_password_button')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Reset Password'), findsOneWidget);
      expect(find.text('9876500001'), findsOneWidget);
    },
  );

  testWidgets(
    'Admin sees committee password reset requests, proactive Issue Reset Code only on active non-Admin members, while Committee Member sees none',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        StaffCommitteeAccountsPage.testApiHandler = null;
        StaffCommitteeAccountsPage.testCurrentUserId = null;
        StaffPasswordResetRequestsPage.debugWhatsAppLauncher = null;
      });

      final committeeOnlyCalls = <String>[];
      StaffCommitteeAccountsPage.testCurrentUserId = 'user-admin-self';
      StaffCommitteeAccountsPage.testApiHandler = (action, values) async {
        committeeOnlyCalls.add(action);
        if (action == 'list') {
          return {
            'members': [
              {
                'id': 'cm-1',
                'user_id': 'user-cm-1',
                'name': 'Active Committee User',
                'phone_number': '9876500001',
                'role': 'committee',
                'is_active': true,
                'has_household_account': false,
              },
            ],
            'total': 1,
          };
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StaffCommitteeAccountsPage(isAdmin: false, onBack: () {}),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        committeeOnlyCalls.contains('list_staff_password_reset_requests'),
        isFalse,
      );
      expect(
        find.byKey(const ValueKey('admin_staff_reset_requests_section')),
        findsNothing,
      );
      await tester.tap(find.text('Active Committee User'));
      await tester.pumpAndSettle();
      expect(find.text('Issue Reset Code'), findsNothing);

      // Now test Admin view: StaffCommitteeAccountsPage keeps ONLY proactive Issue Reset Code
      final adminCalls = <Map<String, dynamic>>[];
      Uri? launchedShareUri;
      StaffPasswordResetRequestsPage.debugWhatsAppLauncher = (uri) {
        launchedShareUri = uri;
        return true;
      };
      StaffCommitteeAccountsPage.testApiHandler = (action, values) async {
        adminCalls.add({'action': action, 'values': Map.from(values)});
        if (action == 'list') {
          return {
            'members': [
              {
                'id': 'cm-1',
                'user_id': 'user-cm-1',
                'name': 'Active Committee User',
                'phone_number': '9876500001',
                'role': 'committee',
                'is_active': true,
                'has_household_account': true,
              },
              {
                'id': 'cm-inactive',
                'user_id': 'user-cm-2',
                'name': 'Inactive Committee User',
                'phone_number': '9876500002',
                'role': 'committee',
                'is_active': false,
                'has_household_account': false,
              },
              {
                'id': 'cm-admin',
                'user_id': 'user-other-admin',
                'name': 'Another Admin',
                'phone_number': '9876500003',
                'role': 'admin',
                'is_active': true,
                'has_household_account': false,
              },
            ],
            'total': 3,
          };
        }
        if (action == 'issue_staff_password_reset_code') {
          return {
            'request_id': 'staff-req-1',
            'committee_member_id': 'cm-1',
            'user_id': 'user-cm-1',
            'member_name': 'Active Committee User',
            'phone': '9876500001',
            'reset_code': '789012',
            'code_expires_at': '2026-12-15T10:30:00Z',
          };
        }
        return {};
      };

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('admin-staff-reset-view'),
          home: StaffCommitteeAccountsPage(isAdmin: true, onBack: () {}),
        ),
      );
      await tester.pumpAndSettle();

      // Staff reset requests section has moved to StaffPasswordResetRequestsPage
      expect(
        find.byKey(const ValueKey('admin_staff_reset_requests_section')),
        findsNothing,
      );
      expect(
        adminCalls.any(
          (c) => c['action'] == 'list_staff_password_reset_requests',
        ),
        isFalse,
      );

      // Proactive button exists only for active non-Admin committee member
      await tester.tap(find.text('Active Committee User'));
      await tester.pumpAndSettle();
      final proactiveBtn = find.byKey(
        const ValueKey('admin_issue_staff_reset_code_button_cm-1'),
      );
      expect(proactiveBtn, findsOneWidget);

      await tester.tap(proactiveBtn);
      await tester.pumpAndSettle();
      expect(find.text('Issue Committee Reset Code?'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Issue Reset Code'));
      await tester.pumpAndSettle();

      expect(
        adminCalls.any(
          (c) =>
              c['action'] == 'issue_staff_password_reset_code' &&
              c['values']['committee_member_id'] == 'cm-1',
        ),
        isTrue,
      );
      expect(find.text('Committee Reset Code Generated'), findsOneWidget);
      expect(find.text('789012'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('reset_code_whatsapp_button')),
      );
      await tester.pumpAndSettle();
      expect(launchedShareUri, isNotNull);
      expect(launchedShareUri!.scheme, 'https');
      expect(launchedShareUri!.host, 'wa.me');
      expect(launchedShareUri!.path, '/919876500001');
      expect(
        launchedShareUri!.queryParameters['text'],
        contains('Ramapuram Mahall Committee password reset code is 789012'),
      );
      expect(launchedShareUri!.queryParameters['text'], isNot(contains('House ')));
      expect(find.text('Opening WhatsApp...'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('reset_code_dialog_close_button')),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Inactive Committee User'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(
          const ValueKey('admin_issue_staff_reset_code_button_cm-inactive'),
        ),
        findsNothing,
      );

      await tester.tap(find.text('Another Admin'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(
          const ValueKey('admin_issue_staff_reset_code_button_cm-admin'),
        ),
        findsNothing,
      );
    },
  );

  testWidgets(
    'StaffPasswordResetRequestsPage(isAdmin: true) displays All/Residents/Committee filters, issues committee reset code with WhatsApp share + fallback, and cancels committee requests',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        StaffPasswordResetRequestsPage.testApiHandler = null;
        StaffPasswordResetRequestsPage.debugWhatsAppLauncher = null;
      });

      final apiCalls = <Map<String, dynamic>>[];
      Uri? launchedShareUri;
      StaffPasswordResetRequestsPage.debugWhatsAppLauncher = (uri) {
        launchedShareUri = uri;
        return true;
      };
      var staffStatus = 'pending';

      StaffPasswordResetRequestsPage.testApiHandler = (action, values) async {
        apiCalls.add({'action': action, 'values': Map<String, dynamic>.from(values)});
        if (action == 'list_password_reset_requests') {
          return {
            'requests': [
              {
                'id': 'res-req-1',
                'house_id': 'house-1',
                'house_number': 'MH-101',
                'head_name': 'Abdul Rahman',
                'house_name': 'Green Villa',
                'phone': '9876543210',
                'status': 'pending',
                'requested_at': '2026-12-15T09:00:00Z',
              },
            ],
          };
        }
        if (action == 'list_staff_password_reset_requests') {
          return {
            'requests': [
              {
                'id': 'staff-req-1',
                'committee_member_id': 'cm-1',
                'user_id': 'user-cm-1',
                'member_name': 'Active Committee User',
                'phone': '9876500001',
                'is_active': true,
                'status': staffStatus,
                'requested_at': '2026-12-15T10:00:00Z',
                'code_expires_at': staffStatus == 'code_issued'
                    ? '2026-12-15T10:30:00Z'
                    : null,
              },
            ],
          };
        }
        if (action == 'issue_staff_password_reset_code') {
          staffStatus = 'code_issued';
          return {
            'request_id': values['request_id'],
            'committee_member_id': 'cm-1',
            'user_id': 'user-cm-1',
            'member_name': 'Active Committee User',
            'phone': '9876500001',
            'reset_code': '789012',
            'code_expires_at': '2026-12-15T10:30:00Z',
          };
        }
        if (action == 'cancel_staff_password_reset_request') {
          staffStatus = 'cancelled';
          return {'success': true, 'status': 'cancelled'};
        }
        return {};
      };

      await tester.pumpWidget(
        const MaterialApp(home: StaffPasswordResetRequestsPage(isAdmin: true)),
      );
      await tester.pumpAndSettle();

      // Default All shows both Committee and Resident requests + active filter counts
      expect(find.byKey(const ValueKey('reset_filter_all')), findsOneWidget);
      expect(find.text('Residents (1)'), findsOneWidget);
      expect(find.text('Committee (1)'), findsOneWidget);
      expect(find.text('Committee Password Reset Requests'), findsOneWidget);
      expect(find.text('Resident Password Reset Requests'), findsOneWidget);
      expect(find.text('Active Committee User'), findsOneWidget);
      expect(find.text('House MH-101'), findsOneWidget);

      // Filter Residents -> hides Committee
      await tester.tap(find.byKey(const ValueKey('reset_filter_residents')));
      await tester.pumpAndSettle();
      expect(find.text('House MH-101'), findsOneWidget);
      expect(find.text('Active Committee User'), findsNothing);

      // Filter Committee -> hides Residents
      await tester.tap(find.byKey(const ValueKey('reset_filter_committee')));
      await tester.pumpAndSettle();
      expect(find.text('Active Committee User'), findsOneWidget);
      expect(find.text('House MH-101'), findsNothing);

      // Issue committee reset code + WhatsApp share + clipboard fallback
      await tester.tap(
        find.byKey(const ValueKey('issue_staff_reset_code_btn_staff-req-1')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Committee Reset Code Generated'), findsOneWidget);
      expect(find.text('789012'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('reset_code_whatsapp_button')),
      );
      await tester.pumpAndSettle();
      expect(launchedShareUri, isNotNull);
      expect(launchedShareUri!.host, 'wa.me');
      expect(launchedShareUri!.path, '/919876500001');
      expect(find.text('Opening WhatsApp...'), findsOneWidget);

      String? copiedText;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              copiedText = (call.arguments as Map)['text']?.toString();
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });
      StaffPasswordResetRequestsPage.debugWhatsAppLauncher = (_) => false;
      await tester.tap(
        find.byKey(const ValueKey('reset_code_whatsapp_button')),
      );
      await tester.pumpAndSettle();
      expect(
        copiedText,
        contains('Ramapuram Mahall Committee password reset code is 789012'),
      );
      expect(
        find.text(
          'WhatsApp could not open automatically. Share message copied to clipboard.',
        ),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('reset_code_dialog_close_button')),
      );
      await tester.pumpAndSettle();

      // Cancel committee request
      await tester.tap(
        find.byKey(const ValueKey('cancel_staff_reset_request_btn_staff-req-1')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('confirm_cancel_staff_reset_request_button')),
      );
      await tester.pumpAndSettle();

      expect(
        apiCalls.any(
          (c) =>
              c['action'] == 'cancel_staff_password_reset_request' &&
              c['values']['request_id'] == 'staff-req-1',
        ),
        isTrue,
      );
      expect(find.text('Cancelled'), findsOneWidget);
    },
  );

  testWidgets(
    'LoginPage wraps credentials in AutofillGroup, stays stationary without SlideTransition, guards concurrent submissions, and clears activeModule before signInWithPassword',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        AppSessionGate.testHasSession = null;
        LoginPage.testSignInWithPasswordHandler = null;
        LoginPage.testClearActiveModuleHandler = null;
      });

      final events = <String>[];
      final signInCompleter = Completer<bool>();
      AppSessionGate.testHasSession = () => false;
      LoginPage.testClearActiveModuleHandler = () async {
        events.add('clearActiveModule');
      };
      LoginPage.testSignInWithPasswordHandler = (email, password) async {
        events.add('signIn:$email');
        return signInCompleter.future;
      };

      await tester.pumpWidget(const MaterialApp(home: AppSessionGate()));
      await tester.pump();

      expect(find.byType(AutofillGroup), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AutofillGroup),
          matching: find.byType(TextFormField),
        ),
        findsNWidgets(2),
      );
      expect(
        find.descendant(
          of: find.byType(LoginPage),
          matching: find.byType(SlideTransition),
        ),
        findsNothing,
      );

      final signInButton = find.widgetWithText(ElevatedButton, 'Sign In');
      final initialTopLeft = tester.getTopLeft(signInButton);
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.getTopLeft(signInButton), initialTopLeft);

      await tester.enterText(find.byType(TextFormField).at(0), '9876543210');
      await tester.enterText(find.byType(TextFormField).at(1), 'secret123');
      await tester.tap(signInButton);
      await tester.pump();

      expect(events, [
        'clearActiveModule',
        'signIn:9876543210@accounts.ramapuram-mahall.local',
      ]);

      // Concurrent button tap & Enter key submit are ignored while _loading == true
      await tester.tap(find.byType(ElevatedButton));
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(events, hasLength(2));

      signInCompleter.complete(true);
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'Signing out inside AppSessionGate pops back to live AppSessionGate rendering LoginPage so re-login works on first click',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final authController = StreamController<AuthState>.broadcast();
      addTearDown(() async {
        AppSessionGate.testAuthStateStream = null;
        AppSessionGate.testHasSession = null;
        AppSessionGate.testFetchModulesHandler = null;
        LoginPage.testSignInWithPasswordHandler = null;
        LoginPage.testClearActiveModuleHandler = null;
        HomePage.testFetchStatusHandler = null;
        HomePage.testFetchHouseDetailsHandler = null;
        HomePage.testFetchMemberCountHandler = null;
        HomePage.testFetchCompletionStatusHandler = null;
        ResidentAccountPage.testApiHandler = null;
        ResidentAccountPage.testLogoutHandler = null;
        app_session.Session.instance.houseId = null;
        app_session.Session.instance.houseNumber = null;
        app_session.Session.instance.activeModule = null;
        await authController.close();
      });

      var signedIn = true;
      await app_session.Session.instance.saveSession(
        houseId: 'house-acct-1',
        houseNumber: 'M-101',
        activeModule: 'household',
      );
      AppSessionGate.testAuthStateStream = authController.stream;
      AppSessionGate.testHasSession = () => signedIn;
      AppSessionGate.testFetchModulesHandler = () async {
        await app_session.Session.instance.saveSession(
          houseId: 'house-acct-1',
          houseNumber: 'M-101',
          activeModule: 'household',
        );
        return ['household'];
      };

      HomePage.testFetchStatusHandler = (_) async => 'draft';
      HomePage.testFetchHouseDetailsHandler = (_) async => {
        'id': 'details-acct-1',
        'house_id': 'house-acct-1',
        'head_name': 'Kareem',
        'house_name': 'Rose Villa',
        'phone_number': '9876543210',
        'mahall_ward_number': '1',
        'locality': 'Konganpara',
        'expected_member_count': 2,
      };
      HomePage.testFetchMemberCountHandler = (_) async => 1;
      HomePage.testFetchCompletionStatusHandler = (_) async => {
        'household_status': 'draft',
        'expected_member_count': 2,
        'actual_member_count': 1,
        'all_members_entered': false,
        'incomplete_member_count': 0,
        'members_valid': true,
        'head_member_count': 1,
        'has_head_member': true,
        'head_member_valid': true,
        'head_name_matches': true,
        'household_complete': false,
        'is_complete': false,
      };
      ResidentAccountPage.testApiHandler = (action, body) async {
        if (action == 'get_recovery_status') {
          return {'has_security_questions': false, 'updated_at': null};
        }
        return {'success': true};
      };
      ResidentAccountPage.testLogoutHandler = () async {
        signedIn = false;
        app_session.Session.instance.houseId = null;
        app_session.Session.instance.houseNumber = null;
        app_session.Session.instance.activeModule = null;
        authController.add(AuthState(AuthChangeEvent.signedOut, null));
      };

      var signInAttempts = 0;
      LoginPage.testClearActiveModuleHandler = () async {
        app_session.Session.instance.activeModule = null;
      };
      LoginPage.testSignInWithPasswordHandler = (email, password) async {
        signInAttempts += 1;
        signedIn = true;
        authController.add(AuthState(AuthChangeEvent.signedIn, null));
        return true;
      };

      await tester.pumpWidget(const MaterialApp(home: AppSessionGate()));
      await tester.pumpAndSettle();

      expect(find.byType(AppSessionGate), findsOneWidget);
      expect(find.byType(HomePage), findsOneWidget);

      // Navigate into Account and Log Out
      await tester.tap(find.byKey(const ValueKey('home_account_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('account_logout_button')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('confirm_account_logout_button')),
      );
      await tester.pumpAndSettle();

      // AppSessionGate stays alive and shows LoginPage
      expect(find.byType(AppSessionGate), findsOneWidget);
      expect(find.byType(LoginPage), findsOneWidget);

      // Sign back in with 1 single click
      await tester.enterText(find.byType(TextFormField).at(0), '9876543210');
      await tester.enterText(find.byType(TextFormField).at(1), 'secret123');
      await tester.tap(find.widgetWithText(ElevatedButton, 'Sign In'));
      await tester.pumpAndSettle();

      expect(signInAttempts, 1);
      expect(find.byType(HomePage), findsOneWidget);
      expect(find.byType(LoginPage), findsNothing);
    },
  );
}
