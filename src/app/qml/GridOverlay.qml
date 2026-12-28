pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Dialogs
import QtQuick.Templates as T
import GameScrcpy.Theme
import GameScrcpy.Controls
import GameScrcpy.Icons
import GameScrcpy.App

Item {
    id: overlay

    property var cells: []
    property var adbPresets: []
    readonly property var chosen: overlay.cells.find(entry => entry.master === true) ?? null
    readonly property real topInset: titleBar.height
    readonly property int footerHeight: Theme.size.control
    readonly property int footerNudge: 2
    readonly property int edge: 0
    readonly property int gap: Theme.space.sm
    readonly property int margin: Theme.space.sm
    readonly property int inset: 0
    readonly property bool popupOpen: cellMenu.visible || syncDialog.visible || remarkEdit.visible || adbMenu.visible
                                      || adbDialog.visible || apkDialog.visible || presetsDialog.visible
    readonly property rect noticeArea: notice.visible ? Qt.rect(notice.x, notice.y, notice.width, notice.height)
                                                      : Qt.rect(0, 0, 0, 0)
    readonly property var syncHues: ["azure", "teal", "rose", "lime", "amber", "orange"].filter(
                                        hue => Theme.toneHues[hue] !== Theme.accentName)
    readonly property bool allFollowChecked: {
        let total = 0
        let checked = 0
        for (const entry of overlay.cells) {
            if (entry.separate === true)
                continue
            total++
            if (entry.checked === true)
                checked++
        }
        return total > 0 && total === checked
    }

    signal releaseWanted()

    function toast(text, icon) {
        if (notice.visible)
            notice.close()
        notice.iconName = icon ?? ""
        notice.show(text, "info")
    }

    function cellOf(serial: string): var {
        return overlay.cells.find(entry => entry.serial === serial) ?? null
    }

    function hueOf(tone: int): string {
        return tone >= 0 && overlay.syncHues.length > 0 ? overlay.syncHues[tone % overlay.syncHues.length] : ""
    }

    function openMenu(button: Item, serial: string) {
        cellMenu.serial = serial
        const corner = button.mapToItem(overlay, button.width, button.height)
        cellMenu.x = corner.x - cellMenu.width
        cellMenu.y = corner.y + Theme.space.xs
        cellMenu.open()
    }

    function checkedCells(): var {
        return overlay.cells.filter(entry => entry.checked === true && entry.separate !== true)
    }

    function requireSelection(): bool {
        if (overlay.checkedCells().length > 0)
            return true
        overlay.toast(qsTr("Select at least one phone in the grid first"), "triangle-alert")
        return false
    }

    function openAdbMenu() {
        const corner = adbButton.mapToItem(overlay, 0, adbButton.height)
        adbMenu.x = corner.x
        adbMenu.y = corner.y + Theme.space.xs
        adbMenu.open()
    }

    function openAdbCommand() {
        if (overlay.requireSelection())
            adbDialog.openCommand()
    }

    function openAdbPresets() {
        presetsDialog.show()
    }

    function reloadPresets() {
        overlay.adbPresets = DeviceManager.gridAdbPresets()
    }

    function savePresets(list) {
        DeviceManager.setGridAdbPresets(list)
        overlay.reloadPresets()
    }

    function chooseApk() {
        if (overlay.requireSelection())
            apkDialog.open()
    }

    function chooseUpload() {
        if (overlay.requireSelection())
            uploadDialog.open()
    }

    function reportAdbProblem(problem: string) {
        if (problem === "selection")
            overlay.toast(qsTr("Select at least one phone in the grid first"), "triangle-alert")
        else if (problem === "command")
            overlay.toast(qsTr("Enter an adb shell command"), "triangle-alert")
        else if (problem === "files")
            overlay.toast(qsTr("Choose at least one local file"), "triangle-alert")
        else
            overlay.toast(qsTr("Choose a local APK file"), "triangle-alert")
    }

    function startAdbShell(command: string) {
        const operation = DeviceManager.gridAdbShell(command)
        if (operation.problem !== undefined) {
            overlay.reportAdbProblem(operation.problem)
            return
        }
        adbDialog.start(operation, true)
        overlay.toast(qsTr("Running ADB command on %n phone(s)", "", operation.targets.length), "terminal")
    }

    function startApkInstall(file, root) {
        const operation = DeviceManager.gridAdbInstall(String(file), root === true)
        if (operation.problem !== undefined) {
            overlay.reportAdbProblem(operation.problem)
            return
        }
        adbDialog.start(operation, true)
        overlay.toast(root === true ? qsTr("Installing APK (root) on %n phone(s)", "", operation.targets.length)
                                    : qsTr("Installing APK on %n phone(s)", "", operation.targets.length), "package")
    }

    function startFileUpload(files) {
        const operation = DeviceManager.gridAdbPush(files)
        if (operation.problem !== undefined) {
            overlay.reportAdbProblem(operation.problem)
            return
        }
        adbDialog.start(operation, true)
        overlay.toast(qsTr("Uploading files to %n phone(s)", "", operation.targets.length), "share")
    }

    function openSync(serial: string) {
        if (serial === "")
            return
        internal.syncSerial = serial
        syncDialog.show()
    }

    function connectOverNetwork(serial: string) {
        if (serial === "")
            return
        const found = overlay.cellOf(serial)
        const name = found !== null && found.name !== "" ? found.name : serial
        internal.networkName = name
        internal.networkWaiting = true
        WirelessController.connectOverNetwork(serial, name)
        overlay.toast(qsTr("Turning on network debugging on %1…").arg(name), "link")
    }

    function editRemark(serial: string, at: Item) {
        if (serial === "")
            return
        const corner = at.mapToItem(overlay, 0, 0)
        internal.remarkSerial = serial
        remarkEdit.x = corner.x
        remarkEdit.y = corner.y
        remarkEdit.width = at.width
        remarkEdit.height = at.height
        remarkEdit.text = overlay.cellOf(serial)?.remark ?? ""
        remarkEdit.visible = true
        remarkEdit.forceActiveFocus()
        remarkEdit.selectAll()
    }

    function commitRemark() {
        if (!remarkEdit.visible)
            return
        DeviceManager.setDeviceRemark(internal.remarkSerial, remarkEdit.text)
        remarkEdit.visible = false
    }

    function cancelRemark() {
        remarkEdit.visible = false
    }

    objectName: "gridOverlay"
    Window.onWindowChanged: internal.attachChrome()
    Component.onCompleted: {
        internal.attachChrome()
        overlay.reloadPresets()
    }
    onCellsChanged: {
        if (cellMenu.visible && overlay.cellOf(cellMenu.serial) === null)
            cellMenu.close()
        if (syncDialog.visible && overlay.cellOf(internal.syncSerial) === null)
            syncDialog.close()
    }

    Connections {
        target: DeviceManager

        function onRebootFailed(serial) {
            overlay.toast(qsTr("Could not reboot %1").arg(serial), "triangle-alert")
        }

        function onGridAdbUpdated(run, result) {
            adbDialog.update(run, result)
        }
    }

    Connections {
        target: WirelessController

        function onConnectAllChanged() {
            if (WirelessController.connectAllState !== "connected" &&
                WirelessController.connectAllState !== "partial")
                return
            const phones = WirelessController.connectAllTotal - WirelessController.connectAllFailed
            overlay.toast(phones > 0 ? qsTr("Connected to %1 phone(s)").arg(phones)
                                     : qsTr("No phone answered"),
                          phones > 0 ? "link" : "triangle-alert")
        }

        function onNetworkChanged() {
            if (!internal.networkWaiting)
                return
            const state = WirelessController.networkState
            if (state === "connected") {
                internal.networkWaiting = false
                overlay.toast(qsTr("Connected to %1.").arg(internal.networkName), "check")
            } else if (state === "notFound") {
                internal.networkWaiting = false
                overlay.toast(qsTr("Cannot find %1. Check the address and the network.").arg(internal.networkName),
                              "triangle-alert")
            } else if (state === "unavailable") {
                internal.networkWaiting = false
                overlay.toast(qsTr("Network debugging could not be turned on for %1.").arg(internal.networkName),
                              "triangle-alert")
            } else if (state === "noWifi") {
                internal.networkWaiting = false
                overlay.toast(qsTr("%1 is not on Wi-Fi, so it cannot be reached over the network.").arg(internal.networkName),
                              "triangle-alert")
            } else if (state === "needsWireless") {
                internal.networkWaiting = false
                overlay.toast(qsTr("%1 is on Android 16 or later: turn on Wireless debugging in its Developer options, "
                                   + "then try again.").arg(internal.networkName),
                              "triangle-alert")
            }
        }
    }

    QtObject {
        id: internal

        property bool chromeAttached: false
        property string syncSerial
        property string remarkSerial
        property bool networkWaiting: false
        property string networkName

        function attachChrome() {
            if (chromeAttached || overlay.Window.window === null)
                return
            chrome.window = overlay.Window.window
            chromeAttached = chrome.attach()
            if (chromeAttached) {
                for (const control of [retryButton, installButton, uploadButton, actions, adbButton])
                    chrome.setHitTestVisible(control, true)
            }
        }
    }

    Binding {
        target: selectAll
        property: "checked"
        value: overlay.allFollowChecked
    }

    TextField {
        id: remarkEdit

        objectName: "gridRemarkEdit"
        visible: false
        z: 10
        dense: true
        bare: true
        placeholderText: qsTr("Number or name")
        onAccepted: overlay.commitRemark()
        onActiveFocusChanged: {
            if (!activeFocus && visible)
                overlay.cancelRemark()
        }
        Keys.onEscapePressed: overlay.cancelRemark()
    }

    WindowChrome {
        id: chrome

        titleBar: titleBar
        minimizeButton: minimizeButton
        maximizeButton: maximizeButton
        closeButton: closeButton
        darkMode: Theme.dark
    }

    Binding {
        target: overlay.Window.window
        property: "color"
        value: Theme.colors.bgBase
        when: overlay.Window.window !== null
    }

    CommandState {
        id: muteCommand

        command: "device.mute"
        target: cellMenu.serial
    }

    CommandState {
        id: menuFollowCommand

        command: "device.orientation.follow"
        target: cellMenu.serial
    }

    CommandState {
        id: menuPortraitCommand

        command: "device.orientation.portrait"
        target: cellMenu.serial
    }

    CommandState {
        id: menuLandscapeCommand

        command: "device.orientation.landscape"
        target: cellMenu.serial
    }

    CommandState {
        id: networkCommand

        command: "device.network"
        target: cellMenu.serial
    }

    CommandState {
        id: appsCommand

        command: "device.apps"
        target: cellMenu.serial
    }

    Item {
        id: titleBar

        objectName: "gridTitleBar"
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: Theme.size.control + 2 * Theme.size.stroke

        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: Theme.size.stroke
            color: Theme.colors.strokeSubtle
        }

        Button {
            id: adbButton

            objectName: "gridAdb"
            anchors.left: parent.left
            anchors.leftMargin: Theme.space.md
            anchors.verticalCenter: parent.verticalCenter
            small: true
            tone: "ghost"
            iconName: "terminal"
            text: ""
            toolTip: qsTr("ADB tools for checked phones")
            onClicked: overlay.openAdbMenu()
        }

        Text {
            id: gridTitle

            objectName: "gridTitle"
            anchors.left: adbButton.right
            anchors.leftMargin: Theme.space.sm
            anchors.verticalCenter: parent.verticalCenter
            width: Math.max(0, Math.min(implicitWidth, actions.x - x - Theme.space.md))
            textFormat: Text.PlainText
            text: overlay.Window.window !== null ? overlay.Window.window.title : ""
            elide: Text.ElideRight
            color: Theme.colors.textSecondary
            font.pixelSize: Theme.type.caption.size
            font.weight: Font.Medium
        }

        Button {
            id: retryButton

            objectName: "gridRetry"
            anchors.left: gridTitle.right
            anchors.leftMargin: Theme.space.sm
            anchors.verticalCenter: parent.verticalCenter
            small: true
            tone: "ghost"
            iconName: "refresh-cw"
            text: ""
            toolTip: qsTr("Reconnect disconnected devices")
            onClicked: {
                // Phones that dropped off Wi-Fi are gone from adb's list, so the retry
                // below cannot see them: ask each of them for a connection again.
                // Hand over every remembered address: the controller asks adb who is really
                // attached, which is fresher than this window's online list right after a drop.
                const addresses = []
                for (const entry of AppSettings.recentConnections)
                    addresses.push(String(entry.address))
                const wireless = WirelessController.connectAll(addresses)
                const count = DeviceManager.retryGridConnections()
                const total = count + wireless
                overlay.toast(total > 0 ? qsTr("Reconnecting %1 phone(s)").arg(total)
                                        : DeviceManager.hasPendingReconnects() ? qsTr("Scanning for phones...")
                                                                               : qsTr("Nothing to reconnect"))
            }
        }

        Button {
            id: installButton

            objectName: "gridInstall"
            anchors.left: retryButton.right
            anchors.leftMargin: Theme.space.sm
            anchors.verticalCenter: parent.verticalCenter
            small: true
            tone: "ghost"
            iconName: "import"
            text: ""
            toolTip: qsTr("Install APK…")
            onClicked: overlay.chooseApk()
        }

        Button {
            id: uploadButton

            objectName: "gridUpload"
            anchors.left: installButton.right
            anchors.leftMargin: Theme.space.sm
            anchors.verticalCenter: parent.verticalCenter
            small: true
            tone: "ghost"
            iconName: "share"
            text: ""
            toolTip: qsTr("Upload files…")
            onClicked: overlay.chooseUpload()
        }

        Row {
            id: captions

            anchors.right: parent.right
            anchors.top: parent.top
            height: parent.height

            CaptionButton {
                id: minimizeButton

                height: parent.height
                glyph: "\uE921"
                onClicked: overlay.Window.window.showMinimized()
            }

            CaptionButton {
                id: maximizeButton

                height: parent.height
                glyph: overlay.Window.visibility === Window.Maximized ? "\uE923" : "\uE922"
                onClicked: {
                    if (overlay.Window.visibility === Window.Maximized)
                        overlay.Window.window.showNormal()
                    else
                        overlay.Window.window.showMaximized()
                }
            }

            CaptionButton {
                id: closeButton

                height: parent.height
                glyph: "\uE8BB"
                destructive: true
                onClicked: overlay.Window.window.close()
            }
        }

        Row {
            id: actions

            anchors.right: captions.left
            anchors.rightMargin: Theme.space.sm
            anchors.verticalCenter: parent.verticalCenter
            spacing: Theme.space.sm

            Button {
                id: settingsButton

                objectName: "gridSettings"
                anchors.verticalCenter: parent.verticalCenter
                small: true
                tone: "ghost"
                iconName: "settings-2"
                text: ""
                toolTip: qsTr("Settings")
                onClicked: AiAssistant.openSettings()
            }

            Checkbox {
                id: selectAll

                objectName: "gridSelectAll"
                anchors.verticalCenter: parent.verticalCenter
                text: qsTr("Select all")
                onClicked: DeviceManager.setGridFollowAll(checked)
            }

            Button {
                id: invertSelect

                objectName: "gridInvertSelect"
                anchors.verticalCenter: parent.verticalCenter
                tone: "ghost"
                small: true
                text: qsTr("Invert selection")
                enabled: overlay.cells.some(entry => entry.separate !== true)
                onClicked: DeviceManager.invertGridFollow()
            }

            Button {
                id: selectNone

                objectName: "gridSelectNone"
                anchors.verticalCenter: parent.verticalCenter
                tone: "ghost"
                small: true
                text: qsTr("Select none")
                onClicked: DeviceManager.setGridFollowAll(false)
            }
        }
    }

    component CellButton: T.AbstractButton {
        id: button

        property string iconName
        property string tip
        property bool selected: false
        // Shrinks in a narrow cell so every button still fits in the footer.
        property int box: Theme.size.controlSmall

        width: box
        height: box
        hoverEnabled: true
        focusPolicy: Qt.TabFocus
        Accessible.name: tip

        Tooltip {
            y: -Theme.size.tooltip
            text: button.tip
            visible: button.tip !== "" && button.hovered && !button.down
        }

        contentItem: Item {
            // Qt stretches the content item to the whole button. Keep the glyph at its
            // natural size and centred so it lines up with the remark text.
            Icon {
                width: Theme.size.iconSmall
                height: Theme.size.iconSmall
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.verticalCenter: parent.verticalCenter
                anchors.verticalCenterOffset: 1
                name: button.iconName
                size: Theme.size.iconSmall
                color: !button.enabled ? Theme.colors.textTertiary
                     : button.selected ? Theme.colors.accentText
                     : button.hovered ? Theme.colors.textPrimary : Theme.colors.textSecondary
            }
        }

        background: Rectangle {
            radius: Theme.radius.xs
            color: button.hovered ? Theme.colors.statePress : "transparent"
        }
    }

    Repeater {
        model: overlay.cells.length

        delegate: Item {
            id: cell

            required property int index
            readonly property var entry: overlay.cells[index] ?? ({})
            readonly property bool chosen: entry.master === true
            readonly property bool away: entry.separate === true
            readonly property real rate: entry.rate ?? -1
            readonly property bool selected: !away && entry.checked === true
            readonly property bool following: !chosen && selected
            readonly property bool narrow: width < 300
            readonly property bool cramped: width < 180
            // A narrow cell cannot hold the dot, the name and six buttons at their usual size, and
            // hiding buttons there was worse than a tighter footer: the screen and pop-out buttons
            // were out of reach exactly when the window was shrunk. The buttons shrink instead, in
            // two steps, so none of them ever leaves the footer.
            readonly property int buttonSize: cramped ? 20 : narrow ? 22 : Theme.size.controlSmall
            readonly property real labelInset: narrow ? Theme.space.md
                                                     : Theme.space.md + Theme.size.pillDot + Theme.space.sm
            // The strip between the name and the buttons is there for the follow-master click.
            // A narrow cell gives up most of it so the buttons keep their room instead.
            readonly property real middleGap: narrow ? Theme.space.xs
                                                     : Theme.size.controlSmall * 2 + Theme.space.md
            // The phone picture keeps its own aspect ratio, so the frame follows it
            // instead of the whole cell. Without a live picture the whole cell is framed.
            readonly property bool hasPicture: (entry.pictureWidth ?? 0) > 0 && (entry.pictureHeight ?? 0) > 0
            readonly property real frameX: hasPicture ? (entry.pictureX ?? 0) - x - Theme.size.edgeLine : 0
            readonly property real frameY: hasPicture ? (entry.pictureY ?? 0) - y - Theme.size.edgeLine : 0
            readonly property real frameW: hasPicture ? (entry.pictureWidth ?? 0) + 2 * Theme.size.edgeLine : width
            readonly property real frameH: hasPicture ? (entry.pictureHeight ?? 0) + 2 * Theme.size.edgeLine : height

            objectName: "gridCell"
            x: entry.x ?? 0
            y: entry.y ?? 0
            width: entry.width ?? 0
            height: entry.height ?? 0

            CommandState { id: backCommand; command: "device.back"; target: cell.entry.serial ?? "" }
            CommandState { id: homeCommand; command: "device.home"; target: cell.entry.serial ?? "" }
            CommandState { id: recentCommand; command: "device.appSwitch"; target: cell.entry.serial ?? "" }
            CommandState { id: screenCommand; command: "device.screenOff"; target: cell.entry.serial ?? "" }

            Rectangle {
                id: gridFrame

                // Selection is the blue line for every phone, the master included; the orange halo
                // marks the master on its own so the two states can show at the same time.
                readonly property color line: cell.selected ? Theme.colors.info : Theme.colors.strokeStrong
                readonly property color halo: cell.chosen ? Theme.colors.accent
                                            : cell.selected ? Theme.colors.info : "transparent"
                objectName: "gridFrame"
                anchors.fill: parent
                radius: Theme.radius.lg
                color: Theme.colors.bgRaised
            }

            Rectangle {
                objectName: "gridPicture"

                readonly property real pad: overlay.inset + overlay.edge

                x: pad
                y: pad
                width: Math.max(0, parent.width - 2 * pad)
                height: Math.max(0, parent.height - overlay.footerHeight - 2 * pad)
                topLeftRadius: Math.max(0, Theme.radius.lg - pad)
                topRightRadius: Math.max(0, Theme.radius.lg - pad)
                color: Theme.colors.bgSunken
            }

            Rectangle {
                objectName: "gridFrameHalo"
                x: cell.frameX
                y: cell.frameY
                width: cell.frameW
                height: cell.frameH
                radius: Theme.radius.xs
                color: "transparent"
                border.width: Theme.size.edgeLine * 2 + Theme.size.stroke
                border.color: gridFrame.halo
                opacity: cell.chosen ? 0.32 : 0.18
            }

            Rectangle {
                objectName: "gridFrameLine"
                x: cell.frameX
                y: cell.frameY
                width: cell.frameW
                height: cell.frameH
                radius: Theme.radius.xs
                color: "transparent"
                border.width: Theme.size.edgeLine
                border.color: gridFrame.line
            }

            Item {
                id: footer

                objectName: "gridFooter"
                y: Math.max(0, parent.height - overlay.footerHeight)
                width: parent.width
                height: overlay.footerHeight

                Rectangle {
                    x: overlay.inset
                    anchors.top: parent.top
                    width: Math.max(0, parent.width - 2 * overlay.inset)
                    height: Theme.size.stroke
                    color: Theme.colors.strokeSubtle
                }

                Rectangle {
                    id: dot

                    objectName: "gridStatusDot"
                    visible: !cell.narrow
                    x: Theme.space.md
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.verticalCenterOffset: overlay.footerNudge
                    width: Theme.size.pillDot
                    height: width
                    radius: width / 2
                    color: cell.entry.tone === "warn" ? Theme.colors.warning
                         : cell.entry.tone === "ok" ? Theme.colors.success : Theme.colors.textTertiary
                }

                Item {
                    id: labelArea

                    // Positioned with an explicit width rather than anchored on both sides: a
                    // narrow cell would otherwise give it a negative width, and everything inside
                    // (the screen button above all) would stop being laid out or clicked.
                    x: cell.labelInset
                    width: Math.max(0, buttonRow.x - x - cell.middleGap)
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.verticalCenterOffset: overlay.footerNudge
                    height: Math.max(0, overlay.footerHeight - 2 * Theme.space.xxs)

                    Text {
                        id: nameText

                        objectName: "gridName"
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        height: Theme.size.controlSmall
                        width: Math.max(0, Math.min(implicitWidth, labelArea.width
                                     - (screenButton.visible ? screenButton.width + Theme.space.xs : 0)))
                        textFormat: Text.PlainText
                        text: {
                            const remark = cell.entry.remark ?? ""
                            return remark !== "" ? remark : (cell.entry.name ?? "")
                        }
                        elide: Text.ElideRight
                        verticalAlignment: Text.AlignVCenter
                        color: cell.chosen ? Theme.colors.accentText : Theme.colors.textPrimary
                        font.pixelSize: Theme.type.caption.size
                        font.weight: Font.DemiBold
                    }

                    MouseArea {
                        anchors.fill: nameText
                        acceptedButtons: Qt.LeftButton
                        onDoubleClicked: overlay.editRemark(cell.entry.serial ?? "", labelArea)
                    }

                    CellButton {
                        id: screenButton

                        objectName: "gridScreen"
                        x: Math.max(0, Math.min(nameText.width + Theme.space.xs,
                                   labelArea.width - width))
                        anchors.verticalCenter: parent.verticalCenter
                        box: cell.buttonSize
                        iconName: "power"
                        tip: screenCommand.title
                        enabled: screenCommand.enabled
                        onClicked: DeviceManager.gridScreen(cell.entry.serial ?? "", !screenCommand.checked)
                    }
                }

                Item {
                    id: midArea

                    // Follow the last thing the row drew instead of the padded label box, so the
                    // clickable strip grows with the window and no gap in the footer is dead.
                    // Position it rather than anchoring both edges: in a narrow cell the right
                    // edge can sit left of the left edge, and an anchored item would then get a
                    // negative width and silently stop responding.
                    readonly property real labelRight: labelArea.x
                                                       + (screenButton.visible
                                                          ? screenButton.x + screenButton.width
                                                          : nameText.x + nameText.width)
                    x: Math.min(labelRight + Theme.space.xs, buttonRow.x)
                    width: Math.max(0, buttonRow.x - x - Theme.space.xs)
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.verticalCenterOffset: overlay.footerNudge
                    height: parent.height

                    MouseArea {
                        id: midClick

                        anchors.fill: parent
                        hoverEnabled: true
                        acceptedButtons: Qt.LeftButton
                        onClicked: DeviceManager.toggleGridFollow(cell.entry.serial ?? "")

                        Tooltip {
                            y: -Theme.size.tooltip
                            text: cell.chosen ? (cell.selected ? qsTr("Uncheck the master") : qsTr("Check the master"))
                                              : cell.following ? qsTr("Stop following the master")
                                                               : qsTr("Follow the master")
                            visible: midClick.containsMouse && !midClick.pressed
                        }
                    }
                }

                Row {
                    id: buttonRow

                    anchors.right: parent.right
                    anchors.rightMargin: Theme.space.xs
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.verticalCenterOffset: overlay.footerNudge
                    spacing: cell.narrow ? 0 : Theme.space.xxs

                    CellButton {
                        objectName: "gridPaw"
                        box: cell.buttonSize
                        iconName: "paw-print"
                        selected: cell.chosen
                        tip: cell.chosen ? qsTr("Stop being the master") : qsTr("Make this the master")
                        onClicked: DeviceManager.setGridMaster(cell.entry.serial ?? "")
                    }

                    CellButton {
                        objectName: "gridBack"
                        box: cell.buttonSize
                        iconName: "arrow-left"
                        tip: qsTr("Back")
                        enabled: backCommand.enabled
                        onClicked: DeviceManager.gridNavigation(cell.entry.serial ?? "", "back")
                    }

                    CellButton {
                        objectName: "gridRecents"
                        box: cell.buttonSize
                        iconName: "square"
                        tip: qsTr("Recent apps")
                        enabled: recentCommand.enabled
                        onClicked: DeviceManager.gridNavigation(cell.entry.serial ?? "", "appSwitch")
                    }

                    CellButton {
                        objectName: "gridHome"
                        box: cell.buttonSize
                        iconName: "house"
                        tip: qsTr("Home")
                        enabled: homeCommand.enabled
                        onClicked: DeviceManager.gridNavigation(cell.entry.serial ?? "", "home")
                    }

                    CellButton {
                        id: moreButton

                        objectName: "gridMore"
                        box: cell.buttonSize
                        iconName: "ellipsis"
                        tip: qsTr("More")
                        onClicked: overlay.openMenu(moreButton, cell.entry.serial ?? "")
                    }

                    CellButton {
                        objectName: "gridExpand"
                        box: cell.buttonSize
                        iconName: "popout"
                        tip: qsTr("Open in its own window")
                        onClicked: DeviceManager.showWindow(cell.entry.serial ?? "")
                    }
                }
            }

            Column {
                objectName: "gridSeparate"
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.verticalCenter: parent.verticalCenter
                anchors.verticalCenterOffset: -overlay.footerHeight / 2
                width: Math.max(0, parent.width - 2 * Theme.space.md)
                visible: cell.away
                spacing: Theme.space.sm

                Icon {
                    anchors.horizontalCenter: parent.horizontalCenter
                    name: "popout"
                    size: Theme.size.iconLarge
                    color: Theme.colors.textTertiary
                }

                Text {
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    textFormat: Text.PlainText
                    text: qsTr("In its own window · double-click to bring it back")
                    wrapMode: Text.Wrap
                    color: Theme.colors.textSecondary
                    font.pixelSize: Theme.type.label.size
                    font.weight: Font.Medium
                }
            }
        }
    }

    Column {
        objectName: "gridEmpty"
        anchors.centerIn: parent
        anchors.verticalCenterOffset: overlay.topInset / 2
        visible: overlay.cells.length === 0
        spacing: Theme.space.lg

        Icon {
            anchors.horizontalCenter: parent.horizontalCenter
            name: "layout-grid"
            size: Theme.size.iconHero
            color: Theme.colors.textTertiary
        }

        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            textFormat: Text.PlainText
            text: qsTr("No phone is mirroring")
            color: Theme.colors.textSecondary
            font.pixelSize: Theme.type.body.size
        }
    }

    Menu {
        id: cellMenu

        property string serial

        objectName: "gridCellMenu"
        modal: true
        dim: false

        MenuItem {
            objectName: "gridMenuVolume"
            iconName: muteCommand.checked ? "volume-x" : "volume-2"
            text: qsTr("Volume")
            description: muteCommand.checked ? qsTr("Muted") : qsTr("Sound on")
            enabled: muteCommand.enabled
            onTriggered: muteCommand.trigger()
        }

        MenuSeparator {}

        Item {
            implicitWidth: orientationLabel.implicitWidth + 2 * (Theme.space.sm + Theme.space.xxs)
            implicitHeight: Theme.size.pill + Theme.space.xs
            height: visible ? implicitHeight : 0
            visible: menuFollowCommand.enabled

            Text {
                id: orientationLabel

                x: Theme.space.sm + Theme.space.xxs
                anchors.bottom: parent.bottom
                textFormat: Text.PlainText
                text: qsTr("Orientation")
                color: Theme.colors.textTertiary
                font.pixelSize: Theme.type.caption.size
                font.weight: Font.DemiBold
            }
        }

        CommandMenuItem {
            objectName: "gridMenuOrientationFollow"
            commandState: menuFollowCommand
            choice: true
        }

        CommandMenuItem {
            objectName: "gridMenuOrientationPortrait"
            commandState: menuPortraitCommand
            choice: true
        }

        CommandMenuItem {
            objectName: "gridMenuOrientationLandscape"
            commandState: menuLandscapeCommand
            choice: true
        }

        MenuSeparator {}

        MenuItem {
            objectName: "gridMenuReboot"
            iconName: "refresh-cw"
            text: qsTr("Reboot this phone")
            onTriggered: {
                const entry = overlay.cellOf(cellMenu.serial)
                overlay.toast(qsTr("Rebooting %1").arg(entry?.name ?? cellMenu.serial), "refresh-cw")
                DeviceManager.rebootDevice(cellMenu.serial)
            }
        }

        MenuItem {
            objectName: "gridMenuApps"
            iconName: "layout-grid"
            text: qsTr("Apps…")
            enabled: appsCommand.enabled
            onTriggered: appsCommand.trigger()
        }

        MenuItem {
            objectName: "gridMenuDisconnect"
            danger: true
            iconName: "x"
            text: qsTr("Disconnect this phone")
            onTriggered: DeviceManager.disconnectDevice(cellMenu.serial)
        }

        MenuSeparator {
            visible: networkCommand.enabled
            height: visible ? implicitHeight : 0
        }

        MenuItem {
            objectName: "gridMenuNetwork"
            visible: networkCommand.enabled
            height: visible ? implicitHeight : 0
            iconName: networkCommand.icon
            text: networkCommand.title
            onTriggered: overlay.connectOverNetwork(cellMenu.serial)
        }
    }

    Menu {
        id: adbMenu

        objectName: "gridAdbMenu"
        modal: true
        dim: false

        MenuItem {
            objectName: "gridAdbCommand"
            iconName: "terminal"
            text: qsTr("Run ADB command…")
            onTriggered: overlay.openAdbCommand()
        }

        MenuSeparator {
            visible: presetInstantiator.count > 0
            height: visible ? implicitHeight : 0
        }

        Instantiator {
            id: presetInstantiator

            model: overlay.adbPresets

            delegate: MenuItem {
                required property var modelData

                iconName: "terminal"
                text: modelData.name !== "" ? modelData.name : modelData.command
                description: modelData.name !== "" ? modelData.command : ""
                onTriggered: overlay.startAdbShell(modelData.command)
            }

            onObjectAdded: (index, object) => adbMenu.insertItem(index + 1, object as Item)
            onObjectRemoved: (index, object) => adbMenu.removeItem(object as Item)
        }

        MenuItem {
            objectName: "gridAdbPresets"
            iconName: "sliders-horizontal"
            text: qsTr("Manage preset commands…")
            onTriggered: overlay.openAdbPresets()
        }
    }

    GridAdbDialog {
        id: adbDialog

        onRunRequested: command => overlay.startAdbShell(command)
        onBatchCompleted: (text, icon) => overlay.toast(text, icon)
    }

    GridAdbPresetsDialog {
        id: presetsDialog

        onSaved: list => overlay.savePresets(list)
    }

    FileDialog {
        id: apkDialog

        title: qsTr("Choose an APK to install on the checked phones")
        fileMode: FileDialog.OpenFile
        nameFilters: [qsTr("Android apps (*.apk)")]
        onAccepted: overlay.startApkInstall(apkDialog.selectedFile, DeviceManager.rootInstallEnabled)
    }

    FileDialog {
        id: uploadDialog

        title: qsTr("Choose files to upload to the Download folder of the checked phones")
        fileMode: FileDialog.OpenFiles
        onAccepted: overlay.startFileUpload(uploadDialog.selectedFiles)
    }

    SyncDialog {
        id: syncDialog

        serial: internal.syncSerial
        syncing: overlay.cellOf(internal.syncSerial)?.syncRole === "master"
        onNotified: message => overlay.toast(message, "triangle-alert")
    }

    Toast {
        id: notice

        capsule: true
        y: overlay.topInset + Theme.space.sm
    }
}
