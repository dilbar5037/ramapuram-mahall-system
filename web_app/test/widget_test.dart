import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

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
    'Resident first insert with zero members opens Family Members list page, Add Family Members opens member form, and back returns to previous route',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HouseDetailsPage.testSaveHandler = null;
        HouseDetailsPage.testHasMembersHandler = null;
        MembersListPage.testFetchMembersHandler = null;
      });

      bool saveCalled = false;
      bool hasMembersChecked = false;
      Map<String, dynamic>? savedPayload;

      HouseDetailsPage.testSaveHandler = (payload, {required isEdit}) async {
        saveCalled = true;
        savedPayload = payload;
        expect(isEdit, isFalse);
      };
      HouseDetailsPage.testHasMembersHandler = (houseId) async {
        hasMembersChecked = true;
        return false; // No existing members
      };
      MembersListPage.testFetchMembersHandler = (houseId) async {
        return []; // Empty members list
      };

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: HouseDetailsPage(
              houseId: 'house-first-time-1',
              houseNumber: '101',
              autoNavigateToAddMemberOnFirstSave: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Verify on HouseDetailsPage
      expect(find.text('Fill House Details'), findsOneWidget);

      // Enter required fields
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

      // Tap Save
      await tester.ensureVisible(find.text('Save Details'));
      await tester.tap(find.text('Save Details'));
      await tester.pumpAndSettle();

      expect(saveCalled, isTrue);
      expect(hasMembersChecked, isTrue);
      expect(savedPayload?['head_name'], 'Ahmed Ali');
      expect(savedPayload?['house_name'], 'Darul Aman');
      expect(savedPayload?['phone_number'], '9876543210');

      // Verify route transitioned to MembersListPage (Family Members list page)
      expect(find.byType(MembersListPage), findsOneWidget);
      expect(find.byType(HouseDetailsPage), findsNothing); // replaced!
      expect(find.text('Family Member List'), findsOneWidget);
      expect(find.text('No Members Added'), findsOneWidget);
      expect(find.text('Add Family Members'), findsOneWidget);
      expect(
        find.byType(MemberFormPage),
        findsNothing,
      ); // did NOT open MemberFormPage directly

      // Tap 'Add Family Members' opens MemberFormPage
      await tester.tap(find.text('Add Family Members'));
      await tester.pumpAndSettle();

      expect(find.byType(MemberFormPage), findsOneWidget);
      expect(find.text('Add Member'), findsWidgets);

      // Back navigation from MemberFormPage returns to MembersListPage
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();

      expect(find.byType(MemberFormPage), findsNothing);
      expect(find.byType(MembersListPage), findsOneWidget);

      // Back navigation from MembersListPage pops back to root (leaving HouseDetailsPage unvisited)
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();

      expect(find.byType(MembersListPage), findsNothing);
      expect(find.byType(HouseDetailsPage), findsNothing);
    },
  );

  testWidgets(
    'Resident existing record update does not redirect to MemberFormPage or MembersListPage',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HouseDetailsPage.testSaveHandler = null;
        HouseDetailsPage.testHasMembersHandler = null;
        MembersListPage.testFetchMembersHandler = null;
      });

      bool saveCalled = false;
      bool hasMembersChecked = false;

      HouseDetailsPage.testSaveHandler = (payload, {required isEdit}) async {
        saveCalled = true;
        expect(isEdit, isTrue);
      };
      HouseDetailsPage.testHasMembersHandler = (houseId) async {
        hasMembersChecked = true;
        return false;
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

      // Tap Save
      await tester.ensureVisible(find.text('Update Details'));
      await tester.tap(find.text('Update Details'));
      await tester.pumpAndSettle();

      expect(saveCalled, isTrue);
      expect(hasMembersChecked, isFalse); // never checked for edit mode!
      expect(find.byType(MembersListPage), findsNothing);
      expect(find.byType(MemberFormPage), findsNothing);
    },
  );

  testWidgets(
    'Staff first insert does not redirect to MemberFormPage or MembersListPage',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HouseDetailsPage.testSaveHandler = null;
        HouseDetailsPage.testHasMembersHandler = null;
        MembersListPage.testFetchMembersHandler = null;
      });

      bool saveCalled = false;
      bool hasMembersChecked = false;

      HouseDetailsPage.testSaveHandler = (payload, {required isEdit}) async {
        saveCalled = true;
        expect(isEdit, isFalse);
      };
      HouseDetailsPage.testHasMembersHandler = (houseId) async {
        hasMembersChecked = true;
        return false;
      };

      // Staff or default caller does NOT set autoNavigateToAddMemberOnFirstSave (defaults to false)
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: HouseDetailsPage(
              houseId: 'house-staff-1',
              houseNumber: '101',
              autoNavigateToAddMemberOnFirstSave: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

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

      await tester.ensureVisible(find.text('Save Details'));
      await tester.tap(find.text('Save Details'));
      await tester.pumpAndSettle();

      expect(saveCalled, isTrue);
      expect(
        hasMembersChecked,
        isFalse,
      ); // never checks members because flag is false
      expect(find.byType(MembersListPage), findsNothing);
      expect(find.byType(MemberFormPage), findsNothing);
    },
  );

  testWidgets(
    'Existing members does not redirect to MemberFormPage or MembersListPage',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HouseDetailsPage.testSaveHandler = null;
        HouseDetailsPage.testHasMembersHandler = null;
        MembersListPage.testFetchMembersHandler = null;
      });

      bool saveCalled = false;

      HouseDetailsPage.testSaveHandler = (payload, {required isEdit}) async {
        saveCalled = true;
      };
      HouseDetailsPage.testHasMembersHandler = (houseId) async {
        return true; // Already has members!
      };

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: HouseDetailsPage(
              houseId: 'house-with-members-1',
              houseNumber: '101',
              autoNavigateToAddMemberOnFirstSave: true,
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

      await tester.ensureVisible(find.text('Save Details'));
      await tester.tap(find.text('Save Details'));
      await tester.pumpAndSettle();

      expect(saveCalled, isTrue);
      expect(find.byType(MembersListPage), findsNothing);
      expect(find.byType(MemberFormPage), findsNothing);
    },
  );

  testWidgets(
    'Save failure does not redirect to MemberFormPage or MembersListPage',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() {
        HouseDetailsPage.testSaveHandler = null;
        HouseDetailsPage.testHasMembersHandler = null;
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
              autoNavigateToAddMemberOnFirstSave: true,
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

      await tester.ensureVisible(find.text('Save Details'));
      await tester.tap(find.text('Save Details'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Database connection failed'), findsOneWidget);
      expect(
        find.byType(HouseDetailsPage),
        findsOneWidget,
      ); // still on HouseDetailsPage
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

      // Prominent Finish & Submit button and secondary Add Family Members button
      expect(find.text('Finish & Submit'), findsOneWidget);
      expect(find.text('Add Family Members'), findsOneWidget);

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

      // Add Family Members remains available
      expect(find.text('Add Family Members'), findsOneWidget);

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
    expect(find.text('Add Family Members'), findsOneWidget);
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
      expect(find.text('Serious illness (Maraka disease)'), findsOneWidget);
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
        savedPayload = payload;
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

      // Tap Save Member
      await tester.ensureVisible(find.text('Save Member'));
      await tester.tap(find.text('Save Member'));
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
        savedPayload = payload;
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

      // Enter manual age
      await tester.enterText(find.widgetWithText(TextFormField, 'Years'), '27');
      await tester.pumpAndSettle();

      // Save (in edit mode, button says Update Member)
      await tester.ensureVisible(find.text('Update Member'));
      await tester.tap(find.text('Update Member'));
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
              'ration_card_no': 'RC9988',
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
      expect(find.text('RC9988'), findsOneWidget);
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
        savedPayload = payload;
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

      // All 5 conditions start unselected (no semantics selected) and Please specify hidden
      for (final label in const [
        'Bedridden person',
        'Cancer',
        'Kidney disease',
        'Serious illness (Maraka disease)',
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
      expect(
        tester.getSemantics(find.bySemanticsLabel('None of these')),
        containsSemantics(isSelected: false),
      );
      expect(find.text('Please specify'), findsNothing);

      // Select Yes for multiple conditions, No for one, leave two unanswered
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

      // Fill required Name & Gender, leave kidney & other unanswered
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
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Save Member'));
      await tester.tap(find.text('Save Member'));
      await tester.pumpAndSettle();

      expect(savedPayload, isNotNull);
      expect(savedPayload!['is_bedridden'], isFalse);
      expect(savedPayload!['has_cancer'], isTrue);
      expect(savedPayload!['has_kidney_disease'], isNull);
      expect(savedPayload!['has_serious_illness'], isTrue);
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
        savedPayload = payload;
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
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Save Member'));
      await tester.tap(find.text('Save Member'));
      await tester.pumpAndSettle();

      expect(savedPayload, isNotNull);
      expect(savedPayload!['is_bedridden'], isNull);
      expect(savedPayload!['has_cancer'], isNull);
      expect(savedPayload!['has_kidney_disease'], isNull);
      expect(savedPayload!['has_serious_illness'], isNull);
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
        savedPayload = payload;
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
        'Serious illness (Maraka disease)',
        'Other health condition',
      ]) {
        expect(
          tester.getSemantics(find.bySemanticsLabel('$label: No')),
          containsSemantics(isSelected: true),
        );
      }

      // Now select Yes for Kidney disease: None clears, others stay false
      await tester.tap(
        find.byKey(const ValueKey('health_has_kidney_disease_yes')),
      );
      await tester.pumpAndSettle();

      expect(
        tester.getSemantics(find.bySemanticsLabel('None of these')),
        containsSemantics(isSelected: false),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Kidney disease: Yes')),
        containsSemantics(isSelected: true),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Cancer: No')),
        containsSemantics(isSelected: true),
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
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Save Member'));
      await tester.tap(find.text('Save Member'));
      await tester.pumpAndSettle();

      expect(savedPayload, isNotNull);
      expect(savedPayload!['is_bedridden'], isFalse);
      expect(savedPayload!['has_cancer'], isFalse);
      expect(savedPayload!['has_kidney_disease'], isFalse);
      expect(savedPayload!['has_serious_illness'], isFalse);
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

      Map<String, dynamic>? savedPayload;
      MemberFormPage.testSaveHandler = (payload, {required isEdit}) async {
        savedPayload = payload;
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

      // Submit without description -> rejected
      await tester.ensureVisible(find.text('Save Member'));
      await tester.tap(find.text('Save Member'));
      await tester.pumpAndSettle();

      expect(
        find.text('Please specify the other health condition'),
        findsOneWidget,
      );
      expect(savedPayload, isNull);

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

      // Toggle Other back to Yes -> cleared text must not come back; fill new details and save
      await tester.tap(
        find.byKey(const ValueKey('health_has_other_health_condition_yes')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Chronic migraine'), findsNothing);

      await tester.enterText(
        find.byKey(const ValueKey('health_other_details_field')),
        'Type 2 Diabetes',
      );

      await tester.ensureVisible(find.text('Save Member'));
      await tester.tap(find.text('Save Member'));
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
        'has_other_health_condition': true,
        'other_health_condition_details': 'Hypertension medication',
      };

      Map<String, dynamic>? householdUpdatePayload;
      MemberFormPage.testSaveHandler = (payload, {required isEdit}) async {
        expect(isEdit, isTrue);
        householdUpdatePayload = payload;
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
        tester.getSemantics(find.bySemanticsLabel('Other health condition: Yes')),
        containsSemantics(isSelected: true),
      );
      expect(find.text('Hypertension medication'), findsOneWidget);

      await tester.ensureVisible(find.text('Update Member'));
      await tester.tap(find.text('Update Member'));
      await tester.pumpAndSettle();

      expect(householdUpdatePayload, isNotNull);
      expect(householdUpdatePayload!['is_bedridden'], isFalse);
      expect(householdUpdatePayload!['has_cancer'], isTrue);
      expect(householdUpdatePayload!['has_kidney_disease'], isNull);
      expect(householdUpdatePayload!['has_serious_illness'], isFalse);
      expect(householdUpdatePayload!['has_other_health_condition'], isTrue);
      expect(
        householdUpdatePayload!['other_health_condition_details'],
        'Hypertension medication',
      );
      // Legacy disease column is omitted so DB value stays untouched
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
      expect(find.text('Serious illness (Maraka disease)'), findsOneWidget);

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
}
