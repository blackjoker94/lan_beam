import 'package:flutter/material.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/lanbeam_card.dart';
import '../../../../core/widgets/signal_bars_icon.dart';
import '../../../../core/widgets/status_pill.dart';
import '../../domain/entity/discovered_peer.dart';
import '../../domain/entity/peer_session_status.dart';
import 'confirm_unpair_dialog.dart';

/// Frosted smoked-glass orbital device node displayed on the Windows v5
/// Spatial Signal Stage for paired devices and nearby UDP peers.
class SpatialDeviceCard extends StatelessWidget {
  final PeerSessionState? pairedSession;
  final DiscoveredPeer? nearbyPeer;
  final bool isBusy;
  final VoidCallback? onUnpair;
  final VoidCallback? onPairNearby;

  const SpatialDeviceCard.paired({
    super.key,
    required PeerSessionState session,
    this.isBusy = false,
    required VoidCallback this.onUnpair,
  }) : pairedSession = session,
       nearbyPeer = null,
       onPairNearby = null;

  const SpatialDeviceCard.nearby({
    super.key,
    required DiscoveredPeer peer,
    this.isBusy = false,
    this.onPairNearby,
  }) : pairedSession = null,
       nearbyPeer = peer,
       onUnpair = null;

  @override
  Widget build(BuildContext context) {
    final session = pairedSession;
    final peer = nearbyPeer;
    final isOnline = session?.isOnline ?? false;
    final isNearby = peer != null;

    final name = session?.device.deviceName ?? peer?.deviceName ?? '';
    final address = session != null
        ? session.device.lastKnownHost
        : (peer?.host ?? '');
    final platform = (session?.device.platform ?? peer?.platform ?? '')
        .toLowerCase();

    final squircleBg = isOnline
        ? AppColors.signalTint
        : isNearby
        ? AppColors.beaconTint
        : AppColors.elevated;
    final squircleBorder = isOnline
        ? AppColors.signalBorder
        : isNearby
        ? AppColors.beaconBorder
        : AppColors.border;
    final iconColor = isOnline
        ? AppColors.signal
        : isNearby
        ? AppColors.beaconCyan
        : AppColors.textMuted;

    final badge = isNearby
        ? const StatusPill.beacon(label: 'Nearby')
        : switch (session!.status) {
            PeerConnectionStatus.connected => const StatusPill.success(
              label: 'Connected',
              leading: SignalBarsIcon(activeBars: 4),
            ),
            PeerConnectionStatus.connecting => const StatusPill.beacon(
              label: 'Connecting',
            ),
            PeerConnectionStatus.reconnecting => const StatusPill.warning(
              label: 'Reconnecting',
            ),
            PeerConnectionStatus.unauthorized => const StatusPill.danger(
              label: 'Revoked',
            ),
            PeerConnectionStatus.disconnected => const StatusPill.muted(
              label: 'Offline',
            ),
          };

    return LanBeamCard(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.md + 2,
      ),
      borderRadius: AppRadii.xl,
      borderColor: isOnline ? AppColors.borderStrong : AppColors.border,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: squircleBg,
                  borderRadius: BorderRadius.circular(AppRadii.md),
                  border: Border.all(color: squircleBorder),
                ),
                child: Icon(
                  platform == 'android'
                      ? Icons.smartphone_rounded
                      : Icons.desktop_windows_rounded,
                  size: 19,
                  color: iconColor,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      address,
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
              badge,
            ],
          ),
          Row(
            children: [
              Expanded(
                child: isNearby
                    ? const Text(
                        'LAN Beacon Ready',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: AppColors.textMuted,
                        ),
                      )
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              'FP ${session!.device.shortFingerprint}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTextStyles.mono(
                                fontSize: 11.5,
                                color: AppColors.textMuted,
                              ),
                            ),
                          ),
                          if (isOnline) ...[
                            const SizedBox(width: AppSpacing.sm),
                            const Icon(
                              Icons.content_paste_rounded,
                              size: 13,
                              color: AppColors.textMuted,
                            ),
                            const SizedBox(width: 6),
                            const Icon(
                              Icons.download_rounded,
                              size: 13,
                              color: AppColors.textMuted,
                            ),
                            const SizedBox(width: 6),
                            const Icon(
                              Icons.play_arrow_rounded,
                              size: 14,
                              color: AppColors.textMuted,
                            ),
                          ],
                        ],
                      ),
              ),
              if (isNearby && onPairNearby != null)
                SizedBox(
                  height: 34,
                  child: OutlinedButton(
                    onPressed: onPairNearby,
                    style: OutlinedButton.styleFrom(
                      backgroundColor: AppColors.elevated,
                      foregroundColor: AppColors.pearl,
                      side: const BorderSide(color: AppColors.borderStrong),
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.md + 2,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadii.sm),
                      ),
                    ),
                    child: const Text(
                      'Pair',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                    ),
                  ),
                )
              else if (onUnpair != null)
                SizedBox(
                  height: 36,
                  child: TextButton(
                    onPressed: isBusy ? null : () => _confirmUnpair(context, name),
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.danger,
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.sm + 2,
                      ),
                    ),
                    child: isBusy
                        ? const SizedBox(
                            width: 13,
                            height: 13,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: AppColors.danger,
                            ),
                          )
                        : const Text(
                            'Unpair',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _confirmUnpair(BuildContext context, String deviceName) async {
    final confirmed = await showConfirmUnpairDialog(
      context,
      deviceName: deviceName,
      description:
          'This device will be disconnected immediately and must re-pair with a new code to reconnect.',
    );
    if (confirmed) {
      onUnpair?.call();
    }
  }
}
