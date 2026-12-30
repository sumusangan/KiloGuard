package com.ryanheise.just_audio;

import java.nio.ByteBuffer;
import java.nio.ByteOrder;

public final class SoundPanelTest {
    public static void main(String[] args) {
        SoundPanel panel = new SoundPanel();
        panel.flush(8000, 1, 2);
        ByteBuffer samples = ByteBuffer.allocate(800).order(ByteOrder.LITTLE_ENDIAN);
        samples.putShort(0, Short.MIN_VALUE);
        panel.handleBuffer(samples);
        if (panel.wave()[119] != 32768) throw new AssertionError();
        samples.putShort(0, (short)0);
        samples.rewind();
        panel.handleBuffer(samples);
        if (panel.wave()[118] != 32768 || panel.wave()[119] != 0) throw new AssertionError();
        panel.flush(48000, 2, 2);
        for (int value : panel.wave()) if (value != 0) throw new AssertionError();
    }
}
