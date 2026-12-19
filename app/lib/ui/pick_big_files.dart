import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';

import 'windows_file_dialog.dart';

/// The files the user picks, as paths to read them from; empty if none. On Android the system's file
/// picker hands each over as a copy in the cache, made in pieces (the file_selector plugin holds a whole
/// file in memory, so recordings and videos of a few hundred MB crash it); the copies are the caller's to
/// delete when it has done with them. On Windows the dialog is the system's, run in a PowerShell of its own (windows_file_dialog.dart). Elsewhere [groups] filter the dialog. Throws a [PlatformException]
/// if a file can't be read.
///
/// On Android [onCopy] hears how far the copy of each file has got (its name, bytes copied, and its size, or -1
/// if the system doesn't say), from the moment the file is chosen.
Future<List<String>> pickBigFiles({
  bool multiple = false,
  List<XTypeGroup> groups = const [],
  String? initialDirectory,
  void Function(String name, int done, int total)? onCopy,
}) async {
  if (Platform.isAndroid) {
    const channel = MethodChannel('dronelab/pick');
    channel.setMethodCallHandler((call) async {
      if (call.method == 'progress' && onCopy != null) {
        final a = call.arguments as Map;
        onCopy(a['name'] as String, (a['done'] as num).toInt(), (a['total'] as num).toInt());
      }
    });
    try {
      final r = await channel.invokeListMethod<String>('files', {'multiple': multiple});
      return r ?? const [];
    } finally {
      channel.setMethodCallHandler(null);
    }
  }
  if (Platform.isWindows) return windowsPickFiles(multiple: multiple, groups: groups);
  if (!multiple) {
    final f = await openFile(acceptedTypeGroups: groups, initialDirectory: initialDirectory);
    return [if (f != null) f.path];
  }
  final f = await openFiles(acceptedTypeGroups: groups, initialDirectory: initialDirectory);
  return [for (final x in f) x.path];
}
