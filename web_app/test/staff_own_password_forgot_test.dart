import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web_app/forgot_password_page.dart';
import 'package:web_app/staff_committee_accounts_page.dart';

void main() {
  testWidgets(
    'StaffOwnPasswordPage shows Forgot Password? for non-Admin Committee Members and opens ForgotPasswordPage as signed-in',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: StaffOwnPasswordPage(
            onBack: () {},
            isAdmin: false,
            initialPhone: '9876543210',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text("Don't remember your current password?"),
        findsOneWidget,
      );
      final forgotButton = find.byKey(
        const ValueKey('staff_forgot_password_button'),
      );
      expect(forgotButton, findsOneWidget);
      expect(find.text('Forgot Password?'), findsOneWidget);

      await tester.ensureVisible(forgotButton);
      await tester.pumpAndSettle();
      await tester.tap(forgotButton);
      await tester.pumpAndSettle();

      final pushedPage = tester.widget<ForgotPasswordPage>(
        find.byType(ForgotPasswordPage),
      );
      expect(pushedPage.openedFromSignedInAccount, isTrue);
      expect(pushedPage.initialPhone, '9876543210');
    },
  );

  testWidgets(
    'StaffOwnPasswordPage hides Forgot Password? for Admin accounts',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: StaffOwnPasswordPage(
            onBack: () {},
            isAdmin: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('staff_forgot_password_button')),
        findsNothing,
      );
      expect(find.text('Forgot Password?'), findsNothing);
    },
  );
}
