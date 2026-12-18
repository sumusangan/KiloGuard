/// 入库前处理，避免截断、界面展示和导出泄漏完整凭证。
String redactLog(String text) {
  return text
      .replaceAllMapped(
        RegExp(r'([a-z][a-z0-9+.-]*://)[^/\s?#]*@', caseSensitive: false),
        (m) => '${m[1]}***@',
      )
      .replaceAllMapped(
        RegExp(
          r'''(\b(?:proxy-authorization|authorization|set-cookie|cookie|server_cookie)["']?\s*[:=]\s*)[^\r\n]*''',
          caseSensitive: false,
        ),
        (m) => '${m[1]}***',
      )
      .replaceAllMapped(
        RegExp(
          r'''(\b(?:[a-z0-9_-]*token|password|passwd|api[-_]?key|signature|secret)["']?\s*[:=]\s*["']?)[^&#\s,"'}]*''',
          caseSensitive: false,
        ),
        (m) => '${m[1]}***',
      );
}
