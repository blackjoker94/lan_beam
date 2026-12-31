package dev.lanbeam.lan_beam.tiles

import android.app.PendingIntent
import android.content.Intent
import android.os.Build
import android.service.quicksettings.TileService
import dev.lanbeam.lan_beam.MainActivity

object LanBeamTileHelper {
    fun launchMainWithAction(tileService: TileService, action: String) {
        val intent = Intent(tileService, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra(MainActivity.EXTRA_QS_ACTION, action)
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                val pi = PendingIntent.getActivity(
                    tileService,
                    action.hashCode(),
                    intent,
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
                )
                tileService.startActivityAndCollapse(pi)
            } else {
                @Suppress("DEPRECATION")
                tileService.startActivityAndCollapse(intent)
            }
        } catch (_: Exception) {
        }
    }
}
