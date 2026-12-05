package com.abdo.telegram_backup

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SourcesChannel.NAME)
        channel.setMethodCallHandler(SourcesChannel(applicationContext))
        // Lets the notification's stop button reach the Dart side.
        UploadService.channel = channel
    }
}
