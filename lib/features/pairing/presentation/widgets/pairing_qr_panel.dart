import 'dart:async';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../../../core/protocol/protocol_constants.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/lanbeam_card.dart';
import '../../../../core/widgets/status_pill.dart';
import '../../domain/entity/pairing_session.dart';

/// Floating Hardware Pairing Plate (Windows Hub v5) featuring a recessed QR
/// well framed by 4 delicate emerald viewfinder corner brackets, glowing
/// progress-tip countdown bar, 6 sculpted 3D-lit beveled keycap PIN tiles, and
/// optional close action.
class PairingQrPanel extends StatelessWidget {
  final PairingSession? session;
  final VoidCallback onRegenerate;
  final VoidCallback? onClose;

  const PairingQrPanel({
    super.key,
    required this.session,
    required this.onRegenerate,
    this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final active = session;
    return LanBeamCard(
      borderRadius: AppRadii.plate,
      borderColor: AppColors.borderStrong,
      padding: const EdgeInsets.all(AppSpacing.xl + 2),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Pair a Device',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 2),
                    const Text(
                      'Scan QR or enter 6-digit LAN PIN',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              if (onClose != null)
                SizedBox(
                  width: 36,
                  height: 36,
                  child: IconButton(
                    onPressed: onClose,
                    tooltip: 'Close pairing plate',
                    padding: EdgeInsets.zero,
                    icon: const Icon(
                      Icons.close_rounded,
                      size: 18,
                      color: AppColors.textMuted,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.xl),
          if (active == null)
            _EmptySessionBody(onRegenerate: onRegenerate)
          else
            _ActiveSessionBody(session: active, onRegenerate: onRegenerate),
        ],
      ),
    );
  }
}

class _EmptySessionBody extends StatelessWidget {
  final VoidCallback onRegenerate;

  const _EmptySessionBody({required this.onRegenerate});

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Container(
          height: 210,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AppColors.recessed,
            borderRadius: BorderRadius.circular(AppRadii.xl),
            border: Border.all(color: AppColors.border),
          ),
          child: const Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.qr_code_2_rounded,
                size: 54,
                color: AppColors.textMuted,
              ),
              SizedBox(height: AppSpacing.sm),
              Text(
                'No active pairing code',
                style: TextStyle(color: AppColors.textMuted, fontSize: 13),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.xl),
        SizedBox(
          height: 44,
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: onRegenerate,
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.pearl,
              foregroundColor: AppColors.textOnPearl,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadii.md),
              ),
            ),
            icon: const Icon(Icons.refresh_rounded, size: 17),
            label: const Text('Generate Code'),
          ),
        ),
      ],
    );
  }
}

class _ActiveSessionBody extends StatefulWidget {
  final PairingSession session;
  final VoidCallback onRegenerate;

  const _ActiveSessionBody({
    required this.session,
    required this.onRegenerate,
  });

  @override
  State<_ActiveSessionBody> createState() => _ActiveSessionBodyState();
}

class _ActiveSessionBodyState extends State<_ActiveSessionBody> {
  Timer? _timer;
  late Duration _remaining;

  @override
  void initState() {
    super.initState();
    _syncRemaining();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(_syncRemaining);
    });
  }

  @override
  void didUpdateWidget(covariant _ActiveSessionBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session.expiresAt != widget.session.expiresAt ||
        oldWidget.session.nonce != widget.session.nonce) {
      _syncRemaining();
    }
  }

  void _syncRemaining() {
    final diff = widget.session.expiresAt.difference(DateTime.now());
    _remaining = diff.isNegative ? Duration.zero : diff;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  String _formatDuration(Duration d) {
    final total = d.inSeconds;
    final mins = (total ~/ 60).toString().padLeft(2, '0');
    final secs = (total % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final totalSec = ProtocolConstants.pairingSessionTtl.inSeconds;
    final progress = totalSec > 0
        ? (_remaining.inSeconds / totalSec).clamp(0.0, 1.0)
        : 0.0;
    final isExpired = _remaining == Duration.zero;
    final isWarning = !isExpired && _remaining.inSeconds < 30;
    final isLocked = session.isLocked || isExpired;
    final barColor = isLocked
        ? AppColors.danger
        : isWarning
        ? AppColors.warning
        : AppColors.signal;
    final displayProgress = isLocked ? 0.0 : progress;

    final pinChars = session.pin.padRight(6, '0').split('');

    return Column(
      children: [
        // Recessed QR bay framed by 4 delicate corner viewfinder brackets.
        Container(
          padding: const EdgeInsets.all(AppSpacing.lg),
          decoration: BoxDecoration(
            color: AppColors.recessed,
            borderRadius: BorderRadius.circular(AppRadii.xl),
            border: Border.all(color: AppColors.border),
          ),
          child: CustomPaint(
            painter: _CornerBracketsPainter(
              color: isLocked ? AppColors.danger : AppColors.signal,
            ),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: Center(
                child: Container(
                  width: 172,
                  height: 172,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppColors.qrSurface,
                    borderRadius: BorderRadius.circular(AppRadii.lg),
                  ),
                  child: Opacity(
                    opacity: isLocked ? 0.25 : 1.0,
                    child: QrImageView(
                      data: session.qrUri,
                      padding: EdgeInsets.zero,
                      backgroundColor: AppColors.qrSurface,
                      eyeStyle: const QrEyeStyle(
                        eyeShape: QrEyeShape.square,
                        color: AppColors.qrMatrix,
                      ),
                      dataModuleStyle: const QrDataModuleStyle(
                        dataModuleShape: QrDataModuleShape.square,
                        color: AppColors.qrMatrix,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        // Countdown bar with glowing tip dot.
        Row(
          children: [
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final fillWidth = constraints.maxWidth * displayProgress;
                  return SizedBox(
                    height: 12,
                    child: Stack(
                      alignment: Alignment.centerLeft,
                      children: [
                        Container(
                          height: 3,
                          decoration: BoxDecoration(
                            color: AppColors.elevated,
                            borderRadius: BorderRadius.circular(AppRadii.pill),
                          ),
                        ),
                        Container(
                          width: fillWidth,
                          height: 3,
                          decoration: BoxDecoration(
                            color: barColor,
                            borderRadius: BorderRadius.circular(AppRadii.pill),
                          ),
                        ),
                        if (displayProgress > 0.02 &&
                            constraints.maxWidth >= 8)
                          Positioned(
                            left: (fillWidth - 4).clamp(
                              0,
                              constraints.maxWidth - 8,
                            ),
                            child: Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                color: barColor,
                                shape: BoxShape.circle,
                                boxShadow: [
                                  BoxShadow(
                                    color: barColor.withAlpha(180),
                                    blurRadius: 8,
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  );
                },
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Text(
              isLocked
                  ? (session.isLocked ? 'Locked' : 'Expired')
                  : _formatDuration(_remaining),
              style: AppTextStyles.mono(
                fontSize: 12,
                color: isLocked
                    ? AppColors.danger
                    : isWarning
                    ? AppColors.warning
                    : AppColors.textMuted,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
        // 6 sculpted 3D-lit beveled keycap PIN tiles.
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var i = 0; i < 3; i++) ...[
              Expanded(child: _KeycapDigit(digit: pinChars[i])),
              if (i < 2) const SizedBox(width: 6),
            ],
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                '·',
                style: TextStyle(
                  fontSize: 20,
                  color: AppColors.textMuted,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            for (var i = 3; i < 6; i++) ...[
              Expanded(child: _KeycapDigit(digit: pinChars[i])),
              if (i < 5) const SizedBox(width: 6),
            ],
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
        Row(
          children: [
            Expanded(
              child: Text(
                '${session.failedAttempts}/${session.maxAttempts} attempts',
                style: AppTextStyles.mono(
                  fontSize: 11.5,
                  color: session.failedAttempts > 0 || session.isLocked
                      ? AppColors.danger
                      : AppColors.textMuted,
                ),
              ),
            ),
            const StatusPill.muted(
              label: 'Pinned TLS',
              showDot: false,
              leading: Icon(
                Icons.lock_outline_rounded,
                size: 13,
                color: AppColors.signal,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
        SizedBox(
          height: 44,
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: widget.onRegenerate,
            style: OutlinedButton.styleFrom(
              backgroundColor: AppColors.elevated,
              foregroundColor: AppColors.textPrimary,
              side: const BorderSide(color: AppColors.borderStrong),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadii.md),
              ),
            ),
            icon: const Icon(Icons.refresh_rounded, size: 17),
            label: const Text(
              'Regenerate',
              style: TextStyle(fontWeight: FontWeight.w500),
            ),
          ),
        ),
      ],
    );
  }
}

class _KeycapDigit extends StatelessWidget {
  final String digit;

  const _KeycapDigit({required this.digit});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 48,
      decoration: BoxDecoration(
        color: AppColors.elevated,
        borderRadius: BorderRadius.circular(AppRadii.md),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color.alphaBlend(AppColors.specularTop, AppColors.elevated),
            AppColors.card,
          ],
        ),
        border: Border.all(color: AppColors.borderStrong),
        boxShadow: const [
          BoxShadow(
            color: Color(0xAA000000),
            offset: Offset(0, 2.5),
            blurRadius: 0,
          ),
          BoxShadow(
            color: Color(0x55000000),
            blurRadius: 8,
            offset: Offset(0, 5),
          ),
        ],
      ),
      alignment: Alignment.center,
      child: Text(
        digit,
        style: AppTextStyles.mono(
          fontSize: 20,
          fontWeight: FontWeight.w600,
          color: AppColors.textPrimary,
        ),
      ),
    );
  }
}

class _CornerBracketsPainter extends CustomPainter {
  final Color color;

  const _CornerBracketsPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    const len = 16.0;
    const radius = 6.0;
    final paint = Paint()
      ..color = color.withAlpha(155)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;

    // Top-left
    canvas.drawPath(
      Path()
        ..moveTo(0, len)
        ..lineTo(0, radius)
        ..quadraticBezierTo(0, 0, radius, 0)
        ..lineTo(len, 0),
      paint,
    );
    // Top-right
    canvas.drawPath(
      Path()
        ..moveTo(size.width - len, 0)
        ..lineTo(size.width - radius, 0)
        ..quadraticBezierTo(size.width, 0, size.width, radius)
        ..lineTo(size.width, len),
      paint,
    );
    // Bottom-left
    canvas.drawPath(
      Path()
        ..moveTo(0, size.height - len)
        ..lineTo(0, size.height - radius)
        ..quadraticBezierTo(0, size.height, radius, size.height)
        ..lineTo(len, size.height),
      paint,
    );
    // Bottom-right
    canvas.drawPath(
      Path()
        ..moveTo(size.width - len, size.height)
        ..lineTo(size.width - radius, size.height)
        ..quadraticBezierTo(
          size.width,
          size.height,
          size.width,
          size.height - radius,
        )
        ..lineTo(size.width, size.height - len),
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant _CornerBracketsPainter oldDelegate) =>
      oldDelegate.color != color;
}
