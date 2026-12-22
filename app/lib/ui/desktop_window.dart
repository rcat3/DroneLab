/// The desktop window's size, for the pages that want room (the HiveSight Guide). Linux and Windows (the
/// runners answer on dronelab/window); anywhere else, or if the runner doesn't, nothing happens.
library;

import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';

class DesktopWindow {
  static const _channel = MethodChannel('dronelab/window');

  /// The window's size now, the room the screen has for it, and whether it's maximized (null: not known).
  static Future<({Size size, Size room, bool maximized})?> info() async {
    if (!Platform.isLinux && !Platform.isWindows) return null;
    try {
      final m = await _channel.invokeMapMethod<String, Object?>('info');
      if (m == null) return null;
      return (
        size: Size((m['width'] as int).toDouble(), (m['height'] as int).toDouble()),
        room: Size((m['roomWidth'] as int).toDouble(), (m['roomHeight'] as int).toDouble()),
        maximized: m['maximized'] == true,
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<void> resize(Size size) async {
    if (!Platform.isLinux && !Platform.isWindows) return;
    try {
      await _channel.invokeMethod<void>('resize', {'width': size.width.round(), 'height': size.height.round()});
    } on MissingPluginException {
      // no runner support: leave it
    } on PlatformException {
      // leave it
    }
  }

  /// Makes the window at least [want] big, as far as the screen allows. Returns the size it had if it was
  /// changed, to hand back to [resize] later, or null if it was big enough already (or can't be changed).
  static Future<Size?> grow(Size want) async {
    final i = await info();
    if (i == null || i.maximized) return null;
    // Leave a margin for the window's frame and any panel
    final room = Size(math.max(0, i.room.width - 40), math.max(0, i.room.height - 80));
    final to = Size(math.min(want.width, room.width), math.min(want.height, room.height));
    final width = math.max(i.size.width, to.width), height = math.max(i.size.height, to.height);
    if (width <= i.size.width && height <= i.size.height) return null;
    await resize(Size(width, height));
    return i.size;
  }
}
