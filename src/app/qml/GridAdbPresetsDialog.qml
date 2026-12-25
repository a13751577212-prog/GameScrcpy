pragma ComponentBehavior: Bound

import QtQuick
import GameScrcpy.Theme
import GameScrcpy.Controls
import GameScrcpy.Icons
import GameScrcpy.App

Dialog {
    id: dialog

    property var rows: []

    readonly property real bodyLimit: (dialog.parent ? dialog.parent.height : 0) - 2 * Theme.space.x6l
                                      - dialog.implicitHeaderHeight - dialog.implicitFooterHeight
                                      - dialog.topPadding - dialog.bottomPadding

    signal saved(var list)

    function show() {
        const next = []
        for (const preset of DeviceManager.gridAdbPresets())
            next.push({name: preset.name ?? "", command: preset.command ?? ""})
        dialog.rows = next
        dialog.open()
    }

    function commit() {
        const list = []
        for (const row of dialog.rows) {
            const name = String(row.name).trim()
            const command = String(row.command).trim()
            if (name !== "" || command !== "")
                list.push({name: name, command: command})
        }
        dialog.saved(list)
        dialog.close()
    }

    function addRow() {
        const next = dialog.rows.slice()
        next.push({name: "", command: ""})
        dialog.rows = next
    }

    function removeRow(index) {
        const next = dialog.rows.slice()
        next.splice(index, 1)
        dialog.rows = next
    }

    objectName: "gridAdbPresetsDialog"
    title: qsTr("ADB preset commands")
    implicitWidth: Theme.size.dialogWidth + Theme.space.x6l

    footer: Item {
        implicitHeight: buttons.implicitHeight + 2 * Theme.space.xl

        Row {
            id: buttons

            anchors.right: parent.right
            anchors.rightMargin: Theme.space.xxl
            anchors.verticalCenter: parent.verticalCenter
            spacing: Theme.space.sm

            Button {
                objectName: "gridAdbPresetsAdd"
                text: qsTr("Add")
                onClicked: dialog.addRow()
            }

            Button {
                objectName: "gridAdbPresetsCancel"
                text: qsTr("Cancel")
                onClicked: dialog.close()
            }

            Button {
                objectName: "gridAdbPresetsSave"
                tone: "primary"
                text: qsTr("Save")
                onClicked: dialog.commit()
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
                textFormat: Text.PlainText
                text: qsTr("Preset commands appear in the ADB menu so you can run them on every checked phone with one tap.")
                wrapMode: Text.Wrap
                color: Theme.colors.textSecondary
                font.pixelSize: Theme.type.caption.size
            }

            Text {
                width: parent.width
                visible: dialog.rows.length === 0
                textFormat: Text.PlainText
                text: qsTr("No preset commands yet. Click Add to create one.")
                wrapMode: Text.Wrap
                color: Theme.colors.textTertiary
                font.pixelSize: Theme.type.caption.size
            }

            Repeater {
                model: dialog.rows

                delegate: Rectangle {
                    id: rowCard

                    required property var modelData
                    required property int index

                    objectName: "gridAdbPresetRow"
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

                            TextField {
                                id: nameField

                                objectName: "gridAdbPresetName"
                                width: Math.max(0, (parent.width - parent.spacing - removeButton.width) * 0.4)
                                placeholderText: qsTr("Name (optional)")
                                text: rowCard.modelData.name
                                onTextEdited: rowCard.modelData.name = text
                            }

                            TextField {
                                id: commandField

                                objectName: "gridAdbPresetCommand"
                                width: Math.max(0, (parent.width - parent.spacing - removeButton.width) * 0.6)
                                mono: true
                                placeholderText: qsTr("Command, e.g. getprop ro.product.model")
                                text: rowCard.modelData.command
                                onTextEdited: rowCard.modelData.command = text
                            }

                            Button {
                                id: removeButton

                                anchors.verticalCenter: parent.verticalCenter
                                small: true
                                tone: "ghost"
                                iconName: "trash-2"
                                text: ""
                                toolTip: qsTr("Remove")
                                onClicked: dialog.removeRow(rowCard.index)
                            }
                        }
                    }
                }
            }
        }
    }
}
