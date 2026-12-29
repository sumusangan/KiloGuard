import 'package:flutter/material.dart';
import 'audio-panel.dart';
import '../utils/string_utils.dart';

/// 时间与滑块共用同一进度，拖动结束后才提交跳转。
class PlaybackTimeline extends StatefulWidget {
  const PlaybackTimeline({
    super.key,
    required this.position,
    required this.duration,
    required this.onSeek,
    required this.onExpand,
  });
  final Duration position;
  final Duration? duration;
  final ValueChanged<Duration> onSeek;
  final VoidCallback onExpand;

  @override
  State<PlaybackTimeline> createState() => _TimelineState();
}

class _TimelineState extends State<PlaybackTimeline> {
  double? drag;
  @override
  Widget build(BuildContext context) {
    final total = widget.duration?.inMilliseconds ?? 0;
    final known = total > 0;
    final now = known
        ? widget.position.inMilliseconds.clamp(0, total)
        : widget.position.inMilliseconds.clamp(0, 1 << 53);
    final value = known ? (drag ?? now / total) : 0.0;
    final elapsed = Duration(
      milliseconds: known ? (value * total).round() : now,
    );
    final theme = Theme.of(context);
    final font = theme.textTheme.labelMedium?.copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    Widget stamp(String label) => FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(label, style: font, maxLines: 1),
    );
    return SizedBox(
      height: 34,
      child: Padding(
        padding: const EdgeInsets.only(left: 16, right: 6),
        child: Row(
          children: [
            stamp(formatDuration(elapsed)),
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 4,
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 5,
                    disabledThumbRadius: 0,
                  ),
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 12,
                  ),
                ),
                child: Slider(
                  value: value,
                  semanticFormatterCallback: (v) => formatDuration(
                    Duration(milliseconds: (v * total).round()),
                  ),
                  onChanged: known ? (v) => setState(() => drag = v) : null,
                  onChangeEnd: known
                      ? (v) {
                          setState(() => drag = null);
                          widget.onSeek(
                            Duration(milliseconds: (v * total).round()),
                          );
                        }
                      : null,
                ),
              ),
            ),
            stamp(known ? formatDuration(widget.duration!) : '--:--'),
            const SizedBox(width: 6),
            const AudioToolButton(),
            IconButton(
              tooltip: '展开完整播放器',
              icon: const Icon(Icons.keyboard_arrow_up),
              onPressed: widget.onExpand,
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
            ),
          ],
        ),
      ),
    );
  }
}
