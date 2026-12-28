# Neo Automation ADB helper R8 rules
# app_process entry point must keep its static main.
-keep class com.neo_automation.adbhelper.Main {
    public static void main(java.lang.String[]);
}
# Keep all helper classes: reflection / hidden API paths are easier to debug this way.
-keep class com.neo_automation.adbhelper.** { *; }
-keep class kotlin.Metadata { *; }
-dontwarn org.jetbrains.annotations.**
-dontwarn java.lang.invoke.**
-dontwarn kotlin.**
-dontwarn kotlinx.**
