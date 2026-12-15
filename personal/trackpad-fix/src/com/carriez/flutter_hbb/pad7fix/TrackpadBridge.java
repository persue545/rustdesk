package com.carriez.flutter_hbb.pad7fix;

import android.app.Activity;
import android.os.Build;
import android.os.SystemClock;
import android.util.Log;
import android.view.InputDevice;
import android.view.MotionEvent;
import java.util.HashMap;
import java.util.Map;
import java.util.WeakHashMap;

/**
 * Normalize finger-reported trackpad events and route two-finger screen scrolling.
 *
 * SOURCE_MOUSE + TOOL_TYPE_FINGER hovers must reach Flutter as mouse events.
 * Finger touch streams from that source are synthetic scrolling, not screen
 * touches or physical button drags. The screen, stylus, physical mouse, and
 * classified gestures are handled separately.
 *
 * Based on the observed event contracts in upstream RustDesk PRs #15650 and
 * #17321.
 */
public final class TrackpadBridge {
    public interface WheelSink { void remoteWheel(int ticks, boolean horizontal); }

    private static final WeakHashMap<Activity, Map<Integer, State>> STATES = new WeakHashMap<>();

    private static final class State {
        final TrackpadGesture gesture;
        final TapFallback taps = new TapFallback();
        final ScreenScroll screen;
        final TrackpadGesture swipe;
        boolean classified, secondaryMouseHeld;
        float swipeX, swipeY;
        float cursorX = Float.NaN, cursorY = Float.NaN;
        boolean reported;
        State(float density) {
            gesture = new TrackpadGesture(density);
            screen = new ScreenScroll(density);
            swipe = new TrackpadGesture(density);
        }
    }

    private static State state(Activity activity, int device) {
        Map<Integer, State> perDevice = STATES.get(activity);
        if (perDevice == null) {
            perDevice = new HashMap<>();
            STATES.put(activity, perDevice);
        }
        State result = perDevice.get(device);
        if (result == null) {
            result = new State(activity.getResources().getDisplayMetrics().density);
            perDevice.put(device, result);
        }
        return result;
    }

    public static void reset(Activity activity) {
        Map<Integer, State> devices = STATES.remove(activity);
        if (devices != null) for (State s : devices.values()) s.taps.finish(false);
    }

    static void onRemoteFocusLost(Activity activity) {
        Map<Integer, State> devices = STATES.get(activity);
        if (devices == null) return;
        for (State s : devices.values()) {
            s.taps.finish(false);
            s.screen.disable();
        }
    }

    static boolean pointerSource(int source) {
        return (source & InputDevice.SOURCE_MOUSE) == InputDevice.SOURCE_MOUSE
                && (source & InputDevice.SOURCE_TOUCHSCREEN) != InputDevice.SOURCE_TOUCHSCREEN;
    }

    static boolean shouldRewrite(int source, int toolType, int classification) {
        return pointerSource(source) && toolType == MotionEvent.TOOL_TYPE_FINGER && classification == 0;
    }

    private static boolean trackpad(MotionEvent event) {
        int classification = Build.VERSION.SDK_INT >= 29 ? event.getClassification() : 0;
        return event.getPointerCount() > 0
                && shouldRewrite(event.getSource(), event.getToolType(0), classification);
    }

    private static void report(State state, MotionEvent event) {
        if (!state.reported) {
            state.reported = true;
            Log.i("Pad7TrackpadFix", "Compatibility enabled for finger-type mouse source; device=" + event.getDeviceId());
        }
    }

    /** -1 means unchanged; 0/1 is a handled Android dispatch return value. */
    public static int onGeneric(Activity activity, MotionEvent event) {
        if (event == null) return -1;
        int swipe = classifiedSwipe(activity, event);
        if (swipe >= 0) return swipe;
        if (!pointerSource(event.getSource())) return -1;
        int action = event.getActionMasked();
        if (action != MotionEvent.ACTION_HOVER_ENTER && action != MotionEvent.ACTION_HOVER_MOVE
                && action != MotionEvent.ACTION_HOVER_EXIT && action != MotionEvent.ACTION_SCROLL) return -1;
        State s = state(activity, event.getDeviceId());
        if (action == MotionEvent.ACTION_SCROLL && SessionKeys.active(activity)
                && InputSettings.prefs(activity).getBoolean(InputSettings.INVERT, true)) {
            MotionEvent reversed = asMouse(event, -1);
            try { return activity.getWindow().superDispatchGenericMotionEvent(reversed) ? 1 : 0; }
            finally { reversed.recycle(); }
        }
        if (action != MotionEvent.ACTION_SCROLL && (s.classified || s.gesture.active())
                && SessionKeys.active(activity)) return 1;
        if (!trackpad(event)) {
            if (event.getToolType(0) == MotionEvent.TOOL_TYPE_MOUSE) {
                s.cursorX = event.getX();
                s.cursorY = event.getY();
            }
            return -1;
        }
        report(s, event);
        // Xiaomi emits hovers alongside the synthetic two-finger drag. Freeze
        // the pointer during scrolling rather than moving its remote anchor.
        // ENTER/EXIT can also be interleaved with that touch stream; they must
        // not terminate its latch before the actual UP/CANCEL arrives.
        if (s.gesture.active()) return 1;
        s.cursorX = event.getX();
        s.cursorY = event.getY();
        MotionEvent mouse = asMouse(event, 1);
        try { return activity.dispatchGenericMotionEvent(mouse) ? 1 : 0; }
        finally { mouse.recycle(); }
    }

    public static int onTouch(Activity activity, MotionEvent event) {
        if (event != null && event.isFromSource(InputDevice.SOURCE_TOUCHSCREEN))
            return screenScroll(activity, event);
        if (event == null) return -1;
        int swipe = classifiedSwipe(activity, event);
        if (swipe >= 0) return swipe;
        if (!pointerSource(event.getSource())) return -1;
        State s = state(activity, event.getDeviceId());
        int action = event.getActionMasked();
        if (action == MotionEvent.ACTION_CANCEL && s.gesture.active() && !s.secondaryMouseHeld) {
            s.gesture.cancel();
            return 1;
        }
        if (!trackpad(event)) {
            if (event.getPointerCount() > 0 && event.getToolType(0) == MotionEvent.TOOL_TYPE_MOUSE) {
                if (action == MotionEvent.ACTION_DOWN) {
                    s.secondaryMouseHeld = SessionKeys.active(activity)
                            && event.getButtonState() == MotionEvent.BUTTON_PRIMARY
                            && (s.gesture.twoFingerContact() || s.taps.preferSecondary());
                    s.taps.mouseDown();
                    s.gesture.cancel();
                } else if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL) {
                    s.taps.mouseUp(event.getEventTime());
                }
                s.cursorX = event.getX();
                s.cursorY = event.getY();
                if (s.secondaryMouseHeld) {
                    if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL)
                        s.secondaryMouseHeld = false;
                    int buttons = event.getButtonState();
                    if ((buttons & MotionEvent.BUTTON_PRIMARY) != 0)
                        buttons = (buttons & ~MotionEvent.BUTTON_PRIMARY) | MotionEvent.BUTTON_SECONDARY;
                    MotionEvent mapped = asMouse(event, 1, buttons);
                    try { return activity.getWindow().superDispatchTouchEvent(mapped) ? 1 : 0; }
                    finally { mapped.recycle(); }
                }
            }
            return -1;
        }
        report(s, event);
        float[] focus = focus(event, action == MotionEvent.ACTION_POINTER_UP ? event.getActionIndex() : -1);
        switch (action) {
            case MotionEvent.ACTION_DOWN:
                s.taps.finish(true);
                s.gesture.begin(focus[0], focus[1], event.getPointerCount(), event.getButtonState(), event.getEventTime());
                break;
            case MotionEvent.ACTION_POINTER_DOWN:
            case MotionEvent.ACTION_POINTER_UP:
                s.gesture.rebase(focus[0], focus[1], event.getPointerCount());
                break;
            case MotionEvent.ACTION_MOVE:
                TrackpadGesture.Scroll scroll = s.gesture.move(focus[0], focus[1]);
                if (scroll.horizontal != 0 || scroll.vertical != 0) {
                    int count = Math.max(Math.abs(scroll.horizontal), Math.abs(scroll.vertical));
                    for (int i = 0; i < count; i++) {
                        sendScroll(activity, event, s, Integer.signum(scroll.horizontal), Integer.signum(scroll.vertical));
                    }
                }
                break;
            case MotionEvent.ACTION_UP:
                boolean claimed = s.gesture.needsMouseConfirmation();
                boolean recover = SessionKeys.active(activity) && !s.taps.overlapsMouse(event.getDownTime());
                int button = s.gesture.finish(focus[0], focus[1], event.getEventTime(), recover);
                if (button != 0 && (claimed || (button == MotionEvent.BUTTON_SECONDARY && recover)))
                    deferTap(activity, event, s, button);
                else if (button != 0) sendClick(activity, event, s, button);
                break;
            case MotionEvent.ACTION_CANCEL:
                s.gesture.cancel();
                break;
            default:
                return -1;
        }
        // Do not leak synthetic DOWN/MOVE/UP to Flutter's touchscreen drag
        // recognizer. Real physical clicks have tool MOUSE and took the path above.
        return 1;
    }

    private static int classifiedSwipe(Activity activity, MotionEvent e) {
        if (Build.VERSION.SDK_INT < 34 || !SessionKeys.active(activity)
                || !(pointerSource(e.getSource()) || e.isFromSource(InputDevice.SOURCE_TOUCHPAD)))
            return -1;
        State s = state(activity, e.getDeviceId());
        int action = e.getActionMasked();
        if (action == MotionEvent.ACTION_DOWN) { s.classified = false; s.swipeX = s.swipeY = 0; s.swipe.cancel(); }
        if (e.getClassification() == MotionEvent.CLASSIFICATION_PINCH
                && InputSettings.prefs(activity).getBoolean(InputSettings.ONLY, true)
                && action != MotionEvent.ACTION_UP && action != MotionEvent.ACTION_CANCEL) {
            if (!s.classified) cancelLocalGesture(activity, e);
            s.classified = true;
            return 1;
        }
        if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL) {
            if (!s.classified) return -1;
            s.classified = false;
            s.swipeX = s.swipeY = 0; s.swipe.cancel();
            s.gesture.cancel();
            return 1;
        }
        if (e.getClassification() != MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE
                || action != MotionEvent.ACTION_MOVE) return -1;
        float dx = e.getAxisValue(MotionEvent.AXIS_GESTURE_SCROLL_X_DISTANCE);
        float dy = e.getAxisValue(MotionEvent.AXIS_GESTURE_SCROLL_Y_DISTANCE);
        if (dx == 0 && dy == 0 && !s.classified) return -1;
        if (!s.classified) {
            cancelLocalGesture(activity, e);
            s.gesture.cancel();
            s.classified = true;
        }
        if (!s.swipe.active()) s.swipe.begin(0, 0, 2, 0, e.getEventTime());
        s.swipeX += dx;
        s.swipeY += dy;
        TrackpadGesture.Scroll scroll = s.swipe.move(s.swipeX, s.swipeY);
        sendScroll(activity, e, s, scroll.horizontal, scroll.vertical);
        return 1;
    }

    private static void cancelLocalGesture(Activity activity, MotionEvent e) {
        MotionEvent cancel = MotionEvent.obtain(e);
        cancel.setAction(MotionEvent.ACTION_CANCEL);
        try { activity.getWindow().superDispatchTouchEvent(cancel); }
        finally { cancel.recycle(); }
    }

    // Flutter owns the first finger until a pair takes over. After cancelling
    // Flutter once, consume the stream through UP, even between two strokes.
    static final class ScreenScroll {
        enum Route { PASS, CANCEL_FLUTTER, CONSUME, SCROLL }
        final TrackpadGesture wheel;
        private boolean eligible, consumed;

        ScreenScroll(float density) { wheel = new TrackpadGesture(density); }

        void disable() {
            eligible = false;
            wheel.cancel();
        }

        Route route(int action, boolean enabled, boolean pair, float x, float y, long time) {
            if (action == MotionEvent.ACTION_DOWN) {
                wheel.cancel();
                eligible = enabled;
                consumed = false;
                return Route.PASS;
            }
            Route fallback = consumed ? Route.CONSUME : Route.PASS;
            if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL) {
                disable();
                consumed = false;
                return fallback;
            }
            if (!enabled) disable();
            if (!eligible) return fallback;
            if (!pair || action == MotionEvent.ACTION_POINTER_UP) {
                wheel.cancel();
            } else if (action == MotionEvent.ACTION_POINTER_DOWN) {
                // A finger may lift and land again while the other stays down.
                wheel.begin(x, y, 2, 0, time);
                if (!consumed) {
                    consumed = true;
                    return Route.CANCEL_FLUTTER;
                }
            } else if (action == MotionEvent.ACTION_MOVE && wheel.active()) {
                return Route.SCROLL;
            }
            return fallback;
        }
    }

    private static int screenScroll(Activity activity, MotionEvent e) {
        ScreenScroll screen = state(activity, e.getDeviceId()).screen;
        int action = e.getActionMasked();
        boolean enabled = SessionKeys.active(activity) && (action != MotionEvent.ACTION_DOWN
                || !InputSettings.prefs(activity).getBoolean(InputSettings.CANVAS, false));
        boolean pair = e.getPointerCount() == 2
                && e.getToolType(0) == MotionEvent.TOOL_TYPE_FINGER
                && e.getToolType(1) == MotionEvent.TOOL_TYPE_FINGER;
        float x = pair ? (e.getX(0) + e.getX(1)) * .5f : 0;
        float y = pair ? (e.getY(0) + e.getY(1)) * .5f : 0;
        switch (screen.route(action, enabled, pair, x, y, e.getEventTime())) {
            case PASS:
                return -1;
            case CANCEL_FLUTTER:
                cancelLocalGesture(activity, e);
                break;
            case SCROLL:
                TrackpadGesture.Scroll scroll = screen.wheel.move(x, y);
                if (scroll.horizontal != 0) {
                    // Moving both fingers right brings earlier columns into view.
                    ((WheelSink) activity).remoteWheel(-scroll.horizontal, true);
                } else if (scroll.vertical != 0) {
                    int sign = screenWheelSign(scroll.vertical, InputSettings.screenInverted(activity));
                    ((WheelSink) activity).remoteWheel(sign * Math.abs(scroll.vertical), false);
                }
                break;
            case CONSUME:
                break;
        }
        return 1;
    }

    static int screenWheelSign(int ticks, boolean inverted) {
        return Integer.signum(ticks) * (inverted ? -1 : 1);
    }

    private static float[] focus(MotionEvent event, int skip) {
        float x = 0, y = 0;
        int count = 0;
        for (int i = 0; i < event.getPointerCount(); i++) {
            if (i == skip) continue;
            x += event.getX(i); y += event.getY(i); count++;
        }
        return count == 0 ? new float[]{event.getX(), event.getY()} : new float[]{x / count, y / count};
    }

    private static MotionEvent asMouse(MotionEvent event, int verticalDirection) {
        return asMouse(event, verticalDirection, event.getButtonState());
    }

    private static MotionEvent asMouse(MotionEvent event, int verticalDirection, int buttons) {
        int n = event.getPointerCount();
        MotionEvent.PointerProperties[] properties = new MotionEvent.PointerProperties[n];
        MotionEvent.PointerCoords[] coordinates = new MotionEvent.PointerCoords[n];
        for (int i = 0; i < n; i++) {
            properties[i] = new MotionEvent.PointerProperties();
            event.getPointerProperties(i, properties[i]);
            if (properties[i].toolType == MotionEvent.TOOL_TYPE_FINGER) properties[i].toolType = MotionEvent.TOOL_TYPE_MOUSE;
            coordinates[i] = new MotionEvent.PointerCoords();
            event.getPointerCoords(i, coordinates[i]);
            if (verticalDirection < 0) coordinates[i].setAxisValue(MotionEvent.AXIS_VSCROLL,
                    -coordinates[i].getAxisValue(MotionEvent.AXIS_VSCROLL));
        }
        return MotionEvent.obtain(event.getDownTime(), event.getEventTime(), event.getAction(), n,
                properties, coordinates, event.getMetaState(), buttons, event.getXPrecision(),
                event.getYPrecision(), event.getDeviceId(), event.getEdgeFlags(), event.getSource(), event.getFlags());
    }

    private static MotionEvent synthetic(MotionEvent source, State state, int action, int button, float h, float v) {
        MotionEvent.PointerProperties properties = new MotionEvent.PointerProperties();
        properties.id = 0;
        properties.toolType = MotionEvent.TOOL_TYPE_MOUSE;
        MotionEvent.PointerCoords coordinates = new MotionEvent.PointerCoords();
        coordinates.x = Float.isNaN(state.cursorX) ? source.getX() : state.cursorX;
        coordinates.y = Float.isNaN(state.cursorY) ? source.getY() : state.cursorY;
        coordinates.pressure = button == 0 ? 0f : 1f;
        coordinates.setAxisValue(MotionEvent.AXIS_HSCROLL, h);
        coordinates.setAxisValue(MotionEvent.AXIS_VSCROLL, v);
        return MotionEvent.obtain(source.getDownTime(), SystemClock.uptimeMillis(), action, 1,
                new MotionEvent.PointerProperties[]{properties}, new MotionEvent.PointerCoords[]{coordinates},
                source.getMetaState(), button, 1f, 1f, source.getDeviceId(), 0, InputDevice.SOURCE_MOUSE, 0);
    }

    private static void sendScroll(Activity activity, MotionEvent source, State state, float h, float v) {
        if (h == 0 && v == 0) return;
        if (SessionKeys.active(activity)) {
            if (h != 0) {
                ((WheelSink) activity).remoteWheel((int) h, true);
                return;
            }
            boolean invert = InputSettings.prefs(activity).getBoolean(InputSettings.INVERT, true);
            ((WheelSink) activity).remoteWheel((int) (invert ? -v : v), false);
            return;
        }
        MotionEvent scroll = synthetic(source, state, MotionEvent.ACTION_SCROLL, 0, h, v);
        try { activity.dispatchGenericMotionEvent(scroll); }
        finally { scroll.recycle(); }
    }

    private static void deferTap(Activity activity, MotionEvent event, State state, int button) {
        // Freeze the cursor and event timestamps at lift-off. A companion
        // mouse DOWN takes precedence if the device also reports one.
        MotionEvent down = synthetic(event, state, MotionEvent.ACTION_DOWN, button, 0, 0);
        MotionEvent up = synthetic(event, state, MotionEvent.ACTION_UP, 0, 0, 0);
        TapFallback.Candidate candidate = emit -> {
            try {
                if (emit && SessionKeys.active(activity)) {
                    activity.getWindow().superDispatchTouchEvent(down);
                    activity.getWindow().superDispatchTouchEvent(up);
                }
            } finally { down.recycle(); up.recycle(); }
        };
        state.taps.schedule(candidate, button);
        activity.getWindow().getDecorView().postDelayed(() -> state.taps.timeout(candidate), TapFallback.WAIT_MS);
    }

    private static void sendClick(Activity activity, MotionEvent source, State state, int button) {
        MotionEvent down = synthetic(source, state, MotionEvent.ACTION_DOWN, button, 0f, 0f);
        MotionEvent up = synthetic(source, state, MotionEvent.ACTION_UP, 0, 0f, 0f);
        try { activity.dispatchTouchEvent(down); activity.dispatchTouchEvent(up); }
        finally { down.recycle(); up.recycle(); }
    }
}
