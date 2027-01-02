package wxnderlist.app

import skip.lib.*
import skip.model.*
import skip.foundation.*
import skip.ui.*

import android.Manifest
import android.app.Application
import android.graphics.Color as AndroidColor
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.SystemBarStyle
import androidx.activity.ComponentActivity
import androidx.appcompat.app.AppCompatActivity
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalContext
import androidx.compose.material3.MaterialTheme
import androidx.core.app.ActivityCompat

internal val logger: SkipLogger = SkipLogger(subsystem = "wxnderlist.app", category = "WxnderlistApp")

private typealias AppRootView = WxnderlistAppRootView
private typealias AppDelegate = WxnderlistAppAppDelegate

/// AndroidAppMain is the `android.app.Application` entry point, and must match `application android:name` in the AndroidMainfest.xml file.
open class AndroidAppMain: Application {
    constructor() {
    }

    override fun onCreate() {
        super.onCreate()
        logger.info("starting app")
        ProcessInfo.launch(applicationContext)
        TodayWidget.context = applicationContext
        AppDelegate.shared.onInit()
        // What a sign-in calls this phone in Settings ▸ Account ▸ Devices: the name in the phone's
        // About page, else its maker and model.
        val named = android.provider.Settings.Global.getString(contentResolver, android.provider.Settings.Global.DEVICE_NAME)
        WxnderlistAppAppDelegate.shared.deviceName(if (named.isNullOrBlank()) "${android.os.Build.MANUFACTURER} ${android.os.Build.MODEL}" else named)
    }

    companion object {
    }
}

/// AndroidAppMain is initial `androidx.appcompat.app.AppCompatActivity`, and must match `activity android:name` in the AndroidMainfest.xml file.
open class MainActivity: AppCompatActivity {
    constructor() {
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        logger.info("starting activity")
        FilePick.register(this, savedInstanceState)
        intent = sharedAsLink(intent)
        UIApplication.launch(this)
        automate(intent)
        enableEdgeToEdge()

        setContent {
            val saveableStateHolder = rememberSaveableStateHolder()
            saveableStateHolder.SaveableStateProvider(true) {
                Box(Modifier.fillMaxSize()) {
                    PresentationRootView(ComposeContext())
                    // A list's chat floats over it (WxFloatingChat.kt).
                    WxChatLayers()
                }
                SideEffect { saveableStateHolder.removeState(true) }
            }
        }

        AppDelegate.shared.onLaunch()

        // Example of requesting permissions on startup.
        // These must match the permissions in the AndroidManifest.xml file.
        //let permissions = listOf(
        //    Manifest.permission.ACCESS_COARSE_LOCATION,
        //    Manifest.permission.ACCESS_FINE_LOCATION
        //    Manifest.permission.CAMERA,
        //    Manifest.permission.WRITE_EXTERNAL_STORAGE,
        //)
        //let requestTag = 1
        //ActivityCompat.requestPermissions(self, permissions.toTypedArray(), requestTag)
    }

    override fun onStart() {
        logger.info("onStart")
        super.onStart()
    }

    override fun onResume() {
        super.onResume()
        ReminderAlarms.activity = java.lang.ref.WeakReference(this)
        AppDelegate.shared.onResume()
        Updates.check(this)
    }

    override fun onPause() {
        super.onPause()
        AppDelegate.shared.onPause()
    }

    override fun onStop() {
        super.onStop()
        AppDelegate.shared.onStop()
    }

    override fun onDestroy() {
        super.onDestroy()
        AppDelegate.shared.onDestroy()
    }

    override fun onLowMemory() {
        super.onLowMemory()
        AppDelegate.shared.onLowMemory()
    }

    override fun onRestart() {
        logger.info("onRestart")
        super.onRestart()
    }

    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(sharedAsLink(intent) ?: intent)
        automate(intent)
    }

    /// Launch-time automation for bin/android-check (Automation.swift): the intent's WX_ extras.
    /// Debug builds only.
    private fun automate(intent: android.content.Intent?) {
        if ((applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) == 0) return
        val extras = intent?.extras ?: return
        val json = org.json.JSONObject()
        for (key in extras.keySet()) if (key.startsWith("WX_")) json.put(key, extras.getString(key))
        if (json.length() > 0) WxnderlistAppAppDelegate.shared.automate(json.toString())
    }

    /// Files shared from another app go to the Inbox (FilePick). Text or a link (ACTION_SEND) becomes a wxnderlist://share link,
    /// which the app's onOpenURL adds to the Inbox; any other intent is left as it is.
    private fun sharedAsLink(intent: android.content.Intent?): android.content.Intent? {
        if (intent?.action != android.content.Intent.ACTION_SEND && intent?.action != android.content.Intent.ACTION_SEND_MULTIPLE) return intent
        // Photos and files: each becomes an item in the Inbox.
        val files = FilePick.shared(intent)
        if (files.isNotEmpty()) {
            FilePick.take(this, files, "inbox", null)
            return android.content.Intent(android.content.Intent.ACTION_MAIN)
        }
        val text = intent.getStringExtra(android.content.Intent.EXTRA_TEXT) ?: return intent
        val link = android.net.Uri.Builder().scheme("wxnderlist").authority("share")
            .appendQueryParameter("text", text)
        intent.getStringExtra(android.content.Intent.EXTRA_SUBJECT)?.let { link.appendQueryParameter("subject", it) }
        return android.content.Intent(android.content.Intent.ACTION_VIEW, link.build())
    }

    override fun onSaveInstanceState(outState: android.os.Bundle) {
        FilePick.save(outState)
        super.onSaveInstanceState(outState)
    }

    override fun onRestoreInstanceState(bundle: android.os.Bundle) {
        // Usually you restore your state in onCreate(). It is possible to restore it in onRestoreInstanceState() as well, but not very common. (onRestoreInstanceState() is called after onStart(), whereas onCreate() is called before onStart().
        logger.info("onRestoreInstanceState")
        super.onRestoreInstanceState(bundle)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: kotlin.Array<String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        logger.info("onRequestPermissionsResult: ${requestCode}")
    }

    companion object {
    }
}

@Composable
internal fun SyncSystemBarsWithTheme() {
    val dark = MaterialTheme.colorScheme.background.luminance() < 0.5f

    val transparent = AndroidColor.TRANSPARENT
    val style = if (dark) {
        SystemBarStyle.dark(transparent)
    } else {
        SystemBarStyle.light(transparent, transparent)
    }

    val activity = LocalContext.current as? ComponentActivity
    DisposableEffect(style) {
        activity?.enableEdgeToEdge(
            statusBarStyle = style,
            navigationBarStyle = style
        )
        onDispose { }
    }
}

@Composable
internal fun PresentationRootView(context: ComposeContext) {
    val colorScheme = if (isSystemInDarkTheme()) ColorScheme.dark else ColorScheme.light
    PresentationRoot(defaultColorScheme = colorScheme, context = context) { ctx ->
        SyncSystemBarsWithTheme()
        val contentContext = ctx.content()
        Box(modifier = ctx.modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            AppRootView().Compose(context = contentContext)
        }
    }
}
