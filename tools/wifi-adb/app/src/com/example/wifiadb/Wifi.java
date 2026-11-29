package com.example.wifiadb;

import android.content.Context;
import android.provider.Settings;

/** Reads/writes Settings.Global adb_wifi_enabled ("Wireless debugging"). */
final class Wifi {
    static final String KEY = "adb_wifi_enabled";

    static boolean isOn(Context c) {
        return Settings.Global.getInt(c.getContentResolver(), KEY, 0) == 1;
    }

    /** state: on, off, toggle or status. Returns "on"/"off", or "error: ..." */
    static String apply(Context c, String state) {
        if (state == null) state = "toggle";
        boolean want;
        switch (state) {
            case "on": case "1": want = true; break;
            case "off": case "0": want = false; break;
            case "toggle": want = !isOn(c); break;
            case "status": return isOn(c) ? "on" : "off";
            default: return "error: unknown state '" + state + "' (on|off|toggle|status)";
        }
        try {
            Settings.Global.putInt(c.getContentResolver(), KEY, want ? 1 : 0);
        } catch (SecurityException e) {
            return "error: no WRITE_SECURE_SETTINGS; run: adb shell pm grant "
                    + c.getPackageName() + " android.permission.WRITE_SECURE_SETTINGS";
        }
        return want ? "on" : "off";
    }
}
