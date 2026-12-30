import AVFoundation

extension URL {
  var sidecar: URL { deletingPathExtension().appendingPathExtension("md") }
}
struct Recording: Identifiable {
  private var stem: String { id.deletingPathExtension().lastPathComponent }

  var displayTitle: String {
    guard let match = stem.wholeMatch(of: /^(\d{4}-\d{2}-\d{2}_\d{6})_(.+)$/) else {
      return stem
    }
    return String(match.2)
  }

  var shortTimeLabel: String { shortTimeLabel(relativeTo: .now) }

  fileprivate static func timestampFormatter(calendar: Calendar) -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    formatter.dateFormat = "yyyy-MM-dd_HHmmss"
    return formatter
  }

  fileprivate static func timestamp(for url: URL, formatter: DateFormatter) -> Date? {
    let stem = url.deletingPathExtension().lastPathComponent
    if let match = stem.prefixMatch(of: /^(\d{4}-\d{2}-\d{2}_\d{6})(?:_|$)/),
      let parsed = formatter.date(from: String(match.1))
    {
      return parsed
    }

    return nil
  }

  func shortTimeLabel(relativeTo now: Date = .now, calendar: Calendar = .current, language: ResolvedLanguage = L10n.current) -> String {
    let formatter = Self.timestampFormatter(calendar: calendar)
    let timestamp = Self.timestamp(for: id, formatter: formatter) ?? date
    formatter.locale = language.locale
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    if calendar.isDate(timestamp, inSameDayAs: now) {
      formatter.dateFormat = L10n.text("'今天' HH:mm:ss", "'Today' HH:mm:ss", language: language)
    } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
      calendar.isDate(timestamp, inSameDayAs: yesterday)
    {
      formatter.dateFormat = L10n.text("'昨天' HH:mm", "'Yesterday' HH:mm", language: language)
    } else {
      formatter.dateFormat = "MM/dd HH:mm"
    }
    return formatter.string(from: timestamp)
  }

  func matches(_ query: String) -> Bool {
    let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return keyword.isEmpty || displayTitle.localizedCaseInsensitiveContains(keyword)
      || id.lastPathComponent.localizedCaseInsensitiveContains(keyword)
  }
  let id: URL
  let date: Date
  let size: Int
  let duration: Double
  let transcript: Bool
}
struct RecordingLibrary: Sendable {
  let root: URL
  private struct Metadata: Codable {
    let fileSize: Int
    let mtime: Double
    let duration: Double
  }
  let cacheURL: URL?
  init(root: URL, cacheURL: URL? = nil) {
    self.root = root
    self.cacheURL = cacheURL
  }
  private var fm: FileManager { .default }
  static func clean(_ title: String, maxLength: Int = 50, language: ResolvedLanguage = L10n.current) -> String {
    let name = title.components(
      separatedBy: CharacterSet(charactersIn: "/:").union(.controlCharacters)
    ).joined(separator: "-").trimmingCharacters(
      in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
    return name.isEmpty ? L10n.text("录音", "Recording", language: language) : String(name.prefix(maxLength))
  }
  func pending() -> [Session] {
    let folders = try? fm.contentsOfDirectory(
      at: root.appending(path: ".in-progress"), includingPropertiesForKeys: nil)
    return (folders ?? []).compactMap { folder in
      guard let data = try? Data(contentsOf: folder.appending(path: "metadata.json")),
        let s = try? JSONDecoder().decode(Session.self, from: data),
        s.id.uuidString == folder.lastPathComponent
      else { return nil }
      return s
    }.sorted { $0.start > $1.start }
  }
  func scan() -> [Recording] {
    func files(_ dir: URL) -> [URL] {
      (try? fm.contentsOfDirectory(
        at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
    }
    let formatter = Recording.timestampFormatter(calendar: .current)
    let cached = cacheURL.flatMap { try? Data(contentsOf: $0) }
      .flatMap { try? JSONDecoder().decode([String: Metadata].self, from: $0) } ?? [:]
    var updated = [String: Metadata]()
    defer {
      if let cacheURL, let data = try? JSONEncoder().encode(updated) {
        try? fm.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        try? data.write(to: cacheURL, options: .atomic)
      }
    }
    let top = files(root)
    let months = top.filter {
      $0.lastPathComponent.range(of: #"^\d{4}-(0[1-9]|1[012])$"#, options: .regularExpression)
        != nil
    }
    return (top + months.flatMap(files)).compactMap { url -> Recording? in
      guard ["wav", "m4a"].contains(url.pathExtension.lowercased()),
        let info = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
        let size = info.fileSize, let modified = info.contentModificationDate
      else { return nil }
      let stamp = modified.timeIntervalSince1970
      let duration: Double
      if let hit = cached[url.path], hit.fileSize == size, hit.mtime == stamp,
         hit.duration.isFinite, hit.duration >= 0 {
        duration = hit.duration
      } else {
        guard let audio = try? AVAudioFile(forReading: url), audio.fileFormat.sampleRate > 0 else { return nil }
        duration = Double(audio.length) / audio.fileFormat.sampleRate
      }
      updated[url.path] = Metadata(fileSize: size, mtime: stamp, duration: duration)
      return Recording(
        id: url,
        date: Recording.timestamp(for: url, formatter: formatter) ?? info.contentModificationDate ?? .distantPast,
        size: info.fileSize ?? 0,
        duration: duration,
        transcript: fm.fileExists(atPath: url.sidecar.path))
    }.sorted { $0.date > $1.date }
  }
  func rename(_ url: URL, to title: String, language: ResolvedLanguage = L10n.current) throws {
    let dest = url.deletingLastPathComponent().appending(path: Self.clean(title, maxLength: 72, language: language))
      .appendingPathExtension(url.pathExtension)
    if dest == url { return }
    let folder = url.deletingLastPathComponent()
    let caseOnly = dest.path.lowercased() == url.path.lowercased()
    let names = caseOnly ? try fm.contentsOfDirectory(atPath: folder.path) : []
    func aliasesSource(_ target: URL) -> Bool {
      caseOnly && fm.fileExists(atPath: target.path) && !names.contains(target.lastPathComponent)
    }
    if fm.fileExists(atPath: dest.path), !aliasesSource(dest) { throw Failure(L10n.text("同名录音已存在", "A recording with this name already exists", language: language)) }
    if fm.fileExists(atPath: dest.sidecar.path), !aliasesSource(dest.sidecar) {
      throw Failure(L10n.text("同名逐字稿已存在", "A transcript with this name already exists", language: language))
    }
    for ext in ["wav", "m4a"] where ext != url.pathExtension.lowercased() {
      let other = dest.deletingPathExtension().appendingPathExtension(ext)
      if fm.fileExists(atPath: other.path) { throw Failure(L10n.text("同名录音已存在", "A recording with this name already exists", language: language)) }
    }

    func move(_ source: URL, to target: URL) throws {
      guard caseOnly && fm.fileExists(atPath: target.path) else {
        try fm.moveItem(at: source, to: target)
        return
      }
      // On case-insensitive APFS both spellings resolve to one directory entry.
      let temp = folder.appending(path: "." + UUID().uuidString)
      try fm.moveItem(at: source, to: temp)
      do {
        try fm.moveItem(at: temp, to: target)
      } catch {
        try fm.moveItem(at: temp, to: source)
        throw error
      }
    }
    try move(url, to: dest)
    do {
      if fm.fileExists(atPath: url.sidecar.path) {
        try move(url.sidecar, to: dest.sidecar)
      }
    } catch {
      try move(dest, to: url)
      throw error
    }
  }
  func trash(
    _ url: URL,
    move: (URL) throws -> Void = {
      try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }
  ) throws {
    try move(url)
    if fm.fileExists(atPath: url.sidecar.path) { try move(url.sidecar) }
  }
}
