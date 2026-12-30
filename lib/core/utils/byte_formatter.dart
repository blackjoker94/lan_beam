import 'package:path/path.dart' as p;

/// Pure-Dart formatting helpers for file sizes, throughput, ETA, and MIME types.
abstract final class ByteFormatter {
  static const List<String> _units = ['B', 'KB', 'MB', 'GB', 'TB'];

  /// Formats [bytes] into a compact human-readable string (e.g. `46.2 MB`).
  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';

    var value = bytes.toDouble();
    var unitIndex = 0;
    while (value >= 1024 && unitIndex < _units.length - 1) {
      value /= 1024;
      unitIndex++;
    }
    final decimals = value >= 100 ? 0 : 1;
    return '${value.toStringAsFixed(decimals)} ${_units[unitIndex]}';
  }

  /// Formats throughput in bytes/second (e.g. `94.2 MB/s`).
  static String formatSpeed(double bytesPerSecond) {
    if (bytesPerSecond <= 0) return '0 B/s';
    return '${formatBytes(bytesPerSecond.round())}/s';
  }

  /// Formats remaining seconds into a concise ETA label (e.g. `~12s left`).
  static String formatEta(int? seconds) {
    if (seconds == null || seconds < 0) return '';
    if (seconds < 1) return '<1s left';
    if (seconds < 60) return '~${seconds}s left';
    final minutes = seconds ~/ 60;
    final secs = seconds % 60;
    if (minutes < 60) {
      return secs == 0 ? '~${minutes}m left' : '~${minutes}m ${secs}s left';
    }
    final hours = minutes ~/ 60;
    final remMins = minutes % 60;
    return '~${hours}h ${remMins}m left';
  }

  /// Infers a MIME type from [fileName] extension for display & transfer metadata.
  static String inferMimeTypeFromName(String fileName) {
    final ext = p.extension(fileName).toLowerCase();
    return switch (ext) {
      '.apk' => 'application/vnd.android.package-archive',
      '.jpg' || '.jpeg' => 'image/jpeg',
      '.png' => 'image/png',
      '.webp' => 'image/webp',
      '.gif' => 'image/gif',
      '.mp4' => 'video/mp4',
      '.mkv' => 'video/x-matroska',
      '.webm' => 'video/webm',
      '.mov' => 'video/quicktime',
      '.mp3' => 'audio/mpeg',
      '.flac' => 'audio/flac',
      '.wav' => 'audio/wav',
      '.pdf' => 'application/pdf',
      '.json' => 'application/json',
      '.txt' || '.log' => 'text/plain',
      '.zip' => 'application/zip',
      '.exe' => 'application/vnd.microsoft.portable-executable',
      _ => 'application/octet-stream',
    };
  }
}
