package com.gamescrcpy.server.input;

import android.content.ClipData;
import android.os.SystemClock;
import android.view.InputDevice;
import android.view.KeyCharacterMap;
import android.view.KeyEvent;
import com.gamescrcpy.server.Log;
import com.gamescrcpy.server.wrappers.Clipboard;
import com.gamescrcpy.server.wrappers.InputInjector;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.Executors;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.Consumer;

public final class TextInjector {

    // KEYCODE_PASTE is only handled by some fields: browsers, WebView inputs and many apps ignore
    // it, so the text silently went nowhere. The Ctrl+V chord is what a real keyboard sends and is
    // answered by both TextView and WebView.
    private static final int KEYCODE_CTRL_LEFT = 113;
    private static final int KEYCODE_V = 50;

    // The app reads the clipboard on its own thread once it handles the key, so restoring right
    // after injecting put the old text back first and the field pasted that instead.
    private static final long RESTORE_DELAY_MS = 600;

    // Keyboard helpers of some vendors rewrite the primary clip a second or two after a paste,
    // leaving a fragment of the typed text behind. Check again once that has had time to happen.
    private static final long[] SETTLE_DELAYS_MS = {800, 2_600};

    private final InputInjector injector;
    private final Clipboard clipboard;
    private final Consumer<String> clipboardDenied;
    private final KeyCharacterMap keys = KeyCharacterMap.load(KeyCharacterMap.VIRTUAL_KEYBOARD);
    private final BlockingQueue<Runnable> tasks = new LinkedBlockingQueue<>();
    private final AtomicInteger pending = new AtomicInteger();
    private final ScheduledExecutorService restorer = Executors.newSingleThreadScheduledExecutor(runnable -> {
        final Thread thread = new Thread(runnable, "gs-text-restore");
        thread.setDaemon(true);
        return thread;
    });
    private final AtomicInteger pasteGeneration = new AtomicInteger();
    private boolean deniedReported;

    public TextInjector(InputInjector injector, Clipboard clipboard, Consumer<String> clipboardDenied) {
        this.injector = injector;
        this.clipboard = clipboard;
        this.clipboardDenied = clipboardDenied;
        final Thread worker = new Thread(this::work, "gs-text");
        worker.setDaemon(true);
        worker.start();
    }

    public void type(String text, int displayId) {
        if (text.isEmpty()) {
            return;
        }
        final KeyEvent[] events = keys.getEvents(text.toCharArray());
        if (events != null) {
            submit(() -> {
                for (KeyEvent event : events) {
                    injector.inject(event, displayId, InputInjector.MODE_ASYNC);
                }
            });
        } else {
            submit(() -> paste(text, displayId));
        }
    }

    public boolean busy() {
        return pending.get() > 0;
    }

    public void submit(Runnable task) {
        pending.incrementAndGet();
        tasks.add(task);
    }

    private void work() {
        while (true) {
            final Runnable task;
            try {
                task = tasks.take();
            } catch (InterruptedException e) {
                return;
            }
            try {
                task.run();
            } finally {
                pending.decrementAndGet();
            }
        }
    }

    private void paste(String text, int displayId) {
        if (clipboard == null) {
            reportDenied("text beyond the keyboard needs the clipboard, which is unavailable");
            return;
        }
        final int generation = pasteGeneration.incrementAndGet();
        clipboard.holdTransientText(true);
        final ClipData saved;
        try {
            saved = clipboard.get();
            clipboard.setText(text);
        } catch (RuntimeException e) {
            reportDenied("the clipboard refused access: " + e.getMessage());
            if (pasteGeneration.get() == generation) {
                clipboard.holdTransientText(false);
            }
            return;
        }
        if (!text.equals(clipboard.text())) {
            // Some systems drop a clipboard write from a background process without any error.
            reportDenied("the clipboard did not keep the text typed from the keyboard");
            restore(saved, generation, null);
            return;
        }
        pressCtrlV(displayId);
        restore(saved, generation, text);
    }

    private void restore(ClipData saved, int generation, String expected) {
        restorer.schedule(() -> {
            if (pasteGeneration.get() != generation) {
                // A later paste owns the clipboard now and will restore it itself.
                return;
            }
            try {
                if (expected == null || expected.equals(clipboard.text())) {
                    clipboard.restore(saved);
                }
            } catch (RuntimeException e) {
                Log.w("cannot restore the clipboard", e);
            } finally {
                if (expected == null && pasteGeneration.get() == generation) {
                    // The typed text never made it out, so nothing else will touch the clip.
                    clipboard.holdTransientText(false);
                }
            }
        }, expected == null ? 0 : RESTORE_DELAY_MS, TimeUnit.MILLISECONDS);
        if (expected != null) {
            for (int i = 0; i < SETTLE_DELAYS_MS.length; ++i) {
                final boolean last = i == SETTLE_DELAYS_MS.length - 1;
                restorer.schedule(() -> settle(saved, generation, expected, last),
                        SETTLE_DELAYS_MS[i], TimeUnit.MILLISECONDS);
            }
        }
    }

    private void settle(ClipData saved, int generation, String typed, boolean last) {
        if (pasteGeneration.get() != generation) {
            return;
        }
        try {
            final String current = clipboard.text();
            if (current != null && !current.equals(typed) && (current.isEmpty() || typed.contains(current))) {
                // Keep suppressing the sync while the clip holds a leftover fragment: forwarding it
                // would replace the text the user copied on the computer with half a character.
                clipboard.restore(saved);
            }
        } catch (RuntimeException e) {
            Log.w("cannot check the clipboard after pasting", e);
        } finally {
            if (last && pasteGeneration.get() == generation) {
                clipboard.holdTransientText(false);
            }
        }
    }

    private void pressCtrlV(int displayId) {
        final long now = SystemClock.uptimeMillis();
        final int ctrlHeld = KeyEvent.META_CTRL_ON | KeyEvent.META_CTRL_LEFT_ON;
        injector.inject(key(now, KeyEvent.ACTION_DOWN, KEYCODE_CTRL_LEFT, ctrlHeld), displayId,
                InputInjector.MODE_ASYNC);
        injector.inject(key(now, KeyEvent.ACTION_DOWN, KEYCODE_V, ctrlHeld), displayId, InputInjector.MODE_ASYNC);
        injector.inject(key(now, KeyEvent.ACTION_UP, KEYCODE_V, ctrlHeld), displayId, InputInjector.MODE_ASYNC);
        injector.inject(key(now, KeyEvent.ACTION_UP, KEYCODE_CTRL_LEFT, 0), displayId,
                InputInjector.MODE_WAIT_FOR_FINISH);
    }

    private void reportDenied(String reason) {
        Log.w(reason);
        if (!deniedReported) {
            deniedReported = true;
            clipboardDenied.accept(reason);
        }
    }

    private static KeyEvent key(long downTime, int action, int keycode, int metaState) {
        return new KeyEvent(downTime, SystemClock.uptimeMillis(), action, keycode, 0, metaState,
                KeyCharacterMap.VIRTUAL_KEYBOARD, 0, 0, InputDevice.SOURCE_KEYBOARD);
    }
}
