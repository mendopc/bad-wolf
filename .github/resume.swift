
// Shows a notification when a playlist is done while the app plays in the background. The app leaves a note in its folder
// (notify.txt); notify.ask asks for permission, the first time there's something to tell later.
final class NoteWatcher {
  static let shared = NoteWatcher()
  private var timer: Timer?

  func start() {
    if timer != nil { return }
    timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { _ in NoteWatcher.look() }
  }

  static func look() {
    let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    let ask = folder.appendingPathComponent("notify.ask")
    let note = folder.appendingPathComponent("notify.txt")
    let center = UNUserNotificationCenter.current()
    if FileManager.default.fileExists(atPath: ask.path) {
      try? FileManager.default.removeItem(at: ask)
      center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }
    guard let text = try? String(contentsOf: note, encoding: .utf8), !text.isEmpty else { return }
    try? FileManager.default.removeItem(at: note)
    let content = UNMutableNotificationContent()
    content.title = "Bad Wolf"
    content.body = text
    center.add(UNNotificationRequest(identifier: "bad-wolf-music", content: content, trigger: nil), withCompletionHandler: nil)
  }
}

// "Resume" for Apple's Shortcuts, so an automation can start Bad Wolf when the car's Bluetooth connects.
// It leaves a note in the app's folder; the app, which runs while the action does, picks it up and plays.
@available(iOS 17.0, *)
struct ResumeBadWolf: AudioPlaybackIntent {
  static let title: LocalizedStringResource = "Resume"
  static let description = IntentDescription("Picks up your music or audiobook where you left off.")

  func perform() async throws -> some IntentResult {
    let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    let note = folder.appendingPathComponent("resume.flag")
    try? "1".write(to: note, atomically: true, encoding: .utf8)
    for _ in 0..<30 {
      try? await Task.sleep(nanoseconds: 500_000_000)
      if !FileManager.default.fileExists(atPath: note.path) {
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        break
      }
    }
    try? FileManager.default.removeItem(at: note)
    return .result()
  }
}

@available(iOS 17.0, *)
struct BadWolfShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(intent: ResumeBadWolf(), phrases: ["Resume \(.applicationName)"], shortTitle: "Resume", systemImageName: "play.fill")
  }
}
