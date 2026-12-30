import 'package:shared_preferences/shared_preferences.dart';

/// Persistence contract for the user-selected download folder path.
abstract interface class TransferPrefsDataSource {
  Future<String?> loadDownloadDirectory();
  Future<void> saveDownloadDirectory(String path);
}

/// Default implementation backed by `shared_preferences`.
final class SharedPrefsTransferPrefsDataSource
    implements TransferPrefsDataSource {
  static const String _prefsKey = 'lanbeam_download_dir_v1';

  const SharedPrefsTransferPrefsDataSource();

  @override
  Future<String?> loadDownloadDirectory() async {
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.getString(_prefsKey);
    if (value == null || value.trim().isEmpty) return null;
    return value.trim();
  }

  @override
  Future<void> saveDownloadDirectory(String path) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, path.trim());
  }
}
