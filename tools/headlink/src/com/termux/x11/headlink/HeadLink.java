package com.termux.x11.headlink;

import android.app.Activity;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.os.Build;
import android.util.Log;
import android.view.View;

import java.lang.reflect.Method;
import java.net.DatagramPacket;
import java.net.DatagramSocket;
import java.net.InetAddress;
import java.nio.charset.StandardCharsets;

/**
 * Head link for Meta Quest (Horizon OS): sends where your head is, relative to the
 * Termux:X11 panel, to a localhost UDP port so X programs (Desk Jazzy) can look at you.
 *
 * Off until asked:  am broadcast -a com.termux.x11.HEADLINK -p com.termux.x11 --ez on true [--ei port 47811]
 * Packets (~30/s):  "HEAD x_px y_px dist_m m_per_px"   x/y = head projected on the panel, in panel
 *                   pixels from its top-left; dist = metres in front of the panel.
 *                   "STAT text" every 2 s.
 *
 * Head pose: an OpenXR session with a hidden GLES context (native/headtrack.c), read in the
 * STATIONARY reference space.
 * Panel pose + physical size: horizonos VolumetricWindowManager.getWindowInfo (reflection).
 * Window poses are in Horizon's own RAW space, which only sometimes coincides with stationary
 * (2026-11-27 it was ~1.8 m and 131 deg off). RawSpace measures that transform live from the head
 * seen in both spaces and maps the panel into stationary. --ez rawfix false turns that off.
 */
public final class HeadLink {
    static final String TAG = "HeadLink";
    static final String ACTION = "com.termux.x11.HEADLINK";

    static volatile Activity act;
    static volatile boolean on, libs;
    static volatile int port = 47811;
    static boolean registered, libTried;
    static Thread thread;
    static volatile String stat = "off";
    static final RawSpace raw = new RawSpace();
    static volatile boolean rawFix = true;

    private HeadLink() {}

    /** Called from MainActivity.onCreate (patched in). Cheap: only registers the receiver. */
    public static void attach(Activity a) {
        try {
            act = a;
            if (!registered) {
                registered = true;
                IntentFilter f = new IntentFilter(ACTION);
                Context app = a.getApplicationContext();
                if (Build.VERSION.SDK_INT >= 33) app.registerReceiver(RECEIVER, f, Context.RECEIVER_EXPORTED);
                else app.registerReceiver(RECEIVER, f);
            }
            if (on) start();                 // activity recreated: rebuild the session for it
        } catch (Throwable t) {
            Log.w(TAG, "attach failed", t);
        }
    }

    static final BroadcastReceiver RECEIVER = new BroadcastReceiver() {
        @Override public void onReceive(Context c, Intent in) {
            port = in.getIntExtra("port", port);
            if (in.hasExtra("rawfix")) { rawFix = in.getBooleanExtra("rawfix", true); Log.i(TAG, "RAWSPACE fix " + rawFix + " " + raw.info()); return; }
            if (in.getBooleanExtra("on", true)) { on = true; start(); }
            else { on = false; stop(); }
        }
    };

    static synchronized void start() {
        Activity a = act;
        if (a == null) return;
        if (!libTried) {
            libTried = true;
            try {
                System.loadLibrary("openxr_loader");
                System.loadLibrary("headlink");
                libs = true;
            } catch (Throwable t) {
                stat = "native libs missing: " + t;
                Log.w(TAG, stat);
            }
        }
        if (!libs) return;
        int r = nativeStart(a);
        Log.i(TAG, "start=" + r + " " + nativeStatus());
        if (thread == null || !thread.isAlive()) {
            thread = new Thread(HeadLink::loop, "HeadLink");
            thread.setDaemon(true);
            thread.start();
        }
    }

    static synchronized void stop() {
        if (libs) nativeStop();
        stat = "off";
    }

    // --- window pose via reflection (horizonos framework) -----------------------------
    static Object vwm, tok;
    static Activity tokFor;
    static Method mInfo, mPose, mBounds, mPos, mOri, mW, mH;
    static final Method[] mP = new Method[3], mQ = new Method[4];

    static boolean window(Activity a, float[] p7, float[] wh) {
        try {
            if (tokFor != a) {
                Class<?> c = Class.forName("horizonos.app.volumetricwindow.VolumetricWindowManager");
                vwm = a.getSystemService(c);
                tok = Class.forName("horizonos.view.WindowExt")
                        .getMethod("getVolumetricWindowToken", android.view.Window.class).invoke(null, a.getWindow());
                mInfo = c.getMethod("getWindowInfo", tok.getClass());
                mPose = null;
                tokFor = a;
            }
            Object info = mInfo.invoke(vwm, tok);
            if (info == null) return false;
            if (mPose == null) {
                mPose = info.getClass().getMethod("getPose");
                mBounds = info.getClass().getMethod("getBounds");
                Object pose = mPose.invoke(info);
                mPos = pose.getClass().getMethod("getPosition");
                mOri = pose.getClass().getMethod("getOrientation");
                String[] n = {"getX", "getY", "getZ", "getW"};
                Object pos = mPos.invoke(pose), ori = mOri.invoke(pose);
                for (int k = 0; k < 3; k++) mP[k] = pos.getClass().getMethod(n[k]);
                for (int k = 0; k < 4; k++) mQ[k] = ori.getClass().getMethod(n[k]);
                Object ext = mBounds.invoke(info);
                mW = ext.getClass().getMethod("getWidth");
                mH = ext.getClass().getMethod("getHeight");
            }
            Object pose = mPose.invoke(info), pos = mPos.invoke(pose), ori = mOri.invoke(pose);
            for (int k = 0; k < 3; k++) p7[k] = (Float) mP[k].invoke(pos);
            for (int k = 0; k < 4; k++) p7[3 + k] = (Float) mQ[k].invoke(ori);
            Object ext = mBounds.invoke(info);
            wh[0] = (Float) mW.invoke(ext);
            wh[1] = (Float) mH.invoke(ext);
            return wh[0] > 0.11f;            // 0.1 x 0.1 = placeholder before it's placed
        } catch (Throwable t) {
            tokFor = null;
            stat = "window info failed: " + t;
            return false;
        }
    }

    /** v rotated by quaternion q (qx qy qz qw at q[o..o+3]). */
    static void qrot(float[] q, int o, float x, float y, float z, float[] out) {
        float qx = q[o], qy = q[o + 1], qz = q[o + 2], qw = q[o + 3];
        float tx = 2 * (qy * z - qz * y), ty = 2 * (qz * x - qx * z), tz = 2 * (qx * y - qy * x);
        out[0] = x + qw * tx + (qy * tz - qz * ty);
        out[1] = y + qw * ty + (qz * tx - qx * tz);
        out[2] = z + qw * tz + (qx * ty - qy * tx);
    }

    static void loop() {
        float[] head = new float[28], win = new float[7], wh = new float[2];
        float[] R = new float[3], U = new float[3], N = new float[3];
        boolean haveWin = false;
        long nextWin = 0, nextStat = 0, nextRaw = 0, sent = 0;
        int rawJumps = 0;
        boolean rawLogged = false;
        try (DatagramSocket sock = new DatagramSocket()) {
            InetAddress lo = InetAddress.getByName("127.0.0.1");
            while (true) {
                Activity a = act;
                if (!on || a == null) { Thread.sleep(250); continue; }
                long now = android.os.SystemClock.uptimeMillis();
                if (now >= nextRaw) {                    // RAW (window) space vs stationary (head)
                    nextRaw = now + 250;
                    if (raw.init()) {
                        raw.sample();
                        if (raw.valid && !rawLogged) { rawLogged = true; Log.i(TAG, "RAWSPACE first " + raw.info()); }
                        if (raw.jumps != rawJumps) { rawJumps = raw.jumps; Log.i(TAG, "RAWSPACE re-anchored " + raw.info()); }
                    } else if (!rawLogged) { rawLogged = true; Log.i(TAG, "RAWSPACE unavailable: " + raw.why); nextRaw = Long.MAX_VALUE; }
                }
                if (now >= nextWin) {                    // the panel only moves when dragged
                    nextWin = now + 100;
                    haveWin = window(a, win, wh);
                    if (haveWin) {
                        if (rawFix) raw.toStationary(win);   // nativePoseAt and the loop both prefer stationary, else stage
                        qrot(win, 3, 1, 0, 0, R); qrot(win, 3, 0, 1, 0, U); qrot(win, 3, 0, 0, 1, N);
                    }
                }
                int f = nativeGetPose(head);
                int o;
                if ((f & 192) == 192) o = 21;            // stationary (what window poses use)
                else if ((f & 12) == 12) o = 7;          // stage fallback
                else o = -1;
                View dv = a.getWindow().getDecorView();
                int pw = dv.getWidth();
                String msg = null;
                if (haveWin && o >= 0 && pw > 0) {
                    float px = head[o + 4] - win[0], py = head[o + 5] - win[1], pz = head[o + 6] - win[2];
                    float x = px * R[0] + py * R[1] + pz * R[2];
                    float y = px * U[0] + py * U[1] + pz * U[2];
                    float z = px * N[0] + py * N[1] + pz * N[2];
                    float mpp = wh[0] / pw;
                    float hx = pw / 2f + x / mpp, hy = dv.getHeight() / 2f - y / mpp;
                    msg = String.format(java.util.Locale.ROOT, "HEAD %.1f %.1f %.4f %.7f", hx, hy, z, mpp);
                    sent++;
                }
                if (now >= nextStat) {
                    nextStat = now + 2000;
                    stat = String.format(java.util.Locale.ROOT, "%s | win %s %.3fx%.3f m | space %s | sent %d | %s | %s%s",
                            on ? "on" : "off", haveWin ? "ok" : "none", wh[0], wh[1],
                            o == 21 ? "stationary" : o == 7 ? "stage" : "none", sent, nativeStatus(),
                            rawFix ? "" : "[fix OFF] ", raw.info());
                    byte[] b = ("STAT " + stat).getBytes(StandardCharsets.UTF_8);
                    sock.send(new DatagramPacket(b, b.length, lo, port));
                }
                if (msg != null) {
                    byte[] b = msg.getBytes(StandardCharsets.UTF_8);
                    sock.send(new DatagramPacket(b, b.length, lo, port));
                }
                Thread.sleep(33);
            }
        } catch (Throwable t) {
            stat = "loop died: " + t;
            Log.w(TAG, stat, t);
        }
    }

    static native int nativeStart(Activity a);
    static native void nativeStop();
    static native int nativeGetPose(float[] out28);
    static native String nativeStatus();
    static native String nativeExtensions();
    static native int nativePoseAt(long monotonicNs, float[] out7);
}
