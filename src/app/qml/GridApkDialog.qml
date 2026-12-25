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
    property string package

    readonly property bool editing: page === "edit"
    readonly property real bodyLimit: (dialog.parent ? dialog.parent.height : 0) - 2 * Theme.space.x6l
                                      - dialog.implicitHeaderHeight - dialog.implicitFooterHeight
                                      - dialog.topPadding - dialog.bottomPadding

    signal extractRequested(string packageName)
    signal batchCompleted(string text, string icon)

    function show() {
        dialog.page = "edit"
        dialog.activeRun = 0
        dialog.rows = []
        dialog.package = ""
        dialog.open()
    }

    function start(operation) {
        dialog.activeRun = operation.run
        dialog.page = operation.kind
        dialog.package = operation.package
        const next = []
        for (const target of operation.targets) {
            next.push({serial: target.serial,
                       name: target.name,
                       state: "queued",
                       message: "",
                       local: ""})
        }
        dialog.rows = next
        dialog.open()
    }

    function update(run, result) {
        if (dialog.editing || run !== dialog.activeRun)
            return
        let found = false
        const next = dialog.rows.map(entry => {
            if (entry.serial !== result.serial)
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
        dialog.batchCompleted(qsTr("APK extraction finished: %1 succeeded, %2 failed").arg(total - failed).arg(failed),
                         failed > 0 ? "triangle-alert" : "check")
    }

    function statusOf(entry) {
        if (entry.state === "queued")
            return qsTr("Waiting")
        if (entry.state === "copying")
            return qsTr("Extracting…")
        if (entry.state === "done")
            return qsTr("Saved")
        if (entry.state === "failed")
            return entry.message !== "" ? entry.message : qsTr("Failed")
        return qsTr("Running…")
    }

    objectName: "gridApkDialog"
    title: dialog.editing ? qsTr("Extract an app's APK")
                          : qsTr("Extracting %1").arg(dialog.package)
    implicitWidth: Theme.size.dialogWidth + Theme.space.x6l

    onOpened: {
        if (dialog.editing)
            packageField.forceActiveFocus()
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
                objectName: "gridApkClose"
                text: dialog.editing ? qsTr("Cancel") : qsTr("Close")
                onClicked: dialog.close()
            }

            Button {
                objectName: "gridApkRun"
                visible: dialog.editing
                tone: "primary"
                text: qsTr("Extract")
                enabled: packageField.text.trim() !== ""
                onClicked: dialog.extractRequested(packageField.text)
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
                text: qsTr("Pull the installed APK of an app from every phone checked in the grid. Saved to the extracted_apks folder.")
                wrapMode: Text.Wrap
                color: Theme.colors.textSecondary
                font.pixelSize: Theme.type.caption.size
            }

            TextField {
                id: packageField

                objectName: "gridApkPackage"
                width: parent.width
                visible: dialog.editing
                mono: true
                placeholderText: "com.example.app"
                onAccepted: {
                    if (text.trim() !== "")
                        dialog.extractRequested(text)
                }
            }

            Repeater {
                model: dialog.editing ? [] : dialog.rows

                delegate: Rectangle {
                    id: resultCard

                    required property var modelData

                    objectName: "gridApkResult"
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
                                    : resultCard.modelData.state === "failed" ? "triangle-alert" : "import"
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
                            visible: resultCard.modelData.state === "done" && resultCard.modelData.local !== ""
                            textFormat: Text.PlainText
                            text: resultCard.modelData.local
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
