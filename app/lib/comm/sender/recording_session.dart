/// The sender's side of making a recording: starts and stops the [Recorder], keeps the Guide's voice in an Opus file,
/// and, once stopped, checks (hashes) and trims the files the timeline points at and gives the Guide page the
/// timeline to name and sign; then writes the signed recording as a stored zip (hivesight_sender.py's
/// _finish_recording and write_recording_file).
///
/// Nothing is copied or re-encoded while recording: pictures, films and music are named by where they lie and are
/// streamed into the zip when it is saved. Only the voice is a new file (one ffmpeg, Opus). The heavy work (hashing,
/// cutting videos, writing) goes through the app's existing editors' code, which does it off the main isolate or in
/// ffmpeg, so the 30 Hz picture clock isn't held up.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../hivesight_recording_writer.dart';
import '../hivesight_trim.dart';
import 'clip_writer.dart';
import 'recorder.dart';
import 'voice_recorder.dart';

class RecordingSession {
  RecordingSession({
    required this.state,
    required this.wordCues,
    required this.ffmpeg,
    required this.broadcast,
    required this.log,
  }) : recorder = Recorder(state, wordCues);

  final Map<String, dynamic> state;
  final Map<int, Map<String, dynamic>> wordCues;
  final String Function() ffmpeg;

  /// To the Guide page(s).
  final void Function(Map<String, dynamic> msg) broadcast;
  final void Function(String line) log;
  final Recorder recorder;

  Directory? _dir;
  VoiceRecorder? _voice;
  bool _voiceNoted = false;
  bool _busy = false; // stopped and being got ready: a new one waits

  /// The recording just stopped, till it's saved (or another is made).
  _Kept? _kept;

  bool get busy => _busy;

  /// The camera's clips (and the test pattern's) in this recording.
  final List<ClipWriter> _clips = [];
  bool _starting = false;

  /// A clip for the camera or test pattern that's about to go on air (or already is); null if no recording is on.
  ClipWriter? newClip() {
    final d = _dir;
    if (d == null || _busy || (!recorder.on && !_starting)) return null;
    final c = ClipWriter(ffmpeg(), '${d.path}${Platform.pathSeparator}camera-${_clips.length + 1}.mp4', log: log);
    _clips.add(c);
    return c;
  }

  /// [onAirNow] says what's on air once the folder is there (a clip of the camera needs it), if it has more than [onAir].
  Future<void> start({
    Map<String, dynamic>? onAir,
    Map<String, dynamic>? Function()? onAirNow,
    Map<String, dynamic>? music,
    bool videoPaused = false,
  }) async {
    if (recorder.on || _busy) return;
    await _dropKept();
    _dir = await Directory.systemTemp.createTemp('hivesight-rec-');
    _clips.clear();
    _starting = true;
    onAir = onAirNow?.call() ?? onAir;
    _starting = false;
    _voice = VoiceRecorder(ffmpeg(), '${_dir!.path}${Platform.pathSeparator}voice.opus');
    _voiceNoted = false;
    recorder.start(onAir: onAir, music: music, videoPaused: videoPaused);
  }

  /// A block of the voice as it goes to the Vessels.
  void onVoice(Float32List block) {
    final v = _voice;
    if (v == null) return;
    v.push(block);
    if (!_voiceNoted) {
      _voiceNoted = true;
      recorder.voice(v.path);
    }
  }

  void _prep(String text, [double? fraction]) =>
      broadcast({'type': 'recording_prep', 'text': text, 'done': ((fraction ?? 0) * 1000).round(), 'of': fraction == null ? 0 : 1000});

  /// Stops recording, if it is, and gives the timeline to the Guide page to name and keep.
  Future<void> finish() async {
    if (!recorder.on || _busy) return;
    _busy = true;
    try {
      final timeline = recorder.stop();
      _prep('Finishing the recording');
      final v = _voice;
      _voice = null;
      if (v != null) await v.finish();
      // The camera's clips are finished, so they can be kept
      final clips = _clips.toList();
      _clips.clear();
      await Future.wait(clips.map((c) => c.finish()));
      // The files it points at: their sizes and hashes go in the manifest, which the Guide page signs
      final files = <EditedMedia>[];
      final names = recorder.media.entries.toList();
      for (var i = 0; i < names.length; i++) {
        final e = names[i];
        _prep('Checking the files', i / names.length);
        try {
          files.add(await EditedMedia.fromFile(e.key, e.value, onProgress: (d) => _prep('Checking the files', (i + d) / names.length)));
        } on FileSystemException catch (err) {
          // a file that has gone: the recording can't be kept whole
          log('recording: ${e.value}: ${err.message}');
          broadcast({'type': 'notice', 'text': "A file the recording uses has gone: ${e.value.split(RegExp(r'[\\/]')).last}"});
          _dropEventsFor(timeline, e.key);
        }
      }
      final text = jsonEncode(timeline);
      final kept = _Kept(timeline, text, files);
      _kept = kept;
      TrimOutcome? cut;
      try {
        cut = await trimVideos(
          timelineText: text,
          files: files,
          progress: (t, f) => _prep(t, f),
        );
      } catch (e) {
        log('recording: trimming failed: $e'); // a tool that misbehaves mustn't lose the recording
      }
      kept.trimmed = cut;
      broadcast({
        'type': 'recorded',
        'timeline': timeline,
        'scripted': recorder.scripted,
        'media': _info(files),
        if (cut != null) 'trimmed': {'timeline': jsonDecode(cut.timeline), 'media': _info(cut.files)},
      });
    } finally {
      _busy = false;
    }
  }

  static Map<String, dynamic> _info(List<EditedMedia> files) => {
    for (final f in files) f.name: {'size': f.size, 'sha256': f.sha256},
  };

  /// The events that name a file that's gone are taken out, so the recording still plays.
  static void _dropEventsFor(Map<String, dynamic> timeline, String name) {
    (timeline['events'] as List).removeWhere((e) {
      if (e is! Map) return false;
      return e['file'] == name || (e['source'] is Map && (e['source'] as Map)['file'] == name);
    });
  }

  /// Writes the recording just stopped: the Guide page has made and signed its manifest.
  Future<void> save(Map<String, dynamic> m) async {
    var error = '';
    final path = '${m['path']}';
    try {
      final kept = _kept;
      if (kept == null) throw const FormatException("there's no recording to save");
      final use = m['trim'] == true && kept.trimmed != null ? kept.trimmed!.files : kept.files;
      final manifest = base64Decode('${m['manifest']}');
      final declared = ((jsonDecode(utf8.decode(manifest)) as Map)['files'] as Map).keys.toSet();
      if (declared.length != use.length + 1 || !declared.containsAll({'timeline.json', ...use.map((f) => f.name)})) {
        throw const FormatException("the manifest doesn't match the recording's files");
      }
      // The timeline the page signed is the one written (it's the page's text, as the Python sender writes it)
      await writeStoredZip(
        path,
        {
          'manifest.json': manifest,
          'manifest.sig': Uint8List.fromList(utf8.encode('${m['sig']}')),
          'timeline.json': Uint8List.fromList(utf8.encode('${m['timeline']}')),
        },
        [for (final f in use) ZipSource(f.name, f.path, f.offset, f.size, f.crc32)],
        progress: (d, of) => _prep('Writing the recording', of == 0 ? null : d / of),
      );
    } on FormatException catch (e) {
      error = e.message;
    } on FileSystemException catch (e) {
      error = e.message.isEmpty ? '$e' : e.message;
    } catch (e) {
      error = '$e';
    }
    if (error.isNotEmpty) log('saving the recording failed: $error');
    broadcast({'type': 'record_saved', 'path': path, 'error': error});
  }

  Future<void> _dropKept() async {
    final k = _kept;
    _kept = null;
    await k?.trimmed?.dispose();
    final d = _dir;
    _dir = null;
    if (d != null) {
      try {
        await d.delete(recursive: true);
      } catch (_) {}
    }
  }

  /// The sender is closing: nothing is left in the temporary folders.
  Future<void> dispose() async {
    if (recorder.on) recorder.stop();
    await _voice?.finish();
    _voice = null;
    await Future.wait(_clips.map((c) => c.finish()));
    _clips.clear();
    await _dropKept();
  }
}

class _Kept {
  _Kept(this.timeline, this.text, this.files);
  final Map<String, dynamic> timeline;
  final String text;
  final List<EditedMedia> files;
  TrimOutcome? trimmed;
}
