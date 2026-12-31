package dev.lanbeam.lan_beam.tiles

import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import dev.lanbeam.lan_beam.LanBeamBridgeRuntime

class PlayPauseTileService : TileService() {
    override fun onStartListening() {
        super.onStartListening()
        val tile = qsTile ?: return
        tile.label = "PC Play/Pause"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = if (LanBeamBridgeRuntime.isPcOnline) {
                "${LanBeamBridgeRuntime.activePcName} · ${LanBeamBridgeRuntime.playerName}"
            } else {
                "Offline"
            }
        }
        tile.state = if (LanBeamBridgeRuntime.isPcOnline) {
            Tile.STATE_ACTIVE
        } else {
            Tile.STATE_INACTIVE
        }
        tile.updateTile()
    }

    override fun onClick() {
        super.onClick()
        if (LanBeamBridgeRuntime.bridgeEventSink != null && LanBeamBridgeRuntime.isPcOnline) {
            LanBeamBridgeRuntime.vibrateLightClick(this)
            LanBeamBridgeRuntime.dispatchBridgeCommand(mapOf("action" to "media_play_pause"))
        } else {
            LanBeamTileHelper.launchMainWithAction(this, "media_play_pause")
        }
    }
}
