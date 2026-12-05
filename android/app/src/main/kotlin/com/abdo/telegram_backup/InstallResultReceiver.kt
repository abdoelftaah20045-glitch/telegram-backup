package com.abdo.telegram_backup

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Android reports the install result here; the system UI already tells him. */
class InstallResultReceiver : BroadcastReceiver() {
    companion object {
        const val ACTION = "com.abdo.telegram_backup.INSTALL_RESULT"
    }

    override fun onReceive(context: Context, intent: Intent) {
        // Nothing to do: the package installer shows success or the error.
    }
}
