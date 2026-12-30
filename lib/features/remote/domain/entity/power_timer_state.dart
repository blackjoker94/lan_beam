enum PowerMode {
  sleep('sleep'),
  shutdown('shutdown');

  final String wireValue;
  const PowerMode(this.wireValue);

  static PowerMode? tryParse(String? raw) {
    if (raw == null) return null;
    for (final mode in values) {
      if (mode.wireValue == raw) return mode;
    }
    return null;
  }
}

/// Pure-Dart synced countdown timer state for a PC.
final class PowerTimerSnapshot {
  final bool active;
  final PowerMode? mode;
  final int remainingSec;
  final int? endsAtMs;

  const PowerTimerSnapshot({
    required this.active,
    this.mode,
    this.remainingSec = 0,
    this.endsAtMs,
  });

  const PowerTimerSnapshot.inactive()
    : active = false,
      mode = null,
      remainingSec = 0,
      endsAtMs = null;

  /// Formats [remainingSec] as `MM:SS` or `HH:MM:SS`.
  String get formattedRemaining {
    final total = remainingSec < 0 ? 0 : remainingSec;
    final hours = total ~/ 3600;
    final minutes = (total % 3600) ~/ 60;
    final seconds = total % 60;
    final mm = minutes.toString().padLeft(2, '0');
    final ss = seconds.toString().padLeft(2, '0');
    if (hours > 0) {
      return '${hours.toString().padLeft(2, '0')}:$mm:$ss';
    }
    return '$mm:$ss';
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PowerTimerSnapshot &&
          other.active == active &&
          other.mode == mode &&
          other.remainingSec == remainingSec &&
          other.endsAtMs == endsAtMs;

  @override
  int get hashCode => Object.hash(active, mode, remainingSec, endsAtMs);
}
