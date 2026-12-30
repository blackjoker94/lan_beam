import 'package:url_launcher/url_launcher.dart';

import '../security/url_validator.dart';

/// Platform abstraction for opening strictly validated external HTTP/HTTPS URLs.
abstract interface class ExternalUrlLauncherService {
  Future<bool> openExternalUrl(Uri uri);
}

/// Default implementation backed by `url_launcher` with defense-in-depth
/// allowlist verification before invoking the OS handler.
final class UrlLauncherPlatformService implements ExternalUrlLauncherService {
  const UrlLauncherPlatformService();

  @override
  Future<bool> openExternalUrl(Uri uri) async {
    final validated = UrlValidator.parseValidHttpUrl(uri.toString());
    if (validated == null) {
      return false;
    }
    return launchUrl(
      validated,
      mode: LaunchMode.externalApplication,
    );
  }
}
