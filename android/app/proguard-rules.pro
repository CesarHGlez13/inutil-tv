# Reglas R8/ProGuard para InútilTV (CameraX + MLKit Barcode + MobileScanner)
-keep class com.google.mlkit.** { *; }
-keep class com.google.android.libraries.barhopper.** { *; }
-keep class androidx.camera.** { *; }
-keep class dev.steenbakker.mobile_scanner.** { *; }
-dontwarn com.google.mlkit.**
-dontwarn androidx.camera.**

# Cronet HTTP/3 (QUIC sobre UDP 443) para TunnelVpnService
-keep class org.chromium.net.** { *; }
-dontwarn org.chromium.net.**

# Motor nativo Nintendo Switch JNI embebido (libyuzu-android.so)
-keep class org.yuzu.yuzu_emu.** { *; }
-keepclassmembers class org.yuzu.yuzu_emu.** { *; }
-keep class kotlin.Pair { *; }
-keepclassmembers class kotlin.Pair { *; }
-dontwarn org.yuzu.yuzu_emu.**

# Motor nativo Xbox 360 JNI embebido (Xendroid+ libe.so + ProcessorInfo)
-keep class xendroid.** { *; }
-keepclassmembers class xendroid.** { *; }
-dontwarn xendroid.**

# Motor nativo Xbox clásico JNI embebido (hakuX libhakuxcore.so + SDL3 shim)
-keep class com.rfandango.haku_x.** { *; }
-keepclassmembers class com.rfandango.haku_x.** { *; }
-dontwarn com.rfandango.haku_x.**
