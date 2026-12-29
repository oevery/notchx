"use strict";

// The host supplies facts, never source code. Only the host knows network
// names, write targets, or the action associated with a matching rule.
(() => {
    let configuration;
    let sequence = 0;
    let watchingUSB = false;
    let watchingPower = false;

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

    function matches(rule, connected, power) {
        const conditions = [];
        if (rule.requiresWiFi) conditions.push(rule.wifiMatch);
        if (rule.timeMatch != null) conditions.push(rule.timeMatch);
        if (rule.usb) conditions.push(matchesUSB(rule.usb, connected));
        if (rule.powerSource) {
            conditions.push(power.source === "unknown" ? null : power.source === rule.powerSource);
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

    function publish() {
        const draft = configuration.preview;
        const usb = watchingUSB || draft?.usb ? devices() : [];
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
        let preview;
        if (draft) {
            // A draft can sample a source once. It never adds a live subscription
            // or contributes a rule to the host's action list.
            const source = draft.powerSource && !power && !configuration.nativeSupply
                ? { source: hs.power.powerSource } : supply;
            const value = matches(draft, usb, source);
            preview = value == null ? "unknown" : value ? "matched" : "unmatched";
        }
        notchxReply(JSON.stringify({
            version: 1,
            engineVersion: notchxEngineVersion,
            session: configuration.session,
            revision: configuration.revision,
            sequence: ++sequence,
            matched, unknown, power, preview,
            ...bluetoothBatteries(configuration.batteryDevices),
            devices: configuration.listUSB ? usb : []
        }));
    }

    function subscribe(wantUSB, wantPower) {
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
    }

    globalThis.notchxReceive = text => {
        const request = JSON.parse(text);
        if (request.version !== 1 || !Array.isArray(request.rules)) return false;
        if (configuration && request.session !== configuration.session) return false;
        if (configuration && request.revision < configuration.revision) return true;
        configuration = request;
        subscribe(request.listUSB || request.rules.some(rule => rule.usb),
                  request.observePower || (!request.nativeSupply && request.rules.some(rule => rule.powerSource)));
        publish();
        return true;
    };

    hs.onShutdown = () => subscribe(false, false);
})();
