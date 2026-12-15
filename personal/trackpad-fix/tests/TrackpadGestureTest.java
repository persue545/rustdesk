package com.carriez.flutter_hbb.pad7fix;

import android.view.MotionEvent;
import com.carriez.flutter_hbb.pad7fix.TrackpadBridge.ScreenScroll;
import static com.carriez.flutter_hbb.pad7fix.TrackpadBridge.ScreenScroll.Route.*;

public final class TrackpadGestureTest {
    private static int assertions;
    private static void check(boolean condition, String name) {
        assertions++;
        if (!condition) throw new AssertionError(name);
    }
    private static void screenTransitions() {
        ScreenScroll screen = new ScreenScroll(1);
        check(screen.route(MotionEvent.ACTION_DOWN, true, false, 0, 0, 0) == PASS, "single finger reaches Flutter");
        check(screen.route(MotionEvent.ACTION_POINTER_DOWN, true, true, 0, 0, 50) == CANCEL_FLUTTER,
                "first pair cancels Flutter");
        check(screen.route(MotionEvent.ACTION_MOVE, true, true, 32, 0, 70) == SCROLL
                && screen.wheel.move(32, 0).horizontal == -2, "first horizontal stroke");
        check(screen.route(MotionEvent.ACTION_POINTER_UP, true, true, 32, 0, 90) == CONSUME,
                "one finger lifts after scroll");
        check(screen.route(MotionEvent.ACTION_MOVE, true, false, 0, 0, 110) == CONSUME,
                "remaining finger cannot drag the canvas");
        check(screen.route(MotionEvent.ACTION_POINTER_DOWN, true, true, 200, 90, 150) == CONSUME,
                "new pair does not cancel Flutter twice");
        check(screen.route(MotionEvent.ACTION_MOVE, true, true, 201, 122, 160) == SCROLL
                && screen.wheel.move(201, 122).vertical == 2, "new pair scrolls on a fresh axis");
        screen.disable();
        check(screen.route(MotionEvent.ACTION_MOVE, true, true, 202, 154, 170) == CONSUME,
                "focus regain does not resume a stale stroke");
        check(screen.route(MotionEvent.ACTION_UP, true, false, 0, 0, 190) == CONSUME,
                "drained release stays out of Flutter");
        screen.route(MotionEvent.ACTION_DOWN, false, false, 0, 0, 200);
        check(screen.route(MotionEvent.ACTION_POINTER_DOWN, true, true, 0, 0, 220) == PASS,
                "canvas mode is retained until release");
        check(screen.route(MotionEvent.ACTION_CANCEL, true, false, 0, 0, 230) == PASS,
                "Flutter receives cancellation of its own gesture");
        screen.route(MotionEvent.ACTION_DOWN, true, false, 0, 0, 250);
        check(screen.route(MotionEvent.ACTION_POINTER_DOWN, true, false, 0, 0, 270) == PASS,
                "stylus or extra pointer is not a two-finger gesture");
        check(screen.route(MotionEvent.ACTION_POINTER_DOWN, true, true, 0, 0, 300) == CANCEL_FLUTTER,
                "fresh session can reclaim a pair");
        check(screen.route(MotionEvent.ACTION_CANCEL, true, false, 0, 0, 310) == CONSUME
                && !screen.wheel.active(), "system cancellation ends wheel tracking");
    }

    public static void main(String[] args) {
        screenTransitions();
        TrackpadGesture g = new TrackpadGesture(1f);
        g.begin(100,100,1,1,1000);
        TrackpadGesture.Scroll s = g.move(103,132);
        check(s.vertical == 2 && s.horizontal == 0, "Xiaomi synthesized button drag becomes vertical scroll");
        check(g.finish(103,132,1100) == 0, "scroll does not synthesize a click");

        g.begin(0,0,1,1,1000);
        check(g.finish(0,0,1050) == 0, "Xiaomi button-claimed stream cannot duplicate physical clicks");
        g.begin(0,0,1,0,1000);
        check(g.finish(2,1,1100) == 1, "buttonless short tap maps to left click");
        g.begin(0,0,2,0,1000);
        check(g.finish(0,0,1100) == 2, "two-finger short tap maps to right click");
        g.begin(0,0,1,0,1000);
        check(g.finish(20,0,1100) == 0, "large final displacement is not a tap");
        g.begin(0,0,1,0,1000);
        check(g.finish(0,0,1400) == 0, "long press is not synthesized as click");

        g.begin(0,0,1,0,1000);
        g.rebase(150,150,2);
        s=g.move(150,150);
        check(s.horizontal == 0 && s.vertical == 0, "pointer count change causes no scroll jump");
        check(g.finish(150,150,1100) == 2, "rebased tap retains multi-finger identity");

        g.begin(0,0,1,1,1000);
        s=g.move(48,2);
        check(s.horizontal == -3 && s.vertical == 0, "horizontal natural scrolling");
        s=g.move(49,90);
        check(s.vertical == 0, "axis lock prevents perpendicular drift");

        g.begin(0,0,1,1,1000);
        s=g.move(0,100000);
        check(s.vertical == 5, "large stalled event is bounded");
        s=g.move(0,100000);
        check(s.vertical == 0, "bounded event leaves no delayed burst");
        g.cancel();
        check(!g.needsMouseConfirmation(), "cancel clears stale button claim");
        check(!g.active() && g.move(0,200000).vertical == 0, "cancel rejects orphan moves");
        check(g.finish(0,0,1200) == 0, "orphan release causes no click");

        g.begin(100,100,1,1,1000);
        check(g.finish(102,101,1080,true)==1, "recover short primary-claimed finger tap");
        g.begin(100,100,1,1,1000); g.move(100,140);
        check(g.finish(100,140,1120,true)==0, "recovery never clicks after scroll");
        g.begin(100,100,1,1,1000); g.rebase(100,100,2);
        check(g.twoFingerContact(), "two contacts can correct the companion primary press");
        check(g.finish(100,100,1100,true)==2, "primary-claimed two-finger tap becomes secondary");
        g.begin(0,0,2,1,1000); g.move(0,48);
        check(!g.twoFingerContact() && g.finish(0,48,1100,true)==0, "two-finger scroll cannot click");
        g.begin(100,100,1,1,1000);
        check(g.finish(100,100,1500,true)==0, "holding is not a tap");
        TapFallback taps = new TapFallback();
        int[] clicks={0};
        TapFallback.Candidate first = emit -> { if (emit) clicks[0]++; };
        TapFallback.Candidate second = emit -> { if (emit) clicks[0]++; };
        taps.schedule(first,1); taps.mouseDown(); taps.timeout(first);
        check(clicks[0]==0 && taps.overlapsMouse(1000), "native button supersedes pending tap");
        taps.mouseUp(1050);
        check(taps.overlapsMouse(1030) && !taps.overlapsMouse(1060), "only overlapping mouse stream vetoes next tap");
        taps.schedule(first,1); taps.finish(true); taps.schedule(second,1);
        taps.timeout(first); taps.timeout(second); taps.timeout(second);
        check(clicks[0]==2, "two taps survive stale timers");
        taps.schedule(first,1); taps.finish(false); taps.timeout(first);
        check(clicks[0]==2, "focus loss drops pending tap");

        taps.schedule(first,2);
        check(taps.preferSecondary(), "late companion primary uses pending secondary");
        taps.mouseDown(); taps.timeout(first);
        check(clicks[0]==2 && !taps.preferSecondary(), "companion click cancels synthetic duplicate");
        taps.mouseUp(1200);
        taps.schedule(first,2); taps.timeout(first);
        check(clicks[0]==3 && !taps.preferSecondary(), "standalone secondary tap delivered once");

        TrackpadGesture a = new TrackpadGesture(2f), b = new TrackpadGesture(2f);
        a.begin(0,0,1,1,1000); b.begin(0,0,1,0,1000);
        check(a.move(0,16).vertical == 0, "threshold scales with density");
        check(a.move(0,32).vertical == 1, "density-scaled accumulated wheel step");
        check(b.finish(0,0,1100) == 1, "devices maintain independent gestures");

        check(TrackpadBridge.shouldRewrite(0x2002,1,0), "finger-type mouse is recognized");
        check(!TrackpadBridge.shouldRewrite(0x1002,1,0), "touchscreen is excluded");
        check(!TrackpadBridge.shouldRewrite(0x2002,3,0), "physical mouse is excluded");
        check(!TrackpadBridge.shouldRewrite(0x4002,2,0), "stylus is excluded");
        check(!TrackpadBridge.shouldRewrite(0x3002,1,0), "mixed touchscreen sources are excluded");
        check(!TrackpadBridge.shouldRewrite(0x2002,1,3), "classified native touchpad gestures are excluded");
        TrackpadGesture screen = new TrackpadGesture(1);
        screen.begin(0,0,2,0,1000);
        check(screen.move(6,2).horizontal==0, "horizontal jitter ignored");
        check(screen.move(34,5).horizontal==-2, "two-finger horizontal");
        TrackpadGesture.Scroll drift=screen.move(34,55);
        check(drift.horizontal==0 && drift.vertical==0, "cross-axis drift cannot move wheel");
        check(screen.move(0,55).horizontal==2, "horizontal reversal");
        screen.cancel();
        check(SessionKeys.target(4,1)==111 && SessionKeys.scanFor(111)==1, "hardware back becomes physical escape");
        check(SessionKeys.target(187,0)==117 && SessionKeys.scanFor(117)==125, "task switch becomes left Win");
        check(SessionKeys.target(0,126)==118, "right Windows scan code");
        check(SessionKeys.target(29,30)==0, "ordinary key unchanged");
        check(SessionKeys.boundTarget(131,59,131,132)==117, "user-selected Win");
        check(SessionKeys.boundTarget(132,60,131,132)==111, "user-selected Escape");
        check(SessionKeys.boundTarget(0,900,-900,0)==117, "unknown OEM key matched by scan");
        check(SessionKeys.boundTarget(0,0,0,0)==0, "unbound unknown key is ignored");
        check(TrackpadBridge.screenWheelSign(2,false)==1, "screen direction independent of physical wheel");
        check(TrackpadBridge.screenWheelSign(2,true)==-1, "vertical inversion affects screen only");
        check(TrackpadBridge.screenWheelSign(-3,false)==-1, "reverse swipe sends opposite wheel");
        for (int round = 0; round < 100; round++) {
            int direction = round % 2 == 0 ? 1 : -1;
            screen.begin(0, 0, 2, 0, 1000);
            check(screen.move(0, direction * 32).vertical == direction * 2, "screen wheel after pad");
            screen.cancel();
            g.begin(0, 0, 2, 0, 1000);
            check(g.move(0, direction * 32).vertical == direction * 2, "pad wheel after screen");
            if (round % 3 == 0) g.cancel();
            else check(g.finish(0, direction * 32, 1100) == 0, "scroll release cannot click");
            check(!g.active(), "ready for next device");
        }
        System.out.println("PASS: " + assertions + " gesture and input-routing assertions");
    }
}
