package com.carriez.flutter_hbb.pad7fix;

import android.app.Activity;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.content.Intent;
import android.content.ActivityNotFoundException;
import android.content.Context;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;

/** Opt-in foreground recovery. A different VPN must never be displaced. */
public final class VpnRecovery {
    private static final Handler handler=new Handler(Looper.getMainLooper());
    private static Runnable pending;
    private static long retryAfter;
    public static void focus(final Activity activity, boolean focused) {
        if (pending!=null) { handler.removeCallbacks(pending); pending=null; }
        if (!focused || !InputSettings.prefs(activity).getBoolean(InputSettings.VPN,false)) return;
        pending=new Runnable() {
            @Override public void run() {
                if (!activity.hasWindowFocus() || pending!=this) return;
                handler.postDelayed(this,10000);
                if (SystemClock.elapsedRealtime()<retryAfter) return;
                try {
                    requestIfOffline(activity);
                } catch (SecurityException ex) {
                    android.util.Log.w("RemoteInput","VPN connect action unavailable");
                }
            }
        };
        handler.postDelayed(pending,3000);
    }

    private static void requestIfOffline(Activity activity) {
        ConnectivityManager cm=(ConnectivityManager)activity.getSystemService(Context.CONNECTIVITY_SERVICE);
        if (cm == null) return;
        boolean internet=false;
        for (Network n:cm.getAllNetworks()) {
            NetworkCapabilities caps=cm.getNetworkCapabilities(n);
            if (caps==null) continue;
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) return;
            internet |= caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET);
        }
        if (!internet) return;
        retryAfter=SystemClock.elapsedRealtime()+60000;
        String pkg="com.tailscale.ipn";
        Intent connect=new Intent(pkg+".CONNECT_VPN").setPackage(pkg);
        try {
            activity.startActivity(connect);
        } catch (ActivityNotFoundException ex) {
            activity.sendBroadcast(connect.setClassName(pkg,pkg+".IPNReceiver"));
        }
    }
}
