#pragma once

#include <QList>
#include <QObject>
#include <QString>
#include <QTimer>
#include <QtQml/qqmlregistration.h>

class QJSEngine;
class QQmlEngine;

namespace gs::app {

class SessionController;

// Shares the computer clipboard with the phones that are mirroring.
//
// One copy used to be picked up by every session on its own: each session
// watched QClipboard::dataChanged and touched the system clipboard from its own
// callback. While another program keeps the clipboard open, every such call
// retries with a blocking sleep on the GUI thread (OleSetClipboard and
// OleGetClipboard fail with 0x800401d0), so a program holding the clipboard
// could keep the window stuck. Here the clipboard is
// probed without blocking first, read once per change after the copy settles,
// and left alone while another program has it open.
//
// It is also the one place the application writes the clipboard: text the
// user asked the application to copy (a package name, a configuration, a
// snippet) goes through copyLocal, which skips the write while another program
// holds the clipboard and keeps that text off the phones.
class ClipboardSync : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

public:
    static ClipboardSync& instance();
    static ClipboardSync* create(QQmlEngine* qmlEngine, QJSEngine* jsEngine);

    void add(SessionController* controller);
    void remove(SessionController* controller);

    // Text copied on a phone goes to the computer clipboard once it is free.
    void phoneCopied(const QString& text);

    // Writes text the application copies for the user, at once when the
    // clipboard is free. Returns false, touching nothing, while another
    // program keeps the clipboard open. Such text stays off the phones.
    Q_INVOKABLE bool copyLocal(const QString& text);

    // The computer clipboard when it can be opened right now; empty otherwise.
    Q_INVOKABLE QString readLocal() const;

private:
    explicit ClipboardSync();

    void computerChanged();
    void step();
    void fanOut(const QString& text);
    void noteBusy();
    bool ownCopy(const QString& text);

    QList<SessionController*> m_sessions;
    QTimer m_timer;
    QString m_phoneText;
    QString m_localText;
    qint64 m_localAt = 0;
    bool m_readPending = false;
    bool m_phonePending = false;
    bool m_busyNoted = false;
    int m_waits = 0;
    qint64 m_busyNotedAt = 0;
};

} // namespace gs::app
