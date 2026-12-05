package com.gamescrcpy.server.device;

import com.gamescrcpy.server.Log;
import com.gamescrcpy.server.wrappers.DisplayPower;
import com.gamescrcpy.server.wrappers.PlatformException;

public final class ScreenPower {

    private final DisplayPower power;
    private boolean turnedOff;

    public ScreenPower(DisplayPower power) {
        this.power = power;
    }

    public synchronized void set(boolean on) throws PlatformException {
        power.set(on);
        turnedOff = !on;
        Log.i(on ? "screen turned on" : "screen turned off while mirroring");
    }

    public synchronized void restore() {
        if (!turnedOff) {
            return;
        }
        turnedOff = false;
        // The user turned the screen off on purpose. Waking it when the cable goes away
        // lights a room the user left, so the screen stays as it is until asked otherwise.
        Log.i("the screen stays off after disconnecting");
    }
}
