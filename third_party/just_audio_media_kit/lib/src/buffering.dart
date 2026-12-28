/// 以媒体时间为刻度，预读变慢或反复耗尽时提高恢复目标。起播、暂停和拖动不计为卡顿。
class BufferPolicy {
  Duration _last = Duration.zero;
  Duration _stable = Duration.zero;
  int _level = 0;
  bool _armed = false;
  int get seconds => const [3, 5, 8, 12][_level];

  void seek(Duration position) {
    _last = position;
    _stable = Duration.zero;
    _armed = false;
  }

  void progress(Duration position, Duration buffered, double rate) {
    final step = position - _last;
    _last = position;
    if (step <= Duration.zero || step > const Duration(seconds: 2)) {
      if (step.isNegative || step > const Duration(seconds: 2)) seek(position);
      return;
    }
    _armed = true;
    final ahead = (buffered - position).inMilliseconds / 1000;
    if (ahead < 2 * rate) {
      _stable = Duration.zero;
    } else if (ahead >= 10 * rate && _level > 0) {
      _stable += step;
      if (_stable >= const Duration(seconds: 20)) {
        _level--;
        _stable = Duration.zero;
      }
    }
  }

  void starved() {
    if (!_armed) return;
    _armed = false;
    _stable = Duration.zero;
    if (_level < 3) _level++;
  }
}
