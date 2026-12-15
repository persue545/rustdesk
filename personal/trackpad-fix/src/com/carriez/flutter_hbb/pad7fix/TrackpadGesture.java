package com.carriez.flutter_hbb.pad7fix;

/** Pure Java gesture state; Android-specific event routing lives in TrackpadBridge. */
public final class TrackpadGesture {
    public static final class Scroll {
        public final int horizontal, vertical;
        Scroll(int horizontal, int vertical) {
            this.horizontal = horizontal;
            this.vertical = vertical;
        }
    }
    private final float step, tapSlop;
    private boolean active, scrolled, canTap;
    private int axis, pointers;
    private long started;
    private boolean claimedPrimary;
    private float lastX, lastY, startX, startY, accX, accY, maxTravel;

    public TrackpadGesture(float density) {
        float scale = Math.max(0.5f, density);
        step = 16f * scale;
        tapSlop = 8f * scale;
    }

    public boolean active() { return active; }

    public void begin(float x, float y, int count, int buttons, long time) {
        cancel();
        active = true;
        lastX = startX = x;
        lastY = startY = y;
        started = time;
        pointers = Math.max(1, count);
        // A primary claim can be either a short tap or a scrolling stream.
        claimedPrimary = buttons == 1;
        canTap = buttons == 0;
    }

    public void rebase(float x, float y, int count) {
        if (!active) return;
        startX += x - lastX;
        startY += y - lastY;
        lastX = x;
        lastY = y;
        pointers = Math.max(pointers, count);
    }

    private void trackTravel(float x, float y) {
        maxTravel = Math.max(maxTravel, Math.abs(x - startX) + Math.abs(y - startY));
    }

    public Scroll move(float x, float y) {
        if (!active) return new Scroll(0, 0);
        accX += x - lastX;
        accY += y - lastY;
        lastX = x;
        lastY = y;
        trackTravel(x, y);
        if (axis == 0) {
            if (Math.abs(accY) >= step && Math.abs(accY) >= Math.abs(accX)) axis = 2;
            else if (Math.abs(accX) >= step) axis = 1;
        }
        int h = 0, v = 0;
        if (axis == 2) {
            int raw = (int)(accY / step);
            accY -= raw * step;
            accX = 0;
            v = Math.max(-5, Math.min(5, raw));
        } else if (axis == 1) {
            int raw = (int)(accX / step);
            accX -= raw * step;
            accY = 0;
            h = -Math.max(-5, Math.min(5, raw));
        }
        if (h != 0 || v != 0) scrolled = true;
        return new Scroll(h, v);
    }

    /** Returns 0, BUTTON_PRIMARY (1), or BUTTON_SECONDARY (2). */
    public int finish(float x, float y, long time) {
        return finish(x, y, time, false);
    }

    boolean twoFingerContact() {
        return active && pointers == 2 && !scrolled && maxTravel <= tapSlop;
    }

    boolean needsMouseConfirmation() { return claimedPrimary && pointers <= 2; }

    public int finish(float x, float y, long time, boolean recoverClaimedTap) {
        if (!active) return 0;
        trackTravel(x, y);
        int button = (canTap || (recoverClaimedTap && needsMouseConfirmation())) && !scrolled && maxTravel <= tapSlop
                && time >= started && time - started <= 300
                ? (pointers >= 2 ? 2 : 1) : 0;
        cancel();
        return button;
    }

    public void cancel() {
        active = scrolled = canTap = claimedPrimary = false;
        axis = pointers = 0;
        accX = accY = maxTravel = 0;
    }
}
