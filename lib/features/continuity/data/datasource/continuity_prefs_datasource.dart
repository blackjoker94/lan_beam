import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/entity/continuity_models.dart';

abstract interface class ContinuityPrefsDataSource {
  Future<ContinuitySettings> loadSettings();
  Future<void> saveSettings(ContinuitySettings settings);
}

final class SharedPrefsContinuityPrefsDataSource
    implements ContinuityPrefsDataSource {
  static const String _keyAutoPause = 'continuity.auto_pause_on_call';
  static const String _keyAutoResume = 'continuity.auto_resume_after_call';
  static const String _keyAutoCopyOtp = 'continuity.auto_copy_otp';
  static const String _keyMirrorNotifications =
      'continuity.mirror_notifications';

  const SharedPrefsContinuityPrefsDataSource();

  @override
  Future<ContinuitySettings> loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    return ContinuitySettings(
      autoPauseOnCall: prefs.getBool(_keyAutoPause) ?? true,
      autoResumeAfterCall: prefs.getBool(_keyAutoResume) ?? false,
      autoCopyOtp: prefs.getBool(_keyAutoCopyOtp) ?? false,
      mirrorNotifications: prefs.getBool(_keyMirrorNotifications) ?? false,
    );
  }

  @override
  Future<void> saveSettings(ContinuitySettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyAutoPause, settings.autoPauseOnCall);
    await prefs.setBool(_keyAutoResume, settings.autoResumeAfterCall);
    await prefs.setBool(_keyAutoCopyOtp, settings.autoCopyOtp);
    await prefs.setBool(_keyMirrorNotifications, settings.mirrorNotifications);
  }
}
