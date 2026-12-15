package com.carriez.flutter_hbb.pad7fix;

public class WideTableTrace {
    public static void main(String[] args) {
        TrackpadGesture[] devices = {new TrackpadGesture(2), new TrackpadGesture(2)};
        for (int round = 0; round < 4; round++) {
            for (int stroke = 0; stroke < 4; stroke++) {
                boolean horizontal = stroke % 2 == 0;
                int device = (round + stroke / 2 + stroke % 2) % 2;
                int direction = stroke < 2 ? 1 : -1;
                TrackpadGesture gesture = devices[device];
                gesture.begin(0, 0, 2, 0, 0);
                int x = 0, y = 0, total = 0;
                for (int i = 1; i <= 8; i++) {
                    int drift = i % 2 == 0 ? 6 : -4;
                    x = horizontal ? direction * i * 8 : drift;
                    y = horizontal ? drift : direction * i * 8;
                    TrackpadGesture.Scroll s = gesture.move(x, y);
                    if ((horizontal ? s.vertical : s.horizontal) != 0)
                        throw new AssertionError("mixed axes");
                    total += horizontal ? s.horizontal : s.vertical;
                }
                if (total != (horizontal ? -2 : 2) * direction || gesture.finish(x, y, 180) != 0)
                    throw new AssertionError("lost scroll or spurious click");
                System.out.println((horizontal ? "x" : "y") + " " + total);
            }
        }
    }
}
