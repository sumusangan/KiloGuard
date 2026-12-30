// 复用 KiloGuard 桌面端时间轴解析和字幕文件匹配规则。
class LyricLine {
  final Duration startTime;
  final Duration endTime;
  final String text;

  LyricLine({
    required this.startTime,
    required this.endTime,
    required this.text,
  });

  LyricLine copyWith({Duration? startTime, Duration? endTime, String? text}) {
    return LyricLine(
      startTime: startTime ?? this.startTime,
      endTime: endTime ?? this.endTime,
      text: text ?? this.text,
    );
  }

  LyricLine applyOffset(Duration offset) {
    return LyricLine(
      startTime: startTime + offset,
      endTime: endTime + offset,
      text: text,
    );
  }
}

class LyricParserSupport {
  const LyricParserSupport._();

  static List<LyricLine> finalizeLyrics(List<LyricLine> lyrics) {
    if (lyrics.isEmpty) return [];

    lyrics.sort((a, b) => a.startTime.compareTo(b.startTime));

    final List<LyricLine> finalLyrics = [];

    for (int i = 0; i < lyrics.length - 1; i++) {
      finalLyrics.add(
        LyricLine(
          startTime: lyrics[i].startTime,
          endTime: lyrics[i + 1].startTime,
          text: lyrics[i].text,
        ),
      );
    }

    final lastIndex = lyrics.length - 1;
    finalLyrics.add(
      LyricLine(
        startTime: lyrics[lastIndex].startTime,
        endTime: lyrics[lastIndex].endTime == lyrics[lastIndex].startTime
            ? lyrics[lastIndex].startTime + const Duration(seconds: 5)
            : lyrics[lastIndex].endTime,
        text: lyrics[lastIndex].text,
      ),
    );

    return _mergeEmptyLines(finalLyrics);
  }

  static Duration parseTime(int hours, int minutes, double seconds) {
    final totalSeconds = hours * 3600 + minutes * 60 + seconds;
    return Duration(milliseconds: (totalSeconds * 1000).round());
  }

  static List<LyricLine> _mergeEmptyLines(List<LyricLine> lyrics) {
    if (lyrics.isEmpty) return [];

    final List<LyricLine> mergedLyrics = [];

    for (final line in lyrics) {
      final isEmpty = line.text.trim().isEmpty;

      if (mergedLyrics.isEmpty) {
        if (isEmpty) {
          mergedLyrics.add(line.copyWith(text: '♪ - ♪'));
        } else {
          mergedLyrics.add(line);
        }
        continue;
      }

      final lastLine = mergedLyrics.last;
      final duration = line.endTime - line.startTime;
      final isShort = duration < const Duration(seconds: 3);

      if (isEmpty && isShort) {
        mergedLyrics.removeLast();
        mergedLyrics.add(lastLine.copyWith(endTime: line.endTime));
      } else {
        if (isEmpty) {
          mergedLyrics.add(line.copyWith(text: '♪ - ♪'));
        } else {
          mergedLyrics.add(line);
        }
      }
    }

    return mergedLyrics;
  }
}

class LrcLyricParser {
  const LrcLyricParser._();

  static final RegExp formatPattern = RegExp(r'\[\d+:\d{1,2}(?:[.,]\d+)?\]');
  static final RegExp metadataPattern = RegExp(r'^\[[a-z]{2}:');
  static final RegExp timestampPattern = RegExp(
    r'\[(\d+):(\d{1,2})(?:[.,](\d+))?\]',
  );

  static bool matches(String content) {
    return content.contains(formatPattern);
  }

  static List<LyricLine> parse(String content) {
    final lines = content.split('\n');
    final List<LyricLine> lyrics = [];

    for (final line in lines) {
      final trimmedLine = line.trim();
      if (trimmedLine.isEmpty) continue;

      if (metadataPattern.hasMatch(trimmedLine)) {
        continue;
      }

      final timeMatches = timestampPattern.allMatches(trimmedLine);

      if (timeMatches.isEmpty) continue;

      final timestamps = <Duration>[];
      for (final match in timeMatches) {
        final minutes = int.parse(match.group(1)!);
        final seconds = int.parse(match.group(2)!);
        final fraction = match.group(3);
        final milliseconds = fraction == null
            ? 0
            : int.parse(fraction.padRight(3, '0').substring(0, 3));
        timestamps.add(
          Duration(
            milliseconds: minutes * 60 * 1000 + seconds * 1000 + milliseconds,
          ),
        );
      }

      final text = trimmedLine.replaceAll(timestampPattern, '').trim();

      for (final timestamp in timestamps) {
        lyrics.add(
          LyricLine(startTime: timestamp, endTime: timestamp, text: text),
        );
      }
    }

    return LyricParserSupport.finalizeLyrics(lyrics);
  }
}

class WebVttLyricParser {
  const WebVttLyricParser._();

  static final RegExp cueTimePattern = RegExp(
    r'(?:(\d{2}):)?(\d{2}):(\d{2}[.,]\d{3})\s*-->\s*(?:(\d{2}):)?(\d{2}):(\d{2}[.,]\d{3})',
  );

  static List<LyricLine> parse(String content) {
    final lines = content.split('\n');
    final List<LyricLine> lyrics = [];

    int i = 0;
    while (i < lines.length) {
      final line = lines[i].trim();

      if (line.isEmpty || line.startsWith('WEBVTT') || line == 'NOTE') {
        i++;
        continue;
      }

      final timeMatch = cueTimePattern.firstMatch(line);

      if (timeMatch != null) {
        final startTime = LyricParserSupport.parseTime(
          int.parse(timeMatch.group(1) ?? '0'),
          int.parse(timeMatch.group(2)!),
          double.parse(timeMatch.group(3)!.replaceAll(',', '.')),
        );

        final endTime = LyricParserSupport.parseTime(
          int.parse(timeMatch.group(4) ?? '0'),
          int.parse(timeMatch.group(5)!),
          double.parse(timeMatch.group(6)!.replaceAll(',', '.')),
        );

        i++;

        final textLines = <String>[];
        while (i < lines.length && lines[i].trim().isNotEmpty) {
          textLines.add(lines[i].trim());
          i++;
        }

        if (textLines.isNotEmpty) {
          lyrics.add(
            LyricLine(
              startTime: startTime,
              endTime: endTime,
              text: textLines.join('\n'),
            ),
          );
        }
      } else {
        i++;
      }
    }

    return lyrics..sort((a, b) => a.startTime.compareTo(b.startTime));
  }
}

class SubtitleMatchResult {
  const SubtitleMatchResult({required this.isMatch, required this.score});

  final bool isMatch;
  final double score;

  (bool, double) toRecord() => (isMatch, score);
}

class SubtitleMatcher {
  static const _subtitleExtensions = ['.vtt', '.srt', '.txt', '.lrc'];
  static const _audioExtensions = [
    '.mp3',
    '.wav',
    '.flac',
    '.m4a',
    '.aac',
    '.ogg',
    '.opus',
    '.wma',
    '.mp4',
    '.m4b',
  ];

  static SubtitleMatchResult check(
    String subtitleFileName,
    String audioFileName,
  ) {
    final lowerSubtitle = subtitleFileName.toLowerCase();
    final lowerAudio = audioFileName.toLowerCase();

    String? subtitleContentName;
    for (final ext in _subtitleExtensions) {
      if (lowerSubtitle.endsWith(ext)) {
        subtitleContentName = lowerSubtitle.substring(
          0,
          lowerSubtitle.length - ext.length,
        );
        break;
      }
    }

    if (subtitleContentName == null) {
      return const SubtitleMatchResult(isMatch: false, score: 0.0);
    }

    final audioBaseName = removeAudioExtension(lowerAudio);
    final subtitleBaseName = removeAudioExtension(subtitleContentName);

    if (audioBaseName == subtitleBaseName) {
      return const SubtitleMatchResult(isMatch: true, score: 1.0);
    }

    final normalizedAudio = normalizeForMatching(audioBaseName);
    final normalizedSubtitle = normalizeForMatching(subtitleBaseName);

    if (normalizedAudio.isEmpty || normalizedSubtitle.isEmpty) {
      return const SubtitleMatchResult(isMatch: false, score: 0.0);
    }

    if (normalizedAudio == normalizedSubtitle) {
      return const SubtitleMatchResult(isMatch: true, score: 1.0);
    }

    final similarity = _calculateSimilarity(
      normalizedAudio,
      normalizedSubtitle,
    );
    final threshold = normalizedAudio.length < 10 ? 0.9 : 0.85;

    return SubtitleMatchResult(
      isMatch: similarity >= threshold,
      score: similarity,
    );
  }

  static bool isSubtitleForAudio(
    String subtitleFileName,
    String audioFileName,
  ) {
    return check(subtitleFileName, audioFileName).isMatch;
  }

  static String removeAudioExtension(String fileName) {
    final lowerName = fileName.toLowerCase();
    for (final ext in _audioExtensions) {
      if (lowerName.endsWith(ext)) {
        return fileName.substring(0, fileName.length - ext.length);
      }
    }
    return fileName;
  }

  static String normalizeForMatching(String fileName) {
    var result = _foldFullWidthAscii(fileName);

    result = result.replaceAll(RegExp(r'\（.*?\）'), '');
    result = result.replaceAll(RegExp(r'\(.*?\)'), '');
    result = result.replaceAll(RegExp(r'\[.*?\]'), '');
    result = result.replaceAll(RegExp(r'【.*?】'), '');

    const suffixesToRemove = [
      '_se无',
      '_se',
      '_se有',
      '_seなし',
      '_nose',
      '_se無し',
      '_se有り',
      '_seあり',
      '_se_off',
      'se无',
      'se有',
      'seなし',
      'nose',
      'se無し',
      'se有り',
      'seあり',
      'se_off',
    ];

    for (final suffix in suffixesToRemove) {
      if (result.toLowerCase().endsWith(suffix)) {
        result = result.substring(0, result.length - suffix.length);
      }
    }

    result = result.replaceAll(
      RegExp(r'[^\w\u4e00-\u9fa5\u3040-\u309f\u30a0-\u30ff]'),
      '',
    );

    return result.trim();
  }

  static String _foldFullWidthAscii(String value) {
    return String.fromCharCodes(
      value.runes.map((codePoint) {
        if (codePoint == 0x3000) return 0x20;
        if (codePoint >= 0xFF01 && codePoint <= 0xFF5E) {
          return codePoint - 0xFEE0;
        }
        return codePoint;
      }),
    );
  }

  static double _calculateSimilarity(String s1, String s2) {
    if (s1 == s2) return 1.0;
    if (s1.isEmpty || s2.isEmpty) return 0.0;

    final distance = _levenshteinDistance(s1, s2);
    final maxLength = s1.length > s2.length ? s1.length : s2.length;

    return 1.0 - (distance / maxLength);
  }

  static int _levenshteinDistance(String s1, String s2) {
    if (s1 == s2) return 0;
    if (s1.isEmpty) return s2.length;
    if (s2.isEmpty) return s1.length;

    final v0 = List<int>.filled(s2.length + 1, 0);
    final v1 = List<int>.filled(s2.length + 1, 0);

    for (var i = 0; i <= s2.length; i++) {
      v0[i] = i;
    }

    for (var i = 0; i < s1.length; i++) {
      v1[0] = i + 1;

      for (var j = 0; j < s2.length; j++) {
        final cost = s1.codeUnitAt(i) == s2.codeUnitAt(j) ? 0 : 1;
        v1[j + 1] = [
          v1[j] + 1,
          v0[j + 1] + 1,
          v0[j] + cost,
        ].reduce((curr, next) => curr < next ? curr : next);
      }

      for (var j = 0; j <= s2.length; j++) {
        v0[j] = v1[j];
      }
    }

    return v1[s2.length];
  }
}
