/// Pure-Dart audio output classification & CPU delta math helpers
/// (zero Flutter and zero Win32 imports).
enum AudioEndpointCategory {
  speakers('speakers'),
  headphones('headphones'),
  hdmiTv('hdmi_tv'),
  bluetooth('bluetooth'),
  usb('usb'),
  other('other');

  final String wireValue;
  const AudioEndpointCategory(this.wireValue);

  static AudioEndpointCategory? tryParse(String? raw) {
    if (raw == null) return null;
    for (final value in values) {
      if (value.wireValue == raw) return value;
    }
    return null;
  }
}

/// Snapshot of a local OS audio output endpoint.
final class LocalAudioEndpoint {
  final String id;
  final String name;
  final AudioEndpointCategory category;
  final bool isDefault;

  const LocalAudioEndpoint({
    required this.id,
    required this.name,
    required this.category,
    required this.isDefault,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LocalAudioEndpoint &&
          other.id == id &&
          other.name == name &&
          other.category == category &&
          other.isDefault == isDefault;

  @override
  int get hashCode => Object.hash(id, name, category, isDefault);
}

/// Classifies a Windows friendly endpoint name into an icon category.
AudioEndpointCategory classifyAudioEndpoint(String friendlyName) {
  final lower = friendlyName.toLowerCase();
  if (lower.contains('headphone') ||
      lower.contains('headset') ||
      lower.contains('earbud') ||
      lower.contains('airpods') ||
      lower.contains('buds')) {
    return AudioEndpointCategory.headphones;
  }
  if (lower.contains('hdmi') ||
      lower.contains('displayport') ||
      lower.contains('nvidia') ||
      lower.contains('amd high definition') ||
      lower.contains('oled') ||
      lower.contains('tv') ||
      lower.contains('monitor')) {
    return AudioEndpointCategory.hdmiTv;
  }
  if (lower.contains('bluetooth') || lower.contains('bt ')) {
    return AudioEndpointCategory.bluetooth;
  }
  if (lower.contains('speaker') ||
      lower.contains('realtek') ||
      lower.contains('line')) {
    return AudioEndpointCategory.speakers;
  }
  if (lower.contains('usb') || lower.contains('dac')) {
    return AudioEndpointCategory.usb;
  }
  return AudioEndpointCategory.other;
}

/// Splits `"Speakers (Realtek High Definition Audio)"` into
/// `(title: "Speakers", subtitle: "Realtek High Definition Audio")`.
({String title, String subtitle}) splitAudioEndpointName(String friendlyName) {
  final trimmed = friendlyName.trim();
  final open = trimmed.indexOf('(');
  final close = trimmed.lastIndexOf(')');
  if (open > 0 && close > open) {
    final title = trimmed.substring(0, open).trim();
    final subtitle = trimmed.substring(open + 1, close).trim();
    if (title.isNotEmpty) {
      return (title: title, subtitle: subtitle);
    }
  }
  return (title: trimmed, subtitle: '');
}

/// Computes CPU usage percentage (`0..100`) from `GetSystemTimes` counter deltas.
///
/// Note: Windows `kernelTime` includes `idleTime`.
int computeCpuPercentFromDeltas({
  required int idleDelta,
  required int kernelDelta,
  required int userDelta,
}) {
  final total = kernelDelta + userDelta;
  if (total <= 0) return 0;
  final busy = total - idleDelta;
  final pct = (busy * 100.0) / total;
  return pct.round().clamp(0, 100);
}
