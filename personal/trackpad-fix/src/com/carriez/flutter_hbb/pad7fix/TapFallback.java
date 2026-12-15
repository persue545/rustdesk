package com.carriez.flutter_hbb.pad7fix;

/** One candidate per device, owned by the Android UI thread. */
final class TapFallback {
    static final int WAIT_MS = 55;
    interface Candidate { void finish(boolean emit); }
    private Candidate pending;
    private int pendingButton;
    boolean preferSecondary() { return pending != null && pendingButton == 2; }
    private long lastMouseUp = -1;
    private boolean mouseHeld;

    boolean overlapsMouse(long fingerDown) {
        return mouseHeld || lastMouseUp >= fingerDown;
    }
    void mouseDown() { mouseHeld = true; finish(false); }
    void mouseUp(long when) { mouseHeld = false; lastMouseUp = when; }
    void schedule(Candidate candidate, int button) { finish(true); pending = candidate; pendingButton = button; }
    void timeout(Candidate candidate) { if (pending == candidate) finish(true); }
    void finish(boolean emit) {
        Candidate candidate = pending;
        pending = null;
        if (candidate != null) candidate.finish(emit);
    }
}
