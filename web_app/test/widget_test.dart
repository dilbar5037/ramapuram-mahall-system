import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:web_app/home_page.dart';
import 'package:web_app/login_page.dart';
import 'package:web_app/main.dart';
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
    expect(find.text('Committee accounts'), findsNothing);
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

      app_session.Session.instance.authorizedModules = ['committee', 'household'];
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
          home: StaffCommitteeAccountsPage(
            isAdmin: true,
            onBack: () {},
          ),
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
      expect(
        find.textContaining('Resident Ali (9876543210)'),
        findsOneWidget,
      );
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
          home: StaffCommitteeAccountsPage(
            isAdmin: true,
            onBack: () {},
          ),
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
    'Staff household registration uses standard registration password workflow',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const MaterialApp(
          home: CreateHouseholdPage(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Register Household'), findsWidgets);
      expect(
        find.text('Register Household (Committee-Assisted)'),
        findsOneWidget,
      );
      expect(find.text('Official Mahall house number *'), findsOneWidget);
      expect(find.text('House name *'), findsOneWidget);
      expect(find.text('Head of family name *'), findsOneWidget);
      expect(find.text('Household contact phone *'), findsOneWidget);
      expect(find.text('Login mobile number *'), findsOneWidget);
      expect(find.text('Confirm login mobile number *'), findsOneWidget);
      expect(find.text('Password *'), findsOneWidget);
      expect(find.text('Confirm password *'), findsOneWidget);
      expect(find.text('Register Household & Continue'), findsOneWidget);

      // Attempt submit without filling fields triggers validation
      await tester.tap(find.text('Register Household & Continue'));
      await tester.pumpAndSettle();

      expect(find.text('House number is required'), findsOneWidget);
      expect(find.text('House name is required'), findsOneWidget);
      expect(find.text('Head of family name is required'), findsOneWidget);
      expect(find.text('Contact phone is required'), findsOneWidget);
      expect(find.text('Login mobile number is required'), findsOneWidget);
      expect(find.text('Please confirm login mobile number'), findsOneWidget);
      expect(find.text('Password must be at least 6 characters'), findsOneWidget);
      expect(find.text('Please confirm password'), findsOneWidget);
    },
  );
}
