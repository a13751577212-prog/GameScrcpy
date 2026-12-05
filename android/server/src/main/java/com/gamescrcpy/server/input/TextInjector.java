package com.gamescrcpy.server.input;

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

    // The keyboard sends characters one at a time. Pasting each of them on its own let a slow field
    // read the clip written for the next key, which repeated or reordered what was typed. It also
    // made the phones input method treat every paste as its own candidate word, and it puts a space
    // between candidate words, so "测试汉字" arrived as "测试 汉字". A whole phrase pasted in one go
    // is inserted as it is, so the burst waits for a pause this long before pasting, and a character
    // that ends a phrase is pasted at once instead of waiting for it.
    private static final long COALESCE_MS = 400;
    private static final String PHRASE_END = "，。！？；：、,.!?;:";

    private final InputInjector injector;
    private final Clipboard clipboard;
    private final Consumer<String> clipboardDenied;
    private final KeyCharacterMap keys = KeyCharacterMap.load(KeyCharacterMap.VIRTUAL_KEYBOARD);
    private final BlockingQueue<Runnable> tasks = new LinkedBlockingQueue<>();
    private final AtomicInteger pending = new AtomicInteger();
    private final ScheduledExecutorService merger = Executors.newSingleThreadScheduledExecutor(runnable -> {
        final Thread thread = new Thread(runnable, "gs-text-merge");
        thread.setDaemon(true);
        return thread;
    });
    private final StringBuilder queued = new StringBuilder();
    private int burst;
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
        if (endsPhrase(text)) {
            merger.execute(() -> flush(seq, displayId));
        } else {
            merger.schedule(() -> flush(seq, displayId), COALESCE_MS, TimeUnit.MILLISECONDS);
        }
    }

    private static boolean endsPhrase(String text) {
        final char last = text.charAt(text.length() - 1);
        return Character.isWhitespace(last) || PHRASE_END.indexOf(last) >= 0;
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
        try {
            // The clip keeps the typed text afterwards instead of getting the previous clip back:
            // restoring it handed a fresh copy of the old text to the keyboard, which showed it on
            // its clipboard bar and pasted it next to what was typed next. The value is tagged as
            // ours so the phone-to-desktop sync ignores it, and the tag is dropped once the desktop
            // sends its own clip or the phone copies something else, so real copies still travel.
            clipboard.markTransient(text);
            clipboard.setText(text);
        } catch (RuntimeException e) {
            reportDenied("the clipboard refused access: " + e.getMessage());
            return;
        }
        if (!text.equals(clipboard.text())) {
            // Some systems drop a clipboard write from a background process without any error.
            reportDenied("the clipboard did not keep the text typed from the keyboard");
            return;
        }
        pressCtrlV(displayId);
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
