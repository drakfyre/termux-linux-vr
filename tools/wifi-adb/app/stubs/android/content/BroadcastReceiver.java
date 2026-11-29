package android.content;
public abstract class BroadcastReceiver {
    public abstract void onReceive(Context c, Intent i);
    public final void setResultCode(int code) {}
    public final void setResultData(String data) {}
}
