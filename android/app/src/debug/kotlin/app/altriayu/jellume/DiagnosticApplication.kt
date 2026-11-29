package app.altriayu.jellume

import android.app.Activity
import android.app.Application
import android.os.Bundle

class DiagnosticApplication : Application(), Application.ActivityLifecycleCallbacks {
    private val requests = mutableMapOf<Activity, HighRefreshRate>()
    override fun onCreate() {
        super.onCreate()
        registerActivityLifecycleCallbacks(this)
    }
    override fun onActivityStarted(activity: Activity) {
        if (activity is MainActivity) requests.getOrPut(activity) { HighRefreshRate(activity) }.start()
    }
    override fun onActivityStopped(activity: Activity) { requests.remove(activity)?.stop() }
    override fun onActivityCreated(activity: Activity, state: Bundle?) {}
    override fun onActivityDestroyed(activity: Activity) { requests.remove(activity)?.stop() }
    override fun onActivityResumed(activity: Activity) {}
    override fun onActivityPaused(activity: Activity) {}
    override fun onActivitySaveInstanceState(activity: Activity, state: Bundle) {}
}
