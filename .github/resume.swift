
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
