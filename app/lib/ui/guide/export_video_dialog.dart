/// "Export as video…" for a recording in the manager: what to make (both eyes for 3D, or one), where to put it,
/// and a box with progress and a Cancel while it's made.
library;

import 'dart:io';

import 'package:file_selector/file_selector.dart' show XTypeGroup;
import '../windows_file_dialog.dart';
import 'package:flutter/material.dart';

import '../../comm/hivesight_export.dart';
import '../../comm/hivesight_recording.dart';
import '../theme.dart';
import 'progress_dialog.dart';

const _layouts = <String, String>{
  'sbs': 'Side by side (wide, the best quality)',
  'hsbs': 'Side by side, squeezed (half width, the size of one eye)',
  'tb': 'Top and bottom (tall)',
  'htb': 'Top and bottom, squeezed (half height)',
};

/// Asks what to make and where, makes it, and tells [say] how it went.
Future<void> exportRecordingVideo(
  BuildContext context,
  Recording r,
  String recordingPath,
  void Function(String) say,
) async {
  var eye = 'both';
  var layout = 'sbs';
  var size = 720;
  var fps = 30;
  var fill = true;
  var sphere = false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (d) => StatefulBuilder(
      builder: (d, setState) {
        final both = eye == 'both';
        return AlertDialog(
          title: Text('Export "${r.title}" as a video'),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Makes an MP4 to share, on YouTube for one. It plays the recording as it is drawn here, without toys, '
                    'the light pulse, or some word movements, so it shows what an experience is like rather than being it.',
                    style: TextStyle(color: Kc.muted),
                  ),
                  const SizedBox(height: 8),
                  RadioGroup<String>(
                    groupValue: eye,
                    onChanged: (v) => setState(() => eye = v ?? eye),
                    child: const Column(
                      children: [
                        RadioListTile<String>(
                          value: 'both',
                          title: Text('Both eyes (3D)'),
                          subtitle: Text(
                            'A stereo video, marked so YouTube and 3D players offer it in 3D.',
                          ),
                        ),
                        RadioListTile<String>(
                          value: 'left',
                          title: Text('Left eye only'),
                        ),
                        RadioListTile<String>(
                          value: 'right',
                          title: Text('Right eye only'),
                        ),
                      ],
                    ),
                  ),
                  CheckboxListTile(
                    value: sphere,
                    onChanged: (v) => setState(() {
                      sphere = v ?? sphere;
                      size = sphere ? 1440 : 720;
                      if (sphere && layout.startsWith('h')) layout = layout == 'hsbs' ? 'sbs' : 'tb';
                    }),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: const Text('A 360° video'),
                    subtitle: const Text(
                      'A whole sphere you can look round (YouTube VR, headsets): 360 pictures fill it as they are, '
                      'and flat pictures and words sit in front of you, where you start.',
                    ),
                  ),
                  const SizedBox(height: 4),
                  DropdownButtonFormField<String>(
                    key: ValueKey('layout$sphere'),
                    initialValue: layout,
                    decoration: InputDecoration(
                      labelText: 'Layout',
                      helperText: both ? null : 'Only for both eyes',
                    ),
                    items: [
                      for (final e in _layouts.entries)
                        if (!sphere || !e.key.startsWith('h'))
                          DropdownMenuItem(value: e.key, child: Text(e.value)),
                    ],
                    onChanged: both
                        ? (v) => setState(() => layout = v ?? layout)
                        : null,
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<int>(
                          key: ValueKey('size$sphere'),
                          initialValue: size,
                          decoration: const InputDecoration(
                            labelText: 'Size (each eye)',
                          ),
                          items: sphere
                              ? const [
                                  DropdownMenuItem(value: 960, child: Text('1920 × 960')),
                                  DropdownMenuItem(value: 1440, child: Text('2880 × 1440')),
                                  DropdownMenuItem(value: 1920, child: Text('3840 × 1920')),
                                ]
                              : const [
                                  DropdownMenuItem(value: 540, child: Text('960 × 540')),
                                  DropdownMenuItem(value: 720, child: Text('1280 × 720')),
                                  DropdownMenuItem(value: 1080, child: Text('1920 × 1080')),
                                ],
                          onChanged: (v) => setState(() => size = v ?? size),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: DropdownButtonFormField<int>(
                          initialValue: fps,
                          decoration: const InputDecoration(
                            labelText: 'Frames per second',
                          ),
                          items: const [
                            DropdownMenuItem(value: 24, child: Text('24')),
                            DropdownMenuItem(value: 30, child: Text('30')),
                          ],
                          onChanged: (v) => setState(() => fps = v ?? fps),
                        ),
                      ),
                    ],
                  ),
                  CheckboxListTile(
                    value: fill,
                    onChanged: (v) => setState(() => fill = v ?? fill),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: const Text('Fill the frame with the picture'),
                    subtitle: const Text(
                      'Off shows the whole view the Vessel has, with black around the picture.',
                    ),
                  ),
                  const Text(
                    'It takes a few minutes for a long recording, and longer for both eyes.',
                    style: TextStyle(color: Kc.muted),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(d, true),
              child: const Text('Choose where to save…'),
            ),
          ],
        );
      },
    ),
  );
  if (ok != true || !context.mounted) return;
  final safe = r.title
      .trim()
      .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_')
      .replaceAll(RegExp(r'\s+'), ' ');
  final suffix = '${sphere ? ' (360)' : ''}${eye == 'both' ? ' (3D)' : ''}';
  final where = await saveLocationSafe(
    suggestedName: '${safe.isEmpty ? 'HiveSight' : safe}$suffix.mp4',
    directory: File(recordingPath).parent.path,
    groups: const [
      XTypeGroup(label: 'MP4 video', extensions: ['mp4']),
    ],
    confirmButtonText: 'Export',
  );
  if (where == null || !context.mounted) return;
  final out = where.toLowerCase().endsWith('.mp4')
      ? where
      : '$where.mp4';
  final job = VideoExport();
  try {
    final bytes = await runWithProgress(
      context,
      'Making the video',
      (report) => exportVideo(
        recordingPath: recordingPath,
        out: out,
        options: VideoExportOptions(
          eye: eye,
          layout: layout,
          width: sphere ? size * 2 : size * 16 ~/ 9,
          height: size,
          fps: fps,
          frame: fill ? 'picture' : 'vessel',
          projection: sphere ? 'equirect' : 'flat',
        ),
        job: job,
        progress: report,
      ),
      onCancel: job.cancel,
    );
    final mb = bytes / (1 << 20);
    say(
      'Saved ${out.split('/').last} (${mb < 10 ? mb.toStringAsFixed(1) : mb.round()} MB)',
    );
  } on RecordingException catch (e) {
    say(job.cancelled ? 'Stopped, nothing saved.' : '$e');
  } on ProcessException catch (e) {
    say("Couldn't start the helper: ${e.message}");
  }
}
