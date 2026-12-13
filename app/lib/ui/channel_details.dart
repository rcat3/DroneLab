import 'package:flutter/material.dart';

import '../comm/channel_rules.dart';
import '../comm/capabilities.dart';
import '../comm/comm_controller.dart';
import '../comm/identity.dart';
import '../comm/conversations.dart';
import 'call_ui.dart';
import 'capabilities_ui.dart';
import 'people.dart';
import 'person_sheet.dart';
import 'theme.dart';
import 'widgets.dart';

/// Who a channel's conversation reaches just now, but us: those in our
/// server channel, the units heard on our direct channel, or for Broadcast,
/// both. Empty while we're not on it.
List<Person> conversationPeople(CommController comm, Conversation c) {
  if (!comm.isOnline(c)) return const [];
  final m = comm.mumble;
  bool inChannel(Person p) => m != null && p.user != null && p.user!.channel == m.myChannel;
  final out = peopleOnce(comm).where((p) => switch (c.kind) {
        ConversationKind.server => inChannel(p),
        ConversationKind.direct => p.board != null,
        ConversationKind.everyone => inChannel(p) || p.board != null,
        ConversationKind.person => false,
      });
  return out.toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
}

/// How many a conversation reaches, by its name at the top: tap for the
/// channel's details.
class PeopleCount extends StatelessWidget {
  final CommController comm;
  final Conversation c;
  const PeopleCount({super.key, required this.comm, required this.c});

  @override
  Widget build(BuildContext context) {
    // Us too, as the channel lists count
    final n = comm.isOnline(c) ? conversationPeople(comm, c).length + 1 : 0;
    return Semantics(
      button: true,
      label: '$n here, you with them: the channel\'s details',
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => showChannelDetails(context, comm, c),
        child: Container(
          margin: const EdgeInsets.only(left: 8),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
              border: Border.all(color: Kc.pink.withValues(alpha: 0.4)), borderRadius: BorderRadius.circular(12)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.people_outline, size: 16, color: Kc.pink),
            const SizedBox(width: 3),
            Text('$n', style: Kc.term(14, color: Kc.pink)),
          ]),
        ),
      ),
    );
  }
}

void showChannelDetails(BuildContext context, CommController comm, Conversation c) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => ChannelDetailsPage(comm: comm, conversationKey: c.key)));

/// A channel's details: what it is and how it's reached, and who's in it,
/// each to tap for their card.
class ChannelDetailsPage extends StatelessWidget {
  final CommController comm;
  final String conversationKey;
  const ChannelDetailsPage({super.key, required this.comm, required this.conversationKey});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([comm, comm.conversations]),
      builder: (context, _) {
        final c = comm.conversations.all[conversationKey];
        if (c == null) return const Scaffold(body: Center(child: Text('Deleted')));
        final online = comm.isOnline(c);
        final people = conversationPeople(comm, c);
        final m = comm.mumble;
        final d = comm.boardSettings?.direct;
        final g = comm.invitableGroup;
        final texts = c.entries.where((e) => e.kind == ConversationEntry.text).length;
        final first = c.entries.isEmpty ? null : c.entries.first.time;
        return Scaffold(
          appBar: AppBar(title: const Text('Details')),
          body: ListView(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 24 + MediaQuery.paddingOf(context).bottom),
            children: [
              const SectionHeader('Channel'),
              Panel(children: [
                Fact('Name', c.title),
                Fact('Type', switch (c.kind) {
                  ConversationKind.server => 'Cloud server',
                  ConversationKind.direct => 'Direct, board to board',
                  ConversationKind.everyone => 'Broadcast: server channel and direct',
                  ConversationKind.person => 'One person',
                }),
                if (!online) const Fact('Status', 'Not on it just now', color: Kc.softRed),
                // The server's: where, how the voice goes, who we are there
                if (online && c.kind == ConversationKind.server && m != null) ...[
                  Fact('Server', '${m.host}:${comm.server.port}'),
                  Fact('Path', m.channelPath(m.myChannel)),
                  Fact('Voice', m.udpActive ? 'UDP, encrypted' : 'TCP tunnel, encrypted'),
                  Fact('You are', comm.server.username),
                ],
                // Direct's: the radio, who can hear it, who we are on it
                if (online && c.kind == ConversationKind.direct && d != null) ...[
                  Fact('Frequency', '${d.channel}'),
                  Fact('Long Range', d.longRange ? 'On' : 'Off'),
                  Fact('Access', d.keyed ? 'Passphrase: encrypted' : 'Open: anyone nearby can hear it'),
                  if (d.keyed) Fact('Channel id', d.id),
                  if (d.keyed && g != null) Fact('Kept here', g.mine ? 'Made on this phone' : 'Joined'),
                  Fact('You are', d.name),
                ],
                if (c.kind == ConversationKind.everyone)
                  const Fact('Reaches', 'Your server channel, and every unit heard nearby'),
                Fact('Messages', texts == 0 ? 'None yet' : '$texts${first == null ? '' : ' since ${_date(first)}'}'),
              ]),
              if (online && c.kind == ConversationKind.server && m != null) ...[
                const SectionHeader('Commands to this channel'),
                _RulesPanel(comm: comm, people: people),
              ],
              if (online) ...[
                const SectionHeader('Offering control'),
                _OfferCounts(comm: comm, people: people, you: online),
              ],
              if (online && c.kind == ConversationKind.direct && g != null) ...[
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () => pickInvitee(context, comm, g),
                  icon: const Icon(Icons.person_add_alt, size: 18),
                  label: Text('Invite someone to ${g.name}'),
                ),
              ],
              SectionHeader('People · ${people.length + (online ? 1 : 0)}'),
              Panel(children: [
                if (online)
                  PanelRow(
                    leading: DroneAvatar(picture: comm.avatar, size: 40),
                    title: 'You',
                    subtitle: c.kind == ConversationKind.direct ? d?.name : comm.server.username,
                    trailing: [_OfferIcons(comm.myCaps)],
                  ),
                for (final p in people)
                  PanelRow(
                    leading: DroneAvatar(picture: p.picture, size: 40, talking: p.talking && !p.mutedByMe),
                    title: p.name,
                    subtitle: p.mutedByMe
                        ? 'Muted by you'
                        : p.talking
                            ? 'TALKING'
                            : [if (p.onServer) 'Server', if (p.board != null) 'Direct'].join(' · '),
                    trailing: [
                      _OfferIcons(comm.capabilitiesOf(user: p.user, board: p.board)),
                      const Icon(Icons.chevron_right, color: Kc.muted),
                    ],
                    onTap: () => showPerson(context, comm, id: p.id),
                  ),
                if (!online) const PanelRow(title: 'Not on this channel just now'),
              ]),
            ],
          ),
        );
      },
    );
  }

  static String _date(DateTime t) {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${t.day} ${months[t.month - 1]} ${t.year}';
  }
}

/// A name and its value, in a panel.
class Fact extends StatelessWidget {
  final String name;
  final String value;
  final Color? color;
  final Widget? trailing;     // after the value: an (i) for more, say
  const Fact(this.name, this.value, {super.key, this.color, this.trailing});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Row(children: [
          Text(name, style: const TextStyle(color: Kc.muted)),
          const SizedBox(width: 16),
          Expanded(child: SelectableText(value, textAlign: TextAlign.end, style: Kc.term(15, color: color ?? Kc.text))),
          ?trailing,
        ]),
      );
}

/// What a person offers others to control, as the icons of the kinds (nothing for none, or if they haven't said).
class _OfferIcons extends StatelessWidget {
  final Capabilities? caps;
  const _OfferIcons(this.caps);

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        for (final k in controlKinds)
          if (caps != null && caps!.has(k.id))
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: Icon(k.icon, size: 18, color: Kc.pink, semanticLabel: 'Offers ${k.name}'),
            ),
        const SizedBox(width: 6),
      ]);
}

/// How many of the people here offer each kind of control: an icon and a number for each.
class _OfferCounts extends StatelessWidget {
  final CommController comm;
  final List<Person> people;

  /// Whether we're on the channel, and count too.
  final bool you;
  const _OfferCounts({required this.comm, required this.people, required this.you});

  @override
  Widget build(BuildContext context) {
    final all = [for (final p in people) comm.capabilitiesOf(user: p.user, board: p.board), if (you) comm.myCaps];
    return Panel(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
          for (final k in controlKinds)
            Builder(builder: (context) {
              final n = all.where((c) => c != null && c.has(k.id)).length;
              return Semantics(
                label: '$n offer ${k.name}',
                excludeSemantics: true,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(k.icon, size: 22, color: n == 0 ? Kc.muted : Kc.pink),
                  const SizedBox(width: 6),
                  Text('$n', style: Kc.term(16, color: n == 0 ? Kc.muted : Kc.text)),
                ]),
              );
            }),
        ]),
      ),
      const Padding(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: Text('How many here, you too, let people control each: Vibe, E-stim, Display, Sounds. '
            'Some only the people they allow.',
            style: TextStyle(color: Kc.muted, fontSize: 13)),
      ),
    ]);
  }
}

/// Who may command the server channel we're in: what its description says, to everyone; and, to those the server
/// lets change it, the way to change it. Only they can name commanders: being one gives no say in it.
class _RulesPanel extends StatelessWidget {
  final CommController comm;
  final List<Person> people;
  const _RulesPanel({required this.comm, required this.people});

  @override
  Widget build(BuildContext context) {
    final r = comm.serverChannelRules;
    final names = [for (final c in r.commanders) comm.commanderName(c)];
    final summary = r.unknown
        ? 'Not known yet (no commands)'
        : r.blocked
        ? 'No one (blocked)'
        : r.commanders.isEmpty
            ? 'Anyone here'
            : 'Only ${names.join(', ')}';
    final m = comm.mumble!;
    final edit = comm.canEditServerChannelRules;
    const small = TextStyle(color: Kc.muted, fontSize: 13);
    return Panel(children: [
      Fact('Who can command it', summary, color: r.blocked || r.unknown ? Kc.warn : null),
      if (!edit)
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Text('Commands sent to the whole channel. Those the server lets manage the channel set this.',
              style: small),
        )
      else ...[
        SwitchListTile(
          key: const ValueKey('rules-block'),
          title: const Text('Block commands to this channel'),
          subtitle: const Text("Nobody can send to the whole channel, commanders included.", style: small),
          value: r.blocked,
          onChanged: (on) => comm.setServerChannelRules(ChannelRules(blocked: on, commanders: r.commanders)),
        ),
        for (final c in r.commanders)
          PanelRow(
            title: comm.commanderName(c) == 'you' ? 'You' : comm.commanderName(c),
            subtitle: 'Commander',
            trailing: [
              IconButton(
                tooltip: 'Remove ${comm.commanderName(c)} as a commander',
                icon: const Icon(Icons.close, color: Kc.muted),
                onPressed: () => comm.setServerChannelRules(
                    ChannelRules(blocked: r.blocked, commanders: [for (final x in r.commanders) if (x != c) x])),
              ),
            ],
          ),
        PanelRow(
          title: 'Add a commander',
          subtitle: r.commanders.isEmpty
              ? 'While nobody is listed, anyone in the channel can command it.'
              : 'Only the commanders can command the channel.',
          trailing: const [Icon(Icons.person_add_alt, color: Kc.pink), SizedBox(width: 8)],
          onTap: () => _add(context, r),
        ),
        if (m.denied != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Text(m.denied!, style: const TextStyle(color: Kc.softRed, fontSize: 13)),
          ),
      ],
    ]);
  }

  /// Pick one of the people here (with a key: others on the server are only a name) to list.
  void _add(BuildContext context, ChannelRules r) {
    final me = comm.identity;
    final candidates = <(String id, String name)>[
      if (me != null && !r.isCommander(me.id)) (me.id, 'You'),
      for (final p in people)
        if (p.who.key != null && !r.isCommander(Identity.idOf(p.who.key!))) (Identity.idOf(p.who.key!), p.name),
    ];
    showModalBottomSheet<void>(
      context: context,
      builder: (sheet) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          const Padding(padding: EdgeInsets.fromLTRB(16, 16, 16, 4), child: SectionHeader('Add a commander')),
          if (candidates.isEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('Nobody else here can be named: only people using DroneLab have a key.',
                  style: TextStyle(color: Kc.muted)),
            ),
          for (final (id, name) in candidates)
            ListTile(
              leading: const Icon(Icons.person_outline, color: Kc.pink),
              title: Text(name),
              onTap: () {
                Navigator.pop(sheet);
                comm.setServerChannelRules(ChannelRules(
                    blocked: r.blocked, commanders: [...r.commanders, Commander(id, name == 'You' ? comm.server.username : name)]));
              },
            ),
        ]),
      ),
    );
  }
}
