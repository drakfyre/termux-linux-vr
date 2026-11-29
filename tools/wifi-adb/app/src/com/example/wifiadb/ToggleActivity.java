package com.example.wifiadb;

import android.app.Activity;
import android.os.Bundle;
import android.widget.Toast;

public class ToggleActivity extends Activity {
    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        String r = Wifi.apply(this, "toggle");
        Toast.makeText(this, r.startsWith("error") ? r : "Wireless debugging " + r,
                Toast.LENGTH_LONG).show();
        finish();
    }
}
