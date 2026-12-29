# BUG-12：安卓 11 及以下录完、开始合成时闪退（NoClassDefFoundError: android/media/metrics/LogSessionId）。
# Media3 本身没写错；是打正式包时 R8 把 DefaultAssetLoaderFactory、ExoPlayerAssetLoader.Factory 等
# 和别的类合并，字段变成 Object，读的时候多出一条 check-cast LogSessionId（安卓 12 才有的类）。
# 这里不让 R8 合并、改写 Media3 的类；没用到的照样删、名字照样混淆（安装包大约大 0.26 MB）。
# 只管出问题的那两个类也行，但以后升级库、改代码，R8 换一种合法，别的类又可能出同样的问题。
-keep,allowshrinking,allowobfuscation class androidx.media3.** { *; }
