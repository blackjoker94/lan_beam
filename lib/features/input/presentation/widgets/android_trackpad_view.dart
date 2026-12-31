import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/protocol/protocol_constants.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/lanbeam_card.dart';
import '../../../bridge/presentation/cubit/background_bridge_cubit.dart';
import '../../../pairing/domain/entity/peer_session_status.dart';
import '../../../pairing/presentation/cubit/session_pool_cubit.dart';
import '../../../pairing/presentation/cubit/session_pool_state.dart';
import '../../../remote/presentation/cubit/remote_cubit.dart';
import '../../../remote/presentation/cubit/remote_state.dart';
import '../../domain/entity/trackpad_input_models.dart';
import '../cubit/input_cubit.dart';
import '../cubit/input_state.dart';

/// Android Companion — Phase 5 Couch Trackpad, Air-Scroll & Movie Hotkeys.
///
/// Matches the verified Stitch v5 `AndroidTrackpadV5` design with `>= 48dp`
/// touch targets, multi-touch trackpad stage, right-edge Air-Scroll strip,
/// inline remote keyboard, special-key strip, and 1-tap movie hotkeys.
class AndroidTrackpadView extends StatefulWidget {
  const AndroidTrackpadView({super.key});

  @override
  State<AndroidTrackpadView> createState() => _AndroidTrackpadViewState();
}

class _AndroidTrackpadViewState extends State<AndroidTrackpadView> {
  final TextEditingController _keyboardController = TextEditingController();
  final Map<int, Offset> _activePointers = {};

  String? _lastPreparedTargetId;
  bool _lastPreparedOnline = false;
  bool _gestureMoved = false;
  int _maxPointersInGesture = 0;
  DateTime? _lastTapAt;
  double _scrollThumbFraction = 0.25;
  double _verticalScrollAccum = 0;
  double _horizontalScrollAccum = 0;
  double _edgeScrollAccum = 0;

  @override
  void dispose() {
    _keyboardController.dispose();
    super.dispose();
  }

  void _ensureFastPathPrepared(String? targetId, bool isOnline) {
    if (targetId == null) {
      _lastPreparedTargetId = null;
      _lastPreparedOnline = false;
      return;
    }
    final changedTarget = targetId != _lastPreparedTargetId;
    final cameOnline = isOnline && !_lastPreparedOnline;
    if (!changedTarget && !cameOnline) return;
    _lastPreparedTargetId = targetId;
    _lastPreparedOnline = isOnline;
    if (!isOnline) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final inputCubit = context.read<InputCubit>();
      inputCubit.prepareFastPath(targetId);
      inputCubit.requestMacros(targetId);
    });
  }

  Future<void> _openTargetPicker(
    BuildContext context,
    List<PeerSessionState> sessions,
    String? activeId,
  ) async {
    final selectedId = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppRadii.plate),
        ),
        side: BorderSide(color: AppColors.borderStrong),
      ),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.md,
            AppSpacing.lg,
            AppSpacing.lg,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.borderStrong,
                    borderRadius: BorderRadius.circular(AppRadii.pill),
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              const Text(
                'Select PC to Control',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              for (final session in sessions) ...[
                Material(
                  color: session.device.deviceId == activeId
                      ? AppColors.signalTint
                      : AppColors.elevated,
                  borderRadius: BorderRadius.circular(AppRadii.lg),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(AppRadii.lg),
                    onTap: () => Navigator.of(sheetContext)
                        .pop(session.device.deviceId),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 56),
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.md,
                        vertical: AppSpacing.sm,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(AppRadii.lg),
                        border: Border.all(
                          color: session.device.deviceId == activeId
                              ? AppColors.signalBorder
                              : AppColors.border,
                        ),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: session.isOnline
                                  ? AppColors.signal
                                  : AppColors.textMuted,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: AppSpacing.md),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  session.device.deviceName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.textPrimary,
                                  ),
                                ),
                                Text(
                                  session.isOnline
                                      ? 'Online · ${session.latencyMs ?? 1} ms'
                                      : 'Offline',
                                  style: AppTextStyles.mono(
                                    fontSize: 11.5,
                                    color: AppColors.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (session.device.deviceId == activeId)
                            const Icon(
                              Icons.check_rounded,
                              size: 18,
                              color: AppColors.signal,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
              ],
            ],
          ),
        ),
      ),
    );
    if (selectedId != null && context.mounted) {
      context.read<SessionPoolCubit>().selectActiveTarget(selectedId);
      context.read<InputCubit>().syncActiveTarget(selectedId);
      context.read<InputCubit>().prepareFastPath(selectedId);
    }
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_activePointers.isEmpty) {
      _gestureMoved = false;
      _maxPointersInGesture = 0;
      _verticalScrollAccum = 0;
      _horizontalScrollAccum = 0;
    }
    _activePointers[event.pointer] = event.localPosition;
    _maxPointersInGesture = math.max(
      _maxPointersInGesture,
      _activePointers.length,
    );
  }

  void _onPointerMove(
    PointerMoveEvent event, {
    required String targetId,
    required bool enabled,
  }) {
    if (!enabled) return;
    final previous = _activePointers[event.pointer];
    _activePointers[event.pointer] = event.localPosition;
    if (previous == null) return;

    final delta = event.localPosition - previous;
    if (delta.distance > 1.2) {
      _gestureMoved = true;
    }

    if (_activePointers.length == 1) {
      if (delta.dx != 0 || delta.dy != 0) {
        context.read<InputCubit>().movePointer(
          targetDeviceId: targetId,
          dx: delta.dx,
          dy: delta.dy,
        );
      }
      return;
    }

    if (_activePointers.length >= 2) {
      // Average movement across two-finger drag for smooth Air-Scroll.
      final avgDy = delta.dy / 2.0;
      final avgDx = delta.dx / 2.0;
      _verticalScrollAccum += avgDy;
      _horizontalScrollAccum += avgDx;

      final stepY = (_verticalScrollAccum / 14.0).truncate();
      final stepX = (_horizontalScrollAccum / 18.0).truncate();
      if (stepY != 0 || stepX != 0) {
        _verticalScrollAccum -= stepY * 14.0;
        _horizontalScrollAccum -= stepX * 18.0;
        setState(() {
          _scrollThumbFraction = (_scrollThumbFraction + (stepY * 0.04))
              .clamp(0.0, 1.0);
        });
        context.read<InputCubit>().scroll(
          targetDeviceId: targetId,
          dx: stepX,
          dy: -stepY,
        );
      }
    }
  }

  void _onPointerUpOrCancel(
    PointerEvent event, {
    required String targetId,
    required bool enabled,
    required bool isCancel,
  }) {
    _activePointers.remove(event.pointer);
    if (!enabled || isCancel || _activePointers.isNotEmpty) return;

    if (!_gestureMoved) {
      final cubit = context.read<InputCubit>();
      if (_maxPointersInGesture >= 2) {
        cubit.click(targetDeviceId: targetId, button: InputButton.right);
      } else {
        final now = DateTime.now();
        final isDouble =
            _lastTapAt != null &&
            now.difference(_lastTapAt!) < const Duration(milliseconds: 280);
        _lastTapAt = isDouble ? null : now;
        cubit.click(
          targetDeviceId: targetId,
          button: InputButton.left,
          kind: isDouble ? InputClickKind.doubleClick : InputClickKind.click,
        );
      }
    }
  }

  void _onEdgeScrollDragUpdate(
    DragUpdateDetails details, {
    required String targetId,
    required bool enabled,
    required double trackHeight,
  }) {
    if (!enabled || trackHeight <= 0) return;
    _edgeScrollAccum += details.delta.dy;
    final steps = (_edgeScrollAccum / 16.0).truncate();
    setState(() {
      _scrollThumbFraction =
          (_scrollThumbFraction + details.delta.dy / trackHeight).clamp(
            0.0,
            1.0,
          );
    });
    if (steps != 0) {
      _edgeScrollAccum -= steps * 16.0;
      context.read<InputCubit>().scroll(
        targetDeviceId: targetId,
        dx: 0,
        dy: -steps,
      );
    }
  }

  Future<void> _sendTypedText(String targetId) async {
    final text = _keyboardController.text;
    if (text.isEmpty) return;
    final ok = await context.read<InputCubit>().sendText(
      targetDeviceId: targetId,
      text: text,
    );
    if (ok && mounted) {
      _keyboardController.clear();
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocSelector<SessionPoolCubit, SessionPoolState,
        ({List<PeerSessionState> sessions, PeerSessionState? active})>(
      selector: (state) => state is SessionPoolLoaded
          ? (sessions: state.sessions, active: state.activeSession)
          : (sessions: const [], active: null),
      builder: (context, pool) {
        final active = pool.active;
        _ensureFastPathPrepared(
          active?.device.deviceId,
          active?.isOnline ?? false,
        );

        if (active == null) {
          return const Center(
            child: Padding(
              padding: EdgeInsets.all(AppSpacing.xxl),
              child: LanBeamCard(
                padding: EdgeInsets.all(AppSpacing.xxl),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.touch_app_rounded,
                      size: 36,
                      color: AppColors.textMuted,
                    ),
                    SizedBox(height: AppSpacing.md),
                    Text(
                      'No PC Paired Yet',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    SizedBox(height: AppSpacing.xs + 2),
                    Text(
                      'Pair a Windows PC from the Signal tab to use the couch trackpad, air-scroll, and movie hotkeys.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13,
                        color: AppColors.textMuted,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        final targetId = active.device.deviceId;
        final targetName = active.device.deviceName;
        final activePlayerName = context.select<RemoteCubit, String>((cubit) {
          final st = cubit.state;
          if (st is RemoteLoaded) {
            return st.mediaFor(targetId).activePlayerName;
          }
          return 'PC';
        });

        return BlocBuilder<InputCubit, InputState>(
          builder: (context, inputState) {
            final InputLoaded loaded;
            switch (inputState) {
              case InputInitial() || InputLoading():
                return const Center(
                  child: CircularProgressIndicator(color: AppColors.signal),
                );
              case InputError(:final message):
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.xxl),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.error_outline_rounded,
                          size: 32,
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
                          height: 48,
                          child: FilledButton(
                            onPressed: () =>
                                context.read<InputCubit>().initialize(),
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
              case final InputLoaded value:
                loaded = value;
            }
            final status = loaded.statusFor(targetId);
            final controlsEnabled = active.isOnline;
            final latencyLabel = active.isOnline
                ? '${active.latencyMs ?? 1} ms'
                : 'Offline';
            final transportLabel = status.isUdpFastPath
                ? 'UDP Low-Latency'
                : 'TLS WSS';

            return SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.xs,
                AppSpacing.lg,
                AppSpacing.lg,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Top target & UDP fast-path status pill
                  Center(
                    child: Material(
                      color: active.isOnline
                          ? AppColors.signalTint
                          : AppColors.elevated,
                      borderRadius: BorderRadius.circular(AppRadii.pill),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(AppRadii.pill),
                        onTap: () =>
                            _openTargetPicker(context, pool.sessions, targetId),
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 48),
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.md + 2,
                            vertical: AppSpacing.sm,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(AppRadii.pill),
                            border: Border.all(
                              color: active.isOnline
                                  ? AppColors.signalBorder
                                  : AppColors.borderStrong,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  color: active.isOnline
                                      ? AppColors.signal
                                      : AppColors.textMuted,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: AppSpacing.sm),
                              Flexible(
                                child: Text(
                                  '${targetName.toUpperCase()} · $latencyLabel · $transportLabel',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTextStyles.mono(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.textPrimary,
                                  ),
                                ),
                              ),
                              if (pool.sessions.length > 1) ...[
                                const SizedBox(width: 4),
                                const Icon(
                                  Icons.expand_more_rounded,
                                  size: 16,
                                  color: AppColors.textMuted,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),

                  // Sculpted Multi-Touch Trackpad Surface + Right-Edge Air-Scroll
                  SizedBox(
                    height: 268,
                    child: LanBeamCard(
                      padding: EdgeInsets.zero,
                      borderRadius: AppRadii.plate,
                      borderColor: AppColors.borderStrong,
                      child: Stack(
                        children: [
                          const Positioned.fill(
                            child: IgnorePointer(
                              child: CustomPaint(
                                painter: _TrackpadDotsPainter(),
                              ),
                            ),
                          ),
                          // Corner precision ticks
                          const _TrackpadCornerTicks(),
                          // Main multi-touch gesture surface
                          Positioned.fill(
                            right: 48,
                            child: Listener(
                              behavior: HitTestBehavior.opaque,
                              onPointerDown: _onPointerDown,
                              onPointerMove: (e) => _onPointerMove(
                                e,
                                targetId: targetId,
                                enabled: controlsEnabled,
                              ),
                              onPointerUp: (e) => _onPointerUpOrCancel(
                                e,
                                targetId: targetId,
                                enabled: controlsEnabled,
                                isCancel: false,
                              ),
                              onPointerCancel: (e) => _onPointerUpOrCancel(
                                e,
                                targetId: targetId,
                                enabled: controlsEnabled,
                                isCancel: true,
                              ),
                              child: Center(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: AppSpacing.xl,
                                  ),
                                  child: Text(
                                    loaded.isDragLocked
                                        ? 'Drag Hold active · Tap Left Click to release'
                                        : '1-finger move · Tap click · 2-finger scroll',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: loaded.isDragLocked
                                          ? AppColors.signal
                                          : AppColors.textMuted,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          // Right-edge Air-Scroll vertical rail (>= 48dp hit target)
                          Positioned(
                            right: 0,
                            top: 20,
                            bottom: 20,
                            width: 48,
                            child: LayoutBuilder(
                              builder: (context, constraints) {
                                final trackH = constraints.maxHeight;
                                final thumbH = 52.0;
                                final maxOffset = math.max(
                                  0.0,
                                  trackH - thumbH,
                                );
                                return GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onVerticalDragUpdate: (details) =>
                                      _onEdgeScrollDragUpdate(
                                        details,
                                        targetId: targetId,
                                        enabled: controlsEnabled,
                                        trackHeight: trackH,
                                      ),
                                  child: Center(
                                    child: Container(
                                      width: 8,
                                      height: trackH,
                                      decoration: BoxDecoration(
                                        color: AppColors.recessed,
                                        borderRadius: BorderRadius.circular(
                                          AppRadii.pill,
                                        ),
                                        border: Border.all(
                                          color: AppColors.border,
                                        ),
                                      ),
                                      child: Stack(
                                        children: [
                                          Positioned(
                                            top:
                                                maxOffset *
                                                _scrollThumbFraction,
                                            left: 1,
                                            right: 1,
                                            height: thumbH,
                                            child: Container(
                                              decoration: BoxDecoration(
                                                color: AppColors.signal,
                                                borderRadius:
                                                    BorderRadius.circular(
                                                      AppRadii.pill,
                                                    ),
                                                boxShadow: const [
                                                  BoxShadow(
                                                    color: Color(0x9934D399),
                                                    blurRadius: 10,
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),

                  // Tactile Left / Right Click paddles (>= 52dp)
                  Row(
                    children: [
                      Expanded(
                        child: _TrackpadKeycapButton(
                          label: loaded.isDragLocked
                              ? 'Drag Hold (On)'
                              : 'Left Click',
                          height: 52,
                          highlighted: loaded.isDragLocked,
                          onTap: controlsEnabled
                              ? () => context.read<InputCubit>().click(
                                  targetDeviceId: targetId,
                                  button: InputButton.left,
                                )
                              : null,
                          onLongPress: controlsEnabled
                              ? () => context.read<InputCubit>().toggleDragLock(
                                  targetId,
                                )
                              : null,
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm + 2),
                      Expanded(
                        child: _TrackpadKeycapButton(
                          label: 'Right Click',
                          height: 52,
                          onTap: controlsEnabled
                              ? () => context.read<InputCubit>().click(
                                  targetDeviceId: targetId,
                                  button: InputButton.right,
                                )
                              : null,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.md),

                  // Inline remote keyboard input bar
                  LanBeamCard(
                    padding: const EdgeInsets.all(AppSpacing.sm),
                    borderRadius: AppRadii.xl,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: SizedBox(
                                height: 48,
                                child: TextField(
                                  controller: _keyboardController,
                                  enabled: controlsEnabled,
                                  maxLength: ProtocolConstants.maxInputTextLength,
                                  textInputAction: TextInputAction.send,
                                  onSubmitted: (_) => _sendTypedText(targetId),
                                  style: const TextStyle(
                                    fontSize: 13.5,
                                    color: AppColors.textPrimary,
                                  ),
                                  decoration: InputDecoration(
                                    counterText: '',
                                    hintText:
                                        'Type into $activePlayerName on $targetName…',
                                    contentPadding: const EdgeInsets.symmetric(
                                      horizontal: AppSpacing.md,
                                      vertical: AppSpacing.sm + 2,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            SizedBox(
                              height: 48,
                              child: FilledButton(
                                onPressed: controlsEnabled
                                    ? () => _sendTypedText(targetId)
                                    : null,
                                style: FilledButton.styleFrom(
                                  backgroundColor: AppColors.pearl,
                                  foregroundColor: AppColors.textOnPearl,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: AppSpacing.lg,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(
                                      AppRadii.md,
                                    ),
                                  ),
                                ),
                                child: const Text(
                                  'Send',
                                  style: TextStyle(fontWeight: FontWeight.w600),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        Row(
                          children: [
                            for (final entry in const [
                              ('Enter', 'Enter', InputSpecialKey.enter),
                              ('⌫', 'Backspace', InputSpecialKey.backspace),
                              ('Esc', 'Escape', InputSpecialKey.escape),
                              ('Tab', 'Tab', InputSpecialKey.tab),
                              ('Space', 'Space', InputSpecialKey.space),
                            ]) ...[
                              Expanded(
                                child: _SpecialKeyChip(
                                  label: entry.$1,
                                  semanticLabel: entry.$2,
                                  onTap: controlsEnabled
                                      ? () => context
                                            .read<InputCubit>()
                                            .pressSpecialKey(
                                              targetDeviceId: targetId,
                                              key: entry.$3,
                                            )
                                      : null,
                                ),
                              ),
                              if (entry.$3 != InputSpecialKey.space)
                                const SizedBox(width: 6),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),

                  // Tactile Wake PC Screen button (v2.2)
                  SizedBox(
                    height: 52,
                    child: OutlinedButton.icon(
                      onPressed:
                          (controlsEnabled ||
                                  (active.device.macAddress?.isNotEmpty ??
                                      false))
                              ? () => context
                                  .read<BackgroundBridgeCubit>()
                                  .wakePcScreenWithVibrate(targetId)
                              : null,
                      style: OutlinedButton.styleFrom(
                        backgroundColor: AppColors.signalTint,
                        foregroundColor: AppColors.pearl,
                        side: BorderSide(
                          color:
                              (controlsEnabled ||
                                      (active.device.macAddress?.isNotEmpty ??
                                          false))
                                  ? AppColors.signalBorder
                                  : AppColors.border,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppRadii.lg),
                        ),
                      ),
                      icon: const Icon(
                        Icons.wb_sunny_outlined,
                        size: 18,
                        color: AppColors.signal,
                      ),
                      label: const Text(
                        'Wake PC Screen',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),

                  // 2x2 Movie Hotkeys Grid (>= 48dp, zero ellipsis on 390px)
                  LayoutBuilder(
                    builder: (context, constraints) {
                      const gap = AppSpacing.sm;
                      final tileWidth = (constraints.maxWidth - gap) / 2;
                      final hotkeys = InputMovieHotkey.values
                          .where((h) => h != InputMovieHotkey.screenWake)
                          .toList(growable: false);
                      return Wrap(
                        spacing: gap,
                        runSpacing: gap,
                        children: [
                          for (final hotkey in hotkeys)
                            SizedBox(
                              width: tileWidth,
                              child: _TrackpadKeycapButton(
                                label: hotkey.label,
                                height: 48,
                                fontSize: 12.5,
                                onTap: controlsEnabled
                                    ? () => context
                                          .read<InputCubit>()
                                          .triggerHotkey(
                                            targetDeviceId: targetId,
                                            hotkey: hotkey,
                                          )
                                    : null,
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: AppSpacing.md),

                  // Custom Macro Deck (PC-owned, synced read-only)
                  _CustomMacroDeckCard(
                    macros: loaded.macrosFor(targetId),
                    triggeringMacroId: loaded.triggeringMacroId,
                    enabled: controlsEnabled,
                    onRefresh: () =>
                        context.read<InputCubit>().requestMacros(targetId),
                    onTrigger: (macroId) => context
                        .read<InputCubit>()
                        .triggerMacro(
                          targetDeviceId: targetId,
                          macroId: macroId,
                        ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

class _TrackpadDotsPainter extends CustomPainter {
  const _TrackpadDotsPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..style = PaintingStyle.fill;
    final center = Offset(size.width / 2, size.height / 2);
    final maxDist = math.max(size.width, size.height) * 0.56;
    const step = 16.0;

    for (double y = 18; y < size.height - 14; y += step) {
      for (double x = 18; x < size.width - 36; x += step) {
        final d = (Offset(x, y) - center).distance;
        final fade = (1.0 - (d / maxDist)).clamp(0.0, 1.0);
        if (fade <= 0.05) continue;
        paint.color = Color.fromRGBO(255, 255, 255, 0.14 * fade);
        canvas.drawCircle(Offset(x, y), 1.1, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _TrackpadDotsPainter oldDelegate) => false;
}

class _TrackpadCornerTicks extends StatelessWidget {
  const _TrackpadCornerTicks();

  @override
  Widget build(BuildContext context) {
    const color = Color(0x38FFFFFF);
    return const Stack(
      children: [
        Positioned(
          top: 16,
          left: 16,
          child: SizedBox(
            width: 12,
            height: 12,
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: color),
                  left: BorderSide(color: color),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          top: 16,
          right: 40,
          child: SizedBox(
            width: 12,
            height: 12,
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: color),
                  right: BorderSide(color: color),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          bottom: 16,
          left: 16,
          child: SizedBox(
            width: 12,
            height: 12,
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: color),
                  left: BorderSide(color: color),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          bottom: 16,
          right: 40,
          child: SizedBox(
            width: 12,
            height: 12,
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: color),
                  right: BorderSide(color: color),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _TrackpadKeycapButton extends StatelessWidget {
  final String label;
  final double height;
  final double fontSize;
  final bool highlighted;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  const _TrackpadKeycapButton({
    required this.label,
    required this.height,
    this.fontSize = 13.5,
    this.highlighted = false,
    this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: highlighted ? AppColors.signalTint : AppColors.elevated,
      borderRadius: BorderRadius.circular(AppRadii.lg),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadii.lg),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          height: height,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadii.lg),
            border: Border.all(
              color: highlighted
                  ? AppColors.signalBorder
                  : AppColors.borderStrong,
            ),
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: fontSize,
              fontWeight: FontWeight.w500,
              color: onTap == null
                  ? AppColors.textMuted
                  : (highlighted ? AppColors.signal : AppColors.textPrimary),
            ),
          ),
        ),
      ),
    );
  }
}

class _SpecialKeyChip extends StatelessWidget {
  final String label;
  final String semanticLabel;
  final VoidCallback? onTap;

  const _SpecialKeyChip({
    required this.label,
    required this.semanticLabel,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: semanticLabel,
      button: true,
      child: SizedBox(
        height: 48,
        child: OutlinedButton(
          onPressed: onTap,
          style: OutlinedButton.styleFrom(
            backgroundColor: AppColors.recessed,
            foregroundColor: AppColors.textPrimary,
            side: const BorderSide(color: AppColors.border),
            padding: EdgeInsets.zero,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadii.md),
            ),
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyles.mono(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}

class _CustomMacroDeckCard extends StatelessWidget {
  final List<CustomMacroTile> macros;
  final String? triggeringMacroId;
  final bool enabled;
  final VoidCallback onRefresh;
  final ValueChanged<String> onTrigger;

  const _CustomMacroDeckCard({
    required this.macros,
    required this.triggeringMacroId,
    required this.enabled,
    required this.onRefresh,
    required this.onTrigger,
  });

  IconData _iconFor(String name) => switch (name) {
    'lock' => Icons.lock_outline_rounded,
    'crop' => Icons.crop_rounded,
    'monitor' => Icons.monitor_rounded,
    'desktop' => Icons.desktop_windows_outlined,
    'power' => Icons.power_settings_new_rounded,
    'terminal' => Icons.terminal_rounded,
    'mic' || 'mic_off' => Icons.mic_off_outlined,
    'camera' || 'screenshot' => Icons.screenshot_monitor_outlined,
    'globe' || 'web' => Icons.public_rounded,
    'app' || 'rocket' => Icons.rocket_launch_outlined,
    'play' => Icons.play_arrow_rounded,
    'mute' => Icons.volume_off_outlined,
    'folder' => Icons.folder_outlined,
    'code' => Icons.code_rounded,
    _ => Icons.bolt_rounded,
  };

  Color _accentFor(String accent) => switch (accent) {
    'signal' || 'green' || 'emerald' => AppColors.signal,
    'cyan' || 'beacon' => AppColors.beaconCyan,
    'danger' || 'red' => AppColors.danger,
    'amber' => const Color(0xFFF59E0B),
    _ => AppColors.pearl,
  };

  @override
  Widget build(BuildContext context) {
    return LanBeamCard(
      padding: const EdgeInsets.all(AppSpacing.md),
      showShadow: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'CUSTOM MACRO DECK',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 1.2,
                    color: AppColors.textMuted,
                  ),
                ),
              ),
              SizedBox(
                height: 48,
                child: TextButton.icon(
                  onPressed: enabled ? onRefresh : null,
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.signal,
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.sm,
                    ),
                  ),
                  icon: const Icon(Icons.sync_rounded, size: 15),
                  label: const Text(
                    'Sync',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ),
            ],
          ),
          if (macros.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
              child: Text(
                'No macros synced yet. Configure custom tiles in LanBeam on your PC.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: AppColors.textMuted),
              ),
            )
          else
            LayoutBuilder(
              builder: (context, constraints) {
                const gap = AppSpacing.sm;
                final tileWidth = (constraints.maxWidth - gap) / 2;
                return Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: [
                    for (final tile in macros)
                      SizedBox(
                        width: tileWidth,
                        child: _MacroDeckTileButton(
                          tile: tile,
                          icon: _iconFor(tile.icon),
                          accent: _accentFor(tile.accent),
                          isLoading: triggeringMacroId == tile.id,
                          onTap: enabled && triggeringMacroId == null
                              ? () => onTrigger(tile.id)
                              : null,
                        ),
                      ),
                  ],
                );
              },
            ),
        ],
      ),
    );
  }
}

class _MacroDeckTileButton extends StatelessWidget {
  final CustomMacroTile tile;
  final IconData icon;
  final Color accent;
  final bool isLoading;
  final VoidCallback? onTap;

  const _MacroDeckTileButton({
    required this.tile,
    required this.icon,
    required this.accent,
    required this.isLoading,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.recessed,
      borderRadius: BorderRadius.circular(AppRadii.lg),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadii.lg),
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 64),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm + 2,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadii.lg),
            border: Border.all(
              color: isLoading ? AppColors.signalBorder : AppColors.border,
            ),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 28,
                height: 28,
                child: isLoading
                    ? const Padding(
                        padding: EdgeInsets.all(5),
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppColors.signal,
                        ),
                      )
                    : Icon(icon, size: 19, color: accent),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      tile.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      tile.actionSummary,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.mono(
                        fontSize: 10.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
