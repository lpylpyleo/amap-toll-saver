import 'package:material_ui/material_ui.dart';

import 'pages/home_page.dart';
import 'settings.dart';

void main() {
  runApp(TollSaverApp(store: SettingsStore()));
}

final class TollSaverApp extends StatelessWidget {
  const TollSaverApp({super.key, required this.store});

  final SettingsStore store;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '高德自驾比价',
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF0F766E)),
      ),
      home: HomePage(store: store),
    );
  }
}
