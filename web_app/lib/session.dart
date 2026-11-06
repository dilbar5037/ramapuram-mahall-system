import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class Session {
  Session._();
  static final Session instance = Session._();

  String? houseId;
  String? houseNumber;
  String? activeModule;
  List<String> authorizedModules = [];

  static const _keyHouseId = 'session_house_id';
  static const _keyHouseNumber = 'session_house_number';
  static const _keyActiveModule = 'session_active_module';

  Future<void> saveSession({
    required String houseId,
    required String houseNumber,
    String? activeModule,
  }) async {
    this.houseId = houseId;
    this.houseNumber = houseNumber;
    if (activeModule != null) {
      this.activeModule = activeModule;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyHouseId, houseId);
    await prefs.setString(_keyHouseNumber, houseNumber);
    if (this.activeModule != null) {
      await prefs.setString(_keyActiveModule, this.activeModule!);
    }
  }

  Future<bool> loadSession() async {
    final prefs = await SharedPreferences.getInstance();
    houseId = prefs.getString(_keyHouseId);
    houseNumber = prefs.getString(_keyHouseNumber);
    activeModule = prefs.getString(_keyActiveModule);
    return houseId != null &&
        houseId!.isNotEmpty &&
        houseNumber != null &&
        houseNumber!.isNotEmpty;
  }

  /// Resolves the authenticated user's authorized modules from database.
  Future<List<String>> fetchAuthorizedModules() async {
    final client = Supabase.instance.client;
    if (client.auth.currentSession == null) {
      authorizedModules = [];
      return [];
    }

    try {
      final response = await client.rpc('get_my_authorized_modules');
      if (response is List) {
        authorizedModules = response.map((e) => e.toString()).toList();
      } else {
        authorizedModules = [];
      }

      // If user has household module, resolve house details under RLS
      if (authorizedModules.contains('household')) {
        await resolveHousehold();
      }

      // Ensure active module is valid among authorized modules
      final prefs = await SharedPreferences.getInstance();
      activeModule ??= prefs.getString(_keyActiveModule);

      if (authorizedModules.isEmpty) {
        activeModule = null;
        await prefs.remove(_keyActiveModule);
      } else if (authorizedModules.length == 1) {
        // Single authorized module: automatically select it
        activeModule = authorizedModules.first;
        await prefs.setString(_keyActiveModule, activeModule!);
      } else {
        // Multiple authorized modules:
        // If previous active module is stale or no longer authorized, clear it safely
        if (activeModule != null && !authorizedModules.contains(activeModule)) {
          activeModule = null;
          await prefs.remove(_keyActiveModule);
        }
        // If activeModule is null, leave it null to present ModuleSelectionPage
      }

      return authorizedModules;
    } catch (e) {
      // Re-throw to allow caller to handle temporary network/database errors
      rethrow;
    }
  }

  /// Resolves the user's mapped house record under authenticated RLS.
  /// To ensure session isolation, stale in-memory and persisted household
  /// values are cleared before lookup so they cannot be reused if the
  /// lookup fails or returns no record.
  Future<Map<String, dynamic>?> resolveHousehold() async {
    // 1. Immediately reset in-memory cache and remove persisted values
    houseId = null;
    houseNumber = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_keyHouseId);
    await prefs.remove(_keyHouseNumber);

    try {
      final client = Supabase.instance.client;
      final data = await client
          .from('houses')
          .select('id, mahall_house_number, status, mahall_ward_number, locality')
          .maybeSingle();

      if (data != null) {
        final resolvedId = data['id']?.toString();
        final resolvedNumber = data['mahall_house_number']?.toString();
        if (resolvedId != null && resolvedNumber != null) {
          houseId = resolvedId;
          houseNumber = resolvedNumber;
          await prefs.setString(_keyHouseId, resolvedId);
          await prefs.setString(_keyHouseNumber, resolvedNumber);
          return Map<String, dynamic>.from(data);
        }
      }
    } catch (_) {
      // Best-effort lookup; stale values remain cleared
    }
    return null;
  }

  Future<void> setActiveModule(String? module) async {
    final prefs = await SharedPreferences.getInstance();
    if (module == null) {
      activeModule = null;
      await prefs.remove(_keyActiveModule);
      return;
    }
    if (authorizedModules.contains(module)) {
      activeModule = module;
      await prefs.setString(_keyActiveModule, module);
    }
  }

  Future<void> clearActiveModule() async {
    await setActiveModule(null);
  }

  Future<void> clearSession() async {
    houseId = null;
    houseNumber = null;
    activeModule = null;
    authorizedModules = [];
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_keyHouseId);
    await prefs.remove(_keyHouseNumber);
    await prefs.remove(_keyActiveModule);
    await Supabase.instance.client.auth.signOut(scope: SignOutScope.local).catchError((_) {});
  }
}
