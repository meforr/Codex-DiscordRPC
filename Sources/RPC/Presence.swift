import Foundation

enum Privacy {
  static func safe(_ value: String?) -> String? {
    guard let v = value, !v.isEmpty, v.utf8.count <= 256,
      v.range(of: #"\A[\p{L}\p{M}\p{N}_. +()-]+\z"#, options: .regularExpression) != nil,
      v.range(
        of:
          #"(?i)((?:^|[^a-z0-9])sk-|gh[pousr]_|github_pat_|AKIA|xox[baprs]-|token|password|secret|api[-_]?key|[a-z0-9]{32,})"#,
        options: .regularExpression) == nil,
      !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    return v
  }
  static func blocked(_ git: Git, cwd: String, config: Config) -> Bool {
    let names = [
      git.project, URL(fileURLWithPath: cwd).lastPathComponent,
      git.slug?.components(separatedBy: "/").last, git.slug,
    ].compactMap { $0?.lowercased() }
    func canonical(_ path: String) -> String {
      URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
    }
    return config.blacklist.contains { entry in
      let key = entry.trimmingCharacters(in: .whitespacesAndNewlines)
      if names.contains(key.lowercased()) { return true }
      let path = (key as NSString).expandingTildeInPath
      guard path.hasPrefix("/") else { return false }
      let prefix = canonical(path)
      return [cwd, git.root].contains {
        let p = canonical($0)
        return prefix == "/" || p == prefix || p.hasPrefix(prefix + "/")
      }
    }
  }
  static func branch(_ raw: String?) -> String? {
    guard let raw, !raw.hasPrefix("/"), !raw.contains(".."), !raw.contains("//"),
      raw.utf8.count <= 256,
      raw.components(separatedBy: "/").allSatisfy({ safe($0) != nil })
    else { return nil }
    return raw
  }
}

struct Presence: Codable, Equatable {
  struct Assets: Codable, Equatable {
    enum CodingKeys: String, CodingKey {
      case largeImage = "large_image"
      case largeText = "large_text"
    }
    let largeImage: String
    let largeText: String
  }
  struct Button: Codable, Equatable {
    let label: String
    let url: String
  }
  struct Times: Codable, Equatable { let start: Int }
  var details: String?
  var state: String?
  var timestamps: Times?
  var assets: Assets?
  var buttons: [Button]?

  static func fit(_ value: String) -> String? {
    guard value.utf8.count >= 2 else { return nil }
    if value.utf8.count <= 128 { return value }
    var out = ""
    for c in value {
      if out.utf8.count + c.utf8.count > 125 { break }
      out.append(c)
    }
    return out + "…"
  }
  static func build(_ s: Session, git: Git, config: Config, confirmedSlug: String?) -> Presence? {
    guard !Privacy.blocked(git, cwd: s.cwd, config: config) else { return nil }
    let show = config.show
    let project = show.project ? Privacy.safe(git.project) : nil
    let title = show.activity ? s.state.rawValue : nil
    var result = Presence()
    if let title, let project {
      result.details = fit(title + (s.state == .working ? " on " : " · ") + project)
    } else {
      result.details = (title ?? project).flatMap(fit)
    }
    let model =
      show.model && s.model?.contains(" ") == false
      ? Privacy.safe(s.model)?.replacingOccurrences(
        of: "^gpt-", with: "GPT-", options: .regularExpression) : nil
    let effort =
      show.effort && ["none", "minimal", "low", "medium", "high", "xhigh"].contains(s.effort ?? "")
      ? s.effort?.capitalized : nil
    let branch = show.branch ? Privacy.branch(git.branch) : nil
    result.state = fit([model, effort, branch].compactMap { $0 }.joined(separator: " · "))
    if show.elapsed, let t = s.start, t.timeIntervalSince1970 > 0, t <= s.last {
      result.timestamps = Times(start: Int(t.timeIntervalSince1970))
    }
    if show.logo { result.assets = Assets(largeImage: "codex", largeText: "Codex") }
    if project != nil, config.githubButton, let slug = git.slug, slug == confirmedSlug,
      Git.github("https://github.com/" + slug) == slug
    {
      result.buttons = [Button(label: "View on GitHub", url: "https://github.com/" + slug)]
    }
    return result
  }
}
