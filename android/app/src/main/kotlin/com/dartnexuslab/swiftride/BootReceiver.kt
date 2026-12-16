package com.dartnexuslab.swiftride

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import androidx.core.content.ContextCompat

/**
 * Restarts [NativeLocationService] after device reboot or app update if the
 * driver was explicitly online (`is_driver_online == true`).
 */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action != Intent.ACTION_BOOT_COMPLETED && action != Intent.ACTION_MY_PACKAGE_REPLACED) {
            return
        }
        val prefs = context.getSharedPreferences(
            NativeLocationService.PREFS_NAME,
            Context.MODE_PRIVATE
        )
        val isOnline = prefs.getBoolean(NativeLocationService.KEY_IS_DRIVER_ONLINE, false)
        if (!isOnline) return

        val serviceIntent = Intent(context, NativeLocationService::class.java)
        try {
            ContextCompat.startForegroundService(context, serviceIntent)
        } catch (_: Exception) {
            // Foreground service start may be restricted on some OEMs at boot;
            // Flutter's DriverProvider.loadForUser will still reconcile on next launch.
        }
    }
}
