enum MediaAction {
  playPause('play_pause'),
  next('next'),
  prev('prev'),
  seekBack('seek_back'),
  seekForward('seek_forward'),
  seekBackLong('seek_back_long'),
  seekForwardLong('seek_forward_long'),
  muteToggle('mute_toggle'),
  volumeSet('volume_set');

  final String wireValue;
  const MediaAction(this.wireValue);

  static MediaAction? tryParse(String? raw) {
    if (raw == null) return null;
    for (final action in values) {
      if (action.wireValue == raw) return action;
    }
    return null;
  }
}
