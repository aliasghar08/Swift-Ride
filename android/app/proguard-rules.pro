# ProGuard / R8 Optimization Rules for SwiftRide
# Fine-tuned for maximum DEX shrinking, obfuscation, and 100% Flutter engine stability

# 1. Flutter Engine, Embedding & Plugins (JNI & PlatformViews)
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }

# 2. SwiftRide Native Platform Entry Points (JNI & MethodChannels)
-keep class com.dartnexuslab.swiftride.** { *; }

# 3. AndroidX Startup, Room & WorkManager (Required by Google Mobile Ads / AdMob)
# Note: Do NOT use -repackageclasses because Room and WorkManager use reflection
# to look up generated *_Impl database classes by package and class name.
-keep class androidx.startup.** { *; }
-keep class * extends androidx.startup.Initializer { *; }

-keep class * extends androidx.room.RoomDatabase { *; }
-keep class androidx.room.** { *; }
-keep class **_Impl extends androidx.room.RoomDatabase {
    public <init>(...);
}
-dontwarn androidx.room.paging.**

-keep class androidx.work.** { *; }
-keep class androidx.work.impl.** { *; }
-keep class androidx.work.impl.WorkDatabase { *; }
-keep class androidx.work.impl.WorkDatabase_Impl {
    public <init>(...);
}
-keep class * extends androidx.work.Worker { *; }
-keep class * extends androidx.work.ListenableWorker { *; }
-keep class * extends androidx.work.InputMerger { *; }
-keep class androidx.work.WorkManagerInitializer { *; }

# 4. Google Mobile Ads (AdMob), UMP Consent SDK & Mediation Adapters
-keep class com.google.android.gms.ads.** { *; }
-keep class com.google.ads.** { *; }
-keep class com.google.ads.mediation.** { *; }
-keep class com.google.android.ump.** { *; }
-dontwarn com.google.android.gms.ads.**
-dontwarn com.google.android.gms.internal.ads.**
-dontwarn com.google.android.ump.**

# 4b. Bundled Mediation Adapter SDKs (Meta, InMobi, Liftoff/Vungle, Mintegral, Pangle, Moloco, AppLovin)
-keep class com.facebook.ads.** { *; }
-dontwarn com.facebook.ads.**
-keep class com.inmobi.** { *; }
-dontwarn com.inmobi.**
-keep class com.vungle.** { *; }
-dontwarn com.vungle.**
-keep class com.mbridge.** { *; }
-dontwarn com.mbridge.**
-keep class com.bytedance.sdk.** { *; }
-dontwarn com.bytedance.sdk.**
-keep class com.moloco.** { *; }
-dontwarn com.moloco.**
-keep class com.applovin.** { *; }
-dontwarn com.applovin.**

# 5. Google Play Core / Deferred Components & Play Integrity
-dontwarn com.google.android.play.core.**
-keep class com.google.android.play.core.integrity.** { *; }

# 6. AndroidX Credential Manager, Google ID, Firebase Auth & App Check
-keep class androidx.credentials.** { *; }
-keep class com.google.android.libraries.identity.googleid.** { *; }
-keep class com.google.firebase.auth.** { *; }
-keep class com.google.firebase.appcheck.** { *; }

# 7. Reflection & Crashlytics Line Numbers
-keepattributes *Annotation*
-keepattributes SourceFile,LineNumberTable
-keepattributes Signature
-keepattributes InnerClasses
-keepattributes EnclosingMethod




