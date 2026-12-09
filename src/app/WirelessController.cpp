#include "WirelessController.h"

#include "AppSettings.h"
#include "DevicePresentation.h"
#include "FailureAdvice.h"
#include "LanHosts.h"
#include "QrPicture.h"

#include <gs/adb/DeviceIdentity.h>

#include <QDebug>
#include <QHostAddress>
#include <QJSEngine>
#include <QMetaObject>
#include <QNetworkInterface>
#include <QRegularExpression>
#include <QRandomGenerator>
#include <QTcpSocket>

#include <algorithm>
#include <cctype>
#include <chrono>
#include <cstdlib>
#include <format>
#include <functional>
#include <mutex>
#include <sstream>
#include <string_view>
#include <thread>
#include <utility>
#include <vector>

namespace gs::app {

namespace {

constexpr std::chrono::milliseconds kDiscoveryInterval{2000};
constexpr std::chrono::milliseconds kNetworkRound{3000};
constexpr std::chrono::minutes kNetworkSearch{5};
constexpr std::size_t kMostLanHosts = 1024;
// A wireless debugging port comes from the kernel's ephemeral range and changes every time
// adbd starts, while the phone keeps its address: when the stored port is dead the port is
// the only thing left to look for, and the address tells us where.
// The kernel's default ephemeral range. Phones that narrowed it hand out ports from a
// smaller window, and the range they use is remembered per phone, so this is only the
// fallback for a phone that has never been asked.
constexpr std::uint32_t kSweepFirstPort = 32768;
constexpr std::uint32_t kSweepLastPort = 60999;
constexpr std::uint32_t kSweepBatch = 1000;
constexpr std::chrono::milliseconds kSweepTick{120};
constexpr std::chrono::milliseconds kSweepBudget{25000};

// The phone's own Wi-Fi address, read while it is still on USB. Connecting straight to it
// is what keeps two phones of the same model apart: a sweep of the subnet can only tell
// them apart by reading every candidate, which needs the adb server to be up and steady.
std::string wifiAddressOf(const adb::AdbClient& client, std::string_view serial)
{
    const adb::AdbResult<adb::ShellResult> result = client.shell(serial, "ip -4 -o addr show 2>/dev/null");
    if (!result) {
        return {};
    }
    std::string_view rest = result->out;
    while (!rest.empty()) {
        const std::size_t end = rest.find('\n');
        std::string_view line = rest.substr(0, end);
        rest = end == std::string_view::npos ? std::string_view() : rest.substr(end + 1);
        if (line.find("wlan") == std::string_view::npos) {
            continue;
        }
        const std::size_t inet = line.find("inet ");
        if (inet == std::string_view::npos) {
            continue;
        }
        const std::size_t at = inet + std::string_view("inet ").size();
        const std::size_t slash = line.find('/', at);
        if (slash == std::string_view::npos) {
            continue;
        }
        const std::string_view text = line.substr(at, slash - at);
        const QHostAddress address(QString::fromLatin1(text.data(), static_cast<int>(text.size())));
        if (address.protocol() == QAbstractSocket::IPv4Protocol && !address.isLoopback()) {
            return std::string(text);
        }
    }
    return {};
}

std::string trimmed(std::string_view text)
{
    while (!text.empty() && (text.back() == '\n' || text.back() == '\r' || text.back() == ' ')) {
        text.remove_suffix(1);
    }
    while (!text.empty() && (text.front() == '\n' || text.front() == '\r' || text.front() == ' ')) {
        text.remove_prefix(1);
    }
    return std::string(text);
}

// `tcpip` can answer "restarting in TCP mode port: 5555" and still leave 5555 shut. adbd
// restarts, writes the property, then cannot read service.adb.tcp.port back, so it comes
// up with USB only. The usual cause is the SELinux label on the property bucket, not the
// Android version: a phone that refuses this is not necessarily a newer one, and the same
// build on another vendor takes it fine. Ask the phone whether 5555 really took, so the
// phones that do take it keep the fast path.
bool tcpPortTook(const adb::AdbClient& client, std::string_view serial)
{
    for (int tries = 0; tries < 10; ++tries) {
        if (tries > 0) {
            std::this_thread::sleep_for(std::chrono::milliseconds(400)); // source-rule-allow R9: adbd restarts after tcpip
        }
        const adb::AdbResult<adb::ShellResult> prop = client.shell(serial, "getprop service.adb.tcp.port");
        if (!prop) {
            // adbd is restarting; the shell comes back once it is up.
            continue;
        }
        if (trimmed(prop->out) == std::to_string(WirelessController::kNetworkPort)) {
            return true;
        }
        // The property answered and says no: waiting longer cannot change that.
        return false;
    }
    return false;
}

std::vector<std::uint16_t> tlsPortsOf(const adb::AdbClient& client, std::string_view serial)
{
    std::vector<std::uint16_t> ports;
    const auto remember = [&ports](std::uint16_t port) {
        if (port > 1024 && std::ranges::find(ports, port) == ports.end()) {
            ports.push_back(port);
        }
    };
    // adbd logs the port it opened; the newest line is the one still listening.
    const adb::AdbResult<adb::ShellResult> log =
        client.shell(serial, "logcat -d -s adbd 2>/dev/null | grep 'TlsServer running on port' | tail -1");
    if (log) {
        const std::string line = trimmed(log->out);
        const std::size_t at = line.rfind("port ");
        if (at != std::string::npos) {
            const long port = std::strtol(line.c_str() + at + 5, nullptr, 10);
            if (port > 1024 && port <= 65535) {
                remember(static_cast<std::uint16_t>(port));
            }
        }
    }
    // Whatever else adbd listens on, highest first: the TLS server is the only high port
    // it owns, and a wrong guess is refused in milliseconds.
    const adb::AdbResult<adb::ShellResult> net = client.shell(serial, "netstat -ltn 2>/dev/null");
    if (net) {
        std::istringstream lines(net->out);
        std::string row;
        while (std::getline(lines, row)) {
            if (row.find("LISTEN") == std::string::npos) {
                continue;
            }
            // tcp6 0 0 [::]:40449 [::]:* LISTEN: the local address is the fourth column.
            std::istringstream fields(row);
            std::string proto;
            std::string receive;
            std::string send;
            std::string local;
            if (!(fields >> proto >> receive >> send >> local)) {
                continue;
            }
            const std::size_t colon = local.rfind(':');
            if (colon == std::string::npos) {
                continue;
            }
            const long port = std::strtol(local.c_str() + colon + 1, nullptr, 10);
            if (port > 1024 && port <= 65535) {
                remember(static_cast<std::uint16_t>(port));
            }
        }
    }
    std::ranges::sort(ports, std::greater<>());
    return ports;
}

bool wirelessDebuggingOn(const adb::AdbClient& client, std::string_view serial)
{
    const adb::AdbResult<adb::ShellResult> value = client.shell(serial, "settings get global adb_wifi_enabled");
    return value && trimmed(value->out) == "1";
}

std::vector<LanAddress> ownAddresses()
{
    std::vector<LanAddress> own;
    for (const QNetworkInterface& face : QNetworkInterface::allInterfaces()) {
        const QNetworkInterface::InterfaceFlags flags = face.flags();
        if (!flags.testFlag(QNetworkInterface::IsUp) || !flags.testFlag(QNetworkInterface::IsRunning)
            || flags.testFlag(QNetworkInterface::IsLoopBack) || flags.testFlag(QNetworkInterface::IsPointToPoint)
            || face.type() == QNetworkInterface::Virtual) {
            continue;
        }
        for (const QNetworkAddressEntry& entry : face.addressEntries()) {
            const QHostAddress ip = entry.ip();
            if (ip.protocol() == QAbstractSocket::IPv4Protocol) {
                own.push_back({.ip = ip.toIPv4Address(), .prefix = entry.prefixLength()});
            }
        }
    }
    return own;
}

}

WirelessController::WirelessController(adb::AdbClient adb, AppSettings& settings, QObject* parent)
    : QObject(parent),
      m_adb(adb),
      m_settings(settings)
{
    Q_ASSERT(s_instance == nullptr);
    s_instance = this;
    m_discovery.setInterval(kDiscoveryInterval);
    connect(&m_discovery, &QTimer::timeout, this, &WirelessController::poll);
    m_networkRounds.setInterval(kNetworkRound);
    connect(&m_networkRounds, &QTimer::timeout, this, &WirelessController::networkTick);
    m_sweepTicks.setInterval(kSweepTick);
    connect(&m_sweepTicks, &QTimer::timeout, this, &WirelessController::sweepTick);
}

WirelessController::~WirelessController()
{
    s_instance = nullptr;
}

WirelessController* WirelessController::create(QQmlEngine*, QJSEngine*)
{
    Q_ASSERT(s_instance != nullptr);
    QJSEngine::setObjectOwnership(s_instance, QJSEngine::CppOwnership);
    return s_instance;
}

void WirelessController::connectTo(const QString& address)
{
    const QString target = address.trimmed();
    if (target.isEmpty()) {
        return;
    }
    const std::uint64_t attempt = ++m_attempt;
    stopSweep();
    m_pending = target;
    m_problem.clear();
    m_action.clear();
    m_detail.clear();
    m_connected.clear();
    emit stateChanged();
    m_connecting = std::jthread([this, attempt, target, client = m_adb](const std::stop_token& stop) {
        adb::AdbResult<std::string> serial = client.connect(target.toStdString(), stop);
        if (stop.stop_requested()) {
            return;
        }
        QMetaObject::invokeMethod(
            this, [this, attempt, serial = std::move(serial)] { finished(attempt, serial); }, Qt::QueuedConnection);
    });
}

void WirelessController::cancel()
{
    if (m_pending.isEmpty()) {
        return;
    }
    ++m_attempt;
    m_connecting.request_stop();
    stopSweep();
    m_pending.clear();
    emit stateChanged();
}

int WirelessController::connectAll(const QStringList& addresses)
{
    QStringList targets;
    for (const QString& address : addresses) {
        const QString trimmed = address.trimmed();
        if (!trimmed.isEmpty() && !targets.contains(trimmed)) {
            targets.append(trimmed);
        }
    }
    // Ask adb instead of trusting the caller's idea of who is online: right after a phone
    // drops, the caller still counts it as connected, and asking it again is exactly what
    // the user wants. A phone that is really attached is left alone.
    QStringList attached;
    if (const auto devices = m_adb.devices()) {
        for (const adb::DeviceEntry& entry : *devices) {
            attached.append(QString::fromStdString(entry.serial));
        }
    }
    targets.erase(std::remove_if(targets.begin(), targets.end(),
                                 [&attached](const QString& address) { return attached.contains(address); }),
                  targets.end());
    if (targets.isEmpty()) {
        return 0;
    }
    const std::uint64_t attempt = ++m_batchAttempt;
    m_batchTotal = static_cast<int>(targets.size());
    m_batchDone = 0;
    m_batchFailed = 0;
    m_batchState = QStringLiteral("connecting");
    emit connectAllChanged();
    m_connectingAll = std::jthread([this, attempt, targets, client = m_adb](const std::stop_token& stop) {
        // Workers get their own copy of the token so a later cancellation also reaches them.
        const std::stop_token token = stop;
        std::vector<std::thread> workers;
        workers.reserve(targets.size());
        for (const QString& target : targets) {
            workers.emplace_back([this, attempt, target, client, token] {
                const adb::AdbResult<std::string> serial = client.connect(target.toStdString(), token);
                if (token.stop_requested()) {
                    return;
                }
                QMetaObject::invokeMethod(
                    this, [this, attempt, target, ok = static_cast<bool>(serial)] { batchStep(attempt, ok, target); },
                    Qt::QueuedConnection);
            });
        }
        for (std::thread& worker : workers) {
            worker.join();
        }
    });
    return static_cast<int>(targets.size());
}

void WirelessController::batchStep(std::uint64_t attempt, bool connected, const QString& address)
{
    if (attempt != m_batchAttempt) {
        return;
    }
    ++m_batchDone;
    if (connected) {
        m_settings.rememberConnection(address);
        m_connected = address;
    } else {
        ++m_batchFailed;
        m_sweepQueue.append(address);
    }
    if (m_batchDone >= m_batchTotal) {
        m_batchState = m_batchFailed == 0 ? QStringLiteral("connected") : QStringLiteral("partial");
    }
    emit connectAllChanged();
    if (m_batchDone >= m_batchTotal && !m_sweepQueue.isEmpty()) {
        const QString next = m_sweepQueue.takeFirst();
        QTimer::singleShot(0, this, [this, next] {
            m_sweepBatch = true;
            startSweep(next);
        });
    }
}

void WirelessController::disconnectDevice(const QString& serial)
{
    m_disconnecting = std::jthread([serial = serial.toStdString(), client = m_adb] {
        (void)client.disconnect(serial);
    });
}

void WirelessController::pair(const QString& address, const QString& code)
{
    startPairing(address, code, false);
}

void WirelessController::startPairing(const QString& address, const QString& code, bool byQrCode)
{
    const QString target = address.trimmed();
    if (target.isEmpty() || code.isEmpty()) {
        return;
    }
    const std::uint64_t attempt = ++m_pairAttempt;
    m_pairing = target;
    m_pairProblem.clear();
    m_pairAction.clear();
    m_pairDetail.clear();
    m_paired.clear();
    emit pairingChanged();
    m_pairingTask = std::jthread([this, attempt, target, code, byQrCode, client = m_adb](const std::stop_token& stop) {
        adb::AdbResult<std::string> result = client.pair(target.toStdString(), code.toStdString(), stop);
        if (stop.stop_requested()) {
            return;
        }
        QMetaObject::invokeMethod(
            this,
            [this, attempt, target, byQrCode, result = std::move(result)] { paired(attempt, target, byQrCode, result); },
            Qt::QueuedConnection);
    });
}

void WirelessController::cancelPairing()
{
    if (m_pairing.isEmpty()) {
        return;
    }
    ++m_pairAttempt;
    m_pairingTask.request_stop();
    m_pairing.clear();
    emit pairingChanged();
}

void WirelessController::showQrCode()
{
    const auto randomText = [](int length) {
        static constexpr std::string_view kAlphabet = "abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789";
        QString text;
        for (int i = 0; i < length; ++i) {
            text += QChar::fromLatin1(kAlphabet[QRandomGenerator::system()->bounded(int(kAlphabet.size()))]);
        }
        return text;
    };
    m_qrName = QStringLiteral("gamescrcpy-") + randomText(8);
    m_qrPassword = randomText(12);
    m_qrText = QStringLiteral("WIFI:T:ADB;S:%1;P:%2;;").arg(m_qrName, m_qrPassword);
    const QrPicture picture = qrPicture(m_qrText.toStdString());
    m_qrSize = picture.size;
    m_qrPath = QString::fromStdString(picture.path);
    m_qrPairingStarted = false;
    qInfo().noquote() << "pairing by QR code as" << m_qrName;
    clearPairingOutcome();
    emit qrChanged();
}

void WirelessController::hideQrCode()
{
    if (m_qrText.isEmpty()) {
        return;
    }
    m_qrName.clear();
    m_qrPassword.clear();
    m_qrText.clear();
    m_qrSize = 0;
    m_qrPath.clear();
    clearPairingOutcome();
    emit qrChanged();
}

void WirelessController::retranslate()
{
    if (!m_problem.isEmpty() && m_connectError) {
        const Advice advice = FailureAdvice::forWirelessConnect(*m_connectError);
        m_problem = advice.problem;
        m_action = advice.action;
    }
    if (!m_pairProblem.isEmpty() && m_pairError) {
        const Advice advice = FailureAdvice::forPairing(*m_pairError, m_pairErrorByQr);
        m_pairProblem = advice.problem;
        m_pairAction = advice.action;
    }
    emit stateChanged();
    emit pairingChanged();
}

void WirelessController::clearPairingOutcome()
{
    if (m_pairProblem.isEmpty() && m_paired.isEmpty()) {
        return;
    }
    m_pairProblem.clear();
    m_pairAction.clear();
    m_pairDetail.clear();
    m_paired.clear();
    emit pairingChanged();
}

void WirelessController::setDiscovering(bool discovering)
{
    if (discovering == m_discovering) {
        return;
    }
    m_discovering = discovering;
    if (discovering) {
        poll();
        m_discovery.start();
    } else {
        m_discovery.stop();
        if (!m_nearby.isEmpty()) {
            m_nearby.clear();
            emit nearbyChanged();
        }
    }
    emit discoveringChanged();
}

void WirelessController::poll()
{
    if (m_querying) {
        return;
    }
    m_querying = true;
    m_lookup = std::jthread([this, client = m_adb] {
        adb::AdbResult<std::vector<adb::WirelessService>> services = client.wirelessServices();
        QMetaObject::invokeMethod(
            this, [this, services = std::move(services)] { discovered(services); }, Qt::QueuedConnection);
    });
}

void WirelessController::discovered(const adb::AdbResult<std::vector<adb::WirelessService>>& services)
{
    m_querying = false;
    if (!m_discovering) {
        return;
    }
    QVariantList nearby;
    if (services) {
        for (const adb::WirelessService& service : *services) {
            if (service.kind != adb::WirelessService::Kind::Pairing) {
                continue;
            }
            const QString name = QString::fromStdString(service.name);
            nearby.append(QVariantMap{{QStringLiteral("name"), name},
                                      {QStringLiteral("label"), DevicePresentation::serviceLabel(name)},
                                      {QStringLiteral("address"), QString::fromStdString(service.address)}});
        }
    }
    if (nearby != m_nearby) {
        m_nearby = std::move(nearby);
        emit nearbyChanged();
    }

    if (m_qrName.isEmpty()) {
        return;
    }
    const auto scanned = std::ranges::find_if(m_nearby, [this](const QVariant& phone) {
        return phone.toMap().value(QStringLiteral("name")).toString() == m_qrName;
    });
    if (scanned == m_nearby.end()) {
        m_qrPairingStarted = false;
    } else if (!m_qrPairingStarted && m_pairing.isEmpty()) {
        m_qrPairingStarted = true;
        startPairing(scanned->toMap().value(QStringLiteral("address")).toString(), m_qrPassword, true);
    }
}

void WirelessController::finished(std::uint64_t attempt, const adb::AdbResult<std::string>& serial)
{
    if (attempt != m_attempt) {
        return;
    }
    const QString address = m_pending;
    m_pending.clear();
    if (serial) {
        m_connected = QString::fromStdString(*serial);
        m_settings.rememberConnection(m_connected);
        emit stateChanged();
        return;
    }
    m_connectError = serial.error();
    const Advice advice = FailureAdvice::forWirelessConnect(serial.error());
    m_problem = advice.problem;
    m_action = advice.action;
    m_detail = QString::fromStdString(serial.error().message);
    emit stateChanged();
    // A wireless debugging port moves whenever adbd restarts. Nothing answered at the old
    // port, but the phone is still at the same address: look for the port it opened now.
    startSweep(address);
}

void WirelessController::paired(std::uint64_t attempt, const QString& address, bool byQrCode,
                                const adb::AdbResult<std::string>& result)
{
    if (attempt != m_pairAttempt) {
        return;
    }
    m_pairing.clear();
    if (result) {
        m_paired = address;
    } else {
        m_pairError = result.error();
        m_pairErrorByQr = byQrCode;
        const Advice advice = FailureAdvice::forPairing(result.error(), byQrCode);
        m_pairProblem = advice.problem;
        m_pairAction = advice.action;
        m_pairDetail = QString::fromStdString(result.error().message);
    }
    emit pairingChanged();
}

void WirelessController::connectOverNetwork(const QString& serial, const QString& name)
{
    if (serial.isEmpty()) {
        return;
    }
    stopNetworkSearch();
    const std::uint64_t attempt = m_networkAttempt;
    m_networkPhone = name.isEmpty() ? serial : name;
    m_networkAddress.clear();
    m_networkId.clear();
    setNetwork(QStringLiteral("enabling"));
    m_networkTask = std::jthread([this, attempt, serial = serial.toStdString(), client = m_adb] {
        std::string id;
        std::string wifi;
        std::vector<std::uint16_t> ports;
        bool needsWireless = false;
        std::optional<adb::AdbError> problem;
        if (const adb::AdbResult<adb::DeviceInfo> info = adb::readDeviceInfo(client, serial); info) {
            id = info->id;
            // Read the address before `tcpip`, while the phone still answers on USB.
            wifi = wifiAddressOf(client, serial);
            // Same reason: the phone is reachable right now, and its port range is what a
            // later sweep needs when this link is gone.
            learnPortRange(client, serial, QString::fromStdString(id));
            // `tcpip` restarts adbd, which drops the port the wireless debugging server was
            // listening on. Take the ports that exist now, before anything moves: a phone
            // that already listens on 5555 needs no `tcpip` at all, and everything below can
            // then tell a port opened after the restart from one that is already dead.
            const std::vector<std::uint16_t> before = tlsPortsOf(client, serial);
            if (std::ranges::find(before, kNetworkPort) != before.end()) {
                ports.push_back(kNetworkPort);
            } else {
                (void)client.tcpip(serial, kNetworkPort);
                if (tcpPortTook(client, serial)) {
                    ports.push_back(kNetworkPort);
                } else {
                    // `tcpip` was answered and 5555 still does not listen: adbd restarted but
                    // could not read service.adb.tcp.port back, so it fell back to USB only.
                    // The wireless debugging panel opens a TLS port instead, and the adb key
                    // from the USB link is trusted there already, so connecting needs no
                    // pairing code. That switch belongs to the user: read it, never flip it.
                    qInfo().noquote() << QString::fromStdString(id) << "refused the plain-text adb port;"
                                      << "trying wireless debugging";
                    if (!wirelessDebuggingOn(client, serial)) {
                        qInfo().noquote() << "wireless debugging is off on" << QString::fromStdString(id)
                                          << "and is left alone";
                        needsWireless = true;
                    } else {
                        // Only a port that was absent before `tcpip` can be the TLS server
                        // that restart opened. The ones in `before` are dead now, or belong
                        // to some other service, and a dead port and a wrong one look the
                        // same from here.
                        std::vector<std::uint16_t> seen;
                        for (int tries = 0; tries < 10 && ports.empty(); ++tries) {
                            if (tries > 0) {
                                // adbd opens the TLS server a moment after it restarts.
                                std::this_thread::sleep_for(std::chrono::milliseconds(300)); // source-rule-allow R9: adbd opens the port after the setting
                            }
                            seen = tlsPortsOf(client, serial);
                            for (const std::uint16_t port : seen) {
                                if (std::ranges::find(before, port) == before.end()) {
                                    ports.push_back(port);
                                }
                            }
                        }
                        if (ports.empty()) {
                            // Nothing new appeared: adbd may not have restarted at all, so
                            // whatever it listens on now is still worth a try.
                            ports = seen;
                        }
                        if (ports.empty()) {
                            needsWireless = true;
                        }
                    }
                }
            }
        } else {
            problem = info.error();
        }
        QMetaObject::invokeMethod(
            this,
            [this, attempt, id = std::move(id), wifi = std::move(wifi), ports = std::move(ports), needsWireless,
             problem = std::move(problem)] {
                networkEnabled(attempt, id, wifi, ports, needsWireless, problem);
            },
            Qt::QueuedConnection);
    });
}

void WirelessController::stopNetworkSearch()
{
    ++m_networkAttempt;
    m_networkRounds.stop();
    dropProbes();
    m_identifyTask.request_stop();
    m_identifying = false;
    m_rejected.clear();
    if (!m_networkState.isEmpty()) {
        setNetwork({});
    }
}

void WirelessController::networkEnabled(std::uint64_t attempt, const std::string& id, const std::string& wifi,
                                        const std::vector<std::uint16_t>& ports, bool needsWireless,
                                        const std::optional<adb::AdbError>& problem)
{
    if (attempt != m_networkAttempt) {
        return;
    }
    if (problem || id.empty()) {
        qWarning().noquote() << "network debugging could not be turned on for" << m_networkPhone << ":"
                             << (problem ? QString::fromStdString(problem->message) : QString());
        setNetwork(QStringLiteral("unavailable"), problem ? QString::fromStdString(problem->message) : QString());
        return;
    }
    m_networkId = id;
    m_networkDeadline = std::chrono::steady_clock::now() + kNetworkSearch;
    if (wifi.empty()) {
        // No address of its own means the phone is not on Wi-Fi at all; sweeping the subnet
        // cannot reach it either, so say so instead of searching for five minutes.
        qInfo().noquote() << m_networkPhone << "has no Wi-Fi address to connect to";
        setNetwork(QStringLiteral("noWifi"));
        return;
    }
    if (needsWireless) {
        // The plain-text port did not open and wireless debugging is off, so there is
        // nothing left to try: the phone has to be told, once, to open its wireless
        // debugging port.
        qInfo().noquote() << m_networkPhone << "needs wireless debugging before it can be reached over the network";
        setNetwork(QStringLiteral("needsWireless"));
        return;
    }
    if (ports.empty()) {
        qInfo().noquote() << m_networkPhone << "has wireless debugging on but no port to reach it at";
        setNetwork(QStringLiteral("needsWireless"));
        return;
    }
    qInfo().noquote() << m_networkPhone << "sits at" << QString::fromStdString(wifi) << "on port"
                      << ports.front();
    m_networkAddress.clear();
    setNetwork(QStringLiteral("searching"));
    directNetwork(attempt, wifi, ports);
}

void WirelessController::directNetwork(std::uint64_t attempt, const std::string& wifi,
                                       const std::vector<std::uint16_t>& ports)
{
    m_identifyTask = std::jthread(
        [this, attempt, wifi, ports, id = m_networkId, client = m_adb](const std::stop_token& stop) {
            // `tcpip` restarts adbd and, on Windows, the adb server with it: the first
            // attempts can land while it is still coming back, so give it a few seconds.
            QString found;
            for (int tries = 0; tries < 10 && !stop.stop_requested() && found.isEmpty(); ++tries) {
                if (tries > 0) {
                    std::this_thread::sleep_for(std::chrono::milliseconds(400)); // source-rule-allow R9: adb restarts
                }
                (void)client.devices();
                for (const std::uint16_t port : ports) {
                    if (stop.stop_requested()) {
                        return;
                    }
                    const std::string target = std::format("{}:{}", wifi, port);
                    const adb::AdbResult<std::string> serial = client.connect(target, stop);
                    if (!serial || !client.waitForDevice(*serial, stop)) {
                        continue;
                    }
                    const adb::AdbResult<adb::DeviceInfo> info = adb::readDeviceInfo(client, *serial);
                    if (info && (id.empty() || info->id == id)) {
                        found = QString::fromStdString(*serial);
                        break;
                    }
                    // Somebody else answers on that port; drop it so the next round is clean.
                    (void)client.disconnect(target);
                }
            }
            QMetaObject::invokeMethod(
                this, [this, attempt, found, plainTcp = ports.front() == kNetworkPort] {
                    networkDirectDone(attempt, found, plainTcp);
                },
                Qt::QueuedConnection);
        });
}

void WirelessController::networkDirectDone(std::uint64_t attempt, const QString& found, bool plainTcp)
{
    if (attempt != m_networkAttempt || m_networkState != u"searching") {
        return;
    }
    if (!found.isEmpty()) {
        m_networkAddress = found;
        m_settings.rememberConnection(found, QString::fromStdString(m_networkId));
        qInfo().noquote() << "found" << m_networkPhone << "on the network at" << found;
        setNetwork(QStringLiteral("connected"));
        return;
    }
    if (!plainTcp) {
        // The wireless debugging port moved: nothing on 5555 can be this phone, so a sweep
        // would only burn five minutes.
        qInfo().noquote() << "the wireless debugging port of" << m_networkPhone << "did not answer";
        setNetwork(QStringLiteral("notFound"));
        return;
    }
    // The address we read may sit behind another interface of this computer; fall back to
    // the sweep, which reaches the phone through whichever interface can see it.
    qInfo().noquote() << "could not reach" << m_networkPhone << "directly; sweeping the subnet";
    m_networkDeadline = std::chrono::steady_clock::now() + kNetworkSearch;
    probe();
    m_networkRounds.start();
}

void WirelessController::networkTick()
{
    std::vector<std::uint32_t> open;
    for (QTcpSocket* socket : m_probes) {
        if (socket->state() == QAbstractSocket::ConnectedState) {
            open.push_back(socket->peerAddress().toIPv4Address());
        }
    }
    dropProbes();
    if (m_networkState != u"searching") {
        m_networkRounds.stop();
        return;
    }
    if (!open.empty() && !m_identifying) {
        identify(std::move(open));
    }
    if (std::chrono::steady_clock::now() >= m_networkDeadline) {
        m_networkRounds.stop();
        m_identifyTask.request_stop();
        setNetwork(QStringLiteral("notFound"));
        return;
    }
    probe();
}

void WirelessController::learnPortRange(const adb::AdbClient& client, const std::string& serial,
                                        const QString& id)
{
    if (id.isEmpty()) {
        return;
    }
    const adb::AdbResult<adb::ShellResult> value = client.shell(serial, "cat /proc/sys/net/ipv4/ip_local_port_range");
    if (!value) {
        return;
    }
    const QString text = QString::fromStdString(trimmed(value->out));
    const QStringList parts = text.split(QRegularExpression(QStringLiteral("\\s+")), Qt::SkipEmptyParts);
    if (parts.size() != 2) {
        return;
    }
    bool firstOk = false;
    bool lastOk = false;
    const int first = parts.at(0).toInt(&firstOk);
    const int last = parts.at(1).toInt(&lastOk);
    if (!firstOk || !lastOk || first < 1024 || last > 65535 || last - first < 1024) {
        return;
    }
    QMetaObject::invokeMethod(
        this,
        [this, id, first, last] {
            m_settings.rememberPortRange(id, first, last);
            qInfo().noquote() << "the ports of" << id << "come from" << first << "to" << last;
        },
        Qt::QueuedConnection);
}

void WirelessController::startSweep(const QString& address)
{
    if (!m_sweepAddress.isEmpty()) {
        if (address != m_sweepAddress && !m_sweepQueue.contains(address)) {
            m_sweepQueue.append(address);
        }
        return;
    }
    const qsizetype colon = address.lastIndexOf(QLatin1Char(':'));
    if (colon <= 0) {
        return;
    }
    const QHostAddress host(address.left(colon));
    bool ok = false;
    const int port = address.mid(colon + 1).toInt(&ok);
    if (!ok || host.protocol() != QAbstractSocket::IPv4Protocol) {
        return;
    }
    // 5555 never moves: a phone that does not answer there has another problem entirely,
    // and sweeping the whole range would only waste half a minute.
    if (port == kNetworkPort) {
        return;
    }
    QString id;
    std::uint32_t first = kSweepFirstPort;
    std::uint32_t last = kSweepLastPort;
    for (const QVariant& entry : m_settings.recentConnections()) {
        const QVariantMap map = entry.toMap();
        if (map.value(QStringLiteral("address")).toString() != address) {
            continue;
        }
        id = map.value(QStringLiteral("id")).toString();
        // A phone that narrowed its ephemeral range never hands out a port outside it, so
        // half of the sweep can be skipped outright. Read from the phone while a link existed.
        const int knownFirst = map.value(QStringLiteral("portFirst")).toInt();
        const int knownLast = map.value(QStringLiteral("portLast")).toInt();
        if (knownFirst >= 1024 && knownLast <= 65535 && knownLast - knownFirst >= 1024) {
            first = static_cast<std::uint32_t>(knownFirst);
            last = static_cast<std::uint32_t>(knownLast);
        }
        break;
    }
    if (id.isEmpty()) {
        return;
    }
    m_sweepAddress = address;
    m_sweepHost = host.toString();
    m_sweepId = id;
    m_sweepProblem = m_problem;
    m_sweepAction = m_action;
    m_sweepDetail = m_detail;
    m_sweepFirst = first;
    m_sweepLast = last;
    m_sweepPort = first;
    m_sweepPending = 0;
    m_sweepBusy = false;
    ++m_sweepAttempt;
    m_sweepDeadline = std::chrono::steady_clock::now() + kSweepBudget;
    // The old port is gone, but the phone is not: say so instead of leaving an error that
    // reads like the phone went away.
    m_problem.clear();
    m_action.clear();
    m_detail.clear();
    m_pending = address;
    qInfo().noquote() << "the port of" << m_sweepHost << "moved; looking for" << m_sweepId << "in"
                      << QStringLiteral("%1-%2").arg(m_sweepFirst).arg(m_sweepLast);
    m_sweepTicks.start();
    emit stateChanged();
}

void WirelessController::stopSweep()
{
    m_sweepTicks.stop();
    dropSweepSockets();
    m_sweepAddress.clear();
    m_sweepHost.clear();
    m_sweepId.clear();
    m_sweepQueue.clear();
    m_sweepBusy = false;
    m_sweepPending = 0;
    m_sweepBatch = false;
    ++m_sweepAttempt;
}

void WirelessController::sweepTick()
{
    std::vector<std::uint16_t> open;
    for (const auto& probe : m_sweepSockets) {
        if (probe.first->state() == QAbstractSocket::ConnectedState) {
            open.push_back(probe.second);
        }
    }
    dropSweepSockets();
    if (!open.empty() && !m_sweepBusy) {
        m_sweepBusy = true;
        m_sweepPending = static_cast<int>(open.size());
        const std::uint64_t attempt = m_sweepAttempt;
        const std::string host = m_sweepHost.toStdString();
        const QString id = m_sweepId;
        m_sweepTask = std::jthread(
            [this, attempt, host, id, open = std::move(open), client = m_adb](const std::stop_token& stop) {
                QString found;
                for (const std::uint16_t port : open) {
                    if (stop.stop_requested()) {
                        return;
                    }
                    const std::string target = std::format("{}:{}", host, port);
                    const adb::AdbResult<std::string> serial = client.connect(target, stop);
                    if (!serial) {
                        continue;
                    }
                    if (!client.waitForDevice(*serial, stop)) {
                        continue;
                    }
                    const adb::AdbResult<adb::DeviceInfo> info = adb::readDeviceInfo(client, *serial);
                    if (info && QString::fromStdString(info->id) == id) {
                        found = QString::fromStdString(target);
                        // The phone answers again: read the range it hands out ports from, so
                        // the next sweep can skip the rest of the ephemeral range.
                        learnPortRange(client, *serial, id);
                        break;
                    }
                }
                QMetaObject::invokeMethod(
                    this, [this, attempt, found] { sweepProbed(attempt, found); }, Qt::QueuedConnection);
            });
    }
    if (std::chrono::steady_clock::now() >= m_sweepDeadline) {
        endSweep();
        return;
    }
    if (m_sweepPort <= m_sweepLast) {
        const std::uint32_t end = std::min<std::uint32_t>(m_sweepPort + kSweepBatch, m_sweepLast + 1);
        const QHostAddress host(m_sweepHost);
        for (; m_sweepPort < end; ++m_sweepPort) {
            auto* socket = new QTcpSocket(this);
            socket->connectToHost(host, static_cast<std::uint16_t>(m_sweepPort));
            m_sweepSockets.emplace_back(socket, static_cast<std::uint16_t>(m_sweepPort));
        }
        return;
    }
    if (!m_sweepBusy) {
        endSweep();
    }
}

void WirelessController::sweepProbed(std::uint64_t attempt, const QString& found)
{
    if (attempt != m_sweepAttempt) {
        return;
    }
    m_sweepBusy = false;
    m_sweepPending = 0;
    if (found.isEmpty()) {
        return;
    }
    m_sweepTicks.stop();
    dropSweepSockets();
    const QString host = m_sweepHost;
    const bool fromBatch = m_sweepBatch;
    m_sweepAddress.clear();
    m_sweepBatch = false;
    m_pending.clear();
    m_problem.clear();
    m_action.clear();
    m_detail.clear();
    // One entry per phone: remembering the new port drops the row with the dead one.
    m_settings.rememberConnection(found, m_sweepId);
    m_connected = found;
    if (fromBatch && m_batchFailed > 0) {
        --m_batchFailed;
        if (m_batchFailed == 0) {
            m_batchState = QStringLiteral("connected");
        }
        emit connectAllChanged();
    }
    qInfo().noquote() << "the port of" << host << "moved to" << found;
    emit stateChanged();
    if (!m_sweepQueue.isEmpty()) {
        const QString next = m_sweepQueue.takeFirst();
        QTimer::singleShot(0, this, [this, next] { startSweep(next); });
    }
}

void WirelessController::endSweep()
{
    const bool wasSweeping = !m_sweepAddress.isEmpty();
    const QString host = m_sweepHost;
    const QString id = m_sweepId;
    m_sweepTicks.stop();
    dropSweepSockets();
    m_sweepAddress.clear();
    m_sweepBusy = false;
    m_sweepPending = 0;
    m_sweepBatch = false;
    if (!wasSweeping) {
        return;
    }
    qInfo().noquote() << "no port on" << host << "answered for" << id;
    m_pending.clear();
    m_problem = m_sweepProblem;
    m_action = m_sweepAction;
    m_detail = m_sweepDetail;
    emit stateChanged();
    if (!m_sweepQueue.isEmpty()) {
        const QString next = m_sweepQueue.takeFirst();
        QTimer::singleShot(0, this, [this, next] { startSweep(next); });
    }
}

void WirelessController::dropSweepSockets()
{
    for (const auto& probe : std::exchange(m_sweepSockets, {})) {
        probe.first->abort();
        probe.first->deleteLater();
    }
}

void WirelessController::probe()
{
    const std::vector<LanAddress> own = ownAddresses();
    for (const std::uint32_t host : lanHosts(own, kMostLanHosts)) {
        if (std::ranges::find(m_rejected, host) != m_rejected.end()) {
            continue;
        }
        auto* socket = new QTcpSocket(this);
        socket->connectToHost(QHostAddress(host), kNetworkPort);
        m_probes.push_back(socket);
    }
}

void WirelessController::dropProbes()
{
    for (QTcpSocket* socket : std::exchange(m_probes, {})) {
        socket->abort();
        socket->deleteLater();
    }
}

void WirelessController::identify(std::vector<std::uint32_t> open)
{
    m_identifying = true;
    const std::uint64_t attempt = m_networkAttempt;
    m_identifyTask = std::jthread([this, attempt, open = std::move(open), id = m_networkId,
                                   client = m_adb](const std::stop_token& stop) {
        std::vector<std::string> known;
        if (const adb::AdbResult<std::vector<adb::DeviceEntry>> devices = client.devices(); devices) {
            for (const adb::DeviceEntry& device : *devices) {
                known.push_back(device.serial);
            }
        }
        QString found;
        std::vector<std::uint32_t> rejected;
        for (const std::uint32_t host : open) {
            if (stop.stop_requested()) {
                return;
            }
            const std::string address =
                std::format("{}:{}", QHostAddress(host).toString().toStdString(), kNetworkPort);
            const adb::AdbResult<std::string> serial = client.connect(address, stop);
            if (!serial) {
                continue;
            }
            if (client.waitForDevice(*serial, stop)) {
                const adb::AdbResult<adb::DeviceInfo> info = adb::readDeviceInfo(client, *serial);
                if (info && info->id == id) {
                    found = QString::fromStdString(*serial);
                    break;
                }
            }
            if (std::ranges::find(known, *serial) == known.end()) {
                (void)client.disconnect(*serial);
            }
            rejected.push_back(host);
        }
        QMetaObject::invokeMethod(
            this,
            [this, attempt, found, rejected = std::move(rejected)] { identified(attempt, found, rejected); },
            Qt::QueuedConnection);
    });
}

void WirelessController::identified(std::uint64_t attempt, const QString& found,
                                    const std::vector<std::uint32_t>& rejected)
{
    if (attempt != m_networkAttempt) {
        return;
    }
    m_identifying = false;
    m_rejected.insert(m_rejected.end(), rejected.begin(), rejected.end());
    if (found.isEmpty() || m_networkState != u"searching") {
        return;
    }
    m_networkRounds.stop();
    dropProbes();
    m_networkAddress = found;
    m_settings.rememberConnection(found, QString::fromStdString(m_networkId));
    qInfo().noquote() << "found" << m_networkPhone << "on the network at" << found;
    setNetwork(QStringLiteral("connected"));
}

void WirelessController::setNetwork(const QString& state, const QString& detail)
{
    m_networkState = state;
    m_networkDetail = detail;
    emit networkChanged();
}

}
