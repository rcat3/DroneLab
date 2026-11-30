/// What the Vessel's phone says of its person to the view, for the {{variables}} in words (hivesight_vars.dart).
library;

import 'dart:convert';

import 'package:flutter/services.dart';

import 'comm_controller.dart';
import 'rules.dart';

/// Tells the Vessel's view what the app knows of its person, for the variables: the name they gave their
/// identity, and their connected toys and how hard they're running. Nothing goes to the Guide. Toys are
/// left out when "Ignore toys" is on for HiveSight.
class VesselFacts {
  VesselFacts(this.comm, this._channel) {
    comm.addListener(_report);
    _report();
  }

  final CommController comm;
  final MethodChannel _channel;
  String? _last;
  bool _disposed = false;

  void _report() {
    if (_disposed) return;
    final ignoreToysNow = comm.permissions.rules.rule(RuleClass.hiveSight).ignore & ignoreToys != 0;
    final toys = ignoreToysNow ? const <(String, int)>[] : comm.myToys;
    final json = jsonEncode({
      'name': comm.server.username,
      'toys': [for (final t in toys) t.$1],
      'toy_level': toys.isEmpty ? -1 : toys.map((t) => t.$2).reduce((a, b) => a > b ? a : b),
    });
    if (json == _last) return;
    _last = json;
    _channel.invokeMethod<void>('vars', json).catchError((_) {});
  }

  void dispose() {
    _disposed = true;
    comm.removeListener(_report);
  }
}
