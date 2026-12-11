import 'package:shared_preferences/shared_preferences.dart';

final class AppSettings {
  const AppSettings({
    required this.apiKey,
    required this.hourlyRate,
  });

  static const double defaultHourlyRate = 60;

  final String apiKey;
  final double hourlyRate;

  bool get hasKey => apiKey.trim().isNotEmpty;

  AppSettings copyWith({String? apiKey, double? hourlyRate}) => AppSettings(
        apiKey: apiKey ?? this.apiKey,
        hourlyRate: hourlyRate ?? this.hourlyRate,
      );
}

final class SettingsStore {
  SettingsStore({Future<SharedPreferences> Function()? prefsProvider})
      : _prefsProvider = prefsProvider ?? SharedPreferences.getInstance;

  static const _keyApiKey = 'amap_web_api_key';
  static const _keyHourlyRate = 'hourly_rate';

  final Future<SharedPreferences> Function() _prefsProvider;

  Future<AppSettings> load() async {
    final prefs = await _prefsProvider();
    return AppSettings(
      apiKey: prefs.getString(_keyApiKey) ?? '',
      hourlyRate: prefs.getDouble(_keyHourlyRate) ?? AppSettings.defaultHourlyRate,
    );
  }

  Future<void> save(AppSettings settings) async {
    final prefs = await _prefsProvider();
    await prefs.setString(_keyApiKey, settings.apiKey.trim());
    await prefs.setDouble(_keyHourlyRate, settings.hourlyRate);
  }

  Future<void> clearKey() async {
    final prefs = await _prefsProvider();
    await prefs.remove(_keyApiKey);
  }
}
