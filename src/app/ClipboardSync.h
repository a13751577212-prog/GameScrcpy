#pragma once

#include <QList>
#include <QObject>
#include <QString>
#include <QTimer>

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
class ClipboardSync : public QObject
{
    Q_OBJECT

public:
    static ClipboardSync& instance();

    void add(SessionController* controller);
    void remove(SessionController* controller);

    // Text copied on a phone goes to the computer clipboard once it is free.
    void phoneCopied(const QString& text);

private:
    explicit ClipboardSync();

    void computerChanged();
    void step();
    void fanOut(const QString& text);
    void noteBusy();

    QList<SessionController*> m_sessions;
    QTimer m_timer;
    QString m_phoneText;
    bool m_readPending = false;
    bool m_phonePending = false;
    bool m_busyNoted = false;
    int m_waits = 0;
    qint64 m_busyNotedAt = 0;
};

} // namespace gs::app
