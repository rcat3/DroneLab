import 'package:flutter_test/flutter_test.dart';

import 'package:dronelab/comm/channel_rules.dart';

const alice = '1a2b3c4d5e6f7a8b';
const bob = '9f8e7d6c5b4a3921';

void main() {
  group('parse', () {
    test('no description, or one with no marker, is open', () {
      expect(ChannelRules.parse(null).isOpen, true);
      expect(ChannelRules.parse('').isOpen, true);
      expect(ChannelRules.parse('<p>Welcome! Be nice.</p>').isOpen, true);
    });

    test('a marker that cannot be read, or a description still loading, takes no commands', () {
      final bad = ChannelRules.parse('DroneLab: commander nothex');
      expect(bad.unknown, true);
      expect(bad.isOpen, false);
      expect(bad.allows(alice), false);
      expect(ChannelRules.parse('DroneLab: commander $alice\nDroneLab: whatever').allows(alice), false);
      expect(ChannelRules.loading.allows(alice), false);
      expect(ChannelRules.loading.isOpen, false);
    });

    test('plain lines', () {
      final r = ChannelRules.parse('Welcome\nDroneLab: commander $alice Alice\nDroneLab: commander ${bob.toUpperCase()}');
      expect(r.commanders, [const Commander(alice, 'Alice'), const Commander(bob)]);
      expect(r.blocked, false);
    });

    test('html paragraphs, breaks and entities', () {
      final r = ChannelRules.parse(
          '<p>Hi</p><p>DroneLab: commander $alice A&amp;B</p><div>DroneLab: no channel commands<br/>x</div>');
      expect(r.blocked, true);
      expect(r.commanders, [const Commander(alice, 'A B')]);
    });

    test('lines run together by a server that drops markup still read', () {
      final r = ChannelRules.parse('DroneLab: commander $alice AliceDroneLab: commander $bob BobDroneLab: no channel commands');
      expect(r.commanders.map((c) => c.id), [alice, bob]);
      expect(r.blocked, true);
    });

    test('a person listed twice counts once', () {
      expect(ChannelRules.parse('DroneLab: commander $alice\nDroneLab: commander $alice').commanders.length, 1);
    });
  });

  group('decision', () {
    test('open: anyone', () => expect(ChannelRules.open.allows(alice), true));
    test('commanders listed: only they', () {
      final r = ChannelRules.parse('DroneLab: commander $alice');
      expect(r.allows(alice), true);
      expect(r.allows(bob), false);
    });
    test('blocked: nobody, and it wins over a list', () {
      final r = ChannelRules.parse('DroneLab: commander $alice\nDroneLab: no channel commands');
      expect(r.allows(alice), false);
      expect(r.allows(bob), false);
      expect(r.isCommander(alice), true);
      expect(ChannelRules.parse('DroneLab: no channel commands').allows(bob), false);
    });
  });

  group('applyTo', () {
    test('an empty description gets paragraphs, and reads back', () {
      const r = ChannelRules(blocked: true, commanders: [Commander(alice, 'Alice')]);
      final d = r.applyTo(null);
      expect(d, '<p>DroneLab: commander $alice Alice</p><p>DroneLab: no channel commands</p>');
      expect(ChannelRules.parse(d), r);
    });

    test('the rest of an html description stays, the old markers go', () {
      const old = '<p>Rules of the room</p><p>DroneLab: commander $alice Alice</p>';
      const r = ChannelRules(commanders: [Commander(bob, 'Bob')]);
      final d = r.applyTo(old);
      expect(d, '<p>Rules of the room</p><p>DroneLab: commander $bob Bob</p>');
      expect(ChannelRules.parse(d), r);
    });

    test('plain text stays plain', () {
      const r = ChannelRules(blocked: true);
      final d = r.applyTo('Rules of the room\nDroneLab: commander $alice');
      expect(d, 'Rules of the room\nDroneLab: no channel commands');
      expect(ChannelRules.parse(d), r);
    });

    test('open again removes every marker', () {
      expect(ChannelRules.open.applyTo('<p>Hi</p><p>DroneLab: no channel commands</p>'), '<p>Hi</p>');
      expect(ChannelRules.open.applyTo('Hi\nDroneLab: no channel commands\n'), 'Hi');
    });

    test('a name with markup is cleaned', () {
      const r = ChannelRules(commanders: [Commander(alice, '<b>Al</b>\nice')]);
      final d = r.applyTo(null);
      expect(d.contains('<b>'), false);
      expect(ChannelRules.parse(d).commanders.single.id, alice);
    });
  });
}
