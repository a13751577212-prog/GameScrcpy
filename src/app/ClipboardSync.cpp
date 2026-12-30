#include "ClipboardSync.h"

#include "SessionController.h"

#include <QClipboard>
#include <QCoreApplication>
#include <QGuiApplication>
#include <QQmlEngine>
#include <QtLogging>

#include <chrono>
#include <utility>

#ifdef Q_OS_WIN
#include <windows.h>
#endif

namespace gs::app {

namespace {

constexpr int kSettleMs = 200; // a copy fills the clipboard in a few steps; let it finish
constexpr int kRetryMs = 300;
constexpr int kMostWaits = 8;
constexpr qint64 kBusyNoteMs = 30'000;
constexpr qint64 kLocalHoldMs = 2'000; // a copy the application made itself is not handed to the phones

qint64 monotonicMs() noexcept
{
    return std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now().time_since_epoch())
        .count();
}

bool haveClipboard() noexcept
{
    return qobject_cast<QGuiApplication*>(QCoreApplication::instance()) != nullptr;
}

// True when the clipboard can be opened right now. Opening it never waits: it
// fails at once while another window keeps it open, which is the case that
// made the Qt clipboard calls retry and sleep on the GUI thread.
bool clipboardFree() noexcept
{
#ifdef Q_OS_WIN
    if (OpenClipboard(nullptr)) {
        CloseClipboard();
        return true;
    }
    return false;
#else
    return true;
#endif
}

} // namespace

ClipboardSync& ClipboardSync::instance()
{
    // Lives for the rest of the process, on the GUI thread it was first used on.
    static ClipboardSync* sync = new ClipboardSync();
    return *sync;
}

ClipboardSync* ClipboardSync::create(QQmlEngine*, QJSEngine*)
{
    ClipboardSync* sync = &instance();
    QJSEngine::setObjectOwnership(sync, QJSEngine::CppOwnership);
    return sync;
}

ClipboardSync::ClipboardSync()
{
    m_timer.setSingleShot(true); // source-rule-allow R9: a debounce; the clipboard is read after a copy settles and tried again while another program holds it
    m_timer.setInterval(kSettleMs);
    connect(&m_timer, &QTimer::timeout, this, &ClipboardSync::step);
    if (haveClipboard()) {
        connect(QGuiApplication::clipboard(), &QClipboard::dataChanged, this, &ClipboardSync::computerChanged);
    }
}

bool ClipboardSync::copyLocal(const QString& text)
{
    if (text.isEmpty() || !haveClipboard() || !clipboardFree()) {
        return false;
    }
    // Remember the text so its echo on dataChanged stays off the phones.
    m_localText = text;
    m_localAt = monotonicMs();
    QGuiApplication::clipboard()->setText(text);
    return true;
}

QString ClipboardSync::readLocal() const
{
    if (!haveClipboard() || !clipboardFree()) {
        return {};
    }
    return QGuiApplication::clipboard()->text();
}

bool ClipboardSync::ownCopy(const QString& text)
{
    // Kept for the whole hold window: a single write can be announced more
    // than once, and none of its announces should reach the phones.
    return !m_localText.isEmpty() && text == m_localText && monotonicMs() - m_localAt <= kLocalHoldMs;
}

void ClipboardSync::add(SessionController* controller)
{
    if (controller != nullptr && !m_sessions.contains(controller)) {
        m_sessions.append(controller);
    }
}

void ClipboardSync::remove(SessionController* controller)
{
    m_sessions.removeAll(controller);
    if (m_sessions.isEmpty()) {
        m_timer.stop();
        m_readPending = false;
        m_phonePending = false;
        m_phoneText.clear();
        m_waits = 0;
    }
}

void ClipboardSync::computerChanged()
{
    if (m_sessions.isEmpty()) {
        return;
    }
    m_readPending = true;
    m_waits = 0;
    m_timer.start(kSettleMs);
}

void ClipboardSync::phoneCopied(const QString& text)
{
    if (m_sessions.isEmpty() || text.isEmpty()) {
        return;
    }
    m_localText.clear();
    m_phoneText = text;
    m_phonePending = true;
    m_waits = 0;
    step();
}

void ClipboardSync::step()
{
    m_timer.stop();
    if (!m_readPending && !m_phonePending) {
        return;
    }
    if (m_sessions.isEmpty()) {
        m_readPending = false;
        m_phonePending = false;
        m_phoneText.clear();
        return;
    }
    if (!clipboardFree()) {
        noteBusy();
        if (++m_waits > kMostWaits) {
            // Another program keeps the clipboard; stop trying until the next
            // copy asks for it again.
            m_readPending = false;
            m_phonePending = false;
            m_phoneText.clear();
            m_waits = 0;
            return;
        }
        m_timer.start(kRetryMs);
        return;
    }
    m_waits = 0;
    if (m_readPending) {
        m_readPending = false;
        const QString text = QGuiApplication::clipboard()->text();
        if (!text.isEmpty() && !ownCopy(text)) {
            fanOut(text);
        }
    }
    if (m_phonePending) {
        m_phonePending = false;
        const QString text = std::exchange(m_phoneText, QString());
        if (!text.isEmpty() && QGuiApplication::clipboard()->text() != text) {
            QGuiApplication::clipboard()->setText(text);
        }
    }
}

void ClipboardSync::fanOut(const QString& text)
{
    const QList<SessionController*> sessions = m_sessions;
    for (SessionController* controller : sessions) {
        if (m_sessions.contains(controller)) {
            controller->shareComputerClipboard(text);
        }
    }
}

void ClipboardSync::noteBusy()
{
    const qint64 now = monotonicMs();
    if (m_busyNoted && now - m_busyNotedAt < kBusyNoteMs) {
        return;
    }
    m_busyNoted = true;
    m_busyNotedAt = now;
    qWarning("another program keeps the computer clipboard open; leaving it alone until it is free");
}

} // namespace gs::app
