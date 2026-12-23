/// A recording opened with HiveSight from outside (the share panel, an email attachment, a file manager): Android
/// copies it to the cache and tells us here, and it goes into the recordings folder.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../comm/hivesight_recording.dart';
import '../main.dart' show messengerKey;

const _channel = MethodChannel('dronelab/incoming');

void _say(String t) => messengerKey.currentState?.showSnackBar(SnackBar(content: Text(t)));

Future<void> _take(String path) async {
  try {
    final r = await Recording.import(path);
    _say('Added "${r.title}" to your HiveSight recordings.');
  } on RecordingException catch (e) {
    _say("That isn't a recording this app can use: $e");
  } on FileSystemException catch (e) {
    _say("Couldn't copy it: ${e.osError?.message ?? e.message}");
  } finally {
    // The copy in the cache can be gigabytes
    try {
      await File(path).parent.delete(recursive: true);
    } catch (_) {}
  }
}

/// Starts taking recordings sent to the app, including one it was started with.
void listenForIncomingRecordings() {
  if (!Platform.isAndroid) return;
  _channel.setMethodCallHandler((call) async {
    if (call.method == 'file') await _take(call.arguments as String);
    if (call.method == 'problem') _say("Couldn't read that file: ${call.arguments}");
  });
  _channel.invokeMethod<void>('ready');
}
