import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme/app_theme.dart';

/// Prompts the user to confirm scheduling a PC shutdown, explicitly naming
/// [targetDeviceName] and the duration in [minutes].
Future<bool> showConfirmShutdownDialog(
  BuildContext context, {
  required String targetDeviceName,
  required int minutes,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      backgroundColor: AppColors.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.xxl),
        side: const BorderSide(color: AppColors.borderStrong),
      ),
      title: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: AppColors.dangerTint,
              borderRadius: BorderRadius.circular(AppRadii.md),
              border: Border.all(color: const Color(0x57F87171)),
            ),
            child: const Icon(
              Icons.power_settings_new_rounded,
              size: 18,
              color: AppColors.danger,
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          const Expanded(
            child: Text(
              'Confirm Shutdown',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
              ),
            ),
          ),
        ],
      ),
      content: Text(
        'Shut down $targetDeviceName in $minutes ${minutes == 1 ? 'minute' : 'minutes'}?\n\n'
        'You can cancel the countdown at any time from your phone or PC before it reaches 00:00.',
        style: const TextStyle(
          fontSize: 13.5,
          color: AppColors.textMuted,
          height: 1.45,
        ),
      ),
      actions: [
        SizedBox(
          height: 44,
          child: TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text(
              'Cancel',
              style: TextStyle(color: AppColors.textMuted),
            ),
          ),
        ),
        SizedBox(
          height: 44,
          child: FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.danger,
              foregroundColor: AppColors.textOnPearl,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadii.md),
              ),
            ),
            child: const Text(
              'Schedule Shutdown',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ),
      ],
    ),
  );
  return confirmed == true;
}

/// Prompts the user for a custom countdown duration between 1 and 1440 minutes.
Future<int?> showCustomMinutesDialog(
  BuildContext context, {
  required int initialMinutes,
}) {
  return showDialog<int>(
    context: context,
    builder: (_) => _CustomMinutesDialog(initialMinutes: initialMinutes),
  );
}

class _CustomMinutesDialog extends StatefulWidget {
  final int initialMinutes;

  const _CustomMinutesDialog({required this.initialMinutes});

  @override
  State<_CustomMinutesDialog> createState() => _CustomMinutesDialogState();
}

class _CustomMinutesDialogState extends State<_CustomMinutesDialog> {
  late final TextEditingController _controller;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: '${widget.initialMinutes}');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final parsed = int.tryParse(_controller.text.trim());
    if (parsed == null || parsed < 1 || parsed > 1440) {
      setState(() => _errorText = 'Enter a number between 1 and 1440.');
      return;
    }
    Navigator.of(context).pop(parsed);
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
        'Custom Timer (Minutes)',
        style: TextStyle(
          fontSize: 17,
          fontWeight: FontWeight.w600,
          color: AppColors.textPrimary,
        ),
      ),
      content: TextField(
        controller: _controller,
        autofocus: true,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        style: AppTextStyles.mono(fontSize: 15),
        decoration: InputDecoration(
          hintText: '1 – 1440',
          suffixText: 'min',
          errorText: _errorText,
        ),
        onSubmitted: (_) => _submit(),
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
              'Set Timer',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ),
      ],
    );
  }
}
