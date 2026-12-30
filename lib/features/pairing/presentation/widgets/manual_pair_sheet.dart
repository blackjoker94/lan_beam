import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/protocol/protocol_constants.dart';
import '../../../../core/theme/app_theme.dart';
import '../cubit/pairing_cubit.dart';
import '../cubit/pairing_state.dart';

/// On-demand slide-up manual IP + 6-digit PIN pairing sheet for Android.
/// Owns and disposes all `TextEditingController`s inside `State`.
class ManualPairSheet extends StatefulWidget {
  final String? initialHost;
  final int? initialPort;

  const ManualPairSheet({
    super.key,
    this.initialHost,
    this.initialPort,
  });

  static Future<void> show(
    BuildContext context, {
    String? initialHost,
    int? initialPort,
  }) {
    final pairingCubit = context.read<PairingCubit>();
    pairingCubit.clearActionMessages();
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppRadii.plate),
        ),
        side: BorderSide(color: AppColors.borderStrong),
      ),
      builder: (_) => BlocProvider<PairingCubit>.value(
        value: pairingCubit,
        child: ManualPairSheet(
          initialHost: initialHost,
          initialPort: initialPort,
        ),
      ),
    );
  }

  @override
  State<ManualPairSheet> createState() => _ManualPairSheetState();
}

class _ManualPairSheetState extends State<ManualPairSheet> {
  late final TextEditingController _hostController;
  late final TextEditingController _portController;
  late final TextEditingController _pinController;

  @override
  void initState() {
    super.initState();
    _hostController = TextEditingController(text: widget.initialHost ?? '');
    _portController = TextEditingController(
      text: '${widget.initialPort ?? ProtocolConstants.defaultHttpsPort}',
    );
    _pinController = TextEditingController();
  }

  @override
  void dispose() {
    _hostController.dispose();
    _portController.dispose();
    _pinController.dispose();
    super.dispose();
  }

  void _submit() {
    FocusScope.of(context).unfocus();
    context.read<PairingCubit>().pairManually(
      host: _hostController.text,
      portText: _portController.text,
      pin: _pinController.text,
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return BlocListener<PairingCubit, PairingState>(
      listenWhen: (prev, curr) =>
          curr is PairingLoaded && curr.actionSuccessMessage != null,
      listener: (context, _) {
        Navigator.of(context).pop();
      },
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          AppSpacing.xl,
          AppSpacing.md,
          AppSpacing.xl,
          AppSpacing.xxl + bottomInset,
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
            const SizedBox(height: AppSpacing.lg),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Enter Pairing PIN',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 2),
                      const Text(
                        'Type the PC IP address and 6-digit code shown on Windows.',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: AppColors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(
                    Icons.close_rounded,
                    color: AppColors.textMuted,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xl),
            BlocSelector<PairingCubit, PairingState, bool>(
              selector: (state) =>
                  state is PairingLoaded && state.isPairingInProgress,
              builder: (context, isBusy) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: TextField(
                          controller: _hostController,
                          keyboardType: TextInputType.url,
                          enabled: !isBusy,
                          style: AppTextStyles.mono(fontSize: 13.5),
                          decoration: const InputDecoration(
                            labelText: 'PC IP Address',
                            hintText: '192.168.1.15',
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        flex: 1,
                        child: TextField(
                          controller: _portController,
                          keyboardType: TextInputType.number,
                          enabled: !isBusy,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                            LengthLimitingTextInputFormatter(5),
                          ],
                          style: AppTextStyles.mono(fontSize: 13.5),
                          decoration: const InputDecoration(
                            labelText: 'Port',
                            hintText: '45821',
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.md),
                  TextField(
                    controller: _pinController,
                    keyboardType: TextInputType.number,
                    textAlign: TextAlign.center,
                    enabled: !isBusy,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(6),
                    ],
                    style: AppTextStyles.mono(
                      fontSize: 20,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 8,
                    ),
                    decoration: const InputDecoration(
                      labelText: '6-Digit PIN',
                      hintText: '000000',
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  BlocSelector<PairingCubit, PairingState, String?>(
                    selector: (state) =>
                        state is PairingLoaded ? state.actionError : null,
                    builder: (context, error) => error == null
                        ? const SizedBox(height: AppSpacing.xs)
                        : Padding(
                            padding: const EdgeInsets.only(
                              bottom: AppSpacing.sm,
                            ),
                            child: Text(
                              error,
                              style: const TextStyle(
                                color: AppColors.danger,
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  SizedBox(
                    height: 52,
                    child: FilledButton(
                      onPressed: isBusy ? null : _submit,
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.pearl,
                        foregroundColor: AppColors.textOnPearl,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppRadii.md),
                        ),
                      ),
                      child: isBusy
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: AppColors.textOnPearl,
                              ),
                            )
                          : const Text(
                              'Pair with PIN',
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 14.5,
                              ),
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
