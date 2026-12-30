import Carbon

@MainActor
final class GlobalHotKey {
  private var key: EventHotKeyRef?
  private var handler: EventHandlerRef?
  private static var action: (@MainActor () -> Void)?

  func register(_ action: @escaping @MainActor () -> Void) throws {
    unregister()
    var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let target = GetApplicationEventTarget()
    let status = InstallEventHandler(target, { _, event, _ in
      var id = EventHotKeyID()
      guard let event, GetEventParameter(event, EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
        id.signature == 0x4D526563, id.id == 1 else { return OSStatus(eventNotHandledErr) }
      DispatchQueue.main.async { GlobalHotKey.action?() }
      return noErr
    }, 1, &event, nil, &handler)
    guard status == noErr,
      RegisterEventHotKey(UInt32(kVK_ANSI_R), UInt32(optionKey | cmdKey),
        EventHotKeyID(signature: 0x4D526563, id: 1), target, 0, &key) == noErr else {
      unregister()
      throw Failure(L10n.text("无法注册 ⌥⌘R，请检查快捷键冲突。", "Unable to register ⌥⌘R. Check for a conflicting shortcut."))
    }
    Self.action = action
  }

  func unregister() {
    if let key { UnregisterEventHotKey(key) }
    if let handler { RemoveEventHandler(handler) }
    key = nil
    handler = nil
    Self.action = nil
  }
}
