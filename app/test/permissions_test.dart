import 'package:dronelab/comm/board_link.dart';
import 'package:dronelab/comm/capabilities.dart';
import 'package:dronelab/comm/permissions.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final key = List<int>.generate(32, (i) => i);
  final hex = key.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  // Rules are the phone's: set them here, as the Permissions tabs do.
  void setRules(Permissions p, {int toys = 1, int term = 1, int ignore = 0, bool allowed = false}) {
    p.rules.rule(Capabilities.vibe)
      ..policy = Policy.of(toys)
      ..ignore = ignore;
    p.rules.rule(Capabilities.display).policy = Policy.of(term);
    final person = p.rules.note(hex, 'Ann');
    allowed ? person.allowed.add(Capabilities.display) : person.allowed.remove(Capabilities.display);
    p.rulesChanged();
  }

  Permissions make({int toys = 1, int term = 1, int ignore = 0, bool allowed = false}) {
    final p = Permissions(BoardLink());
    setRules(p, toys: toys, term: term, ignore: ignore, allowed: allowed);
    return p;
  }

  test('a refused command on Ask is a request, once, gathering what it asks for', () {
    final p = make();
    var told = 0;
    p.onNew = (_) => told++;
    p.refused(Capabilities.display, key, 'Ann', 'k:1', channel: false, what: 'hi');
    p.refused(Capabilities.display, key, 'Ann', 'k:1', channel: false, what: 'hi again');
    p.refused(Capabilities.vibe, key, 'Ann', 'k:1', channel: false, what: 'vibrate 3');
    expect(p.requests.length, 1);
    expect(p.requests.first.caps, {Capabilities.display, Capabilities.vibe});
    expect(told, 2);
  });

  test('no request for Off, Anyone, what is ignored, or someone allowed', () {
    final p = make(toys: 0, ignore: ignoreChannel);
    p.refused(Capabilities.vibe, key, 'Ann', 'k:1', channel: false, what: '');
    expect(p.requests, isEmpty);
    setRules(p, toys: 1, ignore: ignoreChannel);
    p.refused(Capabilities.vibe, key, 'Ann', 'k:1', channel: true, what: '');
    expect(p.requests, isEmpty);
    setRules(p, allowed: true);
    p.refused(Capabilities.display, key, 'Ann', 'k:1', channel: false, what: '');
    expect(p.requests, isEmpty);
  });

  test('declined, it does not ask again for that; allowed, the request goes', () {
    final p = make();
    p.refused(Capabilities.display, key, 'Ann', 'k:1', channel: false, what: '');
    p.decline(p.requests.first);
    p.refused(Capabilities.display, key, 'Ann', 'k:1', channel: false, what: '');
    expect(p.requests, isEmpty);
    expect(p.declined.length, 1);
    p.refused(Capabilities.vibe, key, 'Ann', 'k:1', channel: false, what: '');
    expect(p.requests.length, 1);
    p.grant(hex, 'Ann', {Capabilities.vibe});
    expect(p.requests, isEmpty);
  });

  test('the log says how each command came and what came of it', () {
    final p = make(toys: 0);
    p.heard(Capabilities.display, key, 'Ann', 'k:1',
        done: false, muted: false, direct: true, scope: 2, what: 'put “hi” on your display');
    p.heard(Capabilities.vibe, key, 'Ann', 'k:1',
        done: false, muted: false, direct: false, scope: 1, what: 'set your toys on V1 to 4');
    p.heard(Capabilities.vibe, key, 'Ann', 'k:1', done: true, muted: false, direct: false, scope: 0, what: 'x');
    expect(p.commandLog.map((e) => (e.via, e.scope, e.outcome)), [
      ('Cloud', 'To everyone', 'Done'),
      ('Cloud', 'To the channel', 'Not done: Vibe is off'),
      ('Direct', 'To you only', 'Not done: they asked for permission'),
    ]);
    p.decline(p.requests.first);
    expect(p.commandLog.first.outcome, "You declined Ann's request for Display");
  });

  test('a request is in the conversation its latest command came by, and follows a new id', () {
    final p = make();
    p.refused(Capabilities.vibe, key, 'Ann', 'k:1', channel: false, what: '', conversation: 'server:Lab');
    expect(p.requestsIn('server:Lab').length, 1);
    p.refused(Capabilities.vibe, key, 'Ann', 'k:1', channel: false, what: '', conversation: 'person:k:1');
    expect(p.requestsIn('server:Lab'), isEmpty);
    p.renameWho('k:1', 'k:2');
    expect(p.requestsIn('person:k:2').length, 1);
    expect(PermissionRequest.fromJson(p.requests.first.toJson()).shownIn, 'person:k:2');
    p.decline(p.requests.first);
    expect(p.requestsIn('person:k:2'), isEmpty);
  });
}
