package dev.lanbeam.lan_beam.tiles

import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import dev.lanbeam.lan_beam.LanBeamBridgeRuntime

class WakePcTileService : TileService() {
    override fun onStartListening() {
        super.onStartListening()
        val tile = qsTile ?: return
        tile.label = "Wake PC / Screen"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = if (LanBeamBridgeRuntime.isPcOnline) {
                "Wake Display"
            } else {
                "Wake-on-LAN"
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
        LanBeamBridgeRuntime.vibrateWakePulse(this)
        if (LanBeamBridgeRuntime.bridgeEventSink != null) {
            LanBeamBridgeRuntime.dispatchBridgeCommand(mapOf("action" to "wake_pc_or_screen"))
        } else {
            LanBeamTileHelper.launchMainWithAction(this, "wake_pc_or_screen")
        }
    }
}
