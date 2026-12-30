import AVFoundation

struct Session: Codable, Identifiable {
  var id = UUID()
  var start = Date()
  let title: String
  let mode: Mode
  let format: Output
  let monthly: Bool
  var sampleRate: Int = RecordingWriter.rate

  init(title: String, mode: Mode, format: Output, monthly: Bool) {
    self.title = title
    self.mode = mode
    self.format = format
    self.monthly = monthly
  }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    id = try values.decode(UUID.self, forKey: .id)
    start = try values.decode(Date.self, forKey: .start)
    title = try values.decode(String.self, forKey: .title)
    mode = try values.decode(Mode.self, forKey: .mode)
    format = try values.decode(Output.self, forKey: .format)
    monthly = try values.decode(Bool.self, forKey: .monthly)
    sampleRate = try values.decodeIfPresent(Int.self, forKey: .sampleRate) ?? 44100
  }

  var channels: Int { mode == .stereoSplit ? 2 : 1 }
  func directory(_ root: URL) -> URL {
    root.appending(path: ".in-progress/\(id)")
  }
  func destination(_ root: URL) -> URL {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd_HHmmss"
    let stamp = formatter.string(from: start)
    let folder = monthly ? root.appending(path: String(stamp.prefix(7))) : root
    return folder.appending(path: stamp + "_" + RecordingLibrary.clean(title))
      .appendingPathExtension(format.rawValue)
  }
}

enum PCM {
  static func db(_ samples: [Float]) -> Float {
    guard !samples.isEmpty else { return -100 }
    return 20 * log10(max(0.00001, sqrt(samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count))))
  }
  static func encodeSingle(_ samples: [Float]) -> [Int16] {
    samples.map { Int16(max(-1, min(1, $0)) * 32767) }
  }
  static func mix(_ a: [Float], _ b: [Float], split: Bool) -> [Int16] {
    var result = [Int16]()
    result.reserveCapacity(a.count * (split ? 2 : 1))
    func encode(_ x: Float) -> Int16 { Int16(max(-1, min(1, x)) * 32767) }
    for i in a.indices {
      if split {
        result.append(encode(a[i]))
        result.append(encode(b[i]))
      } else {
        result.append(encode((a[i] + b[i]) / 2))
      }
    }
    return result
  }
}

// All mutable state belongs to queue. Audio callbacks submit owned samples only.
final class RecordingWriter: @unchecked Sendable {
  static let rate = 48000
  private let singleTrack: Int?
  private let micNoiseFilter: Bool
  private var micFilter = MicAudioFilter()
  private var trackHead: [Double?] = [nil, nil]
  let session: Session
  let root: URL
  private let queue = DispatchQueue(label: "AirTape.PCM")
  private let file: FileHandle
  private let origin: UInt64
  private var cursor = 0
  private var tracks = [[Float](), [Float]()]
  private var levels: [Float] = [-100, -100]
  private var lastSound = [Date(), Date()]
  private var synced = 0
  private var failure: Error?
  private var closed = false

  init(
    _ p: Preferences, title: String, system: Bool = true, mic: Bool = true, micNoiseFilter: Bool = true,
    origin: UInt64 = mach_absolute_time()
  ) throws {
    self.micNoiseFilter = micNoiseFilter
    singleTrack = system && mic ? nil : (system ? 0 : 1)
    self.origin = origin
    root = p.archiveDirectory
    session = Session(
      title: title, mode: singleTrack == nil ? p.channelMode : .monoMix, format: p.outputFormat, monthly: p.organizeByMonth)
    let dir = session.directory(root)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appending(path: "audio.pcm")
    try Data().write(to: url)
    file = try FileHandle(forWritingTo: url)
    try JSONEncoder().encode(session).write(
      to: dir.appending(path: "metadata.json"), options: .atomic)
  }

  private func position(_ time: UInt64) -> Int {
    Int(
      max(0, AVAudioTime.seconds(forHostTime: time) - AVAudioTime.seconds(forHostTime: origin))
        * Double(Self.rate))
  }
  func submit(_ samples: [Float], rate: Double, time: UInt64, track: Int) {
    queue.async { [self] in
      guard !closed, failure == nil, !samples.isEmpty, rate.isFinite, rate > 0 else { return }
      let hz = Double(Self.rate)
      let expectedStart =
        (AVAudioTime.seconds(forHostTime: time) - AVAudioTime.seconds(forHostTime: origin)) * hz
      let startPos: Double
      var speedFactor = 1.0
      if let head = trackHead[track], abs(expectedStart - head) <= hz * 0.08 {
        startPos = head
        let drift = expectedStart - head
        // A late write head needs more output frames to catch up.
        if abs(drift) > hz * 0.004 {
          speedFactor += max(-0.001, min(0.001, drift / (hz * 20)))
        }
      } else {
        let bufferedEnd = Double(cursor + tracks[track].count)
        startPos = max(bufferedEnd, expectedStart)
        if track == 1 && (trackHead[track] == nil || expectedStart > bufferedEnd + hz * 0.08) {
          micFilter.reset()
        }
      }
      let baseIdx = Int(startPos.rounded())
      let nextEnd = startPos + Double(samples.count) * (hz / rate) * speedFactor
      let endIdx = Int(nextEnd.rounded())
      let outCount = max(0, endIdx - baseIdx)
      let offset = baseIdx - cursor
      guard offset < Self.rate * 5 else { return }
      trackHead[track] = nextEnd
      var input = samples
      if track == 1 && micNoiseFilter {
        micFilter.process(&input, sampleRate: rate)
      }
      levels[track] = PCM.db(input)
      // Discard only the prefix already committed to disk.
      guard endIdx > cursor, outCount > 0 else { return }
      if tracks[track].count < offset {
        tracks[track] += repeatElement(0, count: offset - tracks[track].count)
      }
      let first = max(0, tracks[track].count - offset)
      guard first < outCount else { return }
      if outCount == input.count {
        tracks[track].append(contentsOf: input.dropFirst(first))
      } else {
        let step = Double(input.count) / Double(outCount)
        for i in first..<outCount {
          let position = Double(i) * step
          let index = Int(position)
          let frac = Float(position - Double(index))
          let s0 = input[index]
          let s1 = input[min(index + 1, input.count - 1)]
          tracks[track].append(s0 + frac * (s1 - s0))
        }
      }
      if levels[track] >= -60 { lastSound[track] = Date() }
    }
  }
  private func drain(_ end: Int) throws {
    while cursor < end {
      let n = min(Self.rate, end - cursor)
      for i in 0...1 where tracks[i].count < n {
        tracks[i] += repeatElement(0, count: n - tracks[i].count)
      }
      let pcm: [Int16]
      if let singleTrack {
        pcm = PCM.encodeSingle(Array(tracks[singleTrack].prefix(n)))
      } else {
        pcm = PCM.mix(
          Array(tracks[0].prefix(n)), Array(tracks[1].prefix(n)), split: session.channels == 2)
      }
      try pcm.withUnsafeBytes { try file.write(contentsOf: $0) }
      for i in 0...1 { tracks[i].removeFirst(n) }
      cursor += n
      if cursor - synced >= Self.rate * 10 {
        try file.synchronize()
        synced = cursor
      }
    }
  }
  func tick() throws -> ([Float], [Date]) {
    try queue.sync { try tickOnQueue() }
  }

  private func tickOnQueue() throws -> ([Float], [Date]) {
    if let failure { throw failure }
    do { try drain(position(mach_absolute_time()) - Self.rate / 2) } catch {
      failure = error
      throw error
    }
    defer { levels = [-100, -100] }
    return (levels, lastSound)
  }
  func close() throws {
    try queue.sync { try closeOnQueue() }
  }

  private func closeOnQueue() throws {
    closed = true
    defer { try? file.close() }
    if let failure { throw failure }
    try drain(max(position(mach_absolute_time()), cursor + (tracks.map(\.count).max() ?? 0)))
    try file.synchronize()
  }

  func tickAsync() async throws -> ([Float], [Date]) {
    try await withCheckedThrowingContinuation { continuation in
      queue.async { continuation.resume(with: Result { try self.tickOnQueue() }) }
    }
  }

  func closeAsync() async throws {
    try await withCheckedThrowingContinuation { continuation in
      queue.async { continuation.resume(with: Result { try self.closeOnQueue() }) }
    }
  }

  static func finalize(_ session: Session, root: URL,
    progress: (@Sendable (Double) -> Void)? = nil) throws -> URL {
    progress?(0)
    let dir = session.directory(root)
    let pcm = dir.appending(path: "audio.pcm")
    let totalBytes = (try? pcm.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    let bytes = session.channels * 2
    let totalFrames = totalBytes / bytes
    let input = try FileHandle(forReadingFrom: pcm)
    defer { try? input.close() }
    let fm = FileManager.default
    var output = session.destination(root)
    try fm.createDirectory(
      at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
    if fm.fileExists(atPath: output.path) || fm.fileExists(atPath: output.sidecar.path) {
      output = output.deletingPathExtension().appendingPathExtension(session.id.uuidString)
        .appendingPathExtension(session.format.rawValue)
    }
    let tmp = dir.appending(path: "export." + session.format.rawValue)
    let channels = UInt32(session.channels)
    guard session.sampleRate > 0, let format = AVAudioFormat(
      commonFormat: .pcmFormatInt16, sampleRate: Double(session.sampleRate), channels: channels,
      interleaved: true) else { throw Failure(L10n.text("音频元数据无效", "Invalid audio metadata")) }
    var settings = format.settings
    if session.format == .m4a {
      settings = [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Double(session.sampleRate),
        AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: 128000,
      ]
    }
    do {
      let encoder = try AVAudioFile(
        forWriting: tmp, settings: settings, commonFormat: .pcmFormatInt16, interleaved: true)
      guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65536),
        let storage = buffer.mutableAudioBufferList.pointee.mBuffers.mData
      else { throw Failure(L10n.text("音频元数据无效", "Invalid audio metadata")) }
      var frames = 0
      var percent = 0
      while try autoreleasepool(invoking: { () throws -> Bool in
        guard let data = try input.read(upToCount: Int(buffer.frameCapacity) * bytes),
          data.count >= bytes else { return false }
        buffer.frameLength = UInt32(data.count / bytes)
        data.copyBytes(
          to: storage.assumingMemoryBound(to: UInt8.self), count: Int(buffer.frameLength) * bytes)
        try encoder.write(from: buffer)
        frames += Int(buffer.frameLength)
        return true
      }) {
        if totalFrames > 0 && frames < totalFrames {
          let fraction = Double(frames) / Double(totalFrames)
          let next = Int((fraction * 100).rounded(.down))
          if next > percent {
            percent = next
            progress?(fraction)
          }
        }
      }
      guard frames > 0 else { throw Failure(L10n.text("没有可恢复的音频", "No audio to recover")) }
    }
    guard try AVAudioFile(forReading: tmp).length > 0 else { throw Failure(L10n.text("编码失败", "Unable to encode audio")) }
    try fm.moveItem(at: tmp, to: output)
    try fm.removeItem(at: dir)
    progress?(1)
    return output
  }
}
