import 'package:shared_preferences/shared_preferences.dart';

class Session {
  Session._();
  static final Session instance = Session._();

  // ── In-memory cache ────────────────────────────────────────
  String? houseId;
  String? houseNumber;

  static const _keyHouseId = 'session_house_id';
  static const _keyHouseNumber = 'session_house_number';

  // ── Synchronous save (in-memory only) — kept for compatibility ──
  void save({required String houseId, required String houseNumber}) {
    this.houseId = houseId;
    this.houseNumber = houseNumber;
  }

  // ── Persist to localStorage ────────────────────────────────
  Future<void> saveSession({
    required String houseId,
    required String houseNumber,
  }) async {
    this.houseId = houseId;
    this.houseNumber = houseNumber;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyHouseId, houseId);
    await prefs.setString(_keyHouseNumber, houseNumber);
  }

  // ── Load from localStorage → returns true if session found ─
  Future<bool> loadSession() async {
    final prefs = await SharedPreferences.getInstance();
    houseId = prefs.getString(_keyHouseId);
    houseNumber = prefs.getString(_keyHouseNumber);
    return houseId != null &&
        houseId!.isNotEmpty &&
        houseNumber != null &&
        houseNumber!.isNotEmpty;
  }

  // ── Clear in-memory + localStorage ────────────────────────
  Future<void> clearSession() async {
    houseId = null;
    houseNumber = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_keyHouseId);
    await prefs.remove(_keyHouseNumber);
  }

  // ── Legacy synchronous clear (kept for compatibility) ─────
  void clear() {
    houseId = null;
    houseNumber = null;
  }
}
