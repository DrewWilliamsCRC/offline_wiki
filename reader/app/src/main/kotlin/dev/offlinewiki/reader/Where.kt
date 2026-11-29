package dev.offlinewiki.reader

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import java.util.Locale

/**
 * Where the device is, found once for Nearby. Asked for only when the reader opens Nearby, found on
 * the device (GPS needs no network), and used only to read the places index beside the book. Many
 * e-readers have no way to tell where they are; then Nearby says so.
 */
object Where {
    const val REQUEST = 2 // MainActivity.onRequestPermissionsResult

    fun allowed(activity: Activity): Boolean =
        activity.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED ||
            activity.checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED

    /** Asks for the location while the app is in use; the answer comes to the activity. */
    fun ask(activity: Activity) {
        activity.requestPermissions(arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION), REQUEST)
    }

    /**
     * Calls [done] once, on the main thread, with the location or with why there is none. A fix
     * from the last ten minutes will do; otherwise every provider that is on is asked (indoors GPS
     * may never answer where the network can), the first answer is taken, and it waits up to half
     * a minute for one.
     */
    @Suppress("MissingPermission") // checked by the caller, with allowed()
    fun find(activity: Activity, done: (Location?, String?) -> Unit) {
        val manager = activity.getSystemService(LocationManager::class.java)
        val providers = listOf(LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER)
            .filter { runCatching { manager?.isProviderEnabled(it) == true }.getOrDefault(false) }
        if (manager == null || providers.isEmpty()) {
            done(null, "Location is off, or this device cannot tell where it is.")
            return
        }
        val recent = providers.mapNotNull { runCatching { manager.getLastKnownLocation(it) }.getOrNull() }
            .filter { System.currentTimeMillis() - it.time < 10 * 60_000 }
            .minByOrNull { it.accuracy }
        if (recent != null) {
            done(recent, null)
            return
        }
        val main = Handler(Looper.getMainLooper())
        var answered = false
        var failures = 0
        val cancels = ArrayList<CancellationSignal>()
        val listeners = ArrayList<LocationListener>()
        lateinit var giveUp: Runnable
        fun answer(location: Location?, why: String?) {
            if (answered) return
            answered = true
            main.removeCallbacks(giveUp)
            cancels.forEach { it.cancel() }
            listeners.forEach { runCatching { manager.removeUpdates(it) } }
            done(location, why)
        }
        giveUp = Runnable { answer(null, "Your location could not be found in time. Try again where the sky can be seen.") }
        main.postDelayed(giveUp, 30_000)
        for (provider in providers) {
            if (Build.VERSION.SDK_INT >= 30) {
                val cancel = CancellationSignal().also { cancels += it }
                manager.getCurrentLocation(provider, cancel, activity.mainExecutor) { location ->
                    // A provider with nothing to say leaves it to the others, until all have failed.
                    if (location != null) answer(location, null)
                    else if (++failures == providers.size) answer(null, "Your location could not be found.")
                }
            } else {
                val listener = object : LocationListener {
                    override fun onLocationChanged(location: Location) = answer(location, null)
                    @Deprecated("Deprecated in Java")
                    override fun onStatusChanged(provider: String?, status: Int, extras: android.os.Bundle?) = Unit
                    override fun onProviderEnabled(provider: String) = Unit
                    override fun onProviderDisabled(provider: String) = Unit
                }
                listeners += listener
                @Suppress("DEPRECATION")
                manager.requestSingleUpdate(provider, listener, Looper.getMainLooper())
            }
        }
    }

    /** "350 m" or "2.4 km"; in feet and miles where those are used. */
    fun distance(meters: Double): String {
        if (Locale.getDefault().country in setOf("US", "LR", "MM")) {
            val feet = meters / 0.3048
            return if (feet < 1000) "${(feet / 10).toInt() * 10} ft" else "%.1f mi".format(meters / 1609.344)
        }
        return if (meters < 1000) "${(meters / 10).toInt() * 10} m" else "%.1f km".format(meters / 1000)
    }
}
