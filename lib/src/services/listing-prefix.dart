import 'dart:convert';

// 仅提取官方列表响应前缀中已经结束的顶层作品对象。完整响应仍交给 Dio 校验。
List<Map<String, dynamic>> listingPrefix(List<int> bytes) {
  const prefix = '{"works":[';
  if (bytes.length <= prefix.length) return const [];
  for (var i = 0; i < prefix.length; i++) {
    if (bytes[i] != prefix.codeUnitAt(i)) return const [];
  }
  var depth = 0;
  var quote = false;
  var escaped = false;
  var stop = 0;
  for (var i = prefix.length; i < bytes.length; i++) {
    final b = bytes[i];
    if (quote) {
      if (escaped) {
        escaped = false;
      } else if (b == 92) {
        escaped = true;
      } else if (b == 34) {
        quote = false;
      }
    } else if (b == 34) {
      quote = true;
    } else if (b == 123 || b == 91) {
      depth++;
    } else if (b == 125 || b == 93) {
      if (depth == 0) break;
      if (--depth == 0 && b == 125) stop = i + 1;
    }
  }
  if (stop == 0) return const [];
  try {
    final rows =
        jsonDecode('[${utf8.decode(bytes.sublist(prefix.length, stop))}]')
            as List;
    return rows.whereType<Map<String, dynamic>>().toList();
  } on FormatException {
    return const [];
  }
}
