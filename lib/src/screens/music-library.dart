// ignore_for_file: file_names
import 'dart:async';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../models/audio_track.dart';
import '../services/music-index.dart';
import '../services/audio_player_service.dart';
import '../widgets/shield.dart';
import '../widgets/listening-progress.dart';
import '../widgets/page-refresh.dart';
import '../widgets/mini_player.dart';

class MusicLibrary extends ConsumerStatefulWidget {
  const MusicLibrary({super.key, this.index, this.player = const MiniPlayer()});
  final MusicIndex? index;
  final Widget player;
  @override
  ConsumerState<MusicLibrary> createState() => _LibraryState();
}

class _LibraryState extends ConsumerState<MusicLibrary> {
  Future<MusicIndex> get library async =>
      widget.index ?? await MusicIndex.shared;
  final query = TextEditingController();
  List<AudioTrack> tracks = [];
  List<String> folders = [];
  bool busy = false;
  int generation = 0;
  Timer? delay;
  String? error;
  @override
  void initState() {
    super.initState();
    refresh();
  }

  @override
  void dispose() {
    delay?.cancel();
    query.dispose();
    super.dispose();
  }

  Future<void> search() async {
    final token = ++generation;
    final q = query.text;
    try {
      final db = await library;
      final items = await db.search(q);
      if (mounted && token == generation) setState(() => tracks = items);
    } on DatabaseException {
      if (mounted) setState(() => error = '无法读取本地索引');
    }
  }

  Future<void> refresh({String? add, String? remove, bool scan = false}) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final db = await library;
      if (remove != null) await db.remove(remove);
      if (add != null) await db.scan(add);
      if (scan) {
        for (final root in await db.folders()) {
          await db.scan(root);
        }
      }
    } on FileSystemException {
      error = '目录不可用或无法读取，已保留上次索引';
    } on FormatException catch (e) {
      error = e.message;
    } on DatabaseException {
      error = '索引更新失败，请检查磁盘空间';
    } finally {
      if (mounted) {
        try {
          folders = await (await library).folders();
          if (mounted) await search();
        } on DatabaseException {
          error = '无法打开本地索引';
        }
        if (mounted) setState(() => busy = false);
      }
    }
  }

  Future<void> play(int i) async {
    final items = tracks;
    try {
      if (!await File(items[i].id).exists()) throw const FileSystemException();
      await AudioPlayerService.instance.updateQueue(
        items,
        startIndex: i,
        autoPlay: true,
      );
    } on Exception {
      if (mounted) setState(() => error = '无法播放该文件，请确认文件可用后刷新');
    }
  }

  @override
  Widget build(BuildContext context) {
    final mask = ref.watch(maskNamesProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('本地音频库'),
        actions: [
          PageRefreshButton(
            loading: busy,
            onRefresh: () => refresh(scan: true),
          ),
          IconButton(
            tooltip: '添加文件夹',
            icon: const Icon(Icons.create_new_folder_outlined),
            onPressed: busy
                ? null
                : () async {
                    final path = await FilePicker.platform.getDirectoryPath(
                      dialogTitle: '选择音频文件夹',
                    );
                    if (path != null && mounted) await refresh(add: path);
                  },
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
            child: TextField(
              controller: query,
              obscureText: mask,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: '搜索文件、目录、标题、歌手、专辑或内嵌歌词',
                suffixIcon: IconButton(
                  icon: const Icon(Icons.clear),
                  onPressed: () {
                    query.clear();
                    search();
                  },
                ),
              ),
              onChanged: (_) {
                delay?.cancel();
                delay = Timer(const Duration(milliseconds: 180), search);
              },
            ),
          ),
          if (folders.isNotEmpty)
            SizedBox(
              height: 48,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  for (final (i, path) in folders.indexed)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: InputChip(
                        label: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: (MediaQuery.sizeOf(context).width - 150)
                                .clamp(80, 440),
                          ),
                          child: Text(
                            mask ? '目录 $i' : path,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        tooltip: mask ? null : path,
                        deleteButtonTooltipMessage: '从音频库移除，不删除原文件',
                        onDeleted: busy
                            ? null
                            : () async {
                                if (await showDialog<bool>(
                                          context: context,
                                          builder: (ctx) => AlertDialog(
                                            title: const Text('移除目录？'),
                                            content: const Text(
                                              '仅移除本机索引，原文件和收听记录会保留。',
                                            ),
                                            actions: [
                                              TextButton(
                                                onPressed: () =>
                                                    Navigator.pop(ctx, false),
                                                child: const Text('取消'),
                                              ),
                                              FilledButton(
                                                onPressed: () =>
                                                    Navigator.pop(ctx, true),
                                                child: const Text('移除'),
                                              ),
                                            ],
                                          ),
                                        ) ==
                                        true &&
                                    mounted)
                                  await refresh(remove: path);
                              },
                      ),
                    ),
                ],
              ),
            ),
          if (busy) const LinearProgressIndicator(),
          if (error != null)
            Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          Expanded(
            child: tracks.isEmpty
                ? Center(
                    child: Text(
                      busy
                          ? '正在读取音频库…'
                          : folders.isEmpty
                          ? '点击右上角文件夹添加本地音频'
                          : '没有匹配的音频',
                    ),
                  )
                : ListView.builder(
                    itemCount: tracks.length,
                    itemBuilder: (context, i) {
                      final t = tracks[i];
                      return ListTile(
                        leading: const Icon(Icons.audiotrack),
                        title: Text(
                          mask ? '文件 $i' : t.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (!mask)
                              Text(
                                [
                                  t.artist,
                                  t.album,
                                  t.id,
                                ].whereType<String>().join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ListeningProgress(t),
                          ],
                        ),
                        trailing: const Icon(Icons.play_arrow),
                        onTap: () => play(i),
                      );
                    },
                  ),
          ),
          widget.player,
        ],
      ),
    );
  }
}
