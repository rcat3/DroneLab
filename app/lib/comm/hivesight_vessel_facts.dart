/// What the Vessel's phone says of its person to the view, for the {{variables}} in words (hivesight_vars.dart).
library;

import 'dart:convert';

import 'package:flutter/services.dart';

import '../toys/phone_estim.dart';
import 'comm_controller.dart';
import 'hivesight_vessel_toys.dart';
import 'rules.dart';

/// Tells the Vessel's view what the app knows of its person, for the variables: the name they gave their
/// identity, and their connected toys and how hard they're running. Nothing goes to the Guide. Toys are
/// left out when "Ignore toys" is on for HiveSight. [toys] is the view's own toy handling: the toy types that
/// a Guide (or the recording's author) could drive now come from it, so they say what the view will really do.
class VesselFacts {
  VesselFacts(this.comm, this._channel, this.toys) {
    comm.addListener(_report);
    comm.phoneToys.addListener(_report);
    _estimBox = comm.phoneEstim?..addListener(_report);
    _report();
  }

  final VesselToys? toys;
  PhoneEstim? _estimBox;
  final CommController comm;
  final MethodChannel _channel;
  String? _last;
  bool _disposed = false;

  void _report() {
    if (_disposed) return;
    final ignoreToysNow = comm.permissions.rules.rule(RuleClass.hiveSight).ignore & ignoreToys != 0;
    final toys = ignoreToysNow ? const <(String, int)>[] : _toys();
    final json = jsonEncode({
      'name': comm.server.username,
      'toys': [for (final t in toys) t.$1],
      'toy_level': toys.isEmpty ? -1 : toys.map((t) => t.$2).reduce((a, b) => a > b ? a : b),
      // what a Guide could use now: vibe toys and the E-stim box (1 or 0)
      'types': {'vibe': this.toys?.vibeCount ?? 0, 'estim': this.toys?.estimCount ?? 0},
    });
    if (json == _last) return;
    _last = json;
    _channel.invokeMethod<void>('vars', json).catchError((_) {});
  }

  /// The unit's toys, or with no unit the phone's own (the ones the app runs itself).
  List<(String, int)> _toys() {
    if (comm.myToys.isNotEmpty) return comm.myToys;
    return [
      for (final t in comm.phoneToys.connected)
        (
          t.model,
          t.outputs.fold<int>(0, (m, o) {
            final l = o.max > 0 ? o.level * 100 ~/ o.max : 0;
            return l > m ? l : m;
          }).clamp(0, 100),
        ),
    ];
  }

  void dispose() {
    _disposed = true;
    comm.removeListener(_report);
    comm.phoneToys.removeListener(_report);
    _estimBox?.removeListener(_report);
  }
}
