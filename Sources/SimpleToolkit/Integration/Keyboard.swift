import AppKit
import Carbon.HIToolbox

extension Modifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.control) { insert(.control) }
        if flags.contains(.option) { insert(.option) }
        if flags.contains(.shift) { insert(.shift) }
        if flags.contains(.command) { insert(.command) }
    }

    var carbon: UInt32 {
        var flags: UInt32 = 0
        if contains(.control) { flags |= UInt32(controlKey) }
        if contains(.option) { flags |= UInt32(optionKey) }
        if contains(.shift) { flags |= UInt32(shiftKey) }
        if contains(.command) { flags |= UInt32(cmdKey) }
        return flags
    }
}

extension ModifierGesture {
    mutating func receive(_ event: NSEvent) -> Modifiers? {
        let flags = Modifiers(event.modifierFlags)
        let disallowed = event.modifierFlags.contains(.function) || event.keyCode == kVK_CapsLock
        let result = update(flags, time: event.timestamp, inputCounter: Self.otherInput)
        if disallowed { cancel(); return nil }
        return result
    }

    private static var otherInput: UInt32 {
        interactionCounter &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyUp)
    }

    static var interactionCounter: UInt32 {
        pasteInputCounter &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: .scrollWheel)
    }

    // Momentum frames can keep arriving after a click. Only new typing
    // or another click should cancel an in-flight history selection.
    static var pasteInputCounter: UInt32 {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
        &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
        &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: .rightMouseDown)
        &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: .otherMouseDown)
    }
}

/// A shortcut may be delivered via AppKit and Carbon across a focus change.
/// A session key-up count also recovers a release delivered to another app.
struct ShortcutPresses {
    private var held: [Shortcut: UInt32] = [:]
    private var last: (Shortcut, TimeInterval)?

    mutating func press(_ shortcut: Shortcut, time: TimeInterval, releases: UInt32) -> Bool {
        guard held[shortcut] != releases else { return false }
        if let last, last.0 == shortcut, abs(time - last.1) < 0.015 { return false }
        held[shortcut] = releases
        last = (shortcut, time)
        return true
    }

    mutating func release(key: UInt16) {
        held = held.filter { $0.key.key != key }
    }
}

@MainActor
final class ShortcutCenter {
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var globalGesture = ModifierGesture()
    private var localGesture = ModifierGesture()
    private var bindings: [Shortcut: Binding] = [:]
    private var registered: [UInt32: (EventHotKeyRef, Binding)] = [:]
    private var handler: EventHandlerRef?
    private var nextID: UInt32 = 0
    private var presses = ShortcutPresses()
    private var registrationFailures: Set<Shortcut> = []
    private static let signature: OSType = 0x53544B54 // STKT

    func configure(_ actions: [Binding], global: Bool) {
        stop()
        guard !actions.isEmpty else { return }
        for action in actions where action.enabled {
            bindings[action.shortcut] = action
        }
        guard !bindings.isEmpty else { return }

        // The local monitor handles shortcuts in our own settings and test fields.
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyUp {
                self.presses.release(key: event.keyCode)
            } else if event.type == .flagsChanged {
                // Inactive panels receive local events too. When a session tap
                // is available it already owns these modifier transitions.
                if self.tap != nil && !NSApp.isActive { return event }
                if let flags = self.localGesture.receive(event) {
                    self.bindings[Shortcut(flags)]?.perform()
                }
            } else {
                self.localGesture.cancel()
                let shortcut = Shortcut(Modifiers(event.modifierFlags), key: event.keyCode)
                if let binding = self.bindings[shortcut], !self.registrationFailures.contains(shortcut) {
                    if !event.isARepeat { self.invoke(binding, time: event.timestamp) }
                    return nil
                }
            }
            return event
        }
        guard global else { return }

        if bindings.keys.contains(where: { $0.key == nil }) && !installModifierTap() {
            CommandTrace.stage("modifier monitor fallback")
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                self?.receiveGlobal(event)
            }
        }
        for binding in bindings.values where binding.shortcut.key != nil {
            if !register(binding) { registrationFailures.insert(binding.shortcut) }
        }
    }

    // A session tap sees modifier transitions even in programs that consume
    // events before AppKit dispatches them. It cannot change or swallow input.
    private func installModifierTap() -> Bool {
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: 1 << CGEventType.flagsChanged.rawValue,
            callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let center = Unmanaged<ShortcutCenter>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated {
                    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                        center.globalGesture = ModifierGesture()
                        if let port = center.tap { CGEvent.tapEnable(tap: port, enable: true) }
                    } else if type == .flagsChanged, let flags = NSEvent(cgEvent: event) {
                        center.receiveGlobal(flags)
                    }
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return false }
        tap = port
        tapSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        CommandTrace.stage("modifier tap enabled")
        return true
    }

    private func receiveGlobal(_ event: NSEvent) {
        guard !NSApp.isActive else {
            globalGesture = ModifierGesture()
            return
        }
        guard let flags = globalGesture.receive(event),
              bindings[Shortcut(flags)] != nil,
              let app = NSWorkspace.shared.frontmostApplication else { return }
        CommandTrace.stage("modifier shortcut recognized")
        // Keep AX calls and keyboard posting outside the event tap callback.
        DispatchQueue.main.async { [weak self] in
            guard app.isActive, !app.isTerminated else { return }
            self?.bindings[Shortcut(flags)]?.perform()
        }
    }

    var unavailable: Set<Shortcut> { registrationFailures }

    func resetGestures() {
        globalGesture = ModifierGesture()
        localGesture = ModifierGesture()
    }

    func stop() {
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tapSource = nil
        tap = nil
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        for entry in registered.values { UnregisterEventHotKey(entry.0) }
        registered.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
        bindings.removeAll()
        registrationFailures.removeAll()
        presses = ShortcutPresses()
        resetGestures()
    }

    // Only explicitly assigned shortcuts with a non-modifier key use Carbon
    // hot keys. macOS routes those combinations exclusively to this app.
    private func register(_ binding: Binding) -> Bool {
        guard let key = binding.shortcut.key else { return false }
        if handler == nil {
            var types = [
                EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
            ]
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var identifier = EventHotKeyID()
                let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier)
                guard status == noErr else { return status }
                let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
                let center = Unmanaged<ShortcutCenter>.fromOpaque(context).takeUnretainedValue()
                return MainActor.assumeIsolated {
                    center.handle(identifier, pressed: pressed, time: GetEventTime(event))
                }
            }, 2, &types, Unmanaged.passUnretained(self).toOpaque(), &handler)
            guard status == noErr else { return false }
        }
        nextID &+= 1
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(key), binding.shortcut.modifiers.carbon,
            EventHotKeyID(signature: Self.signature, id: nextID),
            GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &reference)
        guard status == noErr, let reference else { return false }
        registered[nextID] = (reference, binding)
        return true
    }

    private func invoke(_ binding: Binding, time: TimeInterval) {
        let releases = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyUp)
        if presses.press(binding.shortcut, time: time, releases: releases) { binding.perform() }
    }

    private func handle(_ identifier: EventHotKeyID, pressed: Bool, time: TimeInterval) -> OSStatus {
        guard identifier.signature == Self.signature, let binding = registered[identifier.id]?.1 else {
            return OSStatus(eventNotHandledErr)
        }
        if pressed {
            globalGesture.cancel()
            localGesture.cancel()
            invoke(binding, time: time)
        } else if let key = binding.shortcut.key {
            presses.release(key: key)
        }
        return noErr
    }
}
