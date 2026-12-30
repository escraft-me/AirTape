import Foundation

struct ProbeResult: Sendable, Equatable {
  let capability: ASRCapability
  let maxUploadMB: Int?
}

struct ASRClient: Sendable {
  var session = URLSession.shared
  var pollDelay = Duration.seconds(2)

  func serviceRootURL(from baseURL: String) throws -> URL {
    guard var url = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
      ["http", "https"].contains(url.scheme?.lowercased()), url.host?.isEmpty == false
    else { throw Failure(L10n.text("服务地址无效", "Invalid service URL")) }
    if url.lastPathComponent == "v1" { url.deleteLastPathComponent() }
    return url
  }

  func openaiBaseURL(from baseURL: String) throws -> URL {
    try serviceRootURL(from: baseURL).appendingPathComponent("v1")
  }

  private func request(_ p: ASRProfile, _ path: String) throws -> URLRequest {
    let url = try path.hasPrefix("api/") ? serviceRootURL(from: p.baseURL) : openaiBaseURL(from: p.baseURL)
    var req = URLRequest(url: url.appendingPathComponent(path), timeoutInterval: path == "audio/transcriptions" ? 1800 : 600)
    if !p.apiKey.isEmpty { req.setValue("Bearer " + p.apiKey, forHTTPHeaderField: "Authorization") }
    return req
  }
  private func send(_ req: URLRequest, file: URL? = nil, polling: Bool = false) async throws -> Data {
    let result: (Data, URLResponse)
    if let file {
      result = try await session.upload(for: req, fromFile: file)
    } else {
      result = try await session.data(for: req)
    }
    guard let http = result.1 as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
      if polling, let http = result.1 as? HTTPURLResponse, (500...599).contains(http.statusCode) {
        throw URLError(.badServerResponse)
      }
      let code = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
      throw Failure(L10n.text("转写服务错误（HTTP \(code)）", "Transcription service error (HTTP \(code))"))
    }
    return result.0
  }
  func probeAsyncHealth(_ p: ASRProfile) async throws -> Int? {
    var req = try request(p, "api/health")
    req.timeoutInterval = 8
    let (data, response) = try await session.data(for: req)
    guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    switch http.statusCode {
    case 404, 405: return nil
    case 200:
      guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        json["status"] as? String == "ok",
        ["asr_model", "max_upload_mb", "ttl_hours"].contains(where: { json[$0] != nil && !(json[$0] is NSNull) })
      else { return nil }
      return (json["max_upload_mb"] as? NSNumber)?.intValue ?? 500
    default: throw Failure(L10n.text("健康检查失败（HTTP \(http.statusCode)）", "Health check failed (HTTP \(http.statusCode))"))
    }
  }

  func testConnection(_ p: ASRProfile) async throws -> ProbeResult {
    if let limit = try await probeAsyncHealth(p) {
      return ProbeResult(capability: .asyncEnhanced, maxUploadMB: limit)
    }
    _ = try await send(request(p, "models"))
    return ProbeResult(capability: .openaiStandard, maxUploadMB: nil)
  }

  private struct Job: Decodable {
    var job_id: String?
    var status: String?
    var stage: String?
    var percent: Int?
    var detail: String?
    var error: String?
  }

  static func mimeType(for url: URL) -> String {
    switch url.pathExtension.lowercased() {
    case "wav": "audio/wav"
    case "aac": "audio/aac"
    case "m4a", "mp4": "audio/mp4"
    case "mp3": "audio/mpeg"
    case "flac": "audio/flac"
    case "aiff", "aif": "audio/aiff"
    case "caf": "audio/x-caf"
    default: "application/octet-stream"
    }
  }
  static func progressLabel(stage: String?, percent: Int?, detail: String?, status: String?,
                            language: ResolvedLanguage = L10n.current) -> String {
    let status = status?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    var label = stage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if language == .zhHans {
      switch label.lowercased() {
      case "queued": label = "排队中"
      case "running", "transcribing": label = "转写中"
      case "uploading": label = "上传中"
      case "polishing transcript": label = "精校文本"
      default: break
      }
    } else {
      switch label {
      case "精校文本": label = "Polishing transcript"
      case "语音识别": label = "Transcribing"
      default: if label.range(of: "[一-龥]", options: .regularExpression) != nil { label = "" }
      }
    }
    if label.isEmpty {
      switch status {
      case "queued": label = L10n.text("排队中", "Queued", language: language)
      case "running", "": label = L10n.text("转写中", "Transcribing", language: language)
      default: label = L10n.text("转写中", "Transcribing", language: language)
      }
    }
    if let p = percent, (0...100).contains(p), p > 0 || status == "running" {
      label += " \(p)%"
    }
    if let d = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty,
       language == .zhHans || d.range(of: "[一-龥]", options: .regularExpression) == nil {
      label += " · " + d
    }
    return label
  }

  func uploadAndTranscribe(_ fileURL: URL, _ p: ASRProfile, _ progress: @Sendable (String) -> Void)
    async throws
  {
    try await transcribe(fileURL, p) { progress($0.text) }
  }

  func transcribe(_ fileURL: URL, _ p: ASRProfile, _ progress: @Sendable (TransferLabel) -> Void)
    async throws
  {
    let limit = p.detectedCapability == .openaiStandard ? nil : try await probeAsyncHealth(p)
    try Task.checkCancellation()
    let local = limit != nil
    var req = try request(p, local ? "api/jobs" : "audio/transcriptions")
    guard let size = try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
      throw Failure(L10n.text("无法读取录音文件大小", "Unable to read the recording size"))
    }
    if let limit {
      if Double(size) > Double(limit) * 1_048_576 {
        throw Failure(L10n.text("录音文件超过服务端上传上限（\(limit) MB）", "Recording exceeds server upload limit (\(limit) MB)"))
      }
    }
    let boundary = UUID().uuidString
    req.httpMethod = "POST"
    req.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
    let body = FileManager.default.temporaryDirectory.appending(path: "airtape-upload-" + boundary)
    try Data().write(to: body, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: body) }
    let out = try FileHandle(forWritingTo: body)
    defer { try? out.close() }
    func line(_ s: String) throws { try out.write(contentsOf: Data((s + "\r\n").utf8)) }
    let fields =
      local
      ? [
        "scene": p.scene, "language": p.language, "enable_diarization": String(p.enableDiarization),
        "num_speakers": String(p.numSpeakers), "enable_polish": String(p.enablePolish),
        "normalize_audio": "true", "hotwords": p.hotwords,
      ] : ["model": p.model, "language": p.language == "auto" ? "" : p.language, "prompt": p.hotwords]
    for (key, value) in fields where local || !value.isEmpty {
      try line("--" + boundary)
      try line("Content-Disposition: form-data; name=\"\(key)\"\r\n")
      try line(value)
    }
    try line("--" + boundary)
    let safeFilename = fileURL.lastPathComponent.components(
      separatedBy: CharacterSet.controlCharacters.union(.newlines).union(CharacterSet(charactersIn: "\"\\"))
    ).joined(separator: "_")
    try line("Content-Disposition: form-data; name=\"file\"; filename=\"\(safeFilename)\"")
    try line("Content-Type: \(Self.mimeType(for: fileURL))\r\n")
    let input = try FileHandle(forReadingFrom: fileURL)
    defer { try? input.close() }
    while let chunk = try input.read(upToCount: 1_048_576), !chunk.isEmpty {
      try Task.checkCancellation()
      try out.write(contentsOf: chunk)
    }
    try line("\r\n--" + boundary + "--")
    try out.close()
    progress(TransferLabel("上传中", "Uploading"))
    var data = try await send(req, file: body)
    var cleanup: URLRequest?
    if local {
      let job = try JSONDecoder().decode(Job.self, from: data)
      guard let id = job.job_id, !id.isEmpty, !id.contains("/") else { throw Failure(L10n.text("缺少任务 ID", "Missing job ID")) }
      let path = "api/jobs/" + id
      var poll = try request(p, path)
      poll.url?.append(queryItems: [.init(name: "summary", value: "1")])
      var retries = 0
      for i in 0...3600 {
        try Task.checkCancellation()
        let state: Job
        do {
          state = try JSONDecoder().decode(Job.self, from: await send(poll, polling: true))
          retries = 0
        } catch let error as URLError {
          try Task.checkCancellation()
          guard retries < 5, i < 3600, [
            .badServerResponse, .timedOut, .networkConnectionLost, .cannotConnectToHost,
            .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet
          ].contains(error.code) else { throw error }
          retries += 1
          try await Task.sleep(for: pollDelay)
          continue
        }
        if state.status == "done" { break }
        if ["failed", "error", "cancelled"].contains(state.status) || i == 3600 {
          throw Failure(L10n.text("转写失败或超时", "Transcription failed or timed out"))
        }
        func label(_ language: ResolvedLanguage) -> String {
          Self.progressLabel(stage: state.stage, percent: state.percent, detail: state.detail,
                             status: state.status, language: language)
        }
        progress(TransferLabel(label(.zhHans), label(.en)))
        try await Task.sleep(for: pollDelay)
      }
      progress(TransferLabel("下载逐字稿", "Downloading transcript"))
      var export = try request(p, path + "/export")
      export.url?.append(queryItems: [
        .init(name: "format", value: "md"),
        .init(name: "variant", value: p.enablePolish ? "polished" : "raw"),
      ])
      data = try await send(export)
      cleanup = try request(p, path)
      cleanup?.httpMethod = "DELETE"
    } else {
      let prefix = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      if prefix.lowercased().hasPrefix("<html") || prefix.lowercased().hasPrefix("<!doctype") {
        throw Failure(L10n.text("转写服务返回了 HTML，请检查服务地址", "Service returned HTML; check the server URL"))
      }
      if let json = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) {
        guard let text = (json as? [String: Any])?["text"] as? String else { throw Failure(L10n.text("缺少转写文本", "Missing transcript text")) }
        data = Data(text.utf8)
      }
    }
    guard let text = String(data: data, encoding: .utf8),
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { throw Failure(L10n.text("未识别到有效内容", "No transcript text returned")) }
    try Task.checkCancellation()
    try data.write(to: fileURL.sidecar, options: .atomic)
    if let cleanup { _ = try? await send(cleanup) }
    progress(TransferLabel("已保存", "Saved"))
  }
}
