pragma ComponentBehavior: Bound

import QtQuick
import GameScrcpy.Theme
import GameScrcpy.Controls
import GameScrcpy.Icons

Dialog {
    id: dialog

    property string page: "edit"
    property var activeRun: 0
    property var rows: []
    property string subject

    readonly property bool editing: page === "edit"
    readonly property real bodyLimit: (dialog.parent ? dialog.parent.height : 0) - 2 * Theme.space.x6l
                                      - dialog.implicitHeaderHeight - dialog.implicitFooterHeight
                                      - dialog.topPadding - dialog.bottomPadding

    signal runRequested(string command)
    signal batchCompleted(string text, string icon)

    function openCommand() {
        dialog.page = "edit"
        dialog.activeRun = 0
        dialog.rows = []
        dialog.subject = ""
        dialog.open()
    }

    function start(operation, background) {
        dialog.activeRun = operation.run
        dialog.page = operation.kind
        dialog.subject = operation.kind === "install" || operation.kind === "push" ? operation.name : operation.command
        const next = []
        for (const target of operation.targets) {
            next.push({id: target.id,
                       serial: target.serial,
                       name: target.name,
                       state: "queued",
                       done: 0,
                       total: 0,
                       message: "",
                       exitCode: -1,
                       out: "",
                       err: ""})
        }
        dialog.rows = next
        if (background) {
            dialog.close()
        } else {
            dialog.open()
        }
    }

    function update(run, result) {
        if (dialog.editing || run !== dialog.activeRun)
            return
        let found = false
        const next = dialog.rows.map(entry => {
            if (entry.id !== result.id)
                return entry
            found = true
            return Object.assign({}, entry, result)
        })
        if (!found)
            return
        dialog.rows = next
        if (!next.every(entry => entry.state === "done" || entry.state === "failed" || entry.state === "cancelled"))
            return
        const failed = next.filter(entry => entry.state !== "done").length
        const total = next.length
        if (dialog.page === "install") {
            dialog.batchCompleted(qsTr("APK installation finished: %1 succeeded, %2 failed").arg(total - failed).arg(failed),
                             failed > 0 ? "triangle-alert" : "check")
        } else if (dialog.page === "push") {
            dialog.batchCompleted(qsTr("File upload finished: %1 succeeded, %2 failed").arg(total - failed).arg(failed),
                             failed > 0 ? "triangle-alert" : "check")
        } else {
            dialog.batchCompleted(qsTr("ADB command finished: %1 succeeded, %2 failed").arg(total - failed).arg(failed),
                             failed > 0 ? "triangle-alert" : "check")
        }
    }

    function statusOf(entry) {
        if (entry.state === "queued")
            return qsTr("Waiting")
        if (entry.state === "copying") {
            const percent = entry.total > 0 ? Math.round(100 * entry.done / entry.total) : 0
            return qsTr("Copying %1%").arg(percent)
        }
        if (entry.state === "installing")
            return qsTr("Installing…")
        if (entry.state === "running" && dialog.page === "push") {
            const percent = entry.total > 0 ? Math.round(100 * entry.done / entry.total) : 0
            return qsTr("Uploading %1%").arg(percent)
        }
        if (entry.state === "done")
            return dialog.page === "install" ? qsTr("Installed")
                 : dialog.page === "push" ? qsTr("Uploaded") : qsTr("Exit code %1").arg(entry.exitCode)
        if (entry.state === "failed") {
            if (dialog.page === "install" || dialog.page === "push")
                return entry.message !== "" ? entry.message : qsTr("Failed")
            return entry.exitCode >= 0 ? qsTr("Exit code %1").arg(entry.exitCode) : qsTr("Connection failed")
        }
        if (entry.state === "cancelled")
            return qsTr("Cancelled")
        return qsTr("Running…")
    }

    function outputOf(entry) {
        const sections = []
        if (entry.out !== "")
            sections.push(qsTr("Standard output") + "\n" + entry.out)
        if (entry.err !== "")
            sections.push(qsTr("Error output") + "\n" + entry.err)
        if (entry.message !== "" && !(dialog.page === "install" && entry.state === "failed"))
            sections.push(entry.message)
        if (sections.length === 0 && (entry.state === "done" || entry.state === "failed"))
            return qsTr("No output")
        return sections.join("\n\n")
    }

    objectName: "gridAdbDialog"
    title: dialog.editing ? qsTr("Run ADB shell command")
         : dialog.page === "install" ? qsTr("Install %1").arg(dialog.subject)
         : dialog.page === "push" ? qsTr("Upload %1 file(s)").arg(dialog.subject)
                                     : qsTr("ADB shell: %1").arg(dialog.subject)
    implicitWidth: Theme.size.dialogWidth + Theme.space.x6l

    onOpened: {
        if (dialog.editing)
            commandField.forceActiveFocus()
    }

    footer: Item {
        implicitHeight: buttons.implicitHeight + 2 * Theme.space.xl

        Row {
            id: buttons

            anchors.right: parent.right
            anchors.rightMargin: Theme.space.xxl
            anchors.verticalCenter: parent.verticalCenter
            spacing: Theme.space.sm

            Button {
                objectName: "gridAdbClose"
                text: dialog.editing ? qsTr("Cancel") : qsTr("Close")
                onClicked: dialog.close()
            }

            Button {
                objectName: "gridAdbRun"
                visible: dialog.editing
                tone: "primary"
                text: qsTr("Run")
                enabled: commandField.text.trim() !== ""
                onClicked: dialog.runRequested(commandField.text)
            }
        }
    }

    Flickable {
        width: dialog.availableWidth
        height: implicitHeight
        implicitHeight: Math.max(0, Math.min(body.implicitHeight, dialog.bodyLimit))
        contentWidth: width
        contentHeight: body.implicitHeight
        boundsBehavior: Flickable.StopAtBounds
        clip: true

        Column {
            id: body

            width: parent.width
            spacing: Theme.space.md

            Text {
                width: parent.width
                visible: dialog.editing
                textFormat: Text.PlainText
                text: qsTr("Run one device-side command on every phone checked in the grid. The shell prefix is optional.")
                wrapMode: Text.Wrap
                color: Theme.colors.textSecondary
                font.pixelSize: Theme.type.caption.size
            }

            TextField {
                id: commandField

                objectName: "gridAdbCommand"
                width: parent.width
                visible: dialog.editing
                mono: true
                placeholderText: "getprop ro.product.model"
                onAccepted: {
                    if (text.trim() !== "")
                        dialog.runRequested(text)
                }
            }

            Repeater {
                model: dialog.editing ? [] : dialog.rows

                delegate: Rectangle {
                    id: resultCard

                    required property var modelData

                    objectName: "gridAdbResult"
                    width: parent ? parent.width : 0
                    height: card.implicitHeight + 2 * Theme.space.md
                    radius: Theme.radius.md
                    color: Theme.colors.bgRaised

                    Column {
                        id: card

                        x: Theme.space.md
                        y: Theme.space.md
                        width: parent.width - 2 * Theme.space.md
                        spacing: Theme.space.sm

                        Row {
                            width: parent.width
                            spacing: Theme.space.sm

                            Icon {
                                anchors.verticalCenter: parent.verticalCenter
                                name: resultCard.modelData.state === "done" ? "circle-check"
                                    : resultCard.modelData.state === "failed" ? "triangle-alert" : "terminal"
                                size: Theme.size.iconSmall
                                color: resultCard.modelData.state === "done" ? Theme.colors.successText
                                     : resultCard.modelData.state === "failed" ? Theme.colors.dangerText
                                                                               : Theme.colors.textSecondary
                            }

                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                width: Math.max(0, Math.min(implicitWidth, parent.width - Theme.size.iconSmall
                                                - status.implicitWidth - 2 * parent.spacing))
                                textFormat: Text.PlainText
                                text: resultCard.modelData.name
                                elide: Text.ElideRight
                                color: Theme.colors.textPrimary
                                font.pixelSize: Theme.type.label.size
                                font.weight: Font.DemiBold
                            }

                            Text {
                                id: status

                                anchors.verticalCenter: parent.verticalCenter
                                textFormat: Text.PlainText
                                text: dialog.statusOf(resultCard.modelData)
                                color: resultCard.modelData.state === "done" ? Theme.colors.successText
                                     : resultCard.modelData.state === "failed" ? Theme.colors.dangerText
                                                                               : Theme.colors.textSecondary
                                font.pixelSize: Theme.type.caption.size
                            }
                        }

                        Text {
                            width: parent.width
                            visible: text !== ""
                            textFormat: Text.PlainText
                            text: dialog.outputOf(resultCard.modelData)
                            wrapMode: Text.WrapAnywhere
                            color: Theme.colors.textSecondary
                            font.family: Theme.type.monoFamily
                            font.pixelSize: Theme.type.caption.size
                        }
                    }
                }
            }
        }
    }
}
