package com.neo_automation.adbhelper.third

import android.annotation.SuppressLint
import android.app.Application
import android.app.Instrumentation
import android.content.Context
import android.content.pm.ApplicationInfo
import android.os.Build

/**
 * 在 app_process 中构造一个最小可用的 Android 运行时上下文。
 * 思路参考 scrcpy 的 Workarounds（Apache-2.0），全部用 Kotlin 实现。
 */
@SuppressLint("PrivateApi", "SoonBlockedPrivateApi", "DiscouragedPrivateApi")
object Workarounds {
    private const val TAG = "neo_automation_helper"

    private var activityThreadClass: Class<*>? = null
    private var activityThread: Any? = null
    private var systemContext: Context? = null

    fun apply() {
        disableHiddenApiEnforcement()
        try {
            val cls = Class.forName("android.app.ActivityThread")
            val ctor = cls.getDeclaredConstructor()
            ctor.isAccessible = true
            val thread = ctor.newInstance()
            cls.getDeclaredField("sCurrentActivityThread").apply {
                isAccessible = true
                set(null, thread)
            }
            cls.getDeclaredField("mSystemThread").apply {
                isAccessible = true
                setBoolean(thread, true)
            }
            activityThreadClass = cls
            activityThread = thread

            // Android 12 起 DisplayManagerGlobal 会读取 ConfigurationController；
            // 必须早于 fillAppContext() 与 getSystemContext()。
            if (Build.VERSION.SDK_INT >= 31) {
                fillConfigurationController(cls, thread)
            }
            // 部分 ONYX 设备填 AppBindData 会破坏显示/镜像，和 scrcpy 保持一致跳过。
            if (!Build.BRAND.equals("ONYX", ignoreCase = true)) {
                fillAppInfo(cls, thread)
            }
            // FakeContext 的单例在 fillAppContext() 中创建，base 必须是系统 context。
            systemContext = getSystemContext(cls, thread)
            fillAppContext(cls, thread)
            if (systemContext == null) systemContext = getSystemContext(cls, thread)
        } catch (t: Throwable) {
            logWarn("Workarounds init failed: ${t.javaClass.simpleName}: ${t.message}")
            throw IllegalStateException("cannot initialize app_process runtime", t)
        }
    }

    fun context(): Context? = systemContext

    private fun disableHiddenApiEnforcement() {
        try {
            val vmRuntimeClass = Class.forName("dalvik.system.VMRuntime")
            val runtime = vmRuntimeClass.getDeclaredMethod("getRuntime").invoke(null)
            val setExemptions = vmRuntimeClass.getDeclaredMethod(
                "setHiddenApiExemptions",
                Array<String>::class.java,
            )
            setExemptions.invoke(runtime, arrayOf("L"))
            logInfo("hidden api exemptions applied")
        } catch (t: Throwable) {
            logWarn("hidden api exemption failed: ${t.message}")
        }
    }

    private fun fillAppInfo(cls: Class<*>, thread: Any) {
        try {
            val bindCls = Class.forName("android.app.ActivityThread\$AppBindData")
            val bind = bindCls.getDeclaredConstructor().apply { isAccessible = true }.newInstance()
            val info = ApplicationInfo()
            info.packageName = FakeContext.PACKAGE_NAME
            bindCls.getDeclaredField("appInfo").apply {
                isAccessible = true
                set(bind, info)
            }
            cls.getDeclaredField("mBoundApplication").apply {
                isAccessible = true
                set(thread, bind)
            }
        } catch (t: Throwable) {
            logWarn("fillAppInfo failed: ${t.message}")
        }
    }

    private fun fillAppContext(cls: Class<*>, thread: Any) {
        try {
            val app = Instrumentation.newApplication(Application::class.java, FakeContext.get())
            cls.getDeclaredField("mInitialApplication").apply {
                isAccessible = true
                set(thread, app)
            }
        } catch (t: Throwable) {
            logWarn("fillAppContext failed: ${t.message}")
        }
    }

    private fun fillConfigurationController(cls: Class<*>, thread: Any) {
        try {
            val ccCls = Class.forName("android.app.ConfigurationController")
            val internalCls = Class.forName("android.app.ActivityThreadInternal")
            val cc = ccCls.getDeclaredConstructor(internalCls).apply { isAccessible = true }.newInstance(thread)
            cls.getDeclaredField("mConfigurationController").apply {
                isAccessible = true
                set(thread, cc)
            }
        } catch (_: Throwable) {
            // Android 12 以下没有这个字段，失败不影响显示服务。
        }
    }

    private fun getSystemContext(cls: Class<*>, thread: Any): Context? {
        return try {
            @Suppress("UNCHECKED_CAST")
            (cls.getDeclaredMethod("getSystemContext").apply { isAccessible = true }.invoke(thread) as? Context)
        } catch (t: Throwable) {
            logWarn("getSystemContext failed: ${t.message}")
            null
        }
    }

    internal fun logInfo(message: String) {
        android.util.Log.i(TAG, message)
        System.out.println("I $TAG: $message")
    }

    internal fun logWarn(message: String) {
        android.util.Log.w(TAG, message)
        System.err.println("W $TAG: $message")
    }
}
