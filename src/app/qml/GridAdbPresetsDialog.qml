pragma ComponentBehavior: Bound

import QtQuick
import GameScrcpy.Theme
import GameScrcpy.Controls
import GameScrcpy.Icons
import GameScrcpy.App

Dialog {
    id: dialog

    readonly property real bodyLimit: (dialog.parent ? dialog.parent.height : 0) - 2 * Theme.space.x6l
                                      - dialog.implicitHeaderHeight - dialog.implicitFooterHeight
                                      - dialog.topPadding - dialog.bottomPadding

    signal saved(var list)

    function show() {
        model.clear()
        for (const preset of DeviceManager.gridAdbPresets())
            model.append({name: preset.name ?? "", command: preset.command ?? ""})
        dialog.open()
    }

    function commit() {
        const list = []
        for (let i = 0; i < model.count; ++i) {
            const row = model.get(i)
            const name = String(row.name).trim()
            const command = String(row.command).trim()
            if (name !== "" || command !== "")
                list.push({name: name, command: command})
        }
        dialog.saved(list)
        dialog.close()
    }

    function addRow() {
        model.append({name: "", command: ""})
    }

    function removeRow(index) {
        model.remove(index)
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

    ListModel {
        id: model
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

            Row {
                width: parent.width
                spacing: Theme.space.md

                Column {
                    width: parent.width - rootSwitch.width - parent.spacing
                    spacing: Theme.space.xs

                    Text {
                        width: parent.width
                        textFormat: Text.PlainText
                        text: qsTr("Install APKs as root")
                        wrapMode: Text.Wrap
                        color: Theme.colors.textPrimary
                        font.pixelSize: Theme.type.body.size
                    }
                    Text {
                        width: parent.width
                        textFormat: Text.PlainText
                        text: qsTr("Installs with su -c to bypass the phone's install-permission check. Only works on rooted phones.")
                        wrapMode: Text.Wrap
                        color: Theme.colors.textSecondary
                        font.pixelSize: Theme.type.caption.size
                    }
                }

                Switch {
                    id: rootSwitch

                    objectName: "gridAdbRootInstallSwitch"
                    checked: DeviceManager.rootInstallEnabled
                    onToggled: DeviceManager.setRootInstallEnabled(checked)
                }
            }

            Rectangle {
                width: parent.width
                height: 1
                color: Theme.colors.strokeSubtle
            }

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
                visible: model.count === 0
                textFormat: Text.PlainText
                text: qsTr("No preset commands yet. Click Add to create one.")
                wrapMode: Text.Wrap
                color: Theme.colors.textTertiary
                font.pixelSize: Theme.type.caption.size
            }

            Repeater {
                model: model

                delegate: Rectangle {
                    id: rowCard

                    required property int index
                    required property string name
                    required property string command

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
                                text: rowCard.name
                                onTextEdited: model.setProperty(index, "name", text)
                            }

                            TextField {
                                id: commandField

                                objectName: "gridAdbPresetCommand"
                                width: Math.max(0, (parent.width - parent.spacing - removeButton.width) * 0.6)
                                mono: true
                                placeholderText: qsTr("Command, e.g. getprop ro.product.model")
                                text: rowCard.command
                                onTextEdited: model.setProperty(index, "command", text)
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
