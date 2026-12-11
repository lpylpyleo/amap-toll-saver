import 'package:toll_engine/toll_engine.dart';
import 'package:url_launcher/url_launcher.dart';

enum LaunchOutcome {
  openedApp,
  openedWeb,
  failed,
}

typedef CanLaunchUri = Future<bool> Function(Uri uri);
typedef LaunchExternalUri = Future<bool> Function(Uri uri);

final class AmapLauncher {
  AmapLauncher({
    CanLaunchUri? canLaunch,
    LaunchExternalUri? launch,
  })  : _canLaunch = canLaunch ?? canLaunchUrl,
        _launch = launch ?? _defaultLaunch;

  final CanLaunchUri _canLaunch;
  final LaunchExternalUri _launch;

  static Future<bool> _defaultLaunch(Uri uri) =>
      launchUrl(uri, mode: LaunchMode.externalApplication);

  Future<LaunchOutcome> openRoute({
    required Place origin,
    required Place destination,
    List<ServiceArea> vias = const [],
  }) async {
    final nativeUri = amapRoutePlanUri(
      origin: origin,
      destination: destination,
      vias: vias,
    );
    if (await _canLaunch(nativeUri) && await _launch(nativeUri)) {
      return LaunchOutcome.openedApp;
    }

    final webUri = amapWebNavigationUri(
      origin: origin,
      destination: destination,
      via: vias.isEmpty ? null : vias.first,
    );
    if (await _launch(webUri)) {
      return LaunchOutcome.openedWeb;
    }
    return LaunchOutcome.failed;
  }
}
