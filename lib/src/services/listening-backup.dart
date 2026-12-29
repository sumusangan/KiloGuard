// ignore_for_file: file_names
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:hive/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import '../models/audio_tap_playlist_mode.dart';
import '../providers/theme_provider.dart';
import '../providers/player_buttons_provider.dart';
import '../providers/settings_provider.dart';
import '../utils/interface-style.dart';
import 'audio-tools.dart';

class ListeningBackup {
  ListeningBackup._(this.options, this.positions, this.clips);
  final Map<String, dynamic> options;
  final Map<String, int> positions;
  final List<Map<String, Object>> clips;
  static const maxBytes = 16 * 1024 * 1024;
  static final _key = RegExp(r'^resume_v1_[a-f0-9]{24}$');
  static final _track = RegExp(r'^[a-f0-9]{64}$');
  static final _rules = <String, bool Function(dynamic)>{
    for (final key in [
      'smooth_audio',
      'smart_preload',
      'keep_screen_awake_enabled',
      'auto_save_translated_lyrics',
      'liquid_glass_navigation_enabled',
    ])
      key: (v) => v is bool,
    'interface_style': (v) => InterfaceStyle.values.any((s) => s.name == v),
    'theme_mode': (v) => v is int && v >= 0 && v < AppThemeMode.values.length,
    'color_scheme_type': (v) =>
        v is int && v >= 0 && v < ColorSchemeType.values.length,
    'audio_tap_playlist_mode': (v) =>
        AudioTapPlaylistMode.values.any((s) => s.name == v),
    'preload_count': (v) => v is int && v >= 0 && v <= 3,
    'preload_next_mode': (v) =>
        PreloadThresholdMode.values.any((s) => s.name == v),
    'preload_next_custom_seconds': (v) => v is int && v >= 1 && v <= 300,
    'audio_eq_v1': (v) => v is String && AudioTools.decode(v).join(',') == v,
    'player_buttons_config_desktop': (v) =>
        v is String &&
        v.split(',').toSet().length == v.split(',').length &&
        v
            .split(',')
            .every((k) => PlayerButtonType.values.any((b) => b.key == k)),
    'audio_format_preference': (v) =>
        v is List &&
        v.isNotEmpty &&
        v.toSet().length == v.length &&
        v.every((k) => AudioFormat.values.any((f) => f.extension == k)),
  };
  static String _digest(Object data) =>
      sha256.convert(utf8.encode(jsonEncode(data))).toString();
  static Future<ListeningBackup> capture(Clips store) async {
    final prefs = await SharedPreferences.getInstance();
    final box = Hive.box('settings');
    final options = <String, dynamic>{
      for (final e in _rules.entries)
        if (e.value(prefs.get(e.key))) e.key: prefs.get(e.key),
    };
    final positions = <String, int>{
      for (final k in box.keys.whereType<String>())
        if (_key.hasMatch(k) && box.get(k) is int) k: box.get(k) as int,
    };
    final rows = await store.db.query('audio_clips');
    return ListeningBackup._(options, positions, [
      for (final row in rows) row.cast<String, Object>(),
    ]);
  }

  String encode() {
    final data = {'options': options, 'positions': positions, 'clips': clips};
    final result = jsonEncode({
      'format': 'kiloguard/1',
      'data': data,
      'sha256': _digest(data),
    });
    if (utf8.encode(result).length > maxBytes)
      throw const FormatException('备份超过 16 MB');
    return result;
  }

  static ListeningBackup parse(String text) {
    const invalid = FormatException('文件格式、版本或校验不正确');
    final root = jsonDecode(text);
    if (root is! Map || root['format'] != 'kiloguard/1') throw invalid;
    final data = root['data'];
    if (data is! Map || data.length != 3 || root['sha256'] != _digest(data))
      throw invalid;
    final opts = data['options'], pos = data['positions'], rows = data['clips'];
    if (opts is! Map<String, dynamic> || pos is! Map || rows is! List)
      throw invalid;
    for (final e in opts.entries) {
      if (_rules[e.key]?.call(e.value) != true) throw invalid;
    }
    final positions = <String, int>{};
    for (final e in pos.entries) {
      final ms = e.value;
      if (!_key.hasMatch(e.key as String) ||
          ms is! int ||
          ms < -1 ||
          ms > 0x7fffffff)
        throw invalid;
      positions[e.key as String] = ms;
    }
    final clips = <Map<String, Object>>[];
    for (final row in rows) {
      if (row is! Map) throw invalid;
      final key = row['track'], a = row['a'], b = row['b'];
      if (key is! String ||
          !_track.hasMatch(key) ||
          a is! int ||
          b is! int ||
          a < 0 ||
          b <= a ||
          b > 0x7fffffff)
        throw invalid;
      clips.add({'track': key, 'a': a, 'b': b});
    }
    return ListeningBackup._(opts, positions, clips);
  }

  static Future<void> _write(
    SharedPreferences prefs,
    String key,
    dynamic value,
  ) async {
    final ok = await switch (value) {
      null => prefs.remove(key),
      bool b => prefs.setBool(key, b),
      int n => prefs.setInt(key, n),
      String s => prefs.setString(key, s),
      List l => prefs.setStringList(key, l.cast<String>()),
      _ => throw const FormatException('偏好类型不支持'),
    };
    if (!ok) throw const FileSystemException('写入偏好失败');
  }

  // 片段合并去重，偏好和进度仅更新备份中存在的键。
  Future<void> restore(Clips store, {String? protect}) async {
    final prefs = await SharedPreferences.getInstance();
    final box = Hive.box('settings');
    final incoming = Map.of(positions)..remove(protect);
    final previous = {
      for (final key in incoming.keys)
        if (box.containsKey(key)) key: box.get(key),
    };
    final touched = <String, dynamic>{};
    try {
      await store.db.transaction((txn) async {
        final batch = txn.batch();
        for (final row in clips) {
          batch.insert(
            'audio_clips',
            row,
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
        }
        await batch.commit(noResult: true);
        for (final e in options.entries) {
          touched[e.key] = prefs.get(e.key);
          await _write(prefs, e.key, e.value);
        }
        await box.putAll(incoming);
        await box.flush();
      });
    } catch (_) {
      await box.deleteAll(
        incoming.keys.where((k) => !previous.containsKey(k)).toList(),
      );
      await box.putAll(previous);
      for (final e in touched.entries) {
        await _write(prefs, e.key, e.value);
      }
      rethrow;
    }
  }
}
