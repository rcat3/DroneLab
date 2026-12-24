/// Programs the Linux app runs, and the packages they come in, so a missing
/// one is said in words, with the command to get it, rather than as an
/// error from the system. The same list is in linux/install-deps.sh: change
/// both together.
library;

import 'dart:io' show Platform, Process;

class LinuxTool {
  final String command;
  final String package;     // Debian's, Ubuntu's and Raspberry Pi OS's
  final String forWhat;
  const LinuxTool(this.command, this.package, this.forWhat);

  static const parecord = LinuxTool('parecord', 'pulseaudio-utils', "talking from the computer's microphone");
  static const nmcli = LinuxTool('nmcli', 'network-manager', "joining a unit's hotspot");
  static const ffmpeg = LinuxTool('ffmpeg', 'ffmpeg', 'video and sound in HiveSight');

  /// Whether the program's there. True away from Linux, where there's
  /// nothing to ask.
  Future<bool> present() async {
    if (!Platform.isLinux) return true;
    try {
      final r = await Process.run('which', [command]);
      return r.exitCode == 0;
    } catch (_) {
      return true;    // no `which` to ask: let the real error say
    }
  }

  /// What to tell someone it's missing, or null if it's there.
  Future<String?> missingNote() async => await present()
      ? null
      : "$forWhat needs $command, which isn't installed. Install it with: sudo apt install $package "
          '(or run linux/install-deps.sh from the app\'s folder)';
}
