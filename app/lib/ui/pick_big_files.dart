import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';

/// The files the user picks, as paths to read them from; empty if none. On Android the system's file
/// picker hands each over as a copy in the cache, made in pieces (the file_selector plugin holds a whole
/// file in memory, so recordings and videos of a few hundred MB crash it); the copies are the caller's to
/// delete when it has done with them. Elsewhere [groups] filter the dialog. Throws a [PlatformException]
/// if a file can't be read.
Future<List<String>> pickBigFiles({bool multiple = false, List<XTypeGroup> groups = const [], String? initialDirectory}) async {
  if (Platform.isAndroid) {
    final r = await const MethodChannel('dronelab/pick').invokeListMethod<String>('files', {'multiple': multiple});
    return r ?? const [];
  }
  if (!multiple) {
    final f = await openFile(acceptedTypeGroups: groups, initialDirectory: initialDirectory);
    return [if (f != null) f.path];
  }
  final f = await openFiles(acceptedTypeGroups: groups, initialDirectory: initialDirectory);
  return [for (final x in f) x.path];
}
