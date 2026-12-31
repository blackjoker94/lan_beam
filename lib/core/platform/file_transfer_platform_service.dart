import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../utils/byte_formatter.dart';

/// Metadata for a local file selected for outbound streaming transfer.
final class PickedFileItem {
  final String path;
  final String name;
  final int sizeBytes;
  final String mimeType;
  final String? relativePath;

  const PickedFileItem({
    required this.path,
    required this.name,
    required this.sizeBytes,
    required this.mimeType,
    this.relativePath,
  });
}

/// Platform abstraction for file/folder pickers, default download directory
/// resolution, opening files / installing APKs, and revealing files in Explorer.
abstract interface class FileTransferPlatformService {
  Future<String> getDefaultDownloadDirectory();
  Future<List<PickedFileItem>> pickFiles();
  Future<List<PickedFileItem>> pickFolderFiles();
  Future<String?> pickDownloadDirectory();
  Future<List<PickedFileItem>> inspectFilePaths(List<String> paths);
  Future<bool> openFile(String filePath);
  Future<bool> showInFolder(String filePath);
}

/// Default cross-platform implementation backed by `file_picker`,
/// `path_provider`, and `open_filex`.
final class DefaultFileTransferPlatformService
    implements FileTransferPlatformService {
  const DefaultFileTransferPlatformService();

  @override
  Future<String> getDefaultDownloadDirectory() async {
    if (Platform.isAndroid) {
      const publicDownloads = '/storage/emulated/0/Download/LanBeam';
      try {
        final dir = Directory(publicDownloads);
        await dir.create(recursive: true);
        return dir.path;
      } catch (_) {
        // Fallback to app-scoped external/documents directory if restricted.
        final extDir = await getExternalStorageDirectory();
        final base = extDir ?? await getApplicationDocumentsDirectory();
        final fallback = Directory(p.join(base.path, 'LanBeam'));
        await fallback.create(recursive: true);
        return fallback.path;
      }
    }

    try {
      final downloads = await getDownloadsDirectory();
      if (downloads != null) {
        final dir = Directory(p.join(downloads.path, 'LanBeam'));
        await dir.create(recursive: true);
        return dir.path;
      }
    } catch (_) {}

    final docs = await getApplicationDocumentsDirectory();
    final fallback = Directory(p.join(docs.path, 'LanBeam'));
    await fallback.create(recursive: true);
    return fallback.path;
  }

  @override
  Future<List<PickedFileItem>> pickFiles() async {
    final files = await FilePicker.pickFiles();
    if (files.isEmpty) return const [];
    final paths = files
        .map((f) => f.path)
        .whereType<String>()
        .where((path) => path.trim().isNotEmpty)
        .toList(growable: false);
    return inspectFilePaths(paths);
  }

  @override
  Future<List<PickedFileItem>> pickFolderFiles() async {
    final uri = await FilePicker.pickDirectory();
    if (uri == null) return const [];
    if (uri.scheme != 'file') return const [];
    final dirPath = uri.toFilePath();
    final dir = Directory(dirPath);
    if (!dir.existsSync()) return const [];
    return _collectDirectoryFiles(dir);
  }

  Future<List<PickedFileItem>> _collectDirectoryFiles(Directory dir) async {
    final rootParent = p.dirname(dir.path);
    final files = <File>[];
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        files.add(entity);
      }
    }
    files.sort((a, b) => a.path.compareTo(b.path));
    final result = <PickedFileItem>[];
    for (final file in files) {
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) continue;
      final name = p.basename(file.path);
      final rel = p.relative(file.path, from: rootParent);
      final posixRel = p.posix.joinAll(p.split(rel));
      result.add(
        PickedFileItem(
          path: file.path,
          name: name,
          sizeBytes: stat.size,
          mimeType: ByteFormatter.inferMimeTypeFromName(name),
          relativePath: posixRel,
        ),
      );
    }
    return List<PickedFileItem>.unmodifiable(result);
  }

  @override
  Future<String?> pickDownloadDirectory() async {
    final uri = await FilePicker.pickDirectory();
    if (uri == null) return null;
    if (uri.scheme != 'file') return null;
    final path = uri.toFilePath();
    await Directory(path).create(recursive: true);
    return path;
  }

  @override
  Future<List<PickedFileItem>> inspectFilePaths(List<String> paths) async {
    final result = <PickedFileItem>[];
    for (final rawPath in paths) {
      final trimmed = rawPath.trim();
      if (trimmed.isEmpty) continue;
      final dir = Directory(trimmed);
      if (dir.existsSync()) {
        result.addAll(await _collectDirectoryFiles(dir));
        continue;
      }
      final file = File(trimmed);
      if (!file.existsSync()) continue;
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) continue;
      final name = p.basename(trimmed);
      result.add(
        PickedFileItem(
          path: trimmed,
          name: name,
          sizeBytes: stat.size,
          mimeType: ByteFormatter.inferMimeTypeFromName(name),
        ),
      );
    }
    return List<PickedFileItem>.unmodifiable(result);
  }

  @override
  Future<bool> openFile(String filePath) async {
    final file = File(filePath);
    if (!file.existsSync()) return false;
    final isApk = p.extension(filePath).toLowerCase() == '.apk';
    final res = await OpenFilex.open(
      filePath,
      type: isApk ? 'application/vnd.android.package-archive' : null,
    );
    return res.type == ResultType.done;
  }

  @override
  Future<bool> showInFolder(String filePath) async {
    final exists = File(filePath).existsSync();
    final targetDir = exists ? p.dirname(filePath) : filePath;

    if (Platform.isWindows) {
      final args = exists ? ['/select,', filePath] : [targetDir];
      final res = await Process.run('explorer.exe', args, runInShell: false);
      // explorer.exe commonly returns exit code 1 even when opening succeeds.
      return res.exitCode == 0 || res.exitCode == 1;
    }

    return openFile(targetDir);
  }
}
