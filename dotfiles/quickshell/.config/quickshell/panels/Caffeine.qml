pragma Singleton
import QtQuick
import Quickshell

// Caffeine on/off, shared by the bar cup, the quick settings tile and IPC.
// Starts off and is never saved; locking the screen turns it off.
Singleton {
    property bool on: false
}
