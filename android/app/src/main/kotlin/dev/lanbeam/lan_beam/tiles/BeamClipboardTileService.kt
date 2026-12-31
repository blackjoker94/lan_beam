package dev.lanbeam.lan_beam.tiles

import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import dev.lanbeam.lan_beam.LanBeamBridgeRuntime

class BeamClipboardTileService : TileService() {
    override fun onStartListening() {
        super.onStartListening()
        val tile = qsTile ?: return
        tile.label = "Beam Clipboard"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = if (LanBeamBridgeRuntime.isPcOnline) {
                LanBeamBridgeRuntime.activePcName
            } else {
                "Tap to beam"
            }
        }
        tile.state = Tile.STATE_INACTIVE
        tile.updateTile()
    }

    override fun onClick() {
        super.onClick()
        // Android 10+ requires foreground window focus to read clipboard contents.
        LanBeamTileHelper.launchMainWithAction(this, "beam_clipboard")
    }
}
