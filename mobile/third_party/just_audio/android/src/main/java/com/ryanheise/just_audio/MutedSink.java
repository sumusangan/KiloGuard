package com.ryanheise.just_audio;

import androidx.media3.common.PlaybackParameters;
import androidx.media3.common.util.Clock;
import androidx.media3.exoplayer.StandaloneMediaClock;
import androidx.media3.exoplayer.audio.AudioSink;
import androidx.media3.exoplayer.audio.ForwardingAudioSink;
import java.nio.ByteBuffer;

// 按解码时间戳消费静音数据，避免系统回收长期输出静音的 AudioTrack。
final class MutedSink extends ForwardingAudioSink {
    private final StandaloneMediaClock clock = new StandaloneMediaClock(Clock.DEFAULT);
    private final RouteGuard guard;
    private boolean muted, playing, ended, pendingWrite;
    private boolean firstBuffer = true;
    private long lastUs;

    MutedSink(AudioSink sink, RouteGuard guard) {
        super(sink);
        this.guard = guard;
    }

    @Override public boolean handleBuffer(ByteBuffer data, long timeUs, int count)
            throws AudioSink.InitializationException, AudioSink.WriteException {
        // 预缓冲可能早于播放请求，首帧就选择输出端，避免创建会停滞的静音音轨。
        if (firstBuffer) {
            firstBuffer = false;
            guard.prepareClock();
        }
        // 已交给底层的缓冲必须由同一输出端写完。
        if (!pendingWrite && !RouteGuard.safe && guard.silent()) {
            if (!muted) {
                super.flush();
                muted = true;
                ended = false;
                clock.resetPosition(timeUs);
                clock.setPlaybackParameters(super.getPlaybackParameters());
                if (playing) clock.start();
            }
            // 发生缓冲等待后从新数据重新计时，不补跑等待期间的时间。
            if (clock.getPositionUs() - timeUs > 100000) clock.resetPosition(timeUs);
            if (timeUs > clock.getPositionUs() + 20000) return false;
            lastUs = timeUs;
            data.position(data.limit());
            return true;
        }
        if (muted) {
            if (timeUs > clock.getPositionUs() + 20000) return false;
            clearClock();
            if (playing) super.play();
        }
        pendingWrite = !super.handleBuffer(data, timeUs, count);
        return !pendingWrite;
    }

    @Override public void play() {
        playing = true;
        if (muted) clock.start();
        else super.play();
    }

    @Override public void pause() {
        playing = false;
        clock.stop();
        super.pause();
    }

    @Override public long getCurrentPositionUs(boolean sourceEnded) {
        return muted ? Math.min(clock.getPositionUs(), lastUs) : super.getCurrentPositionUs(sourceEnded);
    }

    @Override public void setPlaybackParameters(PlaybackParameters params) {
        super.setPlaybackParameters(params);
        clock.setPlaybackParameters(params);
    }

    @Override public PlaybackParameters getPlaybackParameters() {
        return muted ? clock.getPlaybackParameters() : super.getPlaybackParameters();
    }

    @Override public void playToEndOfStream() throws AudioSink.WriteException {
        if (muted) ended = true;
        else super.playToEndOfStream();
    }

    @Override public boolean hasPendingData() {
        return muted ? clock.getPositionUs() < lastUs : super.hasPendingData();
    }

    @Override public boolean isEnded() {
        return muted ? ended && !hasPendingData() : super.isEnded();
    }

    private void clearClock() {
        clock.stop();
        muted = ended = pendingWrite = false;
    }

    @Override public void flush() {
        firstBuffer = true;
        clearClock();
        super.flush();
    }

    @Override public void reset() {
        firstBuffer = true;
        clearClock();
        playing = false;
        super.reset();
    }
}
