// ignore_for_file: file_names
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../models/audio_track.dart';
import '../services/audio_player_service.dart';
import '../utils/file_tree_utils.dart';

class ListeningProgress extends StatelessWidget {
  const ListeningProgress(this.track, {super.key});
  final AudioTrack track;

  factory ListeningProgress.file(dynamic file, int workId) {
    final hash = FileTreeUtils.property(file, 'hash')?.toString();
    final seconds = FileTreeUtils.property(file, 'duration');
    final title = FileTreeUtils.titleOf(file, defaultValue: '');
    return ListeningProgress(
      AudioTrack(
        id: hash ?? title,
        title: title,
        url: FileTreeUtils.property(file, 'mediaStreamUrl')?.toString() ?? '',
        hash: hash,
        workId: workId,
        duration: seconds is num
            ? Duration(milliseconds: (seconds * 1000).round())
            : null,
      ),
    );
  }

  static String time(int millis) {
    final seconds = millis ~/ 1000;
    String pad(int v) => v.toString().padLeft(2, '0');
    return '${seconds >= 3600 ? "${seconds ~/ 3600}:" : ""}${pad(seconds ~/ 60 % 60)}:${pad(seconds % 60)}';
  }

  @override
  Widget build(BuildContext context) {
    if (!Hive.isBoxOpen('settings')) return const SizedBox.shrink();
    final keyName = AudioPlayerService.positionKeyFor(track);
    return ValueListenableBuilder<Box>(
      valueListenable: Hive.box('settings').listenable(keys: [keyName]),
      builder: (context, box, _) {
        final ms = box.get(keyName, defaultValue: 0) as int;
        final total = track.duration?.inMilliseconds ?? 0;
        final done = ms == -1 || total > 0 && ms >= total;
        final color = Theme.of(context).colorScheme;
        final state = done
            ? '已听完'
            : ms > 0
            ? '收听中'
            : '未收听';
        final value = done
            ? 1.0
            : total > 0
            ? (ms / total).clamp(0.0, 1.0)
            : 0.0;
        return Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                children: [
                  Text(
                    state,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: ms == 0 ? color.onSurfaceVariant : color.primary,
                    ),
                  ),
                  if (total > 0 || ms > 0)
                    Text(
                      [
                        if (ms > 0 && !done) time(ms),
                        if (total > 0) time(total),
                      ].join(' / '),
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                ],
              ),
              if (total > 0 || done)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: LinearProgressIndicator(
                    value: value,
                    minHeight: 3,
                    borderRadius: BorderRadius.circular(2),
                    semanticsLabel: state,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
