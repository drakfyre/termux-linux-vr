package com.example.wifiadb;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

public class SetReceiver extends BroadcastReceiver {
    @Override public void onReceive(Context c, Intent i) {
        String r = Wifi.apply(c, i.getStringExtra("state"));
        setResultCode(r.startsWith("error") ? 0 : 1);
        setResultData(r);
    }
}
