// ignore_for_file: file_names
import 'dart:io';
import 'dart:isolate';
import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../models/audio_track.dart';

typedef Entry = Map<String, Object?>;

List<Entry> _scan(String root, Map<String, int> stamps) {
  final result = <Entry>[];
  for (final f in Directory(
    root,
  ).listSync(recursive: true, followLinks: false)) {
    if (f is! File ||
        !const {
          '.wav',
          '.mp3',
          '.m4a',
          '.flac',
          '.opus',
          '.ogg',
          '.aac',
          '.wma',
          '.aiff',
          '.ape',
          '.webm',
          '.alac',
        }.contains(p.extension(f.path).toLowerCase()))
      continue;
    final stamp = f.lastModifiedSync().microsecondsSinceEpoch;
    if (stamps[f.path] == stamp) {
      result.add({'path': f.path});
      continue;
    }
    AudioMetadata? tags;
    try {
      tags = readMetadata(f, getImage: false);
    } on MetadataParserException {
      tags = null;
    } on NoMetadataParserException {
      tags = null;
    }
    final title = tags?.title?.trim();
    result.add({
      'path': f.path,
      'stamp': stamp,
      'folder': root,
      'title': title == null || title.isEmpty
          ? p.basenameWithoutExtension(f.path)
          : title,
      'artist': tags?.artist,
      'album': tags?.album,
      'ms': tags?.duration?.inMilliseconds,
      'body': [
        p.basename(root),
        p.relative(f.path, from: root),
        title,
        tags?.artist,
        tags?.album,
        tags?.lyrics,
        tags?.genres.join(' '),
      ].whereType<String>().join('\n').toLowerCase(),
    });
  }
  return result;
}

class MusicIndex {
  MusicIndex._(this.db, this.indexed);
  final Database db;
  final bool indexed;
  static Future<MusicIndex>? _shared;
  static Future<MusicIndex> get shared => _shared ??= _open();
  static Future<MusicIndex> _open() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    return open(p.join(dir.path, 'music-library.db'));
  }

  static Future<MusicIndex> open(String path) async {
    final db = await databaseFactoryFfi.openDatabase(path);
    await db.execute(
      'CREATE TABLE IF NOT EXISTS folders (root TEXT PRIMARY KEY COLLATE NOCASE)',
    );
    await db.execute(
      'CREATE TABLE IF NOT EXISTS audio (path TEXT PRIMARY KEY COLLATE NOCASE, folder TEXT, stamp INTEGER, title TEXT, artist TEXT, album TEXT, ms INTEGER, body TEXT)',
    );
    var indexed = true;
    try {
      await db.execute(
        "CREATE VIRTUAL TABLE IF NOT EXISTS terms USING fts5(body, tokenize='trigram')",
      );
    } on DatabaseException catch (e) {
      if (!e.toString().contains('no such module') &&
          !e.toString().contains('no such tokenizer'))
        rethrow;
      indexed = false;
    }
    if (indexed) {
      await db.transaction((tx) async {
        await tx.execute(
          'CREATE TRIGGER IF NOT EXISTS ins AFTER INSERT ON audio BEGIN INSERT INTO terms(rowid,body) VALUES(new.rowid,new.body); END',
        );
        await tx.execute(
          'CREATE TRIGGER IF NOT EXISTS del AFTER DELETE ON audio BEGIN DELETE FROM terms WHERE rowid=old.rowid; END',
        );
        await tx.execute(
          'INSERT INTO terms(rowid,body) SELECT rowid,body FROM audio WHERE rowid NOT IN (SELECT rowid FROM terms)',
        );
      });
    }
    return MusicIndex._(db, indexed);
  }

  Future<List<String>> folders() async => [
    for (final row in await db.query('folders', orderBy: 'root'))
      row['root'] as String,
  ];
  Future<void> remove(String root) => db.transaction((tx) async {
    await tx.delete('audio', where: 'folder=?', whereArgs: [root]);
    await tx.delete('folders', where: 'root=?', whereArgs: [root]);
  });
  Future<void> scan(String path) async {
    final root = p.normalize(p.absolute(path));
    final names = await folders();
    for (final other in names) {
      if (other != root &&
          (p.equals(other, root) ||
              p.isWithin(other, root) ||
              p.isWithin(root, other)))
        throw const FormatException('该目录与已添加目录重叠');
    }
    final old = await db.query(
      'audio',
      columns: ['path', 'stamp'],
      where: 'folder=?',
      whereArgs: [root],
    );
    final stamps = {
      for (final row in old) row['path'] as String: row['stamp'] as int,
    };
    final rows = await Isolate.run(() => _scan(root, stamps));
    final deleted = stamps.keys.toSet()
      ..removeAll(rows.map((r) => r['path'] as String));
    await db.transaction((tx) async {
      final batch = tx.batch();
      batch.insert('folders', {
        'root': root,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
      for (final name in deleted) {
        batch.delete('audio', where: 'path=?', whereArgs: [name]);
      }
      for (final row in rows) {
        if (row.length == 1) continue;
        if (stamps.containsKey(row['path']))
          batch.delete('audio', where: 'path=?', whereArgs: [row['path']]);
        batch.insert('audio', row);
      }
      await batch.commit(noResult: true);
    });
  }

  Future<List<AudioTrack>> search(String text) async {
    final words = text
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((s) => s.isNotEmpty)
        .toSet();
    final conditions = <String>[], args = <String>[];
    final long = <String>[];
    for (final word in words) {
      if (indexed && word.runes.length >= 3) {
        long.add('"${word.replaceAll('"', '""')}"');
      } else {
        conditions.add('instr(body,?)>0');
        args.add(word);
      }
    }
    if (long.isNotEmpty) {
      conditions.add('rowid IN (SELECT rowid FROM terms WHERE terms MATCH ?)');
      args.add(long.join(' AND '));
    }
    final rows = await db.query(
      'audio',
      columns: ['path', 'title', 'artist', 'album', 'ms'],
      where: conditions.isEmpty ? null : conditions.join(' AND '),
      whereArgs: args,
      orderBy: 'path COLLATE NOCASE',
    );
    return [
      for (final (i, row) in rows.indexed)
        AudioTrack(
          id: row['path'] as String,
          title: row['title'] as String,
          artist: row['artist'] as String?,
          album: row['album'] as String?,
          duration: row['ms'] == null
              ? null
              : Duration(milliseconds: row['ms'] as int),
          url: 'file://${Uri.encodeFull(row['path'] as String)}',
          fileIndex: i,
        ),
    ];
  }
}
