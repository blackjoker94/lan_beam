import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/network/wol_service.dart';
import '../../../../core/platform/audio_endpoint_classifier.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/lanbeam_card.dart';
import '../../../../core/widgets/status_pill.dart';
import '../../../continuity/presentation/widgets/windows_continuity_card.dart';
import '../../../pairing/domain/entity/peer_session_status.dart';
import '../../../pairing/presentation/cubit/session_pool_cubit.dart';
import '../../../pairing/presentation/cubit/session_pool_state.dart';
import '../../domain/entity/hud_models.dart';
import '../cubit/hud_cubit.dart';
import '../cubit/hud_state.dart';
import 'hud_telemetry_gauge.dart';

/// Windows Desktop Hub — Phase 6 System HUD, Audio Output Switcher & Wake-on-LAN.
///
/// Mirrors the Stitch v5 `WindowsSystemHudV5` (`node_4229042290316704004`)
/// balanced 2×2 smoked-glass layout on wide viewports (`>= 1140x580`).
class WindowsHudView extends StatelessWidget {
  static const String _localTargetId = 'local';

  const WindowsHudView({super.key});

  Future<void> _openManualWakeDialog(BuildContext context) async {
    final result = await showDialog<({String name, String mac})>(
      context: context,
      builder: (_) => const _ManualWakeDialog(),
    );
    if (result == null || !context.mounted) return;
    await context.read<HudCubit>().wakeDevice(
      deviceId: 'manual-${result.mac}',
      deviceName: result.name,
      macAddress: result.mac,
    );
  }

  @override
  Widget build(BuildContext context) {
    final poolSessions = context.select<SessionPoolCubit, List<PeerSessionState>>(
      (cubit) => cubit.state is SessionPoolLoaded
          ? (cubit.state as SessionPoolLoaded).sessions
          : const [],
    );

    return BlocBuilder<HudCubit, HudState>(
      builder: (context, hudState) {
        final HudLoaded loaded;
        switch (hudState) {
          case HudInitial() || HudLoading():
            return const Center(
              child: CircularProgressIndicator(color: AppColors.signal),
            );
          case HudError(:final message):
            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.error_outline_rounded,
                      size: 36,
                      color: AppColors.danger,
                    ),
                    const SizedBox(height: AppSpacing.md),
                    Text(
                      message,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: AppColors.textMuted),
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    SizedBox(
                      height: 44,
                      child: FilledButton(
                        onPressed: () => context.read<HudCubit>().initialize(),
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.pearl,
                          foregroundColor: AppColors.textOnPearl,
                        ),
                        child: const Text('Retry'),
                      ),
                    ),
                  ],
                ),
              ),
            );
          case final HudLoaded value:
            loaded = value;
        }

        final telemetry = loaded.telemetryFor(_localTargetId);
        final audioOutputs = loaded.audioOutputsFor(_localTargetId);
        final phoneBattery = loaded.batteriesByDevice.values.firstOrNull;
        final offlineWolPeers = poolSessions
            .where((s) => !s.isOnline && (s.device.macAddress?.isNotEmpty ?? false))
            .toList(growable: false);

        final telemetryCard = _SystemTelemetryCard(
          telemetry: telemetry,
          phoneBattery: phoneBattery,
        );
        final audioCard = _AudioOutputSwitcherCard(
          outputs: audioOutputs,
          busyEndpointId: loaded.busyAudioEndpointId,
          onSelect: (device) => context.read<HudCubit>().switchAudioOutput(
            targetDeviceId: _localTargetId,
            endpointId: device.id,
            endpointName: device.name,
          ),
        );
        final wolCard = _WakeOnLanCard(
          offlinePeers: offlineWolPeers,
          wakingDeviceId: loaded.wakingDeviceId,
          onWakePeer: (session) => context.read<HudCubit>().wakeDevice(
            deviceId: session.device.deviceId,
            deviceName: session.device.deviceName,
            macAddress: session.device.macAddress!,
            lastKnownHost: session.device.lastKnownHost,
          ),
          onWakeManual: () => _openManualWakeDialog(context),
        );
        const continuityCard = WindowsContinuityCard();

        return LayoutBuilder(
          builder: (context, constraints) {
            final isWide =
                constraints.hasBoundedHeight &&
                constraints.maxWidth >= 1140 &&
                constraints.maxHeight >= 680;
            if (isWide) {
              return Column(
                children: [
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(child: telemetryCard),
                        const SizedBox(width: AppSpacing.xl),
                        Expanded(child: audioCard),
                      ],
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xl),
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(child: wolCard),
                        const SizedBox(width: AppSpacing.xl),
                        const Expanded(child: continuityCard),
                      ],
                    ),
                  ),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                telemetryCard,
                const SizedBox(height: AppSpacing.lg),
                audioCard,
                const SizedBox(height: AppSpacing.lg),
                wolCard,
                const SizedBox(height: AppSpacing.lg),
                continuityCard,
              ],
            );
          },
        );
      },
    );
  }
}

class _SystemTelemetryCard extends StatelessWidget {
  final HostTelemetrySnapshot telemetry;
  final PeerBatterySnapshot? phoneBattery;

  const _SystemTelemetryCard({
    required this.telemetry,
    required this.phoneBattery,
  });

  @override
  Widget build(BuildContext context) {
    final battery = phoneBattery;
    return LanBeamCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      borderRadius: AppRadii.plate,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'System Telemetry HUD',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                        letterSpacing: -0.2,
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'Live host load & linked device battery',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              if (battery != null) ...[
                const SizedBox(width: AppSpacing.sm),
                battery.isLowBattery
                    ? StatusPill.warning(
                        label: '${battery.deviceName} · ${battery.percent}% Low',
                        monospace: true,
                      )
                    : StatusPill.success(
                        label:
                            '${battery.deviceName} · ${battery.percent}%${battery.isCharging ? ' ⚡' : ''}',
                        monospace: true,
                      ),
              ],
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          Row(
            children: [
              Expanded(
                child: HudTelemetryGauge(
                  fraction: telemetry.cpuPercent / 100.0,
                  valueLabel: '${telemetry.cpuPercent}%',
                  caption: 'CPU Load',
                  color: AppColors.signal,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: HudTelemetryGauge(
                  fraction: telemetry.ramUsedFraction,
                  valueLabel: telemetry.ramTotalMb > 0
                      ? telemetry.formattedRamUsedGb
                      : '—',
                  caption: telemetry.ramTotalMb > 0
                      ? 'RAM · ${telemetry.formattedRamTotalGb}'
                      : 'RAM',
                  color: AppColors.beaconCyan,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: HudTelemetryGauge(
                  fraction: telemetry.diskFreeFraction,
                  valueLabel: telemetry.diskTotalGb > 0
                      ? '${telemetry.diskFreeGb}G'
                      : '—',
                  caption: 'Disk Free',
                  color: AppColors.signalTeal,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: Text(
                  telemetry.hostLabel.isEmpty
                      ? 'Local Host'
                      : telemetry.hostLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textMuted,
                  ),
                ),
              ),
              Text(
                'Uptime ${telemetry.formattedUptime}',
                style: AppTextStyles.mono(
                  fontSize: 12,
                  color: AppColors.textMuted,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AudioOutputSwitcherCard extends StatelessWidget {
  final List<AudioOutputDevice> outputs;
  final String? busyEndpointId;
  final ValueChanged<AudioOutputDevice> onSelect;

  const _AudioOutputSwitcherCard({
    required this.outputs,
    required this.busyEndpointId,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    return LanBeamCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      borderRadius: AppRadii.plate,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Audio Output Switcher',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                        letterSpacing: -0.2,
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      '1-tap Windows Core Audio endpoint routing',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              StatusPill.muted(label: 'WASAPI', showDot: false, monospace: true),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          if (outputs.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: AppSpacing.lg),
              child: Center(
                child: Text(
                  'No active Windows audio outputs detected.',
                  style: TextStyle(fontSize: 13, color: AppColors.textMuted),
                ),
              ),
            )
          else
            Wrap(
              spacing: AppSpacing.md,
              runSpacing: AppSpacing.md,
              children: [
                for (final device in outputs)
                  _AudioOutputTile(
                    device: device,
                    isBusy: busyEndpointId == device.id,
                    onTap: () => onSelect(device),
                  ),
              ],
            ),
          const SizedBox(height: AppSpacing.md),
          const Text(
            'Synced with Android More & Remote Deck',
            style: TextStyle(fontSize: 12, color: AppColors.textMuted),
          ),
        ],
      ),
    );
  }
}

class _AudioOutputTile extends StatelessWidget {
  final AudioOutputDevice device;
  final bool isBusy;
  final VoidCallback onTap;

  const _AudioOutputTile({
    required this.device,
    required this.isBusy,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final split = splitAudioEndpointName(device.name);
    final active = device.isDefault;

    return Material(
      color: active ? const Color(0x2834D399) : AppColors.recessed,
      borderRadius: BorderRadius.circular(AppRadii.xl),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadii.xl),
        onTap: isBusy ? null : onTap,
        child: Container(
          width: 158,
          constraints: const BoxConstraints(minHeight: 88),
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadii.xl),
            border: Border.all(
              color: active ? AppColors.signalBorder : AppColors.border,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: active
                          ? AppColors.signalTint
                          : AppColors.elevated,
                      borderRadius: BorderRadius.circular(AppRadii.md),
                      border: Border.all(
                        color: active
                            ? AppColors.signalBorder
                            : AppColors.border,
                      ),
                    ),
                    child: Icon(
                      _iconForCategory(device.category),
                      size: 18,
                      color: active ? AppColors.signal : AppColors.textMuted,
                    ),
                  ),
                  if (isBusy)
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: AppColors.signal,
                      ),
                    )
                  else if (active)
                    Container(
                      width: 8,
                      height: 8,
                      decoration: const BoxDecoration(
                        color: AppColors.signal,
                        shape: BoxShape.circle,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                split.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
              Text(
                active ? 'Active' : (split.subtitle.isEmpty ? 'Output' : split.subtitle),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  color: active ? AppColors.signal : AppColors.textMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WakeOnLanCard extends StatelessWidget {
  final List<PeerSessionState> offlinePeers;
  final String? wakingDeviceId;
  final ValueChanged<PeerSessionState> onWakePeer;
  final VoidCallback onWakeManual;

  const _WakeOnLanCard({
    required this.offlinePeers,
    required this.wakingDeviceId,
    required this.onWakePeer,
    required this.onWakeManual,
  });

  @override
  Widget build(BuildContext context) {
    return LanBeamCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      borderRadius: AppRadii.plate,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Wake-on-LAN',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                        letterSpacing: -0.2,
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'Broadcast UDP magic packet on local subnet',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              const StatusPill.muted(
                label: 'UDP :9',
                showDot: false,
                monospace: true,
              ),
              const SizedBox(width: AppSpacing.sm),
              SizedBox(
                height: 44,
                child: OutlinedButton(
                  onPressed: onWakeManual,
                  style: OutlinedButton.styleFrom(
                    backgroundColor: AppColors.elevated,
                    foregroundColor: AppColors.pearl,
                    side: const BorderSide(color: AppColors.borderStrong),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadii.md),
                    ),
                  ),
                  child: const Text('Wake by MAC'),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          if (offlinePeers.isEmpty)
            Container(
              padding: const EdgeInsets.all(AppSpacing.lg),
              decoration: BoxDecoration(
                color: AppColors.recessed,
                borderRadius: BorderRadius.circular(AppRadii.xl),
                border: Border.all(color: AppColors.border),
              ),
              child: const Text(
                'No offline paired PCs with saved MAC address. Use Wake by MAC to send a magic packet directly.',
                style: TextStyle(fontSize: 12.5, color: AppColors.textMuted),
              ),
            )
          else
            for (final session in offlinePeers.take(2)) ...[
              Container(
                padding: const EdgeInsets.all(AppSpacing.md + 2),
                decoration: BoxDecoration(
                  color: AppColors.recessed,
                  borderRadius: BorderRadius.circular(AppRadii.xl),
                  border: Border.all(color: AppColors.border),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: AppColors.elevated,
                        borderRadius: BorderRadius.circular(AppRadii.pill),
                        border: Border.all(color: AppColors.borderStrong),
                      ),
                      child: const Icon(
                        Icons.desktop_windows_rounded,
                        size: 18,
                        color: AppColors.textMuted,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${session.device.deviceName} · Offline',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textPrimary,
                            ),
                          ),
                          Text(
                            'MAC ${session.device.macAddress}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTextStyles.mono(
                              fontSize: 11.5,
                              color: AppColors.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    SizedBox(
                      height: 44,
                      child: FilledButton(
                        onPressed: wakingDeviceId == session.device.deviceId
                            ? null
                            : () => onWakePeer(session),
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.pearl,
                          foregroundColor: AppColors.textOnPearl,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(AppRadii.md),
                          ),
                        ),
                        child: Text(
                          wakingDeviceId == session.device.deviceId
                              ? 'Sending…'
                              : 'Send Magic Packet',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
            ],
          const SizedBox(height: AppSpacing.md),
          const Text(
            'Requires WoL enabled in NIC & BIOS',
            style: TextStyle(fontSize: 12, color: AppColors.textMuted),
          ),
        ],
      ),
    );
  }
}

class _ManualWakeDialog extends StatefulWidget {
  const _ManualWakeDialog();

  @override
  State<_ManualWakeDialog> createState() => _ManualWakeDialogState();
}

class _ManualWakeDialogState extends State<_ManualWakeDialog> {
  final TextEditingController _nameController = TextEditingController(
    text: 'Target PC',
  );
  final TextEditingController _macController = TextEditingController();
  String? _errorText;

  @override
  void dispose() {
    _nameController.dispose();
    _macController.dispose();
    super.dispose();
  }

  void _submit() {
    final normalized = WolMagicPacket.normalizeMac(_macController.text);
    if (normalized == null) {
      setState(() => _errorText = 'Enter a valid MAC (e.g. A4:BB:6D:11:22:33).');
      return;
    }
    final name = _nameController.text.trim().isEmpty
        ? 'Target PC'
        : _nameController.text.trim();
    Navigator.of(context).pop((name: name, mac: normalized));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppColors.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.xxl),
        side: const BorderSide(color: AppColors.borderStrong),
      ),
      title: const Text(
        'Wake PC by MAC',
        style: TextStyle(
          fontSize: 17,
          fontWeight: FontWeight.w600,
          color: AppColors.textPrimary,
        ),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _nameController,
            decoration: const InputDecoration(labelText: 'PC Name'),
          ),
          const SizedBox(height: AppSpacing.md),
          TextField(
            controller: _macController,
            autofocus: true,
            style: AppTextStyles.mono(fontSize: 14),
            decoration: InputDecoration(
              labelText: 'MAC Address',
              hintText: 'A4:BB:6D:11:22:33',
              errorText: _errorText,
            ),
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actions: [
        SizedBox(
          height: 44,
          child: TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text(
              'Cancel',
              style: TextStyle(color: AppColors.textMuted),
            ),
          ),
        ),
        SizedBox(
          height: 44,
          child: FilledButton(
            onPressed: _submit,
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.pearl,
              foregroundColor: AppColors.textOnPearl,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadii.md),
              ),
            ),
            child: const Text(
              'Send Magic Packet',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ),
      ],
    );
  }
}

IconData _iconForCategory(AudioEndpointCategory category) =>
    switch (category) {
      AudioEndpointCategory.speakers => Icons.speaker_rounded,
      AudioEndpointCategory.headphones => Icons.headphones_rounded,
      AudioEndpointCategory.hdmiTv => Icons.tv_rounded,
      AudioEndpointCategory.bluetooth => Icons.bluetooth_audio_rounded,
      AudioEndpointCategory.usb => Icons.usb_rounded,
      AudioEndpointCategory.other => Icons.volume_up_rounded,
    };
