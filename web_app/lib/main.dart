import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'session.dart' as app_session;
import 'login_page.dart';
import 'home_page.dart';
import 'staff_login_page.dart';
import 'module_selection_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await dotenv.load(fileName: '.env');

  await Supabase.initialize(
    url: dotenv.env['SUPABASE_URL']!,
    publishableKey: dotenv.env['SUPABASE_ANON_KEY']!,
  );

  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  final Widget? home;

  const MyApp({super.key, this.home});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Ramapuram Mahall',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2E7D32)),
        useMaterial3: true,
      ),
      home: home ?? const AppSessionGate(),
    );
  }
}

/// Unified session gate enforcing dynamic module authorization.
/// Handles five distinct states:
/// 1. Unauthenticated -> LoginPage
/// 2. Single authorized module -> respective dashboard
/// 3. Multiple authorized modules -> module selector / switcher
/// 4. Authenticated with zero modules -> account status screen
/// 5. Temporary network/database error -> retry screen without logout
class AppSessionGate extends StatefulWidget {
  const AppSessionGate({super.key});

  static int _activeInstances = 0;

  static bool get isActive => _activeInstances > 0;

  @visibleForTesting
  static Stream<AuthState>? testAuthStateStream;

  @visibleForTesting
  static bool Function()? testHasSession;

  @visibleForTesting
  static Future<List<String>> Function()? testFetchModulesHandler;

  @override
  State<AppSessionGate> createState() => _AppSessionGateState();
}

class _AppSessionGateState extends State<AppSessionGate> {
  Future<List<String>>? _modulesFuture;
  StreamSubscription<AuthState>? _authSubscription;

  @override
  void initState() {
    super.initState();
    AppSessionGate._activeInstances += 1;
    _modulesFuture = _fetchModules();
    final authStream =
        AppSessionGate.testAuthStateStream ??
        Supabase.instance.client.auth.onAuthStateChange;
    _authSubscription = authStream.listen((data) {
      if (!mounted) return;
      if (data.event != AuthChangeEvent.initialSession) {
        setState(() {
          _modulesFuture = _fetchModules();
        });
      }
    });
  }

  @override
  void dispose() {
    if (AppSessionGate._activeInstances > 0) {
      AppSessionGate._activeInstances -= 1;
    }
    _authSubscription?.cancel();
    super.dispose();
  }

  Future<List<String>> _fetchModules() async {
    final hasSession =
        AppSessionGate.testHasSession?.call() ??
        (Supabase.instance.client.auth.currentSession != null);
    if (!hasSession) {
      return [];
    }
    if (AppSessionGate.testFetchModulesHandler != null) {
      return AppSessionGate.testFetchModulesHandler!();
    }
    return app_session.Session.instance.fetchAuthorizedModules();
  }

  void _retry() {
    setState(() {
      _modulesFuture = _fetchModules();
    });
  }

  Future<void> _handleModuleSelected(String module) async {
    await app_session.Session.instance.setActiveModule(module);
    if (mounted) {
      setState(() {
        _modulesFuture = _fetchModules();
      });
    }
  }

  Future<void> _handleSwitchModule() async {
    await app_session.Session.instance.clearActiveModule();
    if (mounted) {
      setState(() {
        _modulesFuture = _fetchModules();
      });
    }
  }

  Future<void> _signOut() async {
    await app_session.Session.instance.clearSession();
    if (mounted) {
      setState(() {
        _modulesFuture = Future.value([]);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasSession =
        AppSessionGate.testHasSession?.call() ??
        (Supabase.instance.client.auth.currentSession != null);

    // State 1: Unauthenticated
    if (!hasSession) {
      return const LoginPage();
    }

    return FutureBuilder<List<String>>(
      future: _modulesFuture,
      builder: (context, snapshot) {
        // Loading state
        if (snapshot.connectionState != ConnectionState.done) {
          return const Scaffold(
            backgroundColor: Color(0xFFF0F4F8),
            body: Center(
              child: CircularProgressIndicator(color: Color(0xFF2E7D32)),
            ),
          );
        }

        // State 5: Temporary network / database error
        if (snapshot.hasError) {
          return Scaffold(
            backgroundColor: const Color(0xFFF0F4F8),
            body: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Card(
                    elevation: 3,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.cloud_off_rounded,
                            size: 54,
                            color: Color(0xFFE53935),
                          ),
                          const SizedBox(height: 16),
                          const Text(
                            'Connection Error',
                            style: TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Could not verify account authorization.\n${snapshot.error}',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 14,
                              color: Colors.black87,
                            ),
                          ),
                          const SizedBox(height: 20),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              OutlinedButton.icon(
                                onPressed: _retry,
                                icon: const Icon(Icons.refresh),
                                label: const Text('Retry'),
                              ),
                              const SizedBox(width: 12),
                              ElevatedButton(
                                onPressed: _signOut,
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFFE53935),
                                  foregroundColor: Colors.white,
                                ),
                                child: const Text('Sign out'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        final modules = snapshot.data ?? [];

        // State 4: Authenticated with zero authorized modules
        if (modules.isEmpty) {
          return Scaffold(
            backgroundColor: const Color(0xFFF0F4F8),
            body: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Card(
                    elevation: 3,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.lock_person_outlined,
                            size: 54,
                            color: Color(0xFFFB8C00),
                          ),
                          const SizedBox(height: 16),
                          const Text(
                            'Access Pending',
                            style: TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 8),
                          const Text(
                            'This account is authenticated but does not currently have any active module permissions. If you recently registered, your household verification may still be under review by the Mahall Committee.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 14,
                              color: Colors.black87,
                            ),
                          ),
                          const SizedBox(height: 20),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              OutlinedButton.icon(
                                onPressed: _retry,
                                icon: const Icon(Icons.refresh),
                                label: const Text('Check Status'),
                              ),
                              const SizedBox(width: 12),
                              ElevatedButton(
                                onPressed: _signOut,
                                child: const Text('Sign out'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        // State 2 & 3: Single or Multiple authorized modules
        final activeModule = app_session.Session.instance.activeModule;

        // Multiple authorized modules without a valid active selection -> ModuleSelectionPage
        if (modules.length > 1 &&
            (activeModule == null || !modules.contains(activeModule))) {
          return ModuleSelectionPage(
            modules: modules,
            onModuleSelected: _handleModuleSelected,
            onSignOut: _signOut,
          );
        }

        // Single authorized module OR multiple with a valid active selection
        final targetModule =
            (activeModule != null && modules.contains(activeModule))
                ? activeModule
                : modules.first;

        if (targetModule == 'admin' || targetModule == 'committee') {
          return StaffSessionGate(
            fallback: const LoginPage(),
            onSwitchModule: _handleSwitchModule,
          );
        }

        if (targetModule == 'household') {
          final houseId = app_session.Session.instance.houseId;
          final houseNumber = app_session.Session.instance.houseNumber;

          if (houseId != null && houseNumber != null) {
            return HomePage(houseId: houseId, houseNumber: houseNumber);
          } else {
            // Resolve house under RLS
            return FutureBuilder<Map<String, dynamic>?>(
              future: app_session.Session.instance.resolveHousehold(),
              builder: (context, houseSnap) {
                if (houseSnap.connectionState != ConnectionState.done) {
                  return const Scaffold(
                    body: Center(child: CircularProgressIndicator()),
                  );
                }
                final house = houseSnap.data;
                if (house != null && house['id'] != null) {
                  return HomePage(
                    houseId: house['id'].toString(),
                    houseNumber: house['mahall_house_number']?.toString() ?? '',
                  );
                }
                return Scaffold(
                  body: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('Household details could not be located.'),
                        const SizedBox(height: 12),
                        ElevatedButton(
                          onPressed: _signOut,
                          child: const Text('Sign out'),
                        ),
                      ],
                    ),
                  ),
                );
              },
            );
          }
        }

        // Fallback
        return const LoginPage();
      },
    );
  }
}
