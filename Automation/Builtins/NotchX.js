"use strict";

// The host supplies derived network and time facts and owns action scheduling.
// The only command accepted here is a one-shot request for an idle screen lock.
(() => {
    let configuration;
    let sequence = 0;
    let watchingUSB = false;
    let watchingPower = false;
    let watchingScreen = false;

    function devices() {
        return hs.usb.attachedDevices().map(device => ({
            vendorID: device.vendorID,
            productID: device.productID,
            locationID: device.locationID ? device.locationID >>> 0 : undefined,
            name: device.productName?.slice(0, 120)
        }));
    }

    function matchesUSB(target, connected) {
        const candidates = connected.filter(device =>
            device.vendorID === target.vendorID && device.productID === target.productID &&
            (target.locationID == null || device.locationID === target.locationID));
        if (candidates.length > 1) return null;
        return candidates.length === 1;
    }

    function result(value) {
        if (value == null) return "unknown";
        return value ? "matched" : "unmatched";
    }

    function matches(rule, connected, power, details) {
        const conditions = [];
        function add(key, value) {
            conditions.push(value);
            if (details) details[key] = result(value);
        }
        if (rule.requiresWiFi) add("wifi", rule.wifiMatch);
        if (rule.timeMatch != null) add("time", rule.timeMatch);
        if (rule.usb) add("usb", matchesUSB(rule.usb, connected));
        if (rule.powerSource) {
            add("power", power.source === "unknown" ? null : power.source === rule.powerSource);
        }
        if (conditions.length === 0) return false;
        if (rule.matchAny && conditions.includes(true)) return true;
        if (!rule.matchAny && conditions.includes(false)) return false;
        if (conditions.some(value => value == null)) return null;
        return !rule.matchAny;
    }

    function bluetoothBatteries(addresses) {
        if (!addresses?.length) return {};
        if (!hs.permissions.checkBluetooth()) return { bluetoothAllowed: false };
        const wanted = new Set(addresses);
        const levels = {};
        for (const device of hs.bluetooth.connectedDevices()) {
            const key = device.address.toLowerCase().replaceAll(":", "-");
            if (!wanted.has(key)) continue;
            const level = device.batteryLevel;
            if (Number.isInteger(level) && level >= 0 && level <= 100) levels[key] = level;
        }
        return { bluetoothAllowed: true, levels };
    }

    function screenState(requestLock, matched, unknown) {
        if (!watchingScreen) return undefined;
        const seconds = hs.hostinfo.idleTime();
        const idleSeconds = Number.isFinite(seconds) && seconds >= 0 ? seconds : null;
        const screen = { idleSeconds, locked: hs.power.isScreenLocked };
        if (!requestLock || screen.locked || idleSeconds == null) return screen;

        // Check again at the hardware boundary. The user may have resumed work
        // or unplugged a device since the host received the preceding snapshot.
        const first = configuration.rules.find(rule => rule.idleLockMinutes != null &&
            (matched.includes(rule.id) || unknown.includes(rule.id)));
        if (first?.id === requestLock && matched.includes(requestLock) &&
            first.idleLockMinutes >= 1 && idleSeconds >= first.idleLockMinutes * 60) {
            hs.power.lockScreen();
            screen.requested = requestLock;
        }
        return screen;
    }

    function publish() { sendSnapshot(); }

    function sendSnapshot(requestLock) {
        const draft = configuration.preview;
        const peers = configuration.comparison ?? [];
        const usb = watchingUSB || draft?.usb || peers.some(rule => rule.usb) ? devices() : [];
        const power = watchingPower ? {
            source: hs.power.powerSource,
            level: hs.power.percentage,
            charging: hs.power.isCharging
        } : undefined;
        const supply = power ?? { source: configuration.nativeSupply ?? "unknown" };
        const matched = [];
        const unknown = [];
        for (const rule of configuration.rules) {
            const value = matches(rule, usb, supply);
            if (value === true) matched.push(rule.id);
            if (value == null) unknown.push(rule.id);
        }
        let preview, details, comparison;
        if (draft) {
            // A draft can sample a source once. It never adds a live subscription
            // or contributes a rule to the host's action list.
            const source = (draft.powerSource || peers.some(rule => rule.powerSource)) && !power && !configuration.nativeSupply
                ? { source: hs.power.powerSource } : supply;
            details = {};
            preview = result(matches(draft, usb, source, details));
            comparison = peers.map(rule => result(matches(rule, usb, source)));
            delete configuration.preview;
            delete configuration.comparison;
        }
        notchxReply(JSON.stringify({
            version: 1,
            engineVersion: notchxEngineVersion,
            session: configuration.session,
            revision: configuration.revision,
            sequence: ++sequence,
            matched, unknown, power, preview, details, comparison,
            screen: screenState(requestLock, matched, unknown),
            ...bluetoothBatteries(configuration.batteryDevices),
            devices: configuration.listUSB ? usb : []
        }));
    }

    function subscribe(wantUSB, wantPower, wantScreen) {
        if (wantUSB !== watchingUSB) {
            const method = wantUSB ? "on" : "off";
            hs.usb[method]("added", publish);
            hs.usb[method]("removed", publish);
            watchingUSB = wantUSB;
        }
        if (wantPower !== watchingPower) {
            if (wantPower) hs.power.on("change", publish);
            else hs.power.off("change", publish);
            watchingPower = wantPower;
        }
        if (wantScreen !== watchingScreen) {
            const method = wantScreen ? "on" : "off";
            hs.power[method]("screensDidLock", publish);
            hs.power[method]("screensDidUnlock", publish);
            watchingScreen = wantScreen;
        }
    }

    globalThis.notchxReceive = text => {
        const request = JSON.parse(text);
        if (request.version !== 1 || !Array.isArray(request.rules)) return false;
        if (configuration && request.session !== configuration.session) return false;
        if (configuration && request.revision <= configuration.revision) return true;
        const requestLock = request.requestLock;
        delete request.requestLock;
        configuration = request;
        subscribe(request.listUSB || request.rules.some(rule => rule.usb),
                  request.observePower || (!request.nativeSupply && request.rules.some(rule => rule.powerSource)),
                  request.rules.some(rule => rule.idleLockMinutes != null));
        sendSnapshot(requestLock);
        return true;
    };

    hs.onShutdown = () => subscribe(false, false, false);
})();
