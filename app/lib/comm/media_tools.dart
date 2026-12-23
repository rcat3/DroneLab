/// Where ffmpeg and ffprobe are. The Windows zip carries them in an `ffmpeg` folder beside the app (a GPL build, with
/// its license: see app/windows/README.md); elsewhere, and if that folder is missing, the system's own are used.
library;

import 'dart:io';

/// The command to run for [tool] (`ffmpeg` or `ffprobe`): the bundled one if there is one, else the bare name,
/// for the PATH to find.
String mediaTool(String tool) {
  final bundled = _bundled(tool);
  return bundled ?? tool;
}

String? _bundled(String tool) {
  if (!Platform.isWindows) return null;
  final f = File('${File(Platform.resolvedExecutable).parent.path}\\ffmpeg\\$tool.exe');
  return f.existsSync() ? f.path : null;
}
