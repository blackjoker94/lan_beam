import 'package:flutter/material.dart';

import 'app.dart';
import 'core/di/service_locator.dart';
import 'core/network/file_transfer_server_bridge.dart';
import 'core/network/peer_message_transport.dart';
import 'core/platform/power_control_service.dart';
import 'core/platform/tray_window_service.dart';
import 'features/browser/domain/repo/stream_browser_repo.dart';
import 'features/capture/domain/repo/capture_repo.dart';
import 'features/clipboard/domain/repo/clipboard_repo.dart';
import 'features/continuity/domain/repo/continuity_repo.dart';
import 'features/hud/domain/repo/hud_repo.dart';
import 'features/input/domain/repo/input_repo.dart';
import 'features/mesh/domain/repo/auto_backup_repo.dart';
import 'features/pairing/domain/repo/pairing_repo.dart';
import 'features/remote/domain/repo/remote_repo.dart';
import 'features/transfer/domain/repo/transfer_repo.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await configureDependencies();

  final trayService = getIt<TrayWindowService>();
  await trayService.initialize(
    onQuitRequested: () async {
      await getIt<ContinuityRepo>().dispose();
      await getIt<HudRepo>().dispose();
      await getIt<InputRepo>().dispose();
      await getIt<RemoteRepo>().dispose();
      await getIt<PowerTimerService>().dispose();
      await getIt<CaptureRepo>().dispose();
      await getIt<StreamBrowserRepo>().dispose();
      await getIt<AutoBackupRepo>().dispose();
      await getIt<TransferRepo>().dispose();
      await getIt<FileTransferServerBridge>().dispose();
      await getIt<ClipboardRepo>().dispose();
      await getIt<PairingRepo>().dispose();
      await getIt<LanPeerMessageTransport>().dispose();
    },
  );

  runApp(const LanBeamApp());
}
