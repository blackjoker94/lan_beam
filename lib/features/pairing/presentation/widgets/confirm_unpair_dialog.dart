import 'package:flutter/material.dart';

import '../../../../core/theme/app_theme.dart';

/// Shared unpair confirmation dialog used across Windows Hub and Android Companion.
Future<bool> showConfirmUnpairDialog(
  BuildContext context, {
  required String deviceName,
  required String description,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      backgroundColor: AppColors.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.xl),
        side: const BorderSide(color: AppColors.borderStrong),
      ),
      title: Text('Unpair $deviceName?'),
      content: Text(
        description,
        style: const TextStyle(color: AppColors.textMuted, fontSize: 13.5),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text(
            'Cancel',
            style: TextStyle(color: AppColors.textMuted),
          ),
        ),
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          style: TextButton.styleFrom(foregroundColor: AppColors.danger),
          child: const Text('Unpair'),
        ),
      ],
    ),
  );
  return confirmed == true;
}
