Compile-time stand-ins for the few Android classes the app uses, so it builds without
the Android SDK (javac only needs the signatures; the real classes come from the device
at run time). The dex built against these is byte-identical to one built against the
SDK's android.jar. If you add code that uses more Android APIs, add their signatures here.
