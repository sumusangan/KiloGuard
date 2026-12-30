import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart';
import 'library.dart';

String _digest(List<Object?> parts) =>
    sha256.convert(utf8.encode(jsonEncode(parts))).toString();
String accountScope(String origin, String? user) => _digest([origin, user]);

// 不依赖队列顺序、省流音质、临时签名或 CDN 域名。
String trackKey(int work, Track t) =>
    _digest([work, t.folder, t.name, t.url.path]);

class Bookmark {
  final String key;
  final int work, idx, ms, length;
  final bool done;
  const Bookmark(
    this.key,
    this.work,
    this.idx,
    this.ms,
    this.length,
    this.done,
  );
  Duration get start =>
      Duration(milliseconds: done || (length > 0 && ms >= length) ? 0 : ms);
  Map<String, Object> row(String scope) => {
    'scope': scope,
    'track': key,
    'work': work,
    'idx': idx,
    'ms': ms,
    'length': length,
    'done': done ? 1 : 0,
  };
  factory Bookmark.read(Map<String, Object?> row) => Bookmark(
    row['track'] as String,
    row['work'] as int,
    row['idx'] as int,
    row['ms'] as int,
    row['length'] as int,
    row['done'] == 1,
  );
}

typedef Clip = ({int a, int b});
Future<void> createClips(Database d) => d.execute(
  'CREATE TABLE clips(scope TEXT, track TEXT, a INTEGER, b INTEGER, PRIMARY KEY(scope,track,a,b))',
);

Future<void> createTranslations(Database d) => d.execute(
  'CREATE TABLE translations(scope TEXT,k TEXT,t TEXT,PRIMARY KEY(scope,k))',
);

class Listening {
  String _key(String text) => _digest(['zh-cn', text]);
  Future<String?> cached(String text) async {
    final rows = await _db?.query(
      'translations',
      columns: ['t'],
      where: 'scope=? AND k=?',
      whereArgs: [_scope, _key(text)],
    );
    return rows == null || rows.isEmpty ? null : rows.first['t'] as String;
  }

  Future<void> saveTranslation(String text, String result) async {
    await _db?.insert('translations', {
      'scope': _scope,
      'k': _key(text),
      't': result,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> clearTranslations() async {
    await _db?.delete('translations', where: 'scope=?', whereArgs: [_scope]);
  }

  final clips = <String, Set<Clip>>{};
  Future<void> clip(String key, Clip c, {bool remove = false}) async {
    if (c.a < 0 || c.b - c.a < 500) throw ArgumentError('无效片段');
    final set = clips.putIfAbsent(key, () => {});
    if (remove) {
      await _db?.delete(
        'clips',
        where: 'scope=? AND track=? AND a=? AND b=?',
        whereArgs: [_scope, key, c.a, c.b],
      );
      set.remove(c);
    } else {
      await _db?.insert('clips', {
        'scope': _scope,
        'track': key,
        'a': c.a,
        'b': c.b,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
      set.add(c);
    }
  }

  final Map<String, Bookmark> records = {};
  final Database? _db;
  final String _scope;
  String get account => _scope;
  String get path => _db!.path;
  Listening.memory() : _db = null, _scope = '';
  Listening._(this._db, this._scope);
  static Future<Listening> open(String origin, String? user) async {
    final db = await openDatabase(
      'listening.db',
      version: 3,
      onUpgrade: (d, old, v) async {
        if (old < 2) await createClips(d);
        await createTranslations(d);
      },
      onCreate: (d, _) async {
        await createTranslations(d);
        await createClips(d);
        await d.execute(
          'CREATE TABLE marks(scope TEXT, track TEXT, work INTEGER, idx INTEGER, ms INTEGER, length INTEGER, done INTEGER, PRIMARY KEY(scope,track))',
        );
      },
    );
    final s = Listening._(db, accountScope(origin, user));
    for (final row in await db.query(
      'marks',
      where: 'scope=?',
      whereArgs: [s._scope],
      orderBy: 'rowid',
    )) {
      final b = Bookmark.read(row);
      s.records[b.key] = b;
    }
    for (final row in await db.query(
      'clips',
      where: 'scope=?',
      whereArgs: [s._scope],
      orderBy: 'a',
    )) {
      s.clips.putIfAbsent(row['track'] as String, () => {}).add((
        a: row['a'] as int,
        b: row['b'] as int,
      ));
    }
    return s;
  }

  List<Bookmark> get recent => records.values.toList().reversed.toList();
  Future<void> save(Bookmark b) async {
    final prev = records[b.key];
    if (prev != null &&
        prev.ms == b.ms &&
        prev.done == b.done &&
        prev.length == b.length &&
        prev.idx == b.idx) {
      return;
    }
    records.remove(b.key);
    records[b.key] = b;
    await _db?.insert(
      'marks',
      b.row(_scope),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> clear() async {
    records.clear();
    await _db?.delete('marks', where: 'scope=?', whereArgs: [_scope]);
  }
}
