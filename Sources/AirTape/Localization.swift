import Foundation
import os

enum AppLanguage: String, Codable, CaseIterable, Sendable {
  case system, zhHans, en

  func resolve(preferredLanguages: [String] = Locale.preferredLanguages) -> ResolvedLanguage {
    switch self {
    case .zhHans: .zhHans
    case .en: .en
    case .system: preferredLanguages.first?.lowercased().hasPrefix("zh") == true ? .zhHans : .en
    }
  }
}

enum ResolvedLanguage: String, Sendable {
  case zhHans, en
  var locale: Locale { Locale(identifier: self == .zhHans ? "zh_Hans" : "en_US") }
}

/// Retain both labels for tasks that may outlive a language change.
struct TransferLabel: Sendable {
  let chinese: String
  let english: String

  init(_ chinese: String, _ english: String) {
    self.chinese = chinese
    self.english = english
  }

  var text: String { L10n.text(chinese, english) }
}

enum L10n {
  private static let active = OSAllocatedUnfairLock<ResolvedLanguage>(initialState: AppLanguage.system.resolve())
  static var current: ResolvedLanguage { active.withLock { $0 } }
  static func set(_ language: ResolvedLanguage) { active.withLock { $0 = language } }

  static func text(_ zh: String, _ en: String, language: ResolvedLanguage = L10n.current) -> String {
    language == .zhHans ? zh : en
  }

  static func errorMessage(_ error: Error) -> String {
    if let modelError = error as? OnDeviceModelError { return modelError.localizedDescription }
    if let failure = error as? Failure, let description = failure.errorDescription {
      return description
    }
    let underlying = error as NSError
    let code = underlying.code
    switch underlying.domain {
    case NSURLErrorDomain:
      switch URLError.Code(rawValue: code) {
      case .timedOut: return text("连接超时，请重试。", "The connection timed out. Try again.")
      case .notConnectedToInternet: return text("网络已断开，请检查网络连接。", "Check your internet connection.")
      case .userAuthenticationRequired: return text("认证失败，请检查 API 密钥。", "Authentication failed. Check your API key.")
      default: return text("无法连接到服务（错误 \(code)）", "Unable to connect to the service (error \(code))")
      }
    case NSCocoaErrorDomain:
      switch CocoaError.Code(rawValue: code) {
      case .fileNoSuchFile, .fileReadNoSuchFile: return text("找不到文件", "File not found")
      case .fileReadNoPermission, .fileWriteNoPermission: return text("没有权限访问文件", "Permission denied. Check file access.")
      case .fileWriteOutOfSpace: return text("磁盘空间不足", "Not enough disk space")
      default: break
      }
    default: break
    }
    return text("操作失败（\(underlying.domain) \(code)）", "Operation failed (\(underlying.domain) \(code))")
  }

  static func recordingCount(_ n: Int, language: ResolvedLanguage = L10n.current) -> String {
    text("\(n) 条录音", n == 1 ? "1 recording" : "\(n) recordings", language: language)
  }

  static func characterCount(_ n: Int, language: ResolvedLanguage = L10n.current) -> String {
    text("\(n) 字", n == 1 ? "1 char" : "\(n) chars", language: language)
  }

  static func transcribeWith(_ profile: String, language: ResolvedLanguage = L10n.current) -> String {
    text("使用 \(profile) 转写", "Transcribe with \(profile)", language: language)
  }
}
