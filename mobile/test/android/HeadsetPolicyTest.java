package com.ryanheise.just_audio;

import static android.media.AudioDeviceInfo.*;

public final class HeadsetPolicyTest {
    private static void check(boolean valid) {
        if (!valid) throw new AssertionError();
    }

    public static void main(String[] args) {
        for (int type : new int[]{TYPE_WIRED_HEADSET, TYPE_WIRED_HEADPHONES,
                TYPE_USB_HEADSET, TYPE_BLE_HEADSET}) {
            check(HeadsetPolicy.accepts(type, 7, 0, false));
            check(HeadsetPolicy.accepts(type, 7, 7, false));
            check(!HeadsetPolicy.accepts(type, 0, 0, false));
            check(!HeadsetPolicy.accepts(type, 9, 7, true));
        }
        for (int type : new int[]{TYPE_UNKNOWN, TYPE_BUILTIN_SPEAKER, TYPE_BUILTIN_EARPIECE,
                TYPE_BLE_SPEAKER, TYPE_HDMI, TYPE_USB_DEVICE, TYPE_LINE_ANALOG, TYPE_REMOTE_SUBMIX}) {
            check(!HeadsetPolicy.accepts(type, 7, 0, true));
            check(!HeadsetPolicy.accepts(type, 7, 7, true));
        }
        check(!HeadsetPolicy.accepts(TYPE_BLUETOOTH_A2DP, 7, 0, false));
        check(HeadsetPolicy.accepts(TYPE_BLUETOOTH_A2DP, 7, 0, true));
        check(!HeadsetPolicy.accepts(TYPE_BLUETOOTH_A2DP, 9, 7, true));
        System.out.println("输出策略 35 项断言通过");
    }
}
