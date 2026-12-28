package com.neo_automation.adbhelper.third

import android.annotation.SuppressLint
import android.content.Context
import android.content.ContextWrapper
import android.content.pm.PackageManager

@SuppressLint("PrivateApi", "DiscouragedPrivateApi")
class FakeContext private constructor(base: Context?) : ContextWrapper(base) {
    override fun getPackageName(): String = PACKAGE_NAME

    override fun getApplicationContext(): Context = this

    override fun createPackageContext(packageName: String, flags: Int): Context = this

    override fun getPackageManager(): PackageManager {
        val pm = Workarounds.context()?.packageManager
        if (pm == null) throw IllegalStateException("system PackageManager unavailable")
        return pm
    }

    override fun getSystemService(name: String): Any? {
        val direct = try {
            super.getSystemService(name)
        } catch (_: Throwable) {
            null
        }
        return direct ?: Workarounds.context()?.getSystemService(name)
    }

    companion object {
        const val PACKAGE_NAME = "com.android.shell"
        private val instance by lazy { FakeContext(Workarounds.context()) }
        fun get(): FakeContext = instance
    }
}
