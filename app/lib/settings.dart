import 'package:shared_preferences/shared_preferences.dart';
import 'package:toll_engine/toll_engine.dart';

final class AppSettings {
  const AppSettings({
    required this.apiKey,
    required this.hourlyRate,
    this.energyCostPerKm = defaultEnergyCostPerKm,
    this.carType = CarType.fuel,
    this.plate = '',
  });

  static const double defaultHourlyRate = 60;
  static const double defaultEnergyCostPerKm = 0;

  final String apiKey;
  final double hourlyRate;
  final double energyCostPerKm;
  final CarType carType;
  final String plate;

  bool get hasKey => apiKey.trim().isNotEmpty;

  AppSettings copyWith({
    String? apiKey,
    double? hourlyRate,
    double? energyCostPerKm,
    CarType? carType,
    String? plate,
  }) =>
      AppSettings(
        apiKey: apiKey ?? this.apiKey,
        hourlyRate: hourlyRate ?? this.hourlyRate,
        energyCostPerKm: energyCostPerKm ?? this.energyCostPerKm,
        carType: carType ?? this.carType,
        plate: plate ?? this.plate,
      );
}

final class SettingsStore {
  SettingsStore({Future<SharedPreferences> Function()? prefsProvider})
      : _prefsProvider = prefsProvider ?? SharedPreferences.getInstance;

  static const _keyApiKey = 'amap_web_api_key';
  static const _keyHourlyRate = 'hourly_rate';
  static const _keyEnergyCostPerKm = 'energy_cost_per_km';
  static const _keyCarType = 'car_type';
  static const _keyPlate = 'plate';

  final Future<SharedPreferences> Function() _prefsProvider;

  Future<AppSettings> load() async {
    final prefs = await _prefsProvider();
    final carTypeCode = prefs.getInt(_keyCarType) ?? CarType.fuel.code;
    final carType = CarType.values.firstWhere(
      (c) => c.code == carTypeCode,
      orElse: () => CarType.fuel,
    );
    return AppSettings(
      apiKey: prefs.getString(_keyApiKey) ?? '',
      hourlyRate:
          prefs.getDouble(_keyHourlyRate) ?? AppSettings.defaultHourlyRate,
      energyCostPerKm: prefs.getDouble(_keyEnergyCostPerKm) ??
          AppSettings.defaultEnergyCostPerKm,
      carType: carType,
      plate: prefs.getString(_keyPlate) ?? '',
    );
  }

  Future<void> save(AppSettings settings) async {
    final prefs = await _prefsProvider();
    await prefs.setString(_keyApiKey, settings.apiKey.trim());
    await prefs.setDouble(_keyHourlyRate, settings.hourlyRate);
    await prefs.setDouble(_keyEnergyCostPerKm, settings.energyCostPerKm);
    await prefs.setInt(_keyCarType, settings.carType.code);
    await prefs.setString(_keyPlate, settings.plate.trim().toUpperCase());
  }

  Future<void> clearKey() async {
    final prefs = await _prefsProvider();
    await prefs.remove(_keyApiKey);
  }
}
