# shared_preferences_android 2.5 uses Pigeon JNI bindings with literal JVM
# descriptors. @Keep on its registrars alone does not retain parameter class
# names: R8 renamed kotlin.coroutines.Continuation, causing getAll() lookup to
# fail in a signed release while iOS/debug builds continued to work.
-keep,includedescriptorclasses class io.flutter.plugins.sharedpreferences.** { *; }

# package:jni's Kotlin bridge looks these classes/members up by name in Dart.
-keep,includedescriptorclasses interface kotlin.coroutines.Continuation { *; }
-keep class kotlin.coroutines.intrinsics.** { *; }
-keep class kotlin.Unit { *; }
-keep class kotlin.Result { *; }
-keep class kotlin.Result$Failure { *; }
-keep class kotlin.jvm.internal.DefaultConstructorMarker { *; }
