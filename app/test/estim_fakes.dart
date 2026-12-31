import 'dart:typed_data';

import 'package:dronelab/toys/coyote_driver.dart';
import 'package:dronelab/toys/phone_estim.dart';

/// A pretend Coyote and radio for the e-stim tests: it keeps its soft limits and strengths as the bench found
/// them (a set above the limit puts the channel at 0), and answers numbered changes with a B1.
class FakeBox implements CoyoteLink {
  int limitA = 200, limitB = 200, a = 0, b = 0;
  final writes = <Uint8List>[];
  void Function(Uint8List)? notify;
  @override
  bool write(Uint8List d) {
    writes.add(d);
    if (d[0] == 0xBF) {
      limitA = d[1];
      limitB = d[2];
    } else if (d[0] == 0xB0) {
      final seq = d[1] >> 4, ma = (d[1] >> 2) & 3, mb = d[1] & 3;
      int ap(int mode, int cur, int v, int limit) => mode == 3 ? (v > limit ? 0 : v) : cur;
      a = ap(ma, a, d[2], limitA);
      b = ap(mb, b, d[3], limitB);
      if (seq != 0) notify?.call(Uint8List.fromList([0xB1, seq, a, b]));
    }
    return true;
  }
}

class FakeRadio implements EstimRadio {
  final box = FakeBox();
  void Function(String)? found;
  void Function()? dropped;
  bool failConnect = false;
  int? level = 80;

  @override
  Future<int?> battery(String id) async => level;

  /// Boxes in range (the first is the usual one).
  List<String> inRange = ['C2:00:00:00:00:01'];
  final connected = <String>[];
  @override
  Future<void> scan(void Function(String id) onFound, {bool ask = true, String? also}) async {
    found = onFound;
    for (final id in inRange) {
      Future<void>.delayed(const Duration(milliseconds: 5), () => onFound(id));
    }
  }

  @override
  Future<void> stopScan() async {}
  @override
  Future<CoyoteLink> connect(String id, void Function(Uint8List) onData, void Function() onDropped) async {
    connected.add(id);
    if (failConnect) throw StateError("Couldn't connect to it");
    box.notify = onData;
    dropped = onDropped;
    return box;
  }

  @override
  Future<void> disconnect(String id) async {}
}

