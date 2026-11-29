package android.provider;
public final class Settings {
    public static final class Global {
        public static int getInt(android.content.ContentResolver r, String name, int def) { return def; }
        public static boolean putInt(android.content.ContentResolver r, String name, int value) { return false; }
    }
}
