import 'dart:io';

import 'package:get_it/get_it.dart';

import '../../features/bridge/data/datasource/background_bridge_prefs_datasource.dart';
import '../../features/bridge/data/repo/background_bridge_repo_impl.dart';
import '../../features/bridge/domain/repo/background_bridge_repo.dart';
import '../../features/bridge/presentation/cubit/background_bridge_cubit.dart';
import '../../features/browser/data/repo/stream_browser_repo_impl.dart';
import '../../features/browser/domain/repo/stream_browser_repo.dart';
import '../../features/browser/presentation/cubit/stream_browser_cubit.dart';
import '../../features/capture/data/repo/capture_repo_impl.dart';
import '../../features/capture/domain/repo/capture_repo.dart';
import '../../features/capture/presentation/cubit/capture_cubit.dart';
import '../../features/clipboard/data/datasource/auto_sync_prefs_datasource.dart';
import '../../features/clipboard/data/repo/clipboard_repo_impl.dart';
import '../../features/clipboard/domain/repo/clipboard_repo.dart';
import '../../features/clipboard/presentation/cubit/clipboard_cubit.dart';
import '../../features/continuity/data/datasource/continuity_prefs_datasource.dart';
import '../../features/continuity/data/repo/continuity_repo_impl.dart';
import '../../features/continuity/domain/repo/continuity_repo.dart';
import '../../features/continuity/presentation/cubit/continuity_cubit.dart';
import '../../features/hud/data/repo/hud_repo_impl.dart';
import '../../features/hud/domain/repo/hud_repo.dart';
import '../../features/hud/presentation/cubit/hud_cubit.dart';
import '../../features/input/data/repo/input_repo_impl.dart';
import '../../features/input/domain/repo/input_repo.dart';
import '../../features/input/presentation/cubit/input_cubit.dart';
import '../../features/mesh/data/datasource/auto_backup_prefs_datasource.dart';
import '../../features/mesh/data/datasource/backup_file_scanner.dart';
import '../../features/mesh/data/repo/auto_backup_repo_impl.dart';
import '../../features/mesh/domain/repo/auto_backup_repo.dart';
import '../../features/mesh/presentation/cubit/auto_backup_cubit.dart';
import '../../features/pairing/data/datasource/pairing_http_client_datasource.dart';
import '../../features/pairing/data/datasource/trusted_device_local_datasource.dart';
import '../../features/pairing/data/repo/pairing_repo_impl.dart';
import '../../features/pairing/data/repo/stored_peer_connection_provider.dart';
import '../../features/pairing/domain/repo/pairing_repo.dart';
import '../../features/pairing/presentation/cubit/pairing_cubit.dart';
import '../../features/pairing/presentation/cubit/session_pool_cubit.dart';
import '../../features/remote/data/repo/remote_repo_impl.dart';
import '../../features/remote/domain/repo/remote_repo.dart';
import '../../features/remote/presentation/cubit/remote_cubit.dart';
import '../../features/transfer/data/datasource/transfer_prefs_datasource.dart';
import '../../features/transfer/data/repo/transfer_repo_impl.dart';
import '../../features/transfer/domain/repo/transfer_repo.dart';
import '../../features/transfer/presentation/cubit/transfer_cubit.dart';
import '../network/file_transfer_server_bridge.dart';
import '../network/local_stream_proxy.dart';
import '../network/network_interface_helper.dart';
import '../network/peer_connection_provider.dart';
import '../network/peer_message_transport.dart';
import '../network/udp_input_channel.dart';
import '../network/wol_service.dart';
import '../platform/android_capture_service.dart';
import '../platform/audio_output_service.dart';
import '../platform/background_bridge_service.dart';
import '../platform/continuity_platform_service.dart';
import '../platform/external_url_launcher_service.dart';
import '../platform/file_transfer_platform_service.dart';
import '../platform/input_control_service.dart';
import '../platform/media_control_service.dart';
import '../platform/power_control_service.dart';
import '../platform/share_intent_service.dart';
import '../platform/system_clipboard_service.dart';
import '../platform/system_telemetry_service.dart';
import '../platform/tray_window_service.dart';
import '../security/certificate_service.dart';
import '../security/secure_key_value_store.dart';

final GetIt getIt = GetIt.instance;

/// Registers LanBeam dependencies in `get_it`.
/// Screen/route Cubits are registered with `registerFactory`.
Future<void> configureDependencies() async {
  if (getIt.isRegistered<PairingRepo>()) return;

  getIt.registerLazySingleton<SecureKeyValueStore>(
    () => const FlutterSecureKeyValueStore(),
  );
  getIt.registerLazySingleton<CertificateService>(
    () => CertificateService(getIt<SecureKeyValueStore>()),
  );
  getIt.registerLazySingleton<NetworkInterfaceHelper>(
    () => const SystemNetworkInterfaceHelper(),
  );
  getIt.registerLazySingleton<TrayWindowService>(
    () => Platform.isWindows
        ? WindowsTrayWindowService()
        : NoopTrayWindowService(),
  );

  getIt.registerLazySingleton<TrustedDeviceLocalDataSource>(
    () => TrustedDeviceLocalDataSource(getIt<SecureKeyValueStore>()),
  );
  getIt.registerLazySingleton<PairingHttpClientDataSource>(
    () => PairingHttpClientDataSource(getIt<CertificateService>()),
  );

  getIt.registerLazySingleton<LanPeerMessageTransport>(
    LanPeerMessageTransport.new,
  );
  getIt.registerLazySingleton<PeerMessageTransport>(
    () => getIt<LanPeerMessageTransport>(),
  );
  getIt.registerLazySingleton<SystemClipboardService>(
    () => const FlutterSystemClipboardService(),
  );
  getIt.registerLazySingleton<ExternalUrlLauncherService>(
    () => const UrlLauncherPlatformService(),
  );
  getIt.registerLazySingleton<ShareIntentService>(
    () => Platform.isAndroid
        ? AndroidShareIntentService()
        : const NoopShareIntentService(),
  );
  getIt.registerLazySingleton<AutoSyncPrefsDataSource>(
    () => const SharedPrefsAutoSyncDataSource(),
  );
  getIt.registerLazySingleton<FileTransferServerBridge>(
    FileTransferServerBridge.new,
  );
  getIt.registerLazySingleton<PeerConnectionProvider>(
    () => StoredPeerConnectionProvider(
      getIt<TrustedDeviceLocalDataSource>(),
      getIt<CertificateService>(),
    ),
  );
  getIt.registerLazySingleton<FileTransferPlatformService>(
    () => const DefaultFileTransferPlatformService(),
  );
  getIt.registerLazySingleton<TransferPrefsDataSource>(
    () => const SharedPrefsTransferPrefsDataSource(),
  );
  getIt.registerLazySingleton<MediaControlService>(
    () => Platform.isWindows
        ? WindowsMediaControlService()
        : const NoopMediaControlService(),
  );
  getIt.registerLazySingleton<PowerActionExecutor>(
    () => Platform.isWindows
        ? const WindowsPowerActionExecutor()
        : const NoopPowerActionExecutor(),
  );
  getIt.registerLazySingleton<PowerTimerService>(
    () => PowerTimerService(executor: getIt<PowerActionExecutor>()),
  );
  getIt.registerLazySingleton<InputControlService>(
    () => Platform.isWindows
        ? WindowsInputControlService()
        : const NoopInputControlService(),
  );
  getIt.registerLazySingleton<UdpInputChannel>(UdpInputChannel.new);
  getIt.registerLazySingleton<WolService>(
    () => UdpWolService(getIt<NetworkInterfaceHelper>()),
  );
  getIt.registerLazySingleton<AudioOutputService>(
    () => Platform.isWindows
        ? WindowsAudioOutputService()
        : const NoopAudioOutputService(),
  );
  getIt.registerLazySingleton<SystemTelemetryService>(
    () => Platform.isWindows
        ? WindowsSystemTelemetryService()
        : Platform.isAndroid
        ? const AndroidBatteryTelemetryService()
        : const NoopSystemTelemetryService(),
  );
  getIt.registerLazySingleton<ContinuityPlatformService>(
    () => Platform.isAndroid
        ? AndroidContinuityPlatformService()
        : const NoopContinuityPlatformService(),
  );
  getIt.registerLazySingleton<ContinuityPrefsDataSource>(
    () => const SharedPrefsContinuityPrefsDataSource(),
  );
  getIt.registerLazySingleton<AutoBackupPrefsDataSource>(
    () => const SharedPrefsAutoBackupPrefsDataSource(),
  );
  getIt.registerLazySingleton<BackupFileScanner>(
    () => const LocalBackupFileScanner(),
  );
  getIt.registerLazySingleton<LocalStreamProxyServer>(
    () => LocalStreamProxyServer(
      certificateService: getIt<CertificateService>(),
    ),
  );
  getIt.registerLazySingleton<AndroidCaptureService>(
    () => Platform.isAndroid
        ? MethodChannelAndroidCaptureService()
        : const NoopAndroidCaptureService(),
  );
  getIt.registerLazySingleton<BackgroundBridgeService>(
    () => Platform.isAndroid
        ? MethodChannelBackgroundBridgeService()
        : const NoopBackgroundBridgeService(),
  );
  getIt.registerLazySingleton<BackgroundBridgePrefsDataSource>(
    () => const SharedPrefsBackgroundBridgePrefsDataSource(),
  );

  getIt.registerLazySingleton<PairingRepo>(
    () => PairingRepoImpl(
      certificateService: getIt<CertificateService>(),
      localDataSource: getIt<TrustedDeviceLocalDataSource>(),
      httpClientDataSource: getIt<PairingHttpClientDataSource>(),
      networkHelper: getIt<NetworkInterfaceHelper>(),
      messageTransport: getIt<LanPeerMessageTransport>(),
      fileTransferBridge: getIt<FileTransferServerBridge>(),
      startServer: Platform.isWindows,
      enableDiscovery: true,
    ),
  );

  getIt.registerLazySingleton<ClipboardRepo>(
    () => ClipboardRepoImpl(
      transport: getIt<PeerMessageTransport>(),
      clipboardService: getIt<SystemClipboardService>(),
      urlLauncher: getIt<ExternalUrlLauncherService>(),
      shareIntentService: getIt<ShareIntentService>(),
      autoSyncPrefs: getIt<AutoSyncPrefsDataSource>(),
      connectionProvider: getIt<PeerConnectionProvider>(),
      certificateService: getIt<CertificateService>(),
    ),
  );

  getIt.registerLazySingleton<TransferRepo>(
    () => TransferRepoImpl(
      transport: getIt<PeerMessageTransport>(),
      connectionProvider: getIt<PeerConnectionProvider>(),
      serverBridge: getIt<FileTransferServerBridge>(),
      certificateService: getIt<CertificateService>(),
      platformService: getIt<FileTransferPlatformService>(),
      shareIntentService: getIt<ShareIntentService>(),
      prefsDataSource: getIt<TransferPrefsDataSource>(),
      autoAcceptIncoming: !Platform.isWindows,
      isServerMode: Platform.isWindows,
    ),
  );

  getIt.registerLazySingleton<RemoteRepo>(
    () => RemoteRepoImpl(
      transport: getIt<PeerMessageTransport>(),
      mediaService: getIt<MediaControlService>(),
      powerTimerService: getIt<PowerTimerService>(),
      isServerMode: Platform.isWindows,
    ),
  );

  getIt.registerLazySingleton<InputRepo>(
    () => InputRepoImpl(
      transport: getIt<PeerMessageTransport>(),
      connectionProvider: getIt<PeerConnectionProvider>(),
      udpChannel: getIt<UdpInputChannel>(),
      inputService: getIt<InputControlService>(),
      isServerMode: Platform.isWindows,
    ),
  );

  getIt.registerLazySingleton<HudRepo>(
    () => HudRepoImpl(
      transport: getIt<PeerMessageTransport>(),
      wolService: getIt<WolService>(),
      audioService: getIt<AudioOutputService>(),
      telemetryService: getIt<SystemTelemetryService>(),
      isServerMode: Platform.isWindows,
    ),
  );

  getIt.registerLazySingleton<ContinuityRepo>(
    () => ContinuityRepoImpl(
      transport: getIt<PeerMessageTransport>(),
      platformService: getIt<ContinuityPlatformService>(),
      mediaService: getIt<MediaControlService>(),
      clipboardService: getIt<SystemClipboardService>(),
      prefsDataSource: getIt<ContinuityPrefsDataSource>(),
      isServerMode: Platform.isWindows,
    ),
  );
  getIt.registerLazySingleton<AutoBackupRepo>(
    () => AutoBackupRepoImpl(
      transport: getIt<PeerMessageTransport>(),
      transferRepo: getIt<TransferRepo>(),
      prefs: getIt<AutoBackupPrefsDataSource>(),
      scanner: getIt<BackupFileScanner>(),
    ),
  );
  getIt.registerLazySingleton<StreamBrowserRepo>(
    () => StreamBrowserRepoImpl(
      connectionProvider: getIt<PeerConnectionProvider>(),
      certificateService: getIt<CertificateService>(),
      proxy: getIt<LocalStreamProxyServer>(),
      urlLauncher: getIt<ExternalUrlLauncherService>(),
      clipboardService: getIt<SystemClipboardService>(),
    ),
  );
  getIt.registerLazySingleton<CaptureRepo>(
    () => CaptureRepoImpl(
      connectionProvider: getIt<PeerConnectionProvider>(),
      certificateService: getIt<CertificateService>(),
      transport: getIt<PeerMessageTransport>(),
      captureService: getIt<AndroidCaptureService>(),
      filePlatform: getIt<FileTransferPlatformService>(),
    ),
  );
  getIt.registerLazySingleton<BackgroundBridgeRepo>(
    () => BackgroundBridgeRepoImpl(
      bridgeService: getIt<BackgroundBridgeService>(),
      prefs: getIt<BackgroundBridgePrefsDataSource>(),
      pairingRepo: getIt<PairingRepo>(),
      remoteRepo: getIt<RemoteRepo>(),
      captureRepo: getIt<CaptureRepo>(),
      inputRepo: getIt<InputRepo>(),
      clipboardRepo: getIt<ClipboardRepo>(),
      hudRepo: getIt<HudRepo>(),
      isAndroidMode: Platform.isAndroid,
      coldStartConnectTimeout: const Duration(seconds: 3),
    ),
  );

  // Route-scoped Cubits MUST use registerFactory (never registerLazySingleton).
  getIt.registerFactory<PairingCubit>(() => PairingCubit(getIt<PairingRepo>()));
  getIt.registerFactory<SessionPoolCubit>(
    () => SessionPoolCubit(getIt<PairingRepo>()),
  );
  getIt.registerFactory<ClipboardCubit>(
    () => ClipboardCubit(getIt<ClipboardRepo>()),
  );
  getIt.registerFactory<TransferCubit>(
    () => TransferCubit(getIt<TransferRepo>()),
  );
  getIt.registerFactory<RemoteCubit>(
    () => RemoteCubit(getIt<RemoteRepo>()),
  );
  getIt.registerFactory<InputCubit>(
    () => InputCubit(getIt<InputRepo>()),
  );
  getIt.registerFactory<HudCubit>(
    () => HudCubit(getIt<HudRepo>()),
  );
  getIt.registerFactory<ContinuityCubit>(
    () => ContinuityCubit(getIt<ContinuityRepo>()),
  );
  getIt.registerFactory<AutoBackupCubit>(
    () => AutoBackupCubit(getIt<AutoBackupRepo>()),
  );
  getIt.registerFactory<StreamBrowserCubit>(
    () => StreamBrowserCubit(getIt<StreamBrowserRepo>()),
  );
  getIt.registerFactory<CaptureCubit>(
    () => CaptureCubit(getIt<CaptureRepo>()),
  );
  getIt.registerFactory<BackgroundBridgeCubit>(
    () => BackgroundBridgeCubit(getIt<BackgroundBridgeRepo>()),
  );
}
