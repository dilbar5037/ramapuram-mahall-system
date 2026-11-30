import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:csv/csv.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:web_app/backup_export_service.dart';
import 'package:web_app/home_page.dart';
import 'package:web_app/house_details_page.dart';
import 'package:web_app/login_page.dart';
import 'package:web_app/main.dart';
import 'package:web_app/member_form_page.dart';
import 'package:web_app/members_list_page.dart';
import 'package:web_app/session.dart' as app_session;
import 'package:web_app/staff_committee_accounts_page.dart';
import 'package:web_app/staff_household_management_page.dart';
import 'package:web_app/staff_login_page.dart';

void main() {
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
        find.widgetWithText(TextFormField, 'Full name *'),
        'Resident Ali',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Phone number *'),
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
        find.widgetWithText(TextFormField, 'Full name *'),
        'New Member',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Phone number *'),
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
      expect(find.text('All changes saved'), findsOneWidget);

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
      expect(find.text('All changes saved'), findsOneWidget);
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
      expect(find.text('All changes saved'), findsOneWidget);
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
            body: HouseDetailsPage(
              houseId: 'house-fail-1',
              houseNumber: '101',
            ),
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

      expect(find.text('Save failed / connection problem'), findsOneWidget);
      expect(find.textContaining('Database connection failed'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.byType(HouseDetailsPage), findsOneWidget);
      expect(find.byType(MembersListPage), findsNothing);
      expect(find.byType(MemberFormPage), findsNothing);
    },
  );

  testWidgets(
    'Resident does not see Draft, Pending or Approved indicators, and Home Page has no separate submit button',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HomePage.testFetchStatusHandler = null;
        HomePage.testFetchHouseDetailsHandler = null;
        HomePage.testFetchMemberCountHandler = null;
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testSubmitHandler = null;
      });

      HomePage.testFetchStatusHandler = (id) async => 'draft';
      HomePage.testFetchHouseDetailsHandler = (id) async => {
        'head_name': 'Sulaiman',
        'father_name': 'Ali',
        'house_name': 'Baitul Noor',
        'phone_number': '9876543210',
      };
      HomePage.testFetchMemberCountHandler = (id) async => 3;

      await tester.pumpWidget(
        const MaterialApp(
          home: HomePage(houseId: 'house-123', houseNumber: '45'),
        ),
      );
      await tester.pumpAndSettle();

      // No technical approval status badges or banners
      expect(find.text('Draft'), findsNothing);
      expect(find.text('Draft Mode'), findsNothing);
      expect(find.text('Pending'), findsNothing);
      expect(find.text('Pending Approval'), findsNothing);
      expect(find.text('Approved'), findsNothing);
      expect(find.text('Household Approved'), findsNothing);
      expect(find.text('Awaiting Committee Review'), findsNothing);

      // Friendly neutral guidance when draft/incomplete
      expect(
        find.text(
          'Complete your household and family details whenever you are ready.',
        ),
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
    'Resident empty state on Home Page displays neutral household guidance without Draft status or submit button',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HomePage.testFetchStatusHandler = null;
        HomePage.testFetchHouseDetailsHandler = null;
        HomePage.testFetchMemberCountHandler = null;
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testSubmitHandler = null;
      });

      HomePage.testFetchStatusHandler = (id) async => 'draft';
      HomePage.testFetchHouseDetailsHandler = (id) async => null;

      await tester.pumpWidget(
        const MaterialApp(
          home: HomePage(houseId: 'house-123', houseNumber: '45'),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Complete your household and family details whenever you are ready.',
        ),
        findsOneWidget,
      );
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
    'Family Member List empty state displays "Add Family Members" and cannot submit',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HomePage.testFetchStatusHandler = null;
        HomePage.testFetchHouseDetailsHandler = null;
        HomePage.testFetchMemberCountHandler = null;
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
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
      expect(find.text('Add Family Members'), findsOneWidget);
      expect(find.text('Finish & Submit'), findsNothing);
      expect(find.text('Submit Household Details'), findsNothing);
    },
  );

  testWidgets(
    'Family Member List: Complete household with members displays "Finish & Submit", opens confirmation dialog, and can cancel',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HomePage.testFetchStatusHandler = null;
        HomePage.testFetchHouseDetailsHandler = null;
        HomePage.testFetchMemberCountHandler = null;
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testSubmitHandler = null;
      });

      MembersListPage.testFetchMembersHandler = (id) async => [
        {
          'id': 'm1',
          'full_name': 'Sulaiman',
          'relation_with_head': 'Self',
          'gender': 'Male',
        },
      ];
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

      // Prominent Finish & Submit button and compact bottom-right Add Member button
      expect(find.text('Finish & Submit'), findsOneWidget);
      expect(find.text('Add Member'), findsOneWidget);
      final submitRect = tester.getRect(
        find.ancestor(
          of: find.text('Finish & Submit'),
          matching: find.bySubtype<ButtonStyleButton>(),
        ),
      );
      final addMemberRect = tester.getRect(
        find.ancestor(
          of: find.text('Add Member'),
          matching: find.bySubtype<ButtonStyleButton>(),
        ),
      );
      expect(addMemberRect.width, lessThan(submitRect.width));
      expect(addMemberRect.height, inInclusiveRange(44, 48));
      expect(addMemberRect.right, closeTo(submitRect.right, 1.0));
      // Centered within content maxWidth (480 - 32 = 448), not full viewport (800)
      expect(submitRect.width, closeTo(448.0, 1.0));
      expect(submitRect.center.dx, closeTo(400.0, 1.0));

      // Verify desktop (1200px) and mobile (360px) responsive layout without overflow
      tester.view.physicalSize = const Size(1200, 900);
      await tester.pumpAndSettle();
      final desktopSubmitRect = tester.getRect(
        find.ancestor(
          of: find.text('Finish & Submit'),
          matching: find.bySubtype<ButtonStyleButton>(),
        ),
      );
      final desktopAddRect = tester.getRect(
        find.ancestor(
          of: find.text('Add Member'),
          matching: find.bySubtype<ButtonStyleButton>(),
        ),
      );
      expect(desktopSubmitRect.width, closeTo(448.0, 1.0));
      expect(desktopSubmitRect.center.dx, closeTo(600.0, 1.0));
      expect(desktopAddRect.right, closeTo(desktopSubmitRect.right, 1.0));

      tester.view.physicalSize = const Size(360, 800);
      await tester.pumpAndSettle();
      final mobileSubmitRect = tester.getRect(
        find.ancestor(
          of: find.text('Finish & Submit'),
          matching: find.bySubtype<ButtonStyleButton>(),
        ),
      );
      final mobileAddRect = tester.getRect(
        find.ancestor(
          of: find.text('Add Member'),
          matching: find.bySubtype<ButtonStyleButton>(),
        ),
      );
      expect(mobileSubmitRect.width, closeTo(328.0, 1.0));
      expect(mobileAddRect.right, closeTo(mobileSubmitRect.right, 1.0));
      expect(tester.takeException(), isNull);

      tester.view.physicalSize = const Size(800, 1400);
      await tester.pumpAndSettle();

      // Tap Finish & Submit
      await tester.tap(find.text('Finish & Submit'));
      await tester.pumpAndSettle();

      // Confirmation dialog appears with exact required wording
      expect(find.text('Submit Household Details?'), findsOneWidget);
      expect(
        find.textContaining(
          'Have you added all the members of your household? Once submitted, your information will be sent to the Mahall Committee.',
        ),
        findsOneWidget,
      );
      expect(find.text('Cancel'), findsOneWidget);
      expect(find.text('Submit Now'), findsOneWidget);

      // Tap Cancel - dismisses dialog without submitting
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(find.text('Submit Household Details?'), findsNothing);
      expect(find.text('Finish & Submit'), findsOneWidget);
    },
  );

  testWidgets(
    'Family Member List: Successful submission calls RPC, displays friendly confirmation, and removes "Finish & Submit"',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HomePage.testFetchStatusHandler = null;
        HomePage.testFetchHouseDetailsHandler = null;
        HomePage.testFetchMemberCountHandler = null;
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testSubmitHandler = null;
      });

      String currentStatus = 'draft';
      bool submitCalled = false;

      MembersListPage.testFetchMembersHandler = (id) async => [
        {
          'id': 'm1',
          'full_name': 'Sulaiman',
          'relation_with_head': 'Self',
          'gender': 'Male',
        },
      ];
      MembersListPage.testFetchStatusHandler = (id) async => currentStatus;
      MembersListPage.testFetchHouseDetailsHandler = (id) async => {
        'head_name': 'Sulaiman',
        'father_name': 'Ali',
        'house_name': 'Baitul Noor',
        'phone_number': '9876543210',
      };
      MembersListPage.testSubmitHandler = (id) async {
        submitCalled = true;
        currentStatus = 'pending';
        return {'success': true};
      };

      await tester.pumpWidget(
        const MaterialApp(home: MembersListPage(houseId: 'house-123')),
      );
      await tester.pumpAndSettle();

      // Tap Finish & Submit
      await tester.tap(find.text('Finish & Submit'));
      await tester.pumpAndSettle();

      // Confirm submission
      await tester.tap(find.text('Submit Now'));
      await tester.pumpAndSettle();

      expect(submitCalled, isTrue);

      // Friendly confirmation displayed
      expect(
        find.text(
          'Your household details have been submitted successfully. Thank you!',
        ),
        findsWidgets,
      );

      // Duplicate submission protection: Finish & Submit is removed
      expect(find.text('Finish & Submit'), findsNothing);

      // Add Member remains available
      expect(find.text('Add Member'), findsOneWidget);

      // Technical status words are hidden from resident
      expect(find.text('Pending'), findsNothing);
      expect(find.text('Pending Approval'), findsNothing);
      expect(find.text('Draft'), findsNothing);
      expect(find.text('Approved'), findsNothing);
    },
  );

  testWidgets('Family Member List: Incomplete house details prevent submission', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() {
      HomePage.testFetchStatusHandler = null;
      HomePage.testFetchHouseDetailsHandler = null;
      HomePage.testFetchMemberCountHandler = null;
      MembersListPage.testFetchMembersHandler = null;
      MembersListPage.testFetchStatusHandler = null;
      MembersListPage.testFetchHouseDetailsHandler = null;
      MembersListPage.testSubmitHandler = null;
    });

    MembersListPage.testFetchMembersHandler = (id) async => [
      {
        'id': 'm1',
        'full_name': 'Sulaiman',
        'relation_with_head': 'Self',
        'gender': 'Male',
      },
    ];
    MembersListPage.testFetchStatusHandler = (id) async => 'draft';
    // Missing phone number -> incomplete
    MembersListPage.testFetchHouseDetailsHandler = (id) async => {
      'head_name': 'Sulaiman',
      'father_name': 'Ali',
      'house_name': 'Baitul Noor',
      'phone_number': '',
    };

    await tester.pumpWidget(
      const MaterialApp(home: MembersListPage(houseId: 'house-123')),
    );
    await tester.pumpAndSettle();

    // Incomplete house details prevent submission: Finish & Submit is not shown
    expect(find.text('Finish & Submit'), findsNothing);
    expect(find.text('Add Member'), findsOneWidget);
  });

  testWidgets(
    'Family Member List: Failed submission shows error message and remains retryable',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HomePage.testFetchStatusHandler = null;
        HomePage.testFetchHouseDetailsHandler = null;
        HomePage.testFetchMemberCountHandler = null;
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testSubmitHandler = null;
      });

      MembersListPage.testFetchMembersHandler = (id) async => [
        {
          'id': 'm1',
          'full_name': 'Sulaiman',
          'relation_with_head': 'Self',
          'gender': 'Male',
        },
      ];
      MembersListPage.testFetchStatusHandler = (id) async => 'draft';
      MembersListPage.testFetchHouseDetailsHandler = (id) async => {
        'head_name': 'Sulaiman',
        'father_name': 'Ali',
        'house_name': 'Baitul Noor',
        'phone_number': '9876543210',
      };
      MembersListPage.testSubmitHandler = (id) async => {
        'success': false,
        'message': 'Failed to submit. Please verify details.',
      };

      await tester.pumpWidget(
        const MaterialApp(home: MembersListPage(houseId: 'house-123')),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Finish & Submit'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Submit Now'));
      await tester.pumpAndSettle();

      // Error message is displayed
      expect(
        find.text('Failed to submit. Please verify details.'),
        findsOneWidget,
      );

      // Finish & Submit remains retryable
      expect(find.text('Finish & Submit'), findsOneWidget);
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
      expect(find.text('Serious illness'), findsOneWidget);
      expect(find.text('Disability above 40%'), findsOneWidget);
      expect(find.text('Other health condition'), findsOneWidget);
      expect(find.text('None of these'), findsOneWidget);
      expect(find.text('Remarks'), findsOneWidget);
      expect(find.text('Education'), findsOneWidget);
      expect(find.text('Occupation'), findsOneWidget);
      expect(find.text('Madrasa Education'), findsOneWidget);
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
                'has_serious_illness': false,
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

      expect(find.text('Has Physical Handicap'), findsNothing);
      expect(find.textContaining('Handicap'), findsNothing);
      expect(find.text('Disease / Chronic Illness'), findsNothing);
      expect(find.text('Health Conditions & Special Needs'), findsOneWidget);
      expect(find.text('Bedridden person'), findsOneWidget);
      expect(find.text('Disability above 40%'), findsOneWidget);
      expect(find.text('Other health condition'), findsOneWidget);
      expect(find.text('None of these (All marked No)'), findsOneWidget);
      expect(find.text('Remarks'), findsWidgets);
      expect(find.text('Education'), findsOneWidget);
      expect(find.text('Occupation'), findsOneWidget);
      expect(find.text('Madrasa education'), findsOneWidget);
      expect(find.text('Save Member'), findsNothing);
      expect(find.text('Update Member'), findsNothing);
      expect(find.byType(TextFormField), findsNothing);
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
    'Staff household detail view is read-only for details and members while preserving approval and removal workflows',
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
        return {'household': {'id': 'house-staff-1', 'status': 'approved'}};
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

      // 1. No Add/Edit/Delete controls for household details or members
      expect(find.text('Add member'), findsNothing);
      expect(find.byIcon(Icons.person_add_alt_1), findsNothing);
      expect(find.text('Add details'), findsNothing);
      expect(find.text('Edit'), findsNothing);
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
      await tester.tap(find.widgetWithText(FilledButton, 'Approve'));
      await tester.pumpAndSettle();
      expect(calledActions, contains('approve_household'));

      // 3. Tapping a member opens read-only details with health & legacy notes
      await tester.tap(find.text('Abdul Karim').last);
      await tester.pumpAndSettle();

      expect(find.text('Dialysis care'), findsOneWidget);
      expect(find.text('Legacy asthma note'), findsOneWidget);
      expect(find.text('Save Member'), findsNothing);
      expect(find.text('Update Member'), findsNothing);
      expect(find.byType(TextFormField), findsNothing);
      expect(calledActions.contains('save_member'), isFalse);
      expect(calledActions.contains('save_house_details'), isFalse);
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
        find.widgetWithText(TextFormField, 'Full name *'),
        'Test Member',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Phone number *'),
        '5412345678',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
      await tester.pumpAndSettle();

      // Validation error shown, API was never invoked!
      expect(find.text('Enter a valid Indian mobile number'), findsOneWidget);
      expect(apiCalled, isFalse);

      // Try phone with letters
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Phone number *'),
        '98765abcde',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
      await tester.pumpAndSettle();

      expect(find.text('Enter a valid Indian mobile number'), findsOneWidget);
      expect(apiCalled, isFalse);

      // Now enter valid 10-digit Indian mobile number
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Phone number *'),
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
        find.widgetWithText(TextFormField, 'Full name *'),
        'Test Member',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Phone number *'),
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

  testWidgets('Admin sees Remove button on committee member cards without Deactivate button', (
    tester,
  ) async {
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
  });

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
      find.widgetWithText(TextFormField, 'Full name *'),
      'Zubair Committee',
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Phone number *'),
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
        find.widgetWithText(TextFormField, 'Name *'),
        'Ali Updated',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Phone number *'),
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
      await tester.tap(find.widgetWithText(FilledButton, 'Remove committee access'));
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
      expect(
        find.textContaining('permanently deleted'),
        findsOneWidget,
      );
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

      expect(find.textContaining('Pending Authentication Cleanups'), findsNothing);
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
      expect(find.text('Committee account permanently removed'), findsOneWidget);
      expect(find.textContaining('Pending Authentication Cleanups'), findsNothing);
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
        find.text('Auth cleanup is actively processing or no claimable job exists.'),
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
      expect(find.textContaining('Pending Authentication Cleanups'), findsNothing);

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
      expect(find.textContaining('Status: failed • Attempts: 1'), findsOneWidget);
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
          return {
            'members': [],
            'total': 0,
            'pending_cleanups': pendingJobs,
          };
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
      expect(find.textContaining('Job #1 • Status: failed • Attempts: 1'), findsOneWidget);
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
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => page),
                  ),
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

      // All 6 conditions start unselected (no semantics selected) and Please specify hidden
      for (final label in const [
        'Bedridden person',
        'Cancer',
        'Kidney disease',
        'Serious illness',
        'Disability above 40%',
        'Other health condition',
      ]) {
        expect(
          tester.getSemantics(find.bySemanticsLabel('$label: Yes')),
          containsSemantics(isSelected: false),
        );
        expect(
          tester.getSemantics(find.bySemanticsLabel('$label: No')),
          containsSemantics(isSelected: false),
        );
      }
      // Verify ordering: Disability above 40% is after Serious illness and before Other health condition
      final seriousY = tester.getTopLeft(find.text('Serious illness')).dy;
      final disabilityY =
          tester.getTopLeft(find.text('Disability above 40%')).dy;
      final otherY = tester.getTopLeft(find.text('Other health condition')).dy;
      expect(seriousY < disabilityY, isTrue);
      expect(disabilityY < otherY, isTrue);
      expect(
        tester.getSemantics(find.bySemanticsLabel('None of these')),
        containsSemantics(isSelected: false),
      );
      expect(find.text('Please specify'), findsNothing);

      // Select Yes for multiple conditions, No for Bedridden, leave 3 unanswered
      await tester.ensureVisible(
        find.byKey(const ValueKey('health_has_cancer_yes')),
      );
      await tester.tap(find.byKey(const ValueKey('health_has_cancer_yes')));
      await tester.tap(
        find.byKey(const ValueKey('health_has_serious_illness_yes')),
      );
      await tester.tap(find.byKey(const ValueKey('health_is_bedridden_no')));
      await tester.pumpAndSettle();

      // Partial No answers must NOT select "None of these"
      expect(
        tester.getSemantics(find.bySemanticsLabel('None of these')),
        containsSemantics(isSelected: false),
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
      expect(savedPayload!['has_serious_illness'], isTrue);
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
      expect(savedPayload!['has_serious_illness'], isNull);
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

      await tester.ensureVisible(find.byKey(const ValueKey('health_none_of_these')));
      await tester.tap(find.byKey(const ValueKey('health_none_of_these')));
      await tester.pumpAndSettle();

      expect(
        tester.getSemantics(find.bySemanticsLabel('None of these')),
        containsSemantics(isSelected: true),
      );
      for (final label in const [
        'Bedridden person',
        'Cancer',
        'Kidney disease',
        'Serious illness',
        'Disability above 40%',
        'Other health condition',
      ]) {
        expect(
          tester.getSemantics(find.bySemanticsLabel('$label: No')),
          containsSemantics(isSelected: true),
        );
      }

      // Now select Yes for Disability above 40%: None clears, others stay false
      await tester.tap(
        find.byKey(const ValueKey('health_has_disability_over_40_percent_yes')),
      );
      await tester.pumpAndSettle();

      expect(
        tester.getSemantics(find.bySemanticsLabel('None of these')),
        containsSemantics(isSelected: false),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Disability above 40%: Yes')),
        containsSemantics(isSelected: true),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Cancer: No')),
        containsSemantics(isSelected: true),
      );

      // Re-select None of these, verify all six persist as false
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
      expect(savedPayload!['has_serious_illness'], isFalse);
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
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => page),
                  ),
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
        'has_serious_illness': false,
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
        MemberFormPage(
          houseId: 'house-123',
          existingMember: memberRecord,
        ),
        const ValueKey('household-edit-flow'),
      );

      // Legacy note is readable without an editable Disease / Chronic Illness input
      expect(find.text('Legacy Health Note (Preserved)'), findsOneWidget);
      expect(find.text('Old Asthma Record'), findsOneWidget);
      expect(find.text('Disease / Chronic Illness'), findsNothing);

      // Structured states restored faithfully
      expect(
        tester.getSemantics(find.bySemanticsLabel('Bedridden person: No')),
        containsSemantics(isSelected: true),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Cancer: Yes')),
        containsSemantics(isSelected: true),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Kidney disease: Yes')),
        containsSemantics(isSelected: false),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Kidney disease: No')),
        containsSemantics(isSelected: false),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Disability above 40%: Yes')),
        containsSemantics(isSelected: true),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Other health condition: Yes')),
        containsSemantics(isSelected: true),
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
      expect(householdUpdatePayload!['has_serious_illness'], isFalse);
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
        containsSemantics(isSelected: true),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Cancer: Yes')),
        containsSemantics(isSelected: true),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Kidney disease: Yes')),
        containsSemantics(isSelected: false),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Kidney disease: No')),
        containsSemantics(isSelected: false),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Disability above 40%: Yes')),
        containsSemantics(isSelected: true),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Other health condition: Yes')),
        containsSemantics(isSelected: true),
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
                'has_serious_illness': false,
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
      expect(find.text('Serious illness'), findsOneWidget);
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

      await tester.pumpWidget(
        const MaterialApp(home: SetUpOwnHouseholdPage()),
      );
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
            message: 'House is not in unclaimed state (current status: approved)',
          );
        }
        if (callCount == 2) {
          throw const PostgrestException(
            message:
                'duplicate key value violates unique constraint "unique_phone_number"',
          );
        }
        throw const PostgrestException(
          message: 'Conflict: authenticated user is already linked to a household',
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
      expect(
        app_session.Session.instance.authorizedModules,
        ['committee'],
      );
      expect(
        find.text('This Mahall house number is already registered or occupied.'),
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
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // Returned to StaffDashboardPage with active staff module preserved
      expect(app_session.Session.instance.activeModule, 'committee');
      expect(
        app_session.Session.instance.authorizedModules,
        ['committee', 'household'],
      );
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
            'is_committee_managed': false,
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
      final totalCard = find.ancestor(
        of: find.text('Total households'),
        matching: find.byType(Card),
      );
      expect(
        find.descendant(of: totalCard, matching: find.text('4')),
        findsOneWidget,
      );
      final pendingCard = find.ancestor(
        of: find.text('Pending households'),
        matching: find.byType(Card),
      );
      expect(
        find.descendant(of: pendingCard, matching: find.text('0')),
        findsOneWidget,
      );
      final approvedCard = find.ancestor(
        of: find.text('Approved'),
        matching: find.byType(Card),
      );
      final committeeCard = find.ancestor(
        of: find.text('Committee accounts'),
        matching: find.byType(Card),
      );

      // All 4 clickable summary cards appear above Additional Statistics / Total members
      final membersCard = find.ancestor(
        of: find.text('Total members'),
        matching: find.byType(Card),
      );
      expect(find.text('Additional Statistics'), findsOneWidget);
      expect(
        find.descendant(of: membersCard, matching: find.byType(InkWell)),
        findsNothing,
      );
      expect(
        tester.getTopLeft(pendingCard).dy < tester.getTopLeft(membersCard).dy,
        isTrue,
      );
      expect(
        tester.getTopLeft(totalCard).dy < tester.getTopLeft(membersCard).dy,
        isTrue,
      );
      expect(
        tester.getTopLeft(approvedCard).dy < tester.getTopLeft(membersCard).dy,
        isTrue,
      );
      expect(
        tester.getTopLeft(committeeCard).dy <
            tester.getTopLeft(membersCard).dy,
        isTrue,
      );

      // Workspace sections and duplicate cards are removed, while sidebar & Dashboard data stay
      expect(find.text('Workspace sections'), findsNothing);
      expect(find.text('Open section'), findsNothing);
      expect(find.text('Dashboard data'), findsOneWidget);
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
          .getTopLeft(find.text('Additional Information'))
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
          containsSemantics(isSelected: false),
        );
        expect(
          tester.getSemantics(find.bySemanticsLabel('$label: No')),
          containsSemantics(isSelected: false),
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
        containsSemantics(isSelected: false),
      );
      expect(
        tester.getSemantics(
          find.bySemanticsLabel('Orphan (under 18 years old): No'),
        ),
        containsSemantics(isSelected: false),
      );

      // 3. Blood Group dropdown contains exact 8 options and no Unknown
      await tester.ensureVisible(
        find.byKey(const ValueKey('additional_blood_group_dropdown')),
      );
      await tester.tap(
        find.byKey(const ValueKey('additional_blood_group_dropdown')),
      );
      await tester.pumpAndSettle();
      for (final bg in const ['A+', 'A-', 'B+', 'B-', 'AB+', 'AB-', 'O+', 'O-']) {
        expect(find.text(bg), findsWidgets);
      }
      expect(find.text('Unknown'), findsNothing);

      await tester.tap(find.text('O+').last);
      await tester.pumpAndSettle();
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
        containsSemantics(isSelected: true),
      );
      expect(
        tester.getSemantics(
          find.bySemanticsLabel('Interested in donating blood?: No'),
        ),
        containsSemantics(isSelected: true),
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
        containsSemantics(isSelected: true),
      );
      expect(
        tester.getSemantics(
          find.bySemanticsLabel('Orphan (under 18 years old): Yes'),
        ),
        containsSemantics(isSelected: true),
      );
      expect(
        tester.getSemantics(
          find.bySemanticsLabel('Interested in donating blood?: Yes'),
        ),
        containsSemantics(isSelected: true),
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
        'has_serious_illness': false,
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
        containsSemantics(isSelected: true),
      );
      expect(find.text('B+'), findsOneWidget);
      expect(
        tester.getSemantics(
          find.bySemanticsLabel('Interested in donating blood?: Yes'),
        ),
        containsSemantics(isSelected: true),
      );

      // Clear Blood Group and change Interested in donating blood to No -> autosaves immediately
      await tester.ensureVisible(find.byTooltip('Clear Blood Group'));
      await tester.tap(find.byTooltip('Clear Blood Group'));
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
          .getTopLeft(find.text('Health Conditions & Special Needs'))
          .dy;
      final staffAdditionalY = tester
          .getTopLeft(find.text('Additional Information'))
          .dy;
      final staffRemarksY = tester
          .getTopLeft(find.text('Remarks').first)
          .dy;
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

      expect(find.text('Additional Information'), findsOneWidget);
      expect(find.text('Not answered'), findsWidgets);
      expect(find.text('Not provided'), findsWidgets);
    },
  );

  testWidgets(
    'Export Data button is visible for both Admin and Committee portals, handles narrow screens cleanly, and is absent for Household residents',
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

      // Committee portal also sees Export Data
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

      expect(find.byTooltip('Export Data'), findsOneWidget);
      expect(find.text('Export Data'), findsOneWidget);

      // Narrow screen switches cleanly to icon-only Export Data without overflow
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('narrow-export-check'),
          home: StaffHouseholdManagementPage(
            isAdmin: false,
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
            'is_committee_managed': i == 6,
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
        },
      ];

      // Build 1,150 member rows (>1,000 for 3 pages of 500) referencing non-empty houses;
      // house-uuid-6 remains an empty household cleanly preserved!
      final mockMembers = <Map<String, dynamic>>[
        for (int i = 0; i < 1150; i++)
          {
            'id': 'member-uuid-$i',
            'house_id': 'house-uuid-${i % 6}',
            'full_name': i == 0
                ? 'മുഹമ്മദ് "അലി", ജൂനിയർ\nലൈൻ 2'
                : 'Member $i',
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
            'has_serious_illness': false,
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
      StaffHouseholdManagementPage.testBackupDownloadHandler = (name, bytes) async {
        downloadedName = name;
        downloadedBytes = bytes;
      };
      addTearDown(
        () => StaffHouseholdManagementPage.testBackupDownloadHandler = null,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: StaffHouseholdManagementPage(
            isAdmin: false,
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
      final memberPages = fetchCalls
          .where((c) => c.$1 == 'members')
          .toList();
      expect(memberPages, hasLength(3));
      expect(memberPages[0], ('members', 0, 500));
      expect(memberPages[1], ('members', 500, 500));
      expect(memberPages[2], ('members', 1000, 500));

      // Decode ZIP bytes and inspect every archive file
      expect(downloadedBytes, isNotNull);
      final archive = ZipDecoder().decodeBytes(downloadedBytes!);
      final byName = {for (final f in archive.files) f.name: f.content as List<int>};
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

      // Check houses.csv excludes pin and includes all 7 statuses + empty household + Malayalam/multiline
      final housesCsv = parseCsv('houses.csv');
      expect(housesCsv.first.contains('pin'), isFalse);
      expect(housesCsv, hasLength(8)); // header + 7
      expect(
        BackupExportService.decodeCsvCell(housesCsv[1][8]),
        'രാമപുരം, "നോർത്ത്"\nവാർഡ് 1',
      );
      expect(BackupExportService.decodeCsvCell(housesCsv[6][2]), isNull);
      expect(housesCsv[5][4], 'archived');
      expect(housesCsv[7][5], 'true'); // committee-managed empty household

      // Check house_details.csv preserves both rows + empty string vs NULL vs escaped NULL marker and excludes ration_card_no
      final detailsCsv = parseCsv('house_details.csv');
      expect(detailsCsv, hasLength(3)); // header + 2
      expect(detailsCsv.first, hasLength(14));
      expect(detailsCsv.first.contains('ration_card_no'), isFalse);
      expect(detailsCsv.first[11], 'house_type');
      expect(detailsCsv.first[12], 'ration_card_type');
      expect(BackupExportService.decodeCsvCell(detailsCsv[1][3]), 'അബ്ദുല്ല, "ഹെഡ്"');
      expect(BackupExportService.decodeCsvCell(detailsCsv[1][4]), ''); // empty text
      expect(BackupExportService.decodeCsvCell(detailsCsv[1][8]), '=LEADING_ZERO_001');
      expect(BackupExportService.decodeCsvCell(detailsCsv[1][10]), isNull); // SQL NULL
      expect(detailsCsv[1][11], 'Terrace');
      expect(detailsCsv[1][12], 'Blue (APL)');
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

      // Check members.csv has all 24 columns + all 1,150 members + health/additional fields
      final membersCsv = parseCsv('members.csv');
      expect(membersCsv, hasLength(1151));
      expect(
        membersCsv.first,
        containsAll([
          'id',
          'house_id',
          'is_bedridden',
          'has_cancer',
          'has_kidney_disease',
          'has_serious_illness',
          'has_disability_over_40_percent',
          'has_other_health_condition',
          'other_health_condition_details',
          'is_orphan_under_18',
          'blood_group',
          'interested_in_blood_donation',
          'disease',
          'date_of_birth',
          'remarks',
        ]),
      );
      expect(
        BackupExportService.decodeCsvCell(membersCsv[1][2]),
        'മുഹമ്മദ് "അലി", ജൂനിയർ\nലൈൻ 2',
      );
      expect(BackupExportService.decodeCsvCell(membersCsv[1][18]), 'പരിചരണം ആവശ്യമുണ്ട്, 2x');
      expect(membersCsv[1][19], 'false'); // is_orphan_under_18
      expect(membersCsv[1][20], 'AB+'); // blood_group
      expect(membersCsv[1][21], 'true'); // interested_in_blood_donation
      expect(BackupExportService.decodeCsvCell(membersCsv[1][22]), '=TEXT("test")');
      expect(BackupExportService.decodeCsvCell(membersCsv[1][8]), ''); // education ''
      expect(BackupExportService.decodeCsvCell(membersCsv[1][9]), isNull); // occupation NULL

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
      final manifestJson = jsonDecode(utf8.decode(byName['manifest.json']!))
          as Map<String, dynamic>;
      expect(manifestJson['completion_status'], 'verified_complete');
      final detailsManifestFields =
          (manifestJson['tables']['house_details']['fields'] as List)
              .map((field) => (field as Map)['name'])
              .toList();
      expect(detailsManifestFields.contains('ration_card_no'), isFalse);
      expect(detailsManifestFields, contains('ration_card_type'));
      expect(
        manifestJson['excluded_sensitive_fields'],
        contains('houses.pin'),
      );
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
            return {'table': t, 'has_more': false, 'next_after_seq': 0, 'rows': const []};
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
      expect(find.textContaining('Backup snapshot has expired.'), findsOneWidget);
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
      HouseDetailsPage.testVersionedSaveHandler = (
        payload, {
        required isEdit,
        recordId,
        expectedRowVersion,
      }) async {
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
      expect(find.text('Changes save automatically as a draft'), findsOneWidget);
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
      expect(find.text('All changes saved'), findsOneWidget);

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

      HouseDetailsPage.testVersionedSaveHandler = (
        payload, {
        required isEdit,
        recordId,
        expectedRowVersion,
      }) async {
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
      expect(find.text('All changes saved'), findsOneWidget);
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
      HouseDetailsPage.testVersionedSaveHandler = (
        payload, {
        required isEdit,
        recordId,
        expectedRowVersion,
      }) async {
        if (!isEdit) {
          insertAttempts++;
          if (insertAttempts == 1) {
            // Simulate network drop right after DB inserted Attempt 1
            throw Exception('Network timeout');
          }
          if (insertAttempts == 2) {
            throw const PostgrestException(
              message: 'duplicate key value violates unique constraint "house_details_house_id_key"',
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

      expect(find.text('Save failed / connection problem'), findsOneWidget);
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
      expect(find.text('All changes saved'), findsOneWidget);

      // Part B: Update version conflict shows clear warning and reloads newer server data
      var serverVersion = 8;
      HouseDetailsPage.testVersionedSaveHandler = (
        payload, {
        required isEdit,
        recordId,
        expectedRowVersion,
      }) async {
        if (expectedRowVersion != serverVersion) return null; // version conflict!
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
      expect(find.text('All changes saved'), findsOneWidget);

      // Subsequent edit now succeeds with row_version 8 -> 9
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Family head name'),
        'Fresh Edit After Reload',
      );
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();
      expect(serverVersion, 9);
      expect(find.text('All changes saved'), findsOneWidget);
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
      HouseDetailsPage.testVersionedSaveHandler = (
        payload, {
        required isEdit,
        recordId,
        expectedRowVersion,
      }) async {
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
      HouseDetailsPage.testVersionedSaveHandler = (
        payload, {
        required isEdit,
        recordId,
        expectedRowVersion,
      }) async {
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
      expect(find.text('All changes saved'), findsOneWidget);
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

      MemberFormPage.testVersionedSaveHandler = (
        payload, {
        required isEdit,
        recordId,
        expectedRowVersion,
      }) async {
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
      expect(find.text('All changes saved'), findsNothing);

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
      expect(find.text('All changes saved'), findsOneWidget);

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
        'has_serious_illness': false,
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
        find.byKey(const ValueKey('additional_interested_in_blood_donation_yes')),
      );
      await tester.tap(
        find.byKey(
          const ValueKey('additional_interested_in_blood_donation_yes'),
        ),
      );
      await tester.pumpAndSettle();

      expect(calls, hasLength(8));
      expect(calls[7]['payload'], {'interested_in_blood_donation': true});

      // Debounced Relation and Remarks delta writes
      await tester.ensureVisible(
        find.widgetWithText(TextFormField, 'e.g. Son, Daughter, Wife, Mother'),
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'e.g. Son, Daughter, Wife, Mother'),
        'Wife',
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
      expect(calls[8]['payload'], {
        'relation': 'Wife',
        'remarks': 'Homemaker',
      });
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

      MemberFormPage.testVersionedSaveHandler = (
        payload, {
        required isEdit,
        recordId,
        expectedRowVersion,
      }) async {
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
      expect(find.text('All changes saved'), findsOneWidget);

      // Part B: Stable UUID reuse on retry + 23505 lost-response recovery without duplicate rows
      const deterministicUuid = '11111111-2222-4333-8444-555555555555';
      final insertIds = <String?>[];
      final updateCalls = <Map<String, dynamic>>[];

      MemberFormPage.testUuidGenerator = () => deterministicUuid;
      MemberFormPage.testVersionedSaveHandler = (
        payload, {
        required isEdit,
        recordId,
        expectedRowVersion,
      }) async {
        if (!isEdit) {
          insertIds.add(payload['id']?.toString());
          if (insertIds.length == 1) {
            throw Exception('Network response lost');
          }
          if (insertIds.length == 2) {
            throw const PostgrestException(
              message: 'duplicate key value violates unique constraint "members_pkey"',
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
      expect(find.text('Save failed / connection problem'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);

      // Tap Retry -> reuses EXACT same UUID, recovers 23505 via fetch without duplicate insert
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      expect(insertIds, [deterministicUuid, deterministicUuid]);
      expect(updateCalls, isEmpty);
      expect(find.text('All changes saved'), findsOneWidget);

      // Subsequent edit performs an UPDATE on that recovered UUID (never a 2nd row insert)
      await tester.ensureVisible(
        find.widgetWithText(TextFormField, 'e.g. Son, Daughter, Wife, Mother'),
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'e.g. Son, Daughter, Wife, Mother'),
        'Son',
      );
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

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

      MemberFormPage.testVersionedSaveHandler = (
        payload, {
        required isEdit,
        recordId,
        expectedRowVersion,
      }) async {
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
      expect(find.text('All changes saved'), findsOneWidget);

      // Subsequent edit now writes with expectedRowVersion 8 -> 9
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Member full name'),
        'Clean Post Reload Name',
      );
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();

      expect(attemptVersions, [7, 8]);
      expect(serverVersion, 9);
      expect(find.text('All changes saved'), findsOneWidget);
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
      MemberFormPage.testVersionedSaveHandler = (
        payload, {
        required isEdit,
        recordId,
        expectedRowVersion,
      }) async {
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
      expect(find.text('All changes saved'), findsOneWidget);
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

      MemberFormPage.testVersionedSaveHandler = (
        payload, {
        required isEdit,
        recordId,
        expectedRowVersion,
      }) async {
        if (shouldFailWrite) {
          throw Exception('Simulated offline error');
        }
        writes.add(Map<String, dynamic>.from(payload));
        serverVersion++;
        return {'id': recordId ?? payload['id'], 'row_version': serverVersion};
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
    'MembersListPage marks incomplete partial drafts, disables Finish & Submit until complete, and preserves Edit, Delete, and complete Submit',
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
      var submitCalls = 0;

      MembersListPage.testFetchMembersHandler = (id) async =>
          members.map((e) => Map<String, dynamic>.from(e)).toList();
      MembersListPage.testFetchStatusHandler = (id) async => 'draft';
      MembersListPage.testFetchHouseDetailsHandler = (id) async => {
        'head_name': 'Sulaiman',
        'father_name': 'Ali',
        'house_name': 'Baitul Noor',
        'phone_number': '9876543210',
      };
      MembersListPage.testSubmitHandler = (id) async {
        submitCalls++;
        return {'success': true, 'message': 'Household submitted for approval.'};
      };
      addTearDown(() {
        MembersListPage.testFetchMembersHandler = null;
        MembersListPage.testFetchStatusHandler = null;
        MembersListPage.testFetchHouseDetailsHandler = null;
        MembersListPage.testSubmitHandler = null;
      });

      await tester.pumpWidget(
        const MaterialApp(home: MembersListPage(houseId: 'house-list-1')),
      );
      await tester.pumpAndSettle();

      // Incomplete member clearly labeled and Finish & Submit blocked
      expect(find.text('Incomplete'), findsOneWidget);
      expect(find.text('Unnamed Member'), findsOneWidget);
      expect(
        find.text('Full name or gender missing — tap Edit to complete'),
        findsOneWidget,
      );
      expect(
        find.text(
          'Complete Full Name and Gender for all incomplete members before Finish & Submit.',
        ),
        findsOneWidget,
      );
      expect(find.text('Finish & Submit'), findsNothing);
      expect(submitCalls, 0);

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

      // Once all members have full_name and gender, Finish & Submit becomes available and submits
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
      expect(find.text('Finish & Submit'), findsOneWidget);
      await tester.tap(find.text('Finish & Submit'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Submit Now'));
      await tester.pumpAndSettle();

      expect(submitCalls, 1);
      expect(
        find.text(
          'Your household details have been submitted successfully. Thank you!',
        ),
        findsOneWidget,
      );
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

      StaffHouseholdManagementPage.testCurrentTimeProvider =
          () => DateTime(2026, 6, 15);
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
                {'id': 'm-802', 'full_name': 'Pending Member', 'gender': 'Male'},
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
      await tester.tap(find.widgetWithText(FilledButton, 'Approve'));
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
            'is_committee_managed': false,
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
      final csvText = utf8.decode((detailsFile.content as List<int>).sublist(3));
      final rows = const CsvToListConverter(
        eol: '\r\n',
        shouldParseNumbers: false,
      ).convert(csvText);

      final header = [for (final cell in rows.first) cell.toString()];
      expect(header.contains('ration_card_no'), isFalse);
      expect(header, contains('ration_card_type'));
      final typeCol = header.indexOf('ration_card_type');
      expect(
        [
          for (int i = 1; i < rows.length; i++)
            BackupExportService.decodeCsvCell(rows[i][typeCol].toString()),
        ],
        allCardTypes,
      );
      for (final row in rows) {
        for (final cell in row) {
          expect(cell.toString().contains('SHOULD_NOT_EXPORT'), isFalse);
        }
      }
    },
  );
}
