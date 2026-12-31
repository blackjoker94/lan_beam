import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/entity/background_bridge_models.dart';

abstract interface class BackgroundBridgePrefsDataSource {
  Future<BackgroundBridgeSettings> loadSettings();
  Future<void> saveSettings(BackgroundBridgeSettings settings);
}

final class SharedPrefsBackgroundBridgePrefsDataSource
    implements BackgroundBridgePrefsDataSource {
  static const String _keyKeepAlive = 'lanbeam.bridge.keepAliveEnabled';
  static const String _keyLockScreen = 'lanbeam.bridge.lockScreenRemoteEnabled';
  static const String _keyVolumeRocker = 'lanbeam.bridge.volumeRockerControlsPc';

  const SharedPrefsBackgroundBridgePrefsDataSource();

  @override
  Future<BackgroundBridgeSettings> loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    return BackgroundBridgeSettings(
      keepAliveEnabled: prefs.getBool(_keyKeepAlive) ?? true,
      lockScreenRemoteEnabled: prefs.getBool(_keyLockScreen) ?? true,
      volumeRockerControlsPc: prefs.getBool(_keyVolumeRocker) ?? false,
    );
  }

  @override
  Future<void> saveSettings(BackgroundBridgeSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyKeepAlive, settings.keepAliveEnabled);
    await prefs.setBool(_keyLockScreen, settings.lockScreenRemoteEnabled);
    await prefs.setBool(_keyVolumeRocker, settings.volumeRockerControlsPc);
  }
}

final class InMemoryBackgroundBridgePrefsDataSource
    implements BackgroundBridgePrefsDataSource {
  BackgroundBridgeSettings _settings;

  InMemoryBackgroundBridgePrefsDataSource({
    BackgroundBridgeSettings initial = const BackgroundBridgeSettings(),
  }) : _settings = initial;

  @override
  Future<BackgroundBridgeSettings> loadSettings() async => _settings;

  @override
  Future<void> saveSettings(BackgroundBridgeSettings settings) async {
    _settings = settings;
  }
}
