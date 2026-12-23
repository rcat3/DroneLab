import 'package:flutter/material.dart';

import '../toys/arbiter.dart';
import '../toys/share_view.dart';
import 'theme.dart';

/// What the wearer tells a sender of where they stand in one class of toys: in control, free to take it, locked out by
/// someone else, stopped, or not allowed yet (with a button to ask). Nothing while turns aren't taken.
class TurnNote extends StatelessWidget {
  final ShareView? view;
  final int cls;

  /// Who the wearer is, as the sender calls them: for "Stopped by ..." and the button.
  final String audience;
  const TurnNote({super.key, required this.view, required this.cls, required this.audience});

  @override
  Widget build(BuildContext context) {
    final v = view;
    if (v == null) return const SizedBox.shrink();
    return ListenableBuilder(listenable: v, builder: (context, _) => _note(v));
  }

  Widget _note(ShareView v) {
    final names = v.holders(cls);
    final who = switch (names.length) {
      0 => 'Someone else',
      1 => names.first,
      _ => '${names.take(names.length - 1).join(', ')} and ${names.last}',
    };
    final (icon, text) = switch (v.standing(cls)) {
      Standing.open => (null, ''),
      Standing.yours => (Icons.check_circle_outline, "You're in control"),
      Standing.free => (Icons.lock_open_rounded, 'Free: the first command takes it'),
      Standing.locked => (Icons.lock_outline_rounded, names.length > 1 ? '$who are in control' : '$who is in control'),
      Standing.stopped => (Icons.front_hand_outlined, 'Stopped by $audience. Waiting for them to allow commands'),
      Standing.denied => (Icons.block_rounded, "You don't have permission to control this yet"),
    };
    if (icon == null) return const SizedBox.shrink();
    final denied = v.standing(cls) == Standing.denied;
    final asked = v.requested.contains(cls);
    return Padding(
      key: const ValueKey('turn-note'),
      padding: const EdgeInsets.only(top: 8, bottom: 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(icon, size: 18, color: v.locked(cls) ? Kc.warn : Kc.muted),
          const SizedBox(width: 8),
          Expanded(
              child: Text(text,
                  style: TextStyle(fontWeight: FontWeight.w600, color: v.locked(cls) ? Kc.warn : Kc.text))),
        ]),
        if (denied) ...[
          const SizedBox(height: 8),
          FilledButton.tonal(
            key: const ValueKey('ask-permission'),
            onPressed: asked ? null : () => v.requestAccess(cls),
            child: Text(asked ? 'Asked $audience. Waiting for an answer' : 'Ask $audience for permission'),
          ),
        ],
      ]),
    );
  }
}

/// [child] as it is, or greyed out and not answering while [locked].
class LockedOut extends StatelessWidget {
  final bool locked;
  final Widget child;
  const LockedOut({super.key, required this.locked, required this.child});

  @override
  Widget build(BuildContext context) =>
      AbsorbPointer(absorbing: locked, child: Opacity(opacity: locked ? 0.45 : 1, child: child));
}
