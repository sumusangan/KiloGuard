package com.ryanheise.just_audio;

import android.content.*;
import android.media.*;
import android.os.*;
import android.util.Log;
import androidx.media3.exoplayer.DefaultRenderersFactory;
import androidx.media3.exoplayer.audio.AudioSink;
import androidx.media3.exoplayer.audio.DefaultAudioSink;
import androidx.media3.exoplayer.audio.ForwardingAudioSink;
import io.flutter.plugin.common.MethodChannel;

// 应用只使用一个播放器。系统音量和路由始终由用户控制。
final class RouteGuard {
    static MethodChannel events;
    static volatile boolean safe = true;
    static volatile boolean bluetooth;
    static RouteGuard active;
    final SoundPanel panel = new SoundPanel();
    private final Context context;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final Runnable pause;
    private volatile AudioTrack track;
    private volatile boolean armed, closed;
    private volatile float requested = 1f;
    private int approvedId;
    private long deadline;

    private static final java.util.Set<String> trusted=new java.util.HashSet<>();
    static void load(Context c){
        trusted.clear();
        trusted.addAll(c.getSharedPreferences("privacy",0).getStringSet("audio",java.util.Collections.emptySet()));
    }
    private static String identity(AudioDeviceInfo d){
        if(Build.VERSION.SDK_INT<28 || d==null)return "";
        String a=d.getAddress();
        if(!a.matches("(?i)([0-9a-f]{2}:){5}[0-9a-f]{2}")||a.equals("02:00:00:00:00:00")||a.equals("00:00:00:00:00:00"))return "";
        return java.util.UUID.nameUUIDFromBytes(a.getBytes(java.nio.charset.StandardCharsets.UTF_8)).toString();
    }
    static java.util.Map<String,Boolean> devices(Context c,String toggle){
        java.util.Map<String,Boolean> list=new java.util.LinkedHashMap<>();
        for(AudioDeviceInfo d:c.getSystemService(AudioManager.class).getDevices(AudioManager.GET_DEVICES_OUTPUTS)){
            if(d.getType()!=AudioDeviceInfo.TYPE_BLUETOOTH_A2DP&&d.getType()!=AudioDeviceInfo.TYPE_BLE_HEADSET)continue;
            String id=identity(d);
            if(!id.isEmpty())list.put(id,trusted.contains(id));
        }
        if(toggle!=null){
            if(active!=null)active.block();
            if(toggle.equals("clear"))trusted.clear();
            else if(list.containsKey(toggle)&&!trusted.remove(toggle))trusted.add(toggle);
            c.getSharedPreferences("privacy",0).edit().putStringSet("audio",new java.util.HashSet<>(trusted)).apply();
        }
        return list;
    }
    static void configure(boolean enabled, boolean allowBluetooth) {
        if (active != null) active.disarm();
        safe = enabled;
        bluetooth = allowBluetooth;
    }

    private final AudioRouting.OnRoutingChangedListener listener = source -> {
        if (source == track && armed && safe) inspect();
    };
    private final BroadcastReceiver noisy = new BroadcastReceiver() {
        @Override public void onReceive(Context c, Intent i) {
            if (AudioManager.ACTION_AUDIO_BECOMING_NOISY.equals(i.getAction())) block();
        }
    };
    private final AudioDeviceCallback devices = new AudioDeviceCallback() {
        @Override public void onAudioDevicesRemoved(AudioDeviceInfo[] removed) {
            for (AudioDeviceInfo d : removed) {
                if (d.getId() == approvedId && approvedId != 0) block();
            }
        }
    };

    RouteGuard(Context app, Runnable pause) {
        context = app;
        this.pause = pause;
        active = this;
        IntentFilter filter = new IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY);
        if (Build.VERSION.SDK_INT >= 33) app.registerReceiver(noisy, filter, Context.RECEIVER_NOT_EXPORTED);
        else app.registerReceiver(noisy, filter);
        app.getSystemService(AudioManager.class).registerAudioDeviceCallback(devices, main);
    }

    private volatile boolean mutedStream;

    boolean mediaMuted() {
        return !safe && context.getSystemService(AudioManager.class)
                .isStreamMute(AudioManager.STREAM_MUSIC);
    }

    void prepareClock() {
        mutedStream = mediaMuted();
    }

    void checkUnmute() {
        if (mutedStream && !mediaMuted()) mutedStream = false;
    }

    boolean silent() { return requested == 0f || mutedStream; }

    DefaultRenderersFactory renderers() {
        return new DefaultRenderersFactory(context) {
            @Override protected AudioSink buildAudioSink(Context c, boolean floats, boolean params) {
                DefaultAudioSink sink = new DefaultAudioSink.Builder(c)
                    .setAudioProcessors(new androidx.media3.common.audio.AudioProcessor[]{
                        new androidx.media3.exoplayer.audio.TeeAudioProcessor(panel)})
                    .setEnableFloatOutput(false).setEnableAudioTrackPlaybackParams(params)
                    .setAudioTrackProvider((config, attributes, session) -> {
                        AudioTrack next = DefaultAudioSink.AudioTrackProvider.DEFAULT
                            .getAudioTrack(config, attributes, session);
                        next.setVolume(0f);
                        AudioTrack old = track;
                        track = next;
                        main.post(() -> attach(old, next));
                        return next;
                    }).build();
                // 新建、切歌和重新缓冲时底层默认静音，实际增益只由 inspect 放行。
                sink.setVolume(0f);
                return new MutedSink(new ForwardingAudioSink(sink) {
                    @Override public void setVolume(float value) {
                        requested = value;
                        main.post(RouteGuard.this::inspect);
                    }
                    @Override public void play() {
                        super.play();
                        main.post(RouteGuard.this::inspect);
                    }
                    // 跳转会让 Media3 异步释放旧 AudioTrack。先断开引用，避免主线程再次访问它。
                    @Override public void flush() {
                        forgetTrack();
                        super.flush();
                    }
                    @Override public void reset() {
                        forgetTrack();
                        super.reset();
                    }
                    @Override public void release() {
                        forgetTrack();
                        super.release();
                    }
                    @Override public void pause() {
                        muteTrack();
                        super.pause();
                    }
                }, RouteGuard.this);
            }
        };
    }

    private synchronized void forgetTrack() {
        AudioTrack old = track;
        track = null;
        if (old != null) old.removeOnRoutingChangedListener(listener);
    }

    private synchronized void attach(AudioTrack old, AudioTrack next) {
        if (old != null) old.removeOnRoutingChangedListener(listener);
        if (closed || next != track) return;
        next.addOnRoutingChangedListener(listener, main);
        deadline = SystemClock.uptimeMillis() + 900;
        inspect();
    }

    private final Runnable poll = this::inspect;
    void arm() {
        if (track == null) prepareClock();
        armed = true;
        deadline = SystemClock.uptimeMillis() + 900;
        inspect();
    }

    private synchronized void inspect() {
        main.removeCallbacks(poll);
        AudioTrack out = track;
        if (closed || !armed || out == null || out.getState() != AudioTrack.STATE_INITIALIZED) return;
        if (out.getPlayState() != AudioTrack.PLAYSTATE_PLAYING) {
            muteTrack();
            deadline = SystemClock.uptimeMillis() + 900;
            main.postDelayed(poll, 100);
            return;
        }
        AudioDeviceInfo device;
        if (Build.VERSION.SDK_INT >= 36) {
            java.util.List<AudioDeviceInfo> routes = out.getRoutedDevices();
            device = routes.size() == 1 ? routes.get(0) : null;
        } else device = out.getRoutedDevice();
        if (safe && device == null && approvedId == 0 && SystemClock.uptimeMillis() < deadline) {
            muteTrack();
            main.postDelayed(poll, 40);
            return;
        }
        int id = device == null ? 0 : device.getId();
        int type = device == null ? 0 : device.getType();
        boolean radio=type==AudioDeviceInfo.TYPE_BLUETOOTH_A2DP||type==AudioDeviceInfo.TYPE_BLE_HEADSET;
        boolean listed=radio&&!trusted.isEmpty();
        boolean allowed=listed?trusted.contains(identity(device)):bluetooth;
        if (safe && ((listed&&!allowed)||!HeadsetPolicy.accepts(type, id, approvedId, allowed))) {
            block();
            return;
        }
        approvedId = id;
        if (out == track && armed) applyGain(out, requested);
        if (safe) main.postDelayed(poll, 250);
    }

    private synchronized void muteTrack() {
        AudioTrack out = track;
        if (out != null) applyGain(out, 0f);
    }

    private void applyGain(AudioTrack out, float gain) {
        if (out.getState() != AudioTrack.STATE_INITIALIZED) return;
        try {
            out.setVolume(gain);
        } catch (IllegalStateException released) {
            // 音频渲染器内部也可能在状态检查之后释放原生句柄。
            if (track == out) track = null;
            Log.w("KiloGuard","旧音轨已释放，等待新音轨重新验证输出");
        }
    }

    void disarm() {
        armed = false;
        mutedStream = false;
        muteTrack();
        approvedId = 0;
        main.removeCallbacks(poll);
    }

    private void block() {
        if (!armed || closed) return;
        disarm();
        pause.run();
        Log.i("KiloGuard", "已静音并暂停，输出设备不可用或变更");
        if (events != null) events.invokeMethod("blocked", null);
    }

    void close() {
        panel.session(0);
        closed = true;
        disarm();
        if (active == this) active = null;
        if (track != null) track.removeOnRoutingChangedListener(listener);
        context.unregisterReceiver(noisy);
        context.getSystemService(AudioManager.class).unregisterAudioDeviceCallback(devices);
    }
}
