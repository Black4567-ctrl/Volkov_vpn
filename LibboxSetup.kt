package com.volkov.volkov_vpn

import android.content.Context
import android.os.Build
import io.nekohasekai.libbox.Libbox
import io.nekohasekai.libbox.SetupOptions
import java.io.File

object LibboxSetup {
    private var ready = false

    fun logFile(context: Context): File =
        File(context.applicationContext.filesDir, "core/sing-box.log")

    @Synchronized
    fun ensure(context: Context) {
        if (ready) return
        val app = context.applicationContext
        val working = File(app.filesDir, "core").apply { mkdirs() }
        val temp = app.cacheDir.apply { mkdirs() }
        val sdk = Build.VERSION.SDK_INT
        Libbox.setup(
            SetupOptions().also {
                it.basePath = app.filesDir.path
                it.workingPath = working.path
                it.tempPath = temp.path
                // Обход ошибки стека Go на части версий Android (golang/go#68760).
                it.fixAndroidStack = sdk in 24..25 || sdk >= 28
                it.logMaxLines = 2000
                it.debug = false
            },
        )
        ready = true
    }
}
