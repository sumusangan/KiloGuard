package com.ryanheise.just_audio;

import android.media.audiofx.Equalizer;
import androidx.media3.common.C;
import androidx.media3.exoplayer.audio.TeeAudioProcessor;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.ArrayList;
import java.util.Arrays;

// 仅保留最近 6 秒的解码峰值，不存储原始采样。
final class SoundPanel implements TeeAudioProcessor.AudioBufferSink {
    private final int[] peaks = new int[120];
    private int cursor, samples, width, peak;
    private Equalizer eq;
    private int session;

    @Override public synchronized void flush(int rate, int channels, int encoding) {
        Arrays.fill(peaks,0);
        cursor = samples = peak = 0;
        width = encoding == C.ENCODING_PCM_16BIT ? rate * channels / 20 : 0;
    }

    @Override public synchronized void handleBuffer(ByteBuffer buffer) {
        if (width <= 0) return;
        buffer.order(ByteOrder.LITTLE_ENDIAN);
        while (buffer.remaining() >= 2) {
            peak = Math.max(peak,Math.abs((int)buffer.getShort()));
            if (++samples >= width) {
                peaks[cursor] = peak;
                cursor = (cursor+1)%peaks.length;
                samples = peak = 0;
            }
        }
    }

    synchronized int[] wave() {
        int[] copy = new int[peaks.length];
        for (int i=0;i<copy.length;i++) copy[i]=peaks[(cursor+i)%copy.length];
        return copy;
    }

    void session(int id) {
        if (session == id) return;
        if (eq != null) eq.release();
        eq = null;
        session = id;
    }

    void handle(MethodCall call, MethodChannel.Result result) {
        if (call.method.equals("wave")) { result.success(wave());return; }
        if (!call.method.equals("equalizer")) { result.notImplemented();return; }
        if (session <= 0) { result.error("session","请先载入音轨",null);return; }
        try {
            if (eq == null) eq = new Equalizer(0,session);
            Boolean enabled = call.argument("enabled");
            if (enabled != null && eq.setEnabled(enabled) != 0) {
                result.error("eq","无法切换均衡器",null);return;
            }
            Integer band = call.argument("band");
            if (band != null) {
                Number gain = call.argument("gain");
                eq.setBandLevel(band.shortValue(),gain.shortValue());
            }
            Integer preset = call.argument("preset");
            if (preset != null) {
                if (preset >= 0) eq.usePreset(preset.shortValue());
                else for (short i=0;i<eq.getNumberOfBands();i++) eq.setBandLevel(i,(short)0);
            }
            short[] range=eq.getBandLevelRange();
            ArrayList<Object> bands=new ArrayList<>();
            for (short i=0;i<eq.getNumberOfBands();i++)
                bands.add(Arrays.asList(eq.getCenterFreq(i)/1000,(int)eq.getBandLevel(i)));
            ArrayList<String> presets=new ArrayList<>();
            for (short i=0;i<eq.getNumberOfPresets();i++) presets.add(eq.getPresetName(i));
            result.success(Arrays.asList(eq.getEnabled(),(int)range[0],(int)range[1],bands,presets));
        } catch (RuntimeException e) {
            result.error("eq","当前设备或音频会话不支持此均衡器操作",null);
        }
    }
}
