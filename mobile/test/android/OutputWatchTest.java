package com.ryanheise.just_audio;

public final class OutputWatchTest {
    private static void check(boolean ok) {
        if (!ok) throw new AssertionError();
    }

    private static boolean sample(OutputWatch w, long t, boolean mute) {
        return w.stalled(t, 0, 500, 9000, true) && w.recover(t, mute);
    }

    public static void main(String[] args) {
        for (boolean mute : new boolean[]{true, false}) {
            OutputWatch w = new OutputWatch();
            long deadline = mute ? 400 : 1500;
            for (long t = 0; t < deadline; t += w.interval()) check(!sample(w, t, mute));
            check(sample(w, deadline, mute));
            for (long t = deadline + 500; t < deadline + 60000; t += 500)
                check(!sample(w, t, mute));
            check(sample(w, deadline + 60000, mute));
        }
        for (int scenario = 0; scenario < 6; scenario++) {
            OutputWatch w = new OutputWatch();
            check(!sample(w, 0, true));
            check(!sample(w, 500, true));
            switch (scenario) {
                case 0: check(!w.stalled(750, 0, 500, 9000, false)); break;
                case 1: check(!w.stalled(750, 0, 500, 500, true)); break;
                case 2: check(!w.stalled(750, 1, 500, 9000, true)); break;
                case 3: check(!w.stalled(750, 0, 501, 9000, true)); break;
                case 4: w.reset(); break;
                case 5: check(!sample(w, 2000, true)); break;
            }
            check(!sample(w, scenario == 5 ? 2500 : 1000, true));
        }
        System.out.println("停滞检测、限频与误触发回归通过");
    }
}
