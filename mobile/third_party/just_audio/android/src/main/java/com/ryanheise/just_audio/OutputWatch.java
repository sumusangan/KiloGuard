package com.ryanheise.just_audio;

// 只统计连续可播放的样本。主线程延迟一次或暂时缺数据都不能触发跳转。
final class OutputWatch {
    private long since, position, sampled, lastRecovery = -60000;
    private int index = -1, repeats;

    void reset() {
        index = -1;
        repeats = 0;
    }

    boolean stalled(long now, int item, long pos, long buffered, boolean running) {
        if (!running || buffered <= pos + 1) {
            reset();
            return false;
        }
        if (index != item || position != pos || now - sampled > 1000) {
            index = item;
            position = pos;
            since = now;
            repeats = 0;
        } else {
            repeats++;
        }
        sampled = now;
        return repeats >= 2 && now - since >= 400 && now - lastRecovery >= 60000;
    }

    boolean recover(long now, boolean muted) {
        if (!muted && now - since < 1500) return false;
        lastRecovery = now;
        reset();
        return true;
    }

    int interval() {
        if (sampled - lastRecovery < 60000) return 500;
        return repeats == 0 ? 250 : 150;
    }
}
