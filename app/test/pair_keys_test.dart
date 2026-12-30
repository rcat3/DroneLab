// A nearby unit carrying our own key has no pair key: that's asked once, not over and over (the app hung).
import 'package:dronelab/comm/board_link.dart';
import 'package:dronelab/comm/board_protocol.dart';
import 'package:dronelab/comm/comm_controller.dart';
import 'package:dronelab/comm/identity.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(const MethodChannel('flutter_foreground_task/methods'), (_) async => false);

  test('a nearby unit with our own key does not loop', () async {
    final me = await Identity.fromSeed(Uint8List.fromList(List.generate(32, (i) => i)));
    final comm = CommController()..identity = me;
    comm.board
      ..state = BoardState.connected
      ..status = BoardStatus(commVersionTalkTo, BoardMode.pushToTalk, false, false, false);
    comm.nearby[1] = NearbyBoard(1, 'Me', -50, false, 0, '', '', me.publicKey);

    comm.sendPairs();
    // Never comes back if the key is asked for again from its own answer
    await Future<void>.delayed(const Duration(milliseconds: 200));
  });
}
