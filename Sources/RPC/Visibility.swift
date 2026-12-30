import Foundation

final class NoRedirect: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) { completionHandler(nil) }
}

final class Visibility {
  typealias Fetch = (String, @escaping (Bool) -> Void) -> Void
  private var cache = [String: (Bool, Date)]()
  private var pending = Set<String>()
  private let fetch: Fetch
  init(fetch: @escaping Fetch = Visibility.lookup) { self.fetch = fetch }

  // Called on the service queue. Never use an expired positive while refreshing.
  func confirmed(_ slug: String, now: Date = Date(), refresh: @escaping () -> Void) -> Bool {
    let valid = cache[slug].map { $0.0 && $0.1 > now } ?? false
    if let (value, expiry) = cache[slug], now < expiry, !value || expiry.timeIntervalSince(now) > 15
    {
      return value
    }
    guard pending.insert(slug).inserted else { return valid }
    fetch(slug) { [weak self] value in
      guard let self else { return }
      self.pending.remove(slug)
      self.cache = self.cache.filter { $0.value.1 > Date() }
      self.cache[slug] = (value, Date().addingTimeInterval(value ? 120 : 600))
      refresh()
    }
    return valid
  }
  static func isPublic(status: Int, data: Data, slug: String) -> Bool {
    guard status == 200, let json = try? JSONSerialization.jsonObject(with: data) as? Object,
      let flag = json["private"] as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID(),
      !flag.boolValue,
      json["visibility"] as? String == "public",
      let name = json["full_name"] as? String, name.lowercased() == slug.lowercased()
    else { return false }
    return true
  }
  private static func lookup(_ slug: String, done: @escaping (Bool) -> Void) {
    let config = URLSessionConfiguration.ephemeral
    config.urlCredentialStorage = nil
    config.httpCookieStorage = nil
    config.urlCache = nil
    config.timeoutIntervalForResource = 8
    let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    var request = URLRequest(url: URL(string: "https://api.github.com/repos/" + slug)!)
    request.setValue("Codex-DiscordRPC", forHTTPHeaderField: "User-Agent")
    session.dataTask(with: request) { data, response, error in
      let ok =
        error == nil
        && isPublic(
          status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data ?? Data(), slug: slug)
      DispatchQueue.main.async { done(ok) }
    }.resume()
    session.finishTasksAndInvalidate()
  }
}
