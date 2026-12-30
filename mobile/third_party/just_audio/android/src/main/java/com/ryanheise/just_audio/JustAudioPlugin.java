package com.ryanheise.just_audio;

import android.content.Context;
import androidx.annotation.NonNull;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.embedding.engine.FlutterEngine.EngineLifecycleListener;
import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.MethodChannel.MethodCallHandler;
import io.flutter.plugin.common.MethodChannel.Result;

/**
 * JustAudioPlugin
 */
public class JustAudioPlugin implements FlutterPlugin {
    private MethodChannel channel, cacheChannel;
    private MainMethodCallHandler methodCallHandler;

    @Override
    public void onAttachedToEngine(@NonNull FlutterPluginBinding binding) {
        Context applicationContext = binding.getApplicationContext();
        BinaryMessenger messenger = binding.getBinaryMessenger();
        PlaybackTools.connect(new MethodChannel(messenger, "kiloguard/playback"));
        RouteGuard.load(applicationContext);
        RouteGuard.events = new MethodChannel(messenger, "kiloguard/protection");
        RouteGuard.events.setMethodCallHandler((call, result) -> {
            if(call.method.equals("devices")){
                result.success(RouteGuard.devices(applicationContext,(String)call.arguments));
            } else if (call.method.equals("configure")) {
                RouteGuard.configure(!Boolean.FALSE.equals(call.argument("safe")),
                    Boolean.TRUE.equals(call.argument("bluetooth")));
                result.success(null);
            } else result.notImplemented();
        });
        cacheChannel = new MethodChannel(messenger, "kiloguard/cache");
        cacheChannel.setMethodCallHandler((call, result) -> AudioCache.handle(applicationContext, call, result));
        methodCallHandler = new MainMethodCallHandler(applicationContext, messenger);

        channel = new MethodChannel(messenger, "com.ryanheise.just_audio.methods");
        channel.setMethodCallHandler(methodCallHandler);
        @SuppressWarnings("deprecation")
        FlutterEngine engine = binding.getFlutterEngine();
        engine.addEngineLifecycleListener(new EngineLifecycleListener() {
            @Override
            public void onPreEngineRestart() {
                methodCallHandler.dispose();
            }

            @Override
            public void onEngineWillDestroy() {
            }
        });
    }

    @Override
    public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
        methodCallHandler.dispose();
        methodCallHandler = null;

        PlaybackTools.close();
        RouteGuard.events.setMethodCallHandler(null);
        RouteGuard.events = null;
        cacheChannel.setMethodCallHandler(null);
        channel.setMethodCallHandler(null);
    }
}
