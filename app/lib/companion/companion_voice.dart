// Bridge for her old voice file. The shared voice definitions now live in
// `speech/voice_playback.dart` and `speech/voice_source.dart`; this file keeps
// only what belongs to the companion's phone work, so the plain read-aloud path
// no longer depends on it.

import '../phone/phone_channel.dart';
import 'companion_agent_phone_tools.dart' show companionPhoneWindow;

export '../speech/voice_playback.dart';
export '../speech/voice_source.dart';

/// Each time the person stops her phone work from outside her room (the
/// island, the pill, the notification): a task of hers seen running, now
/// stopped by them. Her voice stops with it.
Stream<void> companionPhoneUserStops(Stream<PhoneStatus> statuses) {
  final running = <String>{};
  return statuses.expand((status) {
    var stopped = false;
    for (final task in status.tasks) {
      final id = task.sessionId;
      if (id == null || companionPhoneWindow(id) == null) continue;
      if (!task.stopped) {
        running.add(id);
      } else if (running.remove(id) && task.stopSource == 'USER') {
        stopped = true;
      }
    }
    return [if (stopped) null];
  });
}