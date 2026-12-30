/// Pending text/URL payload received from the OS Share Sheet.
///
/// Redacts [text] and [detectedUrl] in [toString].
final class SharedBeamDraft {
  final String text;
  final String? detectedUrl;
  final DateTime receivedAt;

  const SharedBeamDraft({
    required this.text,
    this.detectedUrl,
    required this.receivedAt,
  });

  bool get hasValidUrl => detectedUrl != null && detectedUrl!.isNotEmpty;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SharedBeamDraft &&
          other.text == text &&
          other.detectedUrl == detectedUrl &&
          other.receivedAt == receivedAt;

  @override
  int get hashCode => Object.hash(text, detectedUrl, receivedAt);

  @override
  String toString() =>
      'SharedBeamDraft(length: ${text.length}, hasUrl: $hasValidUrl)';
}
