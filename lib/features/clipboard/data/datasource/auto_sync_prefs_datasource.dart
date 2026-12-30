import 'package:shared_preferences/shared_preferences.dart';

/// Persistence contract for per-PC clipboard auto-sync toggle IDs.
///
/// Stores ONLY peer device IDs — never clipboard text or URL history.
abstract interface class AutoSyncPrefsDataSource {
  Future<Set<String>> loadEnabledPeerIds();
  Future<void> saveEnabledPeerIds(Set<String> peerIds);
}

/// Default implementation backed by `shared_preferences`.
final class SharedPrefsAutoSyncDataSource implements AutoSyncPrefsDataSource {
  static const String _prefsKey = 'lanbeam_autosync_peer_ids_v1';

  const SharedPrefsAutoSyncDataSource();

  @override
  Future<Set<String>> loadEnabledPeerIds() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getStringList(_prefsKey);
    if (stored == null) return const {};
    return stored.where((id) => id.trim().isNotEmpty).toSet();
  }

  @override
  Future<void> saveEnabledPeerIds(Set<String> peerIds) async {
    final prefs = await SharedPreferences.getInstance();
    final sorted = peerIds.toList(growable: false)..sort();
    await prefs.setStringList(_prefsKey, sorted);
  }
}
