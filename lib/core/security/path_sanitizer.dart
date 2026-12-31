import 'dart:io';

import 'package:path/path.dart' as p;

import '../protocol/protocol_constants.dart';

/// Validated, collision-safe local destination paths strictly confined inside
/// the configured download root directory.
final class SafeFileTarget {
  final String fileName;
  final String targetPath;
  final String partPath;

  const SafeFileTarget({
    required this.fileName,
    required this.targetPath,
    required this.partPath,
  });
}

/// Hardened filename sanitizer & path-traversal defense for incoming transfers.
///
/// Pure Dart — zero Flutter imports. Defends against `../` / `..\` traversal,
/// null/control/C1 characters, NTFS forbidden symbols, trailing dot/space
/// evasion, Windows reserved device names (`CON`, `PRN`, `AUX`, `NUL`,
/// `COM1–9`, `LPT1–9`), and enforces `p.isWithin(downloadRoot, targetPath)`.
abstract final class PathSanitizer {
  static const int maxFileNameLength = 180;
  static const int maxExtensionLength = 24;
  static const int maxCollisionAttempts = 9999;

  static final RegExp _ntfsForbiddenRegex = RegExp(r'[<>:"/\\|?*]');
  static final RegExp _windowsReservedStemRegex = RegExp(
    r'^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])$',
    caseSensitive: false,
  );

  /// Sanitizes an untrusted peer-supplied filename into a safe single basename.
  ///
  /// Throws [FormatException] when the filename contains control characters or
  /// resolves to an empty string, `.`, or `..`.
  static String sanitizeFileName(String rawName) {
    if (rawName.trim().isEmpty) {
      throw const FormatException('File name cannot be empty.');
    }

    for (var i = 0; i < rawName.length; i++) {
      final code = rawName.codeUnitAt(i);
      if (code <= 0x1F || code == 0x7F || (code >= 0x80 && code <= 0x9F)) {
        throw const FormatException(
          'File name contains forbidden control characters.',
        );
      }
    }

    // Strip any POSIX or Windows directory components by splitting on both
    // separators and taking the final non-empty segment.
    final segments = rawName
        .split(RegExp(r'[/\\]+'))
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    if (segments.isEmpty) {
      throw const FormatException('File name is invalid.');
    }

    var candidate = segments.last;
    if (candidate == '.' || candidate == '..') {
      throw const FormatException('File name cannot be "." or "..".');
    }

    candidate = candidate.replaceAll(_ntfsForbiddenRegex, '_');
    candidate = candidate.trim();
    candidate = _stripTrailingDotsAndSpaces(candidate);

    if (candidate.isEmpty || candidate == '.' || candidate == '..') {
      throw const FormatException('File name is invalid after sanitization.');
    }

    candidate = _neutralizeWindowsReservedName(candidate);
    candidate = _capLengthPreservingExtension(candidate);
    candidate = _stripTrailingDotsAndSpaces(candidate);

    if (candidate.isEmpty || candidate == '.' || candidate == '..') {
      throw const FormatException('File name is invalid after sanitization.');
    }

    candidate = _neutralizeWindowsReservedName(candidate);
    return candidate;
  }

  /// Resolves a collision-safe final path and `.lanbeam.part` path strictly
  /// inside [downloadRoot].
  static SafeFileTarget resolveSafeTargetPath({
    required String downloadRoot,
    required String rawName,
    bool Function(String path)? existsCheck,
    p.Context? pathContext,
  }) {
    final ctx = pathContext ?? p.context;
    final sanitized = sanitizeFileName(rawName);
    final root = ctx.normalize(ctx.absolute(downloadRoot));
    final exists =
        existsCheck ??
        ((String path) => File(path).existsSync() || Directory(path).existsSync());

    final dotIndex = sanitized.lastIndexOf('.');
    final hasExt = dotIndex > 0 && dotIndex < sanitized.length - 1;
    final stem = hasExt ? sanitized.substring(0, dotIndex) : sanitized;
    final ext = hasExt ? sanitized.substring(dotIndex) : '';

    String? chosenName;
    String? chosenTarget;
    String? chosenPart;

    for (var attempt = 0; attempt <= maxCollisionAttempts; attempt++) {
      final candidateName = attempt == 0 ? sanitized : '$stem ($attempt)$ext';
      final candidateTarget = ctx.normalize(ctx.join(root, candidateName));
      final candidatePart =
          '$candidateTarget${ProtocolConstants.transferPartSuffix}';

      if (!ctx.isWithin(root, candidateTarget) ||
          ctx.dirname(candidateTarget) != root ||
          !ctx.isWithin(root, candidatePart) ||
          ctx.dirname(candidatePart) != root) {
        throw const FormatException(
          'Resolved transfer path escapes download root.',
        );
      }

      if (!exists(candidateTarget) && !exists(candidatePart)) {
        chosenName = candidateName;
        chosenTarget = candidateTarget;
        chosenPart = candidatePart;
        break;
      }
    }

    if (chosenName == null || chosenTarget == null || chosenPart == null) {
      throw const FormatException(
        'Too many colliding files with the same name in download folder.',
      );
    }

    return SafeFileTarget(
      fileName: chosenName,
      targetPath: chosenTarget,
      partPath: chosenPart,
    );
  }

  /// Sanitizes an untrusted folder-transfer relative path (e.g. `"Trip/Day 1/photo.jpg"`)
  /// into safe path segments strictly bounded by depth and length.
  ///
  /// Mirrors Rust `path_sanitizer::sanitize_relative_path`.
  static List<String> sanitizeRelativePath(String rawRelPath) {
    if (rawRelPath.trim().isEmpty) {
      throw const FormatException('Relative path cannot be empty.');
    }
    if (rawRelPath.length > ProtocolConstants.maxTransferRelPathLen) {
      throw const FormatException('Relative path is too long.');
    }
    for (var i = 0; i < rawRelPath.length; i++) {
      final code = rawRelPath.codeUnitAt(i);
      if (code <= 0x1F || code == 0x7F || (code >= 0x80 && code <= 0x9F)) {
        throw const FormatException(
          'Relative path contains forbidden control characters.',
        );
      }
      if (rawRelPath[i] == ':') {
        throw const FormatException(
          'Relative path cannot contain drive prefixes or colons.',
        );
      }
    }
    if (rawRelPath.startsWith('/') || rawRelPath.startsWith('\\')) {
      throw const FormatException('Relative path cannot be absolute.');
    }

    final segments = <String>[];
    for (final rawSeg in rawRelPath.split(RegExp(r'[/\\]'))) {
      if (rawSeg.isEmpty) continue;
      if (rawSeg == '.' || rawSeg == '..') {
        throw const FormatException(
          'Path traversal segments are forbidden.',
        );
      }
      segments.add(sanitizeFileName(rawSeg));
    }

    if (segments.isEmpty) {
      throw const FormatException('Relative path has no valid segments.');
    }
    if (segments.length > ProtocolConstants.maxTransferRelPathDepth) {
      throw const FormatException(
        'Relative path exceeds maximum folder nesting depth.',
      );
    }
    return List<String>.unmodifiable(segments);
  }

  /// Resolves a collision-safe target path and `.lanbeam.part` path strictly
  /// inside [downloadRoot], preserving sanitized subdirectories when
  /// [rawRelativePath] is provided.
  static SafeFileTarget resolveSafeRelativeTargetPath({
    required String downloadRoot,
    required String rawName,
    String? rawRelativePath,
    bool Function(String path)? existsCheck,
    p.Context? pathContext,
  }) {
    final trimmedRel = rawRelativePath?.trim();
    if (trimmedRel == null || trimmedRel.isEmpty) {
      return resolveSafeTargetPath(
        downloadRoot: downloadRoot,
        rawName: rawName,
        existsCheck: existsCheck,
        pathContext: pathContext,
      );
    }

    final ctx = pathContext ?? p.context;
    final segments = sanitizeRelativePath(trimmedRel);
    final root = ctx.normalize(ctx.absolute(downloadRoot));
    final exists =
        existsCheck ??
        ((String path) =>
            File(path).existsSync() || Directory(path).existsSync());

    final dirSegments = segments.sublist(0, segments.length - 1);
    final leafName = segments.last;
    final targetDir = dirSegments.isEmpty
        ? root
        : ctx.normalize(ctx.joinAll([root, ...dirSegments]));

    if (targetDir != root && !ctx.isWithin(root, targetDir)) {
      throw const FormatException(
        'Resolved folder path escapes download root.',
      );
    }

    final dotIndex = leafName.lastIndexOf('.');
    final hasExt = dotIndex > 0 && dotIndex < leafName.length - 1;
    final stem = hasExt ? leafName.substring(0, dotIndex) : leafName;
    final ext = hasExt ? leafName.substring(dotIndex) : '';

    for (var attempt = 0; attempt <= maxCollisionAttempts; attempt++) {
      final candidateName = attempt == 0 ? leafName : '$stem ($attempt)$ext';
      final candidateTarget = ctx.normalize(ctx.join(targetDir, candidateName));
      final candidatePart =
          '$candidateTarget${ProtocolConstants.transferPartSuffix}';

      if (!ctx.isWithin(root, candidateTarget) ||
          ctx.dirname(candidateTarget) != targetDir ||
          !ctx.isWithin(root, candidatePart) ||
          ctx.dirname(candidatePart) != targetDir) {
        throw const FormatException(
          'Resolved transfer path escapes download root.',
        );
      }

      if (!exists(candidateTarget) && !exists(candidatePart)) {
        return SafeFileTarget(
          fileName: candidateName,
          targetPath: candidateTarget,
          partPath: candidatePart,
        );
      }
    }

    throw const FormatException(
      'Too many colliding files with the same name in destination folder.',
    );
  }

  static String _stripTrailingDotsAndSpaces(String input) {
    var end = input.length;
    while (end > 0) {
      final ch = input[end - 1];
      if (ch == '.' || ch == ' ') {
        end--;
      } else {
        break;
      }
    }
    return input.substring(0, end);
  }

  static String _neutralizeWindowsReservedName(String fileName) {
    final firstDot = fileName.indexOf('.');
    final stem = firstDot == -1 ? fileName : fileName.substring(0, firstDot);
    if (_windowsReservedStemRegex.hasMatch(stem.trim())) {
      return '_$fileName';
    }
    return fileName;
  }

  static String _takeRunes(String input, int maxRunes) {
    if (maxRunes <= 0) return '';
    return String.fromCharCodes(input.runes.take(maxRunes));
  }

  static String _capLengthPreservingExtension(String fileName) {
    if (fileName.runes.length <= maxFileNameLength) return fileName;

    final lastDot = fileName.lastIndexOf('.');
    if (lastDot > 0 && lastDot < fileName.length - 1) {
      final rawExt = fileName.substring(lastDot);
      final extRuneLen = rawExt.runes.length;
      if (extRuneLen <= maxExtensionLength) {
        final maxStem = maxFileNameLength - extRuneLen;
        final stem = fileName.substring(0, lastDot);
        final clippedStem = _stripTrailingDotsAndSpaces(
          _takeRunes(stem, maxStem),
        );
        if (clippedStem.isNotEmpty) {
          return '$clippedStem$rawExt';
        }
      }
    }
    return _takeRunes(fileName, maxFileNameLength);
  }
}
