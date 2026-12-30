import 'dart:async';
import 'dart:io';

import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

/// Platform abstraction for desktop system-tray minimize-to-tray behavior
/// and explicit graceful shutdown (`Quit LanBeam`).
abstract interface class TrayWindowService {
  Future<void> initialize({required Future<void> Function() onQuitRequested});
  Future<void> showWindow();
  Future<void> hideToTray();
  Future<void> quitApp();
  Future<void> dispose();
}

/// No-op implementation used on Android/mobile and in headless tests.
final class NoopTrayWindowService implements TrayWindowService {
  Future<void> Function()? _onQuitRequested;

  @override
  Future<void> initialize({
    required Future<void> Function() onQuitRequested,
  }) async {
    _onQuitRequested = onQuitRequested;
  }

  @override
  Future<void> showWindow() async {}

  @override
  Future<void> hideToTray() async {}

  @override
  Future<void> quitApp() async {
    await _onQuitRequested?.call();
  }

  @override
  Future<void> dispose() async {}
}

/// Windows system-tray & window lifecycle implementation using the classic
/// `window_manager` 0.5.x / `tray_manager` 0.5.x plugin API (zero C build-hook
/// native-assets dependency).
final class WindowsTrayWindowService
    with WindowListener, TrayListener
    implements TrayWindowService {
  Future<void> Function()? _onQuitRequested;
  bool _isQuitting = false;
  bool _initialized = false;

  @override
  Future<void> initialize({
    required Future<void> Function() onQuitRequested,
  }) async {
    _onQuitRequested = onQuitRequested;
    if (!Platform.isWindows || _initialized) return;

    await windowManager.ensureInitialized();
    await windowManager.setPreventClose(true);
    windowManager.addListener(this);
    trayManager.addListener(this);

    await trayManager.setIcon('assets/icons/app_icon.ico');
    await trayManager.setToolTip('LanBeam — LAN Bridge Active');
    await trayManager.setContextMenu(
      Menu(
        items: [
          MenuItem(key: 'open', label: 'Open LanBeam'),
          MenuItem.separator(),
          MenuItem(key: 'quit', label: 'Quit LanBeam'),
        ],
      ),
    );
    _initialized = true;
  }

  @override
  void onWindowClose() {
    if (!_isQuitting) {
      unawaited(hideToTray());
    }
  }

  @override
  void onTrayIconMouseDown() {
    unawaited(showWindow());
  }

  @override
  void onTrayIconRightMouseDown() {
    unawaited(trayManager.popUpContextMenu());
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    if (menuItem.key == 'open') {
      unawaited(showWindow());
    } else if (menuItem.key == 'quit') {
      unawaited(quitApp());
    }
  }

  @override
  Future<void> showWindow() async {
    if (!Platform.isWindows) return;
    await windowManager.show();
    await windowManager.focus();
  }

  @override
  Future<void> hideToTray() async {
    if (!Platform.isWindows) return;
    await windowManager.hide();
  }

  @override
  Future<void> quitApp() async {
    if (_isQuitting) return;
    _isQuitting = true;
    await _onQuitRequested?.call();
    await dispose();
    if (Platform.isWindows) {
      await windowManager.setPreventClose(false);
      await windowManager.destroy();
    }
    exit(0);
  }

  @override
  Future<void> dispose() async {
    if (!_initialized) return;
    _initialized = false;
    windowManager.removeListener(this);
    trayManager.removeListener(this);
    await trayManager.destroy();
  }
}
