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
    // after injecting put the old text back first and the field pasted that instead. Some input
    // methods read it more than half a second later, so wait long enough to be behind them.
    private static final long RESTORE_DELAY_MS = 2_000;

    // The keyboard sends characters one at a time. Pasting each of them on its own let a slow field
    // read the clip written for the next key, which repeated or reordered what was typed; a short
    // burst is pasted in one go instead.
    private static final long COALESCE_MS = 120;

    // Keyboard helpers of some vendors rewrite the primary clip a second or two after a paste,
    // leaving a fragment of the typed text behind. Keep the sync away from the clip until that has
    // had time to happen, so half a character never replaces what the user copied.
    private static final long SYNC_HOLD_MS = 4_500;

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
    private final StringBuilder queued = new StringBuilder();
    private ClipData savedClip;
    private int burst;
    private boolean burstOpen;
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
            return;
        }
        final int seq;
        synchronized (queued) {
            queued.append(text);
            seq = ++burst;
        }
        pending.incrementAndGet();
        restorer.schedule(() -> flush(seq, displayId), COALESCE_MS, TimeUnit.MILLISECONDS);
    }

    private void flush(int seq, int displayId) {
        try {
            final String text;
            synchronized (queued) {
                if (seq != burst) {
                    // A later burst owns the queue and pastes the whole text itself.
                    return;
                }
                text = queued.toString();
                queued.setLength(0);
            }
            paste(text, displayId);
        } finally {
            pending.decrementAndGet();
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
        if (text.isEmpty()) {
            return;
        }
        if (clipboard == null) {
            reportDenied("text beyond the keyboard needs the clipboard, which is unavailable");
            return;
        }
        final int generation = pasteGeneration.incrementAndGet();
        clipboard.holdTransientText(true);
        if (!burstOpen) {
            // Keep what the user had once per burst: saving the text of the previous key would have
            // put a single leftover character back on the clipboard instead of their own text.
            try {
                savedClip = clipboard.get();
                burstOpen = true;
            } catch (RuntimeException e) {
                reportDenied("the clipboard refused access: " + e.getMessage());
                release(generation);
                return;
            }
        }
        try {
            clipboard.setText(text);
        } catch (RuntimeException e) {
            reportDenied("the clipboard refused access: " + e.getMessage());
            endBurst(generation);
            return;
        }
        if (!text.equals(clipboard.text())) {
            // Some systems drop a clipboard write from a background process without any error.
            reportDenied("the clipboard did not keep the text typed from the keyboard");
            endBurst(generation);
            return;
        }
        pressCtrlV(displayId);
        restorer.schedule(() -> endBurst(generation), RESTORE_DELAY_MS, TimeUnit.MILLISECONDS);
    }

    private void endBurst(int generation) {
        if (pasteGeneration.get() != generation) {
            // A later paste owns the clipboard now and will put the original back itself.
            return;
        }
        try {
            clipboard.restore(savedClip);
        } catch (RuntimeException e) {
            Log.w("cannot restore the clipboard", e);
        } finally {
            savedClip = null;
            burstOpen = false;
        }
        restorer.schedule(() -> release(generation), SYNC_HOLD_MS, TimeUnit.MILLISECONDS);
    }

    private void release(int generation) {
        if (pasteGeneration.get() == generation) {
            clipboard.holdTransientText(false);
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
