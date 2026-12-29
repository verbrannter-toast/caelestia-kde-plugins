import QtQuick
import Quickshell
import Quickshell.Io

// Data engine for the Agent Activity Indicator.
//
// It keeps a fresh snapshot of the computer-controller's /activity feed for
// the overlay to draw. Everything it touches stays on this machine:
//
//   - polling is one small request per tick to the controller named in the
//     settings, or the default loopback address, using that controller's own
//     API token; no other host is ever contacted;
//   - the token comes from the controller's token file (the same one the NOCA
//     bridge uses) unless the settings name one; it is re-read from disk when
//     the controller rejects it, so a rotated token picks itself up.
Item {
    id: root

    // ---- Inputs, set by the overlay from the plugin settings --------------

    // Controller root, e.g. "http://127.0.0.1:8000". Empty: use the default.
    property string controllerUrl: ""
    // API token override. Empty: use the token from the token file.
    property string token: ""

    // ---- Latest snapshot --------------------------------------------------

    // True while the controller reports recent agent activity.
    property bool active: false
    // The newest activity event (route, input kind, per-action targets).
    property var lastEvent: null
    // The last pointer target seen, in desktop pixels - kept across
    // keyboard-only events, which carry no target of their own.
    property var lastPoint: null
    // Where the capture canvas sits in desktop pixels, and the per-display
    // bounds in that same space, so a target can be mapped onto a screen
    // without guessing. Sticky: a blip in the feed must not lose the mapping.
    property var canvasOrigin: null
    property var displays: []

    // ---- Connection state -------------------------------------------------

    // pending | ok | auth | offline
    property string status: "pending"
    property int failStreak: 0
    property string lastError: ""

    readonly property string baseUrl: {
        const override = root.controllerUrl.trim();
        if (override === "")
            return "http://127.0.0.1:8000";
        let url = override;
        if (!/^https?:\/\//i.test(url))
            url = "http://" + url;
        return url.replace(/\/+$/, "");
    }

    // The controller's token file: first whitespace-separated field is the
    // bearer token (the rest of the line carries scopes, which we ignore).
    readonly property string tokenPath: (Quickshell.env("HOME") || "")
        + "/.local/state/noca-wayland-bridge/token"

    property string fileToken: ""
    readonly property string activeToken: root.token.trim() !== ""
        ? root.token.trim()
        : root.fileToken

    property real lastTokenReadAt: 0

    // ---- Token file -------------------------------------------------------

    Process {
        id: tokenProcess

        command: []
        stdout: StdioCollector {
            id: tokenOutput
            waitForEnd: true
        }
        onExited: (code, exitStatus) => {
            const raw = (tokenOutput.text || "").trim();
            const first = raw.split(/\s+/)[0] || "";
            root.fileToken = first;
            root.lastTokenReadAt = Date.now();
            root.lastError = "";
            if (root.status === "auth" || root.status === "pending")
                root.status = "pending";
            root.poll();
        }
    }

    function readTokenFile(): void {
        if (tokenProcess.running || root.tokenPath === "")
            return;
        tokenProcess.command = ["cat", root.tokenPath];
        tokenProcess.running = true;
    }

    // ---- Polling ----------------------------------------------------------

    property bool inFlight: false

    Timer {
        interval: 300
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: root.poll()
    }

    function poll(): void {
        if (root.inFlight)
            return;
        root.inFlight = true;
        var xhr = new XMLHttpRequest(); // caelestia-audit: allow-network
        xhr.open("GET", root.baseUrl + "/activity");
        if (root.activeToken !== "")
            xhr.setRequestHeader("Authorization", "Bearer " + root.activeToken);
        xhr.onreadystatechange = () => {
            if (xhr.readyState !== 4) // 4 = done
                return;
            root.inFlight = false;
            root.handleSnapshot(xhr.status, xhr.responseText);
        };
        xhr.send();
    }

    function handleSnapshot(statusCode: int, body: string): void {
        if (statusCode === 200) {
            let parsed = null;
            try {
                parsed = JSON.parse(body);
            } catch (error) {
                root.lastError = "The controller replied with something that is not JSON.";
                root.noteFailure();
                return;
            }
            if (parsed === null || typeof parsed !== "object") {
                root.lastError = "The controller did not return an activity snapshot.";
                root.noteFailure();
                return;
            }
            root.active = parsed.active === true;
            root.lastEvent = parsed.last_event ?? null;
            if (parsed.canvas_origin_desktop_px !== undefined)
                root.canvasOrigin = parsed.canvas_origin_desktop_px;
            if (Array.isArray(parsed.displays))
                root.displays = parsed.displays;
            root.lastError = "";
            root.failStreak = 0;
            root.status = "ok";
            // Track the newest pointer target (desktop pixels only; other
            // coordinate spaces cannot be mapped to a screen from here).
            const event = root.lastEvent;
            if (event !== null) {
                const actions = Array.isArray(event.actions) ? event.actions : [];
                for (const action of actions) {
                    const point = action && typeof action === "object" ? action.point : null;
                    if (point !== null && typeof point === "object" && point.space === "desktop_px") {
                        root.lastPoint = { x: point.x, y: point.y };
                        break;
                    }
                }
            }
            return;
        }
        if (statusCode === 401 || statusCode === 403) {
            root.lastError = "The controller rejected the API token.";
            root.status = "auth";
            root.failStreak++;
            // The token file may have been rewritten: try again from disk,
            // at most every 15 s so a bad token cannot spin `cat`.
            if (Date.now() - root.lastTokenReadAt > 15000)
                root.readTokenFile();
            return;
        }
        root.lastError = "The controller replied with status " + statusCode + ".";
        root.noteFailure();
    }

    function noteFailure(): void {
        root.failStreak++;
        if (root.failStreak >= 3)
            root.status = "offline";
    }

    // ---- Lifecycle --------------------------------------------------------

    Component.onCompleted: root.readTokenFile()
    onControllerUrlChanged: root.poll()
    onTokenChanged: root.poll()
}
