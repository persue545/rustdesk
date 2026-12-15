package com.carriez.flutter_hbb.pad7fix;

import android.app.Activity;
import android.view.InputDevice;
import android.view.KeyEvent;
import java.util.HashSet;
import java.util.WeakHashMap;

/** Normalize only physical keyboard input while the remote view owns input. */
public final class SessionKeys {
    private static final WeakHashMap<Activity, HashSet<Integer>> heldLaunchers = new WeakHashMap<>();
    public static void reset(Activity activity) { heldLaunchers.remove(activity); }
    private static final WeakHashMap<Activity, Boolean> remoteFocus = new WeakHashMap<>();
    public static void setRemoteFocus(Activity activity, Boolean focused) {
        if (Boolean.TRUE.equals(focused)) remoteFocus.put(activity, true);
        else { remoteFocus.remove(activity); reset(activity); TrackpadBridge.onRemoteFocusLost(activity); }
    }
    static boolean active(Activity activity) {
        return activity.hasWindowFocus() && Boolean.TRUE.equals(remoteFocus.get(activity));
    }

    static int target(int code, int scan) {
        switch (code) {
            case KeyEvent.KEYCODE_ESCAPE:
            case KeyEvent.KEYCODE_BACK:
                return KeyEvent.KEYCODE_ESCAPE;
            case KeyEvent.KEYCODE_APP_SWITCH:
            case KeyEvent.KEYCODE_ALL_APPS:
            case KeyEvent.KEYCODE_HOME:
            case KeyEvent.KEYCODE_META_LEFT:
                return KeyEvent.KEYCODE_META_LEFT;
            case KeyEvent.KEYCODE_META_RIGHT:
                return KeyEvent.KEYCODE_META_RIGHT;
            case KeyEvent.KEYCODE_UNKNOWN:
                if (scan == 1) return KeyEvent.KEYCODE_ESCAPE;
                if (scan == 125) return KeyEvent.KEYCODE_META_LEFT;
                if (scan == 126) return KeyEvent.KEYCODE_META_RIGHT;
                break;
            default:
                break;
        }
        return 0;
    }

    static int scanFor(int code) {
        return code == KeyEvent.KEYCODE_ESCAPE ? 1 : code == KeyEvent.KEYCODE_META_RIGHT ? 126 : 125;
    }

    static boolean physical(KeyEvent e) {
        if (!e.isFromSource(InputDevice.SOURCE_KEYBOARD)
                || e.getAction() == KeyEvent.ACTION_MULTIPLE
                || (e.getFlags() & (KeyEvent.FLAG_VIRTUAL_HARD_KEY | KeyEvent.FLAG_SOFT_KEYBOARD)) != 0)
            return false;
        InputDevice device = e.getDevice();
        return device != null && !device.isVirtual()
                && device.getKeyboardType() == InputDevice.KEYBOARD_TYPE_ALPHABETIC;
    }
    static int boundTarget(int original, int scan, int win, int esc) {
        int id = InputSettings.identity(original, scan);
        if (id != 0 && id == win) return KeyEvent.KEYCODE_META_LEFT;
        if (id != 0 && id == esc) return KeyEvent.KEYCODE_ESCAPE;
        return target(original, scan);
    }
    public static KeyEvent normalize(Activity activity, KeyEvent e) {
        if (!active(activity) || !physical(e)) return e;
        int original = e.getKeyCode();
        android.content.SharedPreferences settings = InputSettings.prefs(activity);
        int key = boundTarget(original, e.getScanCode(), settings.getInt(InputSettings.WIN,0),
                settings.getInt(InputSettings.ESC,0));
        HashSet<Integer> held = heldLaunchers.get(activity);
        if (key == KeyEvent.KEYCODE_META_LEFT && original != key) {
            if (held == null) { held = new HashSet<>(); heldLaunchers.put(activity, held); }
            if (e.getAction() == KeyEvent.ACTION_DOWN) held.add(e.getDeviceId());
            else held.remove(e.getDeviceId());
        }
        int meta = e.getMetaState();
        if (held != null && held.contains(e.getDeviceId()))
            meta |= KeyEvent.META_META_ON | KeyEvent.META_META_LEFT_ON;
        int scan = key == 0 ? e.getScanCode() : scanFor(key);
        if (key == 0) key = original;
        if (key == original && scan == e.getScanCode() && meta == e.getMetaState()) return e;
        return new KeyEvent(e.getDownTime(), e.getEventTime(), e.getAction(), key,
                e.getRepeatCount(), meta, e.getDeviceId(), scan, e.getFlags(), e.getSource());
    }
}
