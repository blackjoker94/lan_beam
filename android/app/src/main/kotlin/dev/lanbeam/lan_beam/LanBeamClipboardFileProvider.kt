package dev.lanbeam.lan_beam

import androidx.core.content.FileProvider

/**
 * Dedicated FileProvider subclass to avoid manifest-merger collisions with
 * `open_filex`'s own `androidx.core.content.FileProvider` entry.
 */
class LanBeamClipboardFileProvider : FileProvider()
