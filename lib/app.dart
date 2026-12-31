import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import 'core/di/service_locator.dart';
import 'core/platform/tray_window_service.dart';
import 'core/theme/app_theme.dart';
import 'features/bridge/presentation/cubit/background_bridge_cubit.dart';
import 'features/browser/presentation/cubit/stream_browser_cubit.dart';
import 'features/capture/presentation/cubit/capture_cubit.dart';
import 'features/clipboard/presentation/cubit/clipboard_cubit.dart';
import 'features/continuity/presentation/cubit/continuity_cubit.dart';
import 'features/hud/presentation/cubit/hud_cubit.dart';
import 'features/input/presentation/cubit/input_cubit.dart';
import 'features/mesh/presentation/cubit/auto_backup_cubit.dart';
import 'features/pairing/presentation/cubit/pairing_cubit.dart';
import 'features/pairing/presentation/cubit/session_pool_cubit.dart';
import 'features/pairing/presentation/screens/android_companion_screen.dart';
import 'features/pairing/presentation/screens/windows_hub_screen.dart';
import 'features/remote/presentation/cubit/remote_cubit.dart';
import 'features/transfer/presentation/cubit/transfer_cubit.dart';

/// Root LanBeam application widget routing between the Windows Hub and
/// Android Companion screens.
class LanBeamApp extends StatelessWidget {
  final bool? isDesktopOverride;
  final TrayWindowService? trayWindowServiceOverride;

  const LanBeamApp({
    super.key,
    this.isDesktopOverride,
    this.trayWindowServiceOverride,
  });

  @override
  Widget build(BuildContext context) {
    final isDesktop = isDesktopOverride ?? Platform.isWindows;
    final trayService =
        trayWindowServiceOverride ?? getIt<TrayWindowService>();

    return MultiBlocProvider(
      providers: [
        BlocProvider<PairingCubit>(
          create: (_) => getIt<PairingCubit>()
            ..initialize(openHostPairingSession: isDesktop),
        ),
        BlocProvider<SessionPoolCubit>(
          create: (_) => getIt<SessionPoolCubit>()..startWatching(),
        ),
        BlocProvider<ClipboardCubit>(
          create: (_) => getIt<ClipboardCubit>()..initialize(),
        ),
        BlocProvider<TransferCubit>(
          create: (_) => getIt<TransferCubit>()..initialize(),
        ),
        BlocProvider<RemoteCubit>(
          create: (_) => getIt<RemoteCubit>()..initialize(),
        ),
        BlocProvider<InputCubit>(
          create: (_) => getIt<InputCubit>()..initialize(),
        ),
        BlocProvider<HudCubit>(
          create: (_) => getIt<HudCubit>()..initialize(),
        ),
        BlocProvider<ContinuityCubit>(
          create: (_) => getIt<ContinuityCubit>()..initialize(),
        ),
        BlocProvider<AutoBackupCubit>(
          create: (_) => getIt<AutoBackupCubit>()..initialize(),
        ),
        BlocProvider<StreamBrowserCubit>(
          create: (_) => getIt<StreamBrowserCubit>(),
        ),
        BlocProvider<CaptureCubit>(
          create: (_) => getIt<CaptureCubit>(),
        ),
        BlocProvider<BackgroundBridgeCubit>(
          create: (_) => getIt<BackgroundBridgeCubit>()..initialize(),
        ),
      ],
      child: MaterialApp(
        title: 'LanBeam',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.darkTheme,
        home: isDesktop
            ? WindowsHubScreen(trayWindowService: trayService)
            : const AndroidCompanionScreen(),
      ),
    );
  }
}
