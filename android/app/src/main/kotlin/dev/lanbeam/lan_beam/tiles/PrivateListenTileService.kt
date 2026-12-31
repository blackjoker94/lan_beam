package dev.lanbeam.lan_beam.tiles

import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import dev.lanbeam.lan_beam.LanBeamBridgeRuntime

class PrivateListenTileService : TileService() {
    override fun onStartListening() {
        super.onStartListening()
        val tile = qsTile ?: return
        tile.label = "Private Listen"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = when {
                LanBeamBridgeRuntime.isPrivateListening -> "Active · 48 kHz"
                LanBeamBridgeRuntime.isPcOnline -> LanBeamBridgeRuntime.activePcName
                else -> "Tap to connect"
            }
        }
        tile.state = if (LanBeamBridgeRuntime.isPrivateListening) {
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
            LanBeamBridgeRuntime.dispatchBridgeCommand(mapOf("action" to "toggle_private_listen"))
        } else {
            LanBeamTileHelper.launchMainWithAction(this, "toggle_private_listen")
        }
    }
}
