pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import GameScrcpy.Theme
import GameScrcpy.Controls
import GameScrcpy.Icons
import GameScrcpy.App

Column {
    id: section

    property real now: Date.now() / 1000
    property bool typedPairing: false
    property bool focusWanted: false
    readonly property bool awake: section.visible && !AppSettings.wirelessCollapsed
                                  && section.Window.visibility !== Window.Minimized
                                  && section.Window.visibility !== Window.Hidden

    readonly property var nearby: WirelessController.nearby
    readonly property var offlineRecent: AppSettings.recentConnections.filter(
                                             entry => DeviceManager.onlineSerials.indexOf(String(entry.address)) < 0)
    readonly property string pairTarget: typedPairing
                                         ? pairingAddress.text.trim()
                                         : nearby.length > 0
                                           ? nearby[Math.max(0, Math.min(phoneChoice.currentIndex, nearby.length - 1))].address
                                           : ""

    function connectAllRecent() {
        const addresses = []
        for (const entry of AppSettings.recentConnections)
            addresses.push(String(entry.address))
        WirelessController.connectAll(addresses)
    }

    function connectTyped() {
        if (addressField.text.trim() !== "")
            WirelessController.connectTo(addressField.text)
    }

    function focusPairing() {
        if (code.enabled)
            code.forceActiveFocus(Qt.OtherFocusReason)
        else if (section.typedPairing)
            pairingAddress.forceActiveFocus(Qt.OtherFocusReason)
        else
            section.focusWanted = true
    }

    function since(lastUsed) {
        const minutes = Math.floor((section.now - lastUsed) / 60)
        if (minutes < 1)
            return qsTr("just now")
        if (minutes < 60)
            return qsTr("%n minute(s) ago", "", minutes)
        const hours = Math.floor(minutes / 60)
        if (hours < 24)
            return qsTr("%n hour(s) ago", "", hours)
        const days = Math.floor(hours / 24)
        return days === 1 ? qsTr("yesterday") : qsTr("%n day(s) ago", "", days)
    }

    spacing: Theme.space.md

    Timer {
        interval: 30000
        repeat: true
        running: section.awake
        onTriggered: section.now = Date.now() / 1000
    }

    Binding {
        target: WirelessController
        property: "discovering"
        value: section.awake
    }

    Connections {
        target: WirelessController

        function onPairingChanged() {
            if (WirelessController.pairProblem !== "")
                code.text = ""
        }
    }

    Connections {
        target: AppSettings

        function onWirelessChanged() {
            if (AppSettings.wirelessCollapsed)
                section.focusWanted = false
        }
    }

    Item {
        width: section.width
        implicitHeight: toggle.implicitHeight

        Text {
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: qsTr("Wireless debugging")
            color: Theme.colors.textSecondary
            font.pixelSize: Theme.type.label.size
            font.weight: Theme.type.label.weight
        }

        Button {
            id: toggle

            anchors.right: parent.right
            tone: "ghost"
            small: true
            text: AppSettings.wirelessCollapsed ? qsTr("Show") : qsTr("Hide")
            onClicked: AppSettings.wirelessCollapsed = !AppSettings.wirelessCollapsed
        }
    }

    RowLayout {
        width: section.width
        visible: !AppSettings.wirelessCollapsed
        spacing: Theme.space.md

        Card {
            id: pairingCard

            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.preferredWidth: 0
            Layout.horizontalStretchFactor: 115

            ColumnLayout {
                width: pairingCard.availableWidth
                spacing: Theme.space.xs

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.space.sm

                    Icon {
                        name: "wifi"
                        size: Theme.size.iconSmall
                        color: Theme.colors.textSecondary
                    }

                    Text {
                        Layout.fillWidth: true
                        Layout.maximumWidth: Math.ceil(implicitWidth)
                        textFormat: Text.PlainText
                        text: WirelessController.qrText === "" ? qsTr("Pair with a pairing code") : qsTr("Pair with a QR code")
                        color: Theme.colors.textPrimary
                        font.pixelSize: Theme.type.body.size
                        font.weight: Font.DemiBold
                        elide: Text.ElideRight
                    }

                    InfoButton {
                        objectName: "pairInfo"
                        title: WirelessController.qrText === "" ? qsTr("Pair with a pairing code")
                                                               : qsTr("Pair with a QR code")
                        info: WirelessController.qrText === ""
                              ? qsTr("On the phone: Developer options > Wireless debugging > Pair device with "
                                     + "pairing code.")
                              : qsTr("On the phone: Developer options > Wireless debugging > Pair device with "
                                     + "QR code.")
                    }

                    Item {
                        Layout.fillWidth: true
                    }

                    Button {
                        visible: WirelessController.qrText === ""
                        small: true
                        tone: "ghost"
                        iconName: "qr-code"
                        text: qsTr("Use a QR code")
                        onClicked: WirelessController.showQrCode()
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: Theme.space.sm
                    visible: WirelessController.qrText === ""
                    spacing: Theme.space.sm

                    Text {
                        Layout.fillWidth: true
                        visible: !section.typedPairing && section.nearby.length <= 1
                        textFormat: Text.PlainText
                        text: section.nearby.length === 0
                              ? qsTr("Looking for a phone that shows its pairing dialog…")
                              : qsTr("Found %1 at %2").arg(section.nearby[0].label).arg(section.nearby[0].address)
                        color: section.nearby.length === 0 ? Theme.colors.textTertiary : Theme.colors.textSecondary
                        font.pixelSize: Theme.type.caption.size
                        elide: Text.ElideRight
                    }

                    Select {
                        id: phoneChoice

                        Layout.fillWidth: true
                        visible: !section.typedPairing && section.nearby.length > 1
                        model: section.nearby.map(phone => phone.label + "  " + phone.address)
                    }

                    TextField {
                        id: pairingAddress

                        Layout.fillWidth: true
                        visible: section.typedPairing
                        mono: true
                        placeholderText: qsTr("IP address and port of the pairing dialog")
                    }

                    Button {
                        small: true
                        tone: "ghost"
                        text: section.typedPairing ? qsTr("Find it nearby") : qsTr("Type the address")
                        onClicked: section.typedPairing = !section.typedPairing
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: Theme.space.sm
                    visible: WirelessController.qrText === ""
                    spacing: Theme.space.md

                    CodeField {
                        id: code

                        description: qsTr("Pairing code")
                        enabled: section.pairTarget !== "" && WirelessController.pairingAddress === ""
                        onCompleted: digits => WirelessController.pair(section.pairTarget, digits)
                        onEnabledChanged: {
                            if (code.enabled && section.focusWanted) {
                                section.focusWanted = false
                                code.forceActiveFocus(Qt.OtherFocusReason)
                            }
                        }
                    }

                    Button {
                        visible: WirelessController.pairingAddress !== ""
                        tone: "ghost"
                        text: qsTr("Cancel")
                        onClicked: WirelessController.cancelPairing()
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: Theme.space.sm
                    visible: WirelessController.qrText !== ""
                    spacing: Theme.space.lg

                    QrCodeView {
                        modules: WirelessController.qrSize
                        path: WirelessController.qrPath
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignTop
                        spacing: Theme.space.sm

                        Text {
                            Layout.fillWidth: true
                            visible: WirelessController.pairingAddress === "" && WirelessController.pairedAddress === ""
                                     && WirelessController.pairProblem === ""
                            textFormat: Text.PlainText
                            text: qsTr("Waiting for the phone to scan the code…")
                            color: Theme.colors.textTertiary
                            font.pixelSize: Theme.type.caption.size
                            wrapMode: Text.Wrap
                        }

                        RowLayout {
                            spacing: Theme.space.sm

                            Button {
                                visible: WirelessController.pairingAddress !== ""
                                small: true
                                tone: "ghost"
                                text: qsTr("Cancel")
                                onClicked: WirelessController.cancelPairing()
                            }

                            Button {
                                small: true
                                tone: "ghost"
                                text: qsTr("Use a pairing code")
                                onClicked: WirelessController.hideQrCode()
                            }
                        }
                    }
                }

                Text {
                    Layout.fillWidth: true
                    visible: WirelessController.pairingAddress !== ""
                    textFormat: Text.PlainText
                    text: qsTr("Pairing with %1…").arg(WirelessController.pairingAddress)
                    color: Theme.colors.textSecondary
                    font.pixelSize: Theme.type.caption.size
                    elide: Text.ElideRight
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    visible: WirelessController.pairingAddress === "" && WirelessController.pairedAddress !== ""
                    spacing: Theme.space.xxs

                    Text {
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: qsTr("Paired with %1.").arg(WirelessController.pairedAddress)
                        color: Theme.colors.successText
                        font.pixelSize: Theme.type.label.size
                        font.weight: Theme.type.label.weight
                        wrapMode: Text.Wrap
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    visible: WirelessController.pairingAddress === "" && WirelessController.pairProblem !== ""
                    spacing: Theme.space.xxs

                    Text {
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: WirelessController.pairProblem
                        color: Theme.colors.dangerText
                        font.pixelSize: Theme.type.label.size
                        font.weight: Theme.type.label.weight
                        wrapMode: Text.Wrap

                        HoverHandler {
                            id: pairProblemHover
                        }

                        Tooltip {
                            text: WirelessController.pairProblem
                            detail: qsTr("adb: %1").arg(WirelessController.pairDetail)
                            visible: pairProblemHover.hovered && WirelessController.pairDetail !== ""
                        }
                    }

                    Text {
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: WirelessController.pairAction
                        color: Theme.colors.textSecondary
                        font.pixelSize: Theme.type.caption.size
                        wrapMode: Text.Wrap
                    }
                }
            }
        }

        Card {
            id: recent

            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.preferredWidth: 0
            Layout.horizontalStretchFactor: 100

            ColumnLayout {
                width: recent.availableWidth
                spacing: Theme.space.xs

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.space.sm

                    Icon {
                        name: "history"
                        size: Theme.size.iconSmall
                        color: Theme.colors.textSecondary
                    }

                    Text {
                        textFormat: Text.PlainText
                        text: qsTr("Recent connections")
                        color: Theme.colors.textPrimary
                        font.pixelSize: Theme.type.body.size
                        font.weight: Font.DemiBold
                    }

                    Item {
                        Layout.fillWidth: true
                    }

                    Button {
                        objectName: "connectAllRecent"
                        small: true
                        tone: "ghost"
                        iconName: "link"
                        // Phones join the adb list as they connect, so `offlineRecent` drains
                        // while the batch runs: keep the button mounted until it settles.
                        visible: section.offlineRecent.length > 0
                                 || WirelessController.connectAllState === "connecting"
                        enabled: WirelessController.connectAllState !== "connecting"
                        text: WirelessController.connectAllState === "connecting"
                              ? qsTr("Connecting %1 of %2")
                                .arg(WirelessController.connectAllDone)
                                .arg(WirelessController.connectAllTotal)
                              : qsTr("Connect all")
                        onClicked: section.connectAllRecent()
                    }
                }

                Repeater {
                    model: AppSettings.recentConnections

                    delegate: Item {
                        id: entry

                        required property var modelData
                        required property int index
                        // A phone that is already here under a different port is still the
                        // same phone, so match on the serial before falling back to the address.
                        readonly property string deviceId: {
                            const raw = modelData["id"]
                            return raw === undefined || raw === null ? "" : String(raw)
                        }
                        readonly property bool online: DeviceManager.onlineSerials.indexOf(String(modelData.address)) >= 0
                                                       || (deviceId !== "" && DeviceManager.onlineDeviceIds.indexOf(deviceId) >= 0)
                        // Two phones of one model share their name: the tail of the serial
                        // is the only thing that tells their entries apart.
                        readonly property string label: {
                            const name = modelData.name !== "" ? modelData.name : qsTr("Wireless device")
                            return deviceId !== "" ? name + " · " + deviceId.slice(-4) : name
                        }

                        Layout.fillWidth: true
                        implicitHeight: row.implicitHeight + 2 * Theme.space.sm

                        Rectangle {
                            width: parent.width
                            height: Theme.size.stroke
                            visible: entry.index > 0
                            color: Theme.colors.strokeSubtle
                        }

                        RowLayout {
                            id: row

                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: Theme.space.md

                            Text {
                                Layout.minimumWidth: 0
                                textFormat: Text.PlainText
                                text: entry.label
                                color: Theme.colors.textPrimary
                                font.pixelSize: Theme.type.label.size
                                elide: Text.ElideRight
                            }

                            Text {
                                textFormat: Text.PlainText
                                text: entry.modelData.address
                                color: Theme.colors.textSecondary
                                font.family: Theme.type.monoFamily
                                font.pixelSize: Theme.type.caption.size
                            }

                            Item {
                                Layout.fillWidth: true
                            }

                            Text {
                                textFormat: Text.PlainText
                                text: entry.online ? qsTr("Connected") : section.since(entry.modelData.lastUsed)
                                color: entry.online ? Theme.colors.successText : Theme.colors.textTertiary
                                font.pixelSize: Theme.type.caption.size
                            }

                            Button {
                                visible: !entry.online
                                small: true
                                enabled: WirelessController.pendingAddress === ""
                                text: qsTr("Connect")
                                onClicked: {
                                    // The phone may be here under a new port, or plugged in by
                                    // cable: hand it to WiFi direct instead of dialling a stale
                                    // address that wireless debugging has since changed.
                                    const serial = entry.deviceId !== ""
                                                   ? DeviceManager.serialOfDeviceId(entry.deviceId) : ""
                                    if (serial !== "")
                                        DeviceManager.useWifiDirect(serial)
                                    else
                                        WirelessController.connectTo(entry.modelData.address)
                                }
                            }

                            Button {
                                small: true
                                tone: "ghost"
                                iconName: "x"
                                toolTip: qsTr("Remove from the list")
                                onClicked: AppSettings.forgetConnection(entry.modelData.address)
                            }
                        }
                    }
                }

                Text {
                    Layout.fillWidth: true
                    visible: WirelessController.connectAllState === "connected"
                             || WirelessController.connectAllState === "partial"
                    textFormat: Text.PlainText
                    text: WirelessController.connectAllState === "connected"
                          ? qsTr("All %1 phones are connected.").arg(WirelessController.connectAllTotal)
                          : qsTr("Connected to %1 of %2 phones.")
                            .arg(WirelessController.connectAllTotal - WirelessController.connectAllFailed)
                            .arg(WirelessController.connectAllTotal)
                    color: WirelessController.connectAllState === "connected" ? Theme.colors.successText
                                                                                : Theme.colors.textSecondary
                    font.pixelSize: Theme.type.caption.size
                    wrapMode: Text.Wrap
                }

                RowLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: Theme.space.sm
                    spacing: Theme.space.sm

                    TextField {
                        id: addressField
                        Layout.fillWidth: true
                        mono: true
                        enabled: WirelessController.pendingAddress === ""
                        placeholderText: qsTr("IP address and port, such as 192.168.1.5:5555")
                        onAccepted: section.connectTyped()
                    }

                    Button {
                        visible: WirelessController.pendingAddress === ""
                        enabled: addressField.text.trim() !== ""
                        iconName: "link"
                        text: qsTr("Connect")
                        onClicked: section.connectTyped()
                    }

                    Button {
                        visible: WirelessController.pendingAddress !== ""
                        tone: "ghost"
                        text: qsTr("Cancel")
                        onClicked: WirelessController.cancel()
                    }
                }

                Text {
                    Layout.fillWidth: true
                    visible: WirelessController.pendingAddress !== ""
                    textFormat: Text.PlainText
                    text: qsTr("Connecting to %1…").arg(WirelessController.pendingAddress)
                    color: Theme.colors.textSecondary
                    font.pixelSize: Theme.type.caption.size
                    elide: Text.ElideRight
                }

                Text {
                    Layout.fillWidth: true
                    visible: WirelessController.pendingAddress === ""
                             && DeviceManager.onlineSerials.indexOf(WirelessController.connectedAddress) >= 0
                    textFormat: Text.PlainText
                    text: qsTr("Connected to %1.").arg(WirelessController.connectedAddress)
                    color: Theme.colors.successText
                    font.pixelSize: Theme.type.caption.size
                    wrapMode: Text.Wrap
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    visible: WirelessController.problem !== ""
                    spacing: Theme.space.xxs

                    Text {
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: WirelessController.problem
                        color: Theme.colors.dangerText
                        font.pixelSize: Theme.type.label.size
                        font.weight: Theme.type.label.weight
                        wrapMode: Text.Wrap

                        HoverHandler {
                            id: connectProblemHover
                        }

                        Tooltip {
                            text: WirelessController.problem
                            detail: qsTr("adb: %1").arg(WirelessController.detail)
                            visible: connectProblemHover.hovered && WirelessController.detail !== ""
                        }
                    }

                    Text {
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: WirelessController.action
                        color: Theme.colors.textSecondary
                        font.pixelSize: Theme.type.caption.size
                        wrapMode: Text.Wrap
                    }
                }

                ColumnLayout {
                    id: networkBox

                    readonly property string phoneName: WirelessController.networkPhone
                    readonly property string phase: WirelessController.networkState
                    readonly property bool looking: networkBox.phase === "enabling" || networkBox.phase === "searching"

                    objectName: "networkSearch"
                    Layout.fillWidth: true
                    Layout.topMargin: Theme.space.sm
                    visible: networkBox.phase !== ""
                    spacing: Theme.space.xxs

                    Text {
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        font.pixelSize: Theme.type.caption.size
                        color: networkBox.phase === "connected" ? Theme.colors.successText
                             : networkBox.phase === "unavailable" || networkBox.phase === "notFound"
                               || networkBox.phase === "noWifi" || networkBox.phase === "needsWireless"
                               ? Theme.colors.dangerText : Theme.colors.textSecondary
                        text: {
                            switch (networkBox.phase) {
                            case "enabling":
                                return qsTr("Turning on network debugging on %1…").arg(networkBox.phoneName)
                            case "searching":
                                return qsTr("%1 takes adb connections over the network until it restarts. Unplug the "
                                            + "cable and keep the phone on the same network as this computer; "
                                            + "GameScrcpy connects to it.")
                                       .arg(networkBox.phoneName)
                            case "connected":
                                return qsTr("Connected to %1 at %2.")
                                       .arg(networkBox.phoneName).arg(WirelessController.networkAddress)
                            case "noWifi":
                                return qsTr("%1 is not on Wi-Fi, so it cannot be reached over the network. Join a "
                                            + "Wi-Fi network on the phone and choose Connect over the network "
                                            + "again.").arg(networkBox.phoneName)
                            case "needsWireless":
                                return qsTr("%1 is on Android 16 or later, which no longer takes the plain adb port. "
                                            + "Open Developer options on the phone, turn on Wireless debugging, "
                                            + "then choose Connect over the network again.")
                                       .arg(networkBox.phoneName)
                            case "unavailable":
                                return qsTr("Network debugging could not be turned on for %1.").arg(networkBox.phoneName)
                            case "notFound":
                                return qsTr("%1 was not found on the network within 5 minutes. Check that it is on "
                                            + "the same network as this computer, then connect it with USB and "
                                            + "choose Connect over the network again.").arg(networkBox.phoneName)
                            }
                            return ""
                        }

                        HoverHandler {
                            id: networkHover
                        }

                        Tooltip {
                            text: networkBox.phoneName
                            detail: qsTr("adb: %1").arg(WirelessController.networkDetail)
                            visible: networkHover.hovered && WirelessController.networkDetail !== ""
                        }
                    }

                    Button {
                        objectName: "networkSearchStop"
                        tone: "ghost"
                        small: true
                        text: networkBox.looking ? qsTr("Stop looking") : qsTr("Dismiss")
                        onClicked: WirelessController.stopNetworkSearch()
                    }
                }
            }
        }
    }
}
