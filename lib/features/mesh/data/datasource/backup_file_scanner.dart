import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../../../core/protocol/protocol_constants.dart';
import '../../domain/entity/auto_backup_models.dart';

abstract interface class BackupFileScanner {
  Future<List<BackupCandidateFile>> scanFolders(List<String> folders);
}

final class LocalBackupFileScanner implements BackupFileScanner {
  const LocalBackupFileScanner();

  @override
  Future<List<BackupCandidateFile>> scanFolders(List<String> folders) async {
    final results = <BackupCandidateFile>[];
    for (final folder in folders) {
      final dir = Directory(folder);
      if (!await dir.exists()) continue;
      await for (final entity in dir.list(recursive: false, followLinks: false)) {
        if (results.length >= ProtocolConstants.maxBackupManifestFiles) break;
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        final lower = name.toLowerCase();
        if (name.startsWith('.') ||
            lower.endsWith('.tmp') ||
            lower.endsWith('.part') ||
            lower.endsWith('.lanbeam.part')) {
          continue;
        }
        try {
          final stat = await entity.stat();
          final digest = await sha256.bind(entity.openRead()).first;
          results.add(
            BackupCandidateFile(
              fullPath: entity.path,
              relativePath: name,
              fileName: name,
              sizeBytes: stat.size,
              sha256: digest.toString(),
              modifiedAtMs: stat.modified.millisecondsSinceEpoch,
            ),
          );
        } catch (_) {
          continue;
        }
      }
    }
    return results;
  }
}
