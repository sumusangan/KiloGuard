package com.ryanheise.just_audio;

import android.media.AudioDeviceInfo;

final class HeadsetPolicy {
    static boolean accepts(int type, int id, int previousId, boolean bluetooth) {
        if (id <= 0 || (previousId != 0 && previousId != id)) return false;
        switch (type) {
            case AudioDeviceInfo.TYPE_WIRED_HEADSET:
            case AudioDeviceInfo.TYPE_WIRED_HEADPHONES:
            case AudioDeviceInfo.TYPE_USB_HEADSET:
            case AudioDeviceInfo.TYPE_BLE_HEADSET:
                return true;
            case AudioDeviceInfo.TYPE_BLUETOOTH_A2DP:
                // A2DP 也可能是音箱，只允许用户在本次会话明确确认。
                return bluetooth;
            default:
                return false;
        }
    }
}
