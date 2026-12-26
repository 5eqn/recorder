import AppKit
import Carbon.HIToolbox

struct Shortcut: Codable, Equatable {
    var code: UInt32
    var flags: UInt32
    var key: String

    static let defaults = [
        Shortcut(code: UInt32(kVK_ANSI_R), flags: UInt32(controlKey), key: "R"),
        Shortcut(code: UInt32(kVK_ANSI_E), flags: UInt32(controlKey), key: "E")
    ]

    var label: String {
        [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
            .filter { flags & UInt32($0.0) != 0 }.map { $0.1 }.joined() + key
    }

    static func read(_ event: NSEvent) -> Shortcut? {
        let modifiers = event.modifierFlags
        var flags: UInt32 = 0
        if modifiers.contains(.command) { flags |= UInt32(cmdKey) }
        if modifiers.contains(.control) { flags |= UInt32(controlKey) }
        if modifiers.contains(.option) { flags |= UInt32(optionKey) }
        guard flags != 0, let key = event.characters(byApplyingModifiers: [])?.uppercased(),
              key.count == 1, key.first?.isLetter == true || key.first?.isNumber == true else { return nil }
        if modifiers.contains(.shift) { flags |= UInt32(shiftKey) }
        return Shortcut(code: UInt32(event.keyCode), flags: flags, key: key)
    }
}

private let signature: OSType = 0x514C5243

final class Shortcuts: ObservableObject {
    @Published private(set) var keys = Shortcut.defaults
    @Published private(set) var editing: Int?
    @Published var warning: String?
    var action: ((Int) -> Void)?
    private var registered = [EventHotKeyRef?](repeating: nil, count: 2)
    private var handler: EventHandlerRef?
    private var monitor: Any?
    private var localKeys: Any?

    init() {
        if let data = UserDefaults.standard.data(forKey: "keys"),
           let stored = try? JSONDecoder().decode([Shortcut].self, from: data), stored.count == 2 {
            keys = stored
        }
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, pointer in
            guard let pointer else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard status == noErr, key.signature == signature else { return OSStatus(eventNotHandledErr) }
            let manager = Unmanaged<Shortcuts>.fromOpaque(pointer).takeUnretainedValue()
            manager.action?(Int(key.id))
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
        if result != noErr { warning = "系统无法安装全局快捷键。" }
        else { register() }
        // Targeted key events can reach the foreground app without going
        // through the system hotkey dispatcher (e.g. accessibility tools).
        localKeys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, editing == nil, let key = Shortcut.read(event),
                  let index = keys.firstIndex(where: { $0.code == key.code && $0.flags == key.flags }),
                  registered[index] != nil else { return event }
            if !event.isARepeat { action?(index) }
            return nil
        }
    }

    private func register() {
        for (i, key) in keys.enumerated() {
            let id = EventHotKeyID(signature: signature, id: UInt32(i))
            if RegisterEventHotKey(key.code, key.flags, id, GetApplicationEventTarget(), 0, &registered[i]) != noErr {
                warning = "\(key.label) 已被占用，请更换快捷键。"
            }
        }
    }

    private func unregister() {
        for i in registered.indices {
            if let ref = registered[i] { UnregisterEventHotKey(ref) }
            registered[i] = nil
        }
    }

    func listen(_ index: Int) {
        if editing != nil { cancel() }
        warning = nil
        unregister()
        editing = index
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == kVK_Escape { cancel(); return nil }
            guard let key = Shortcut.read(event) else {
                warning = "请用 ⌃、⌥ 或 ⌘ 搭配字母或数字。"
                return nil
            }
            if key.flags == keys[1-index].flags && key.code == keys[1-index].code {
                warning = "两个操作不能使用同一快捷键。"
                return nil
            }
            var updated = keys
            updated[index] = key
            apply(updated)
            return nil
        }
    }

    func cancel() {
        guard editing != nil else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        editing = nil
        warning = nil
        register()
    }

    func apply(_ updated: [Shortcut]) {
        cancel()
        let original = keys
        unregister()
        warning = nil
        keys = updated
        register()
        if warning != nil {
            unregister()
            keys = original
            register()
        } else {
            UserDefaults.standard.set(try? JSONEncoder().encode(keys), forKey: "keys")
        }
    }

    deinit {
        unregister()
        if let handler { RemoveEventHandler(handler) }
        if let localKeys { NSEvent.removeMonitor(localKeys) }
        if let monitor { NSEvent.removeMonitor(monitor) }
    }
}
