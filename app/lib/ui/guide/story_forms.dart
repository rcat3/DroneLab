/// The forms the story editor shares: one action (where a scene or a cue leads), a condition, and the four cues
/// that run a story (marker, set_var, jump, choice). Used by the map editor's inspector and by the timeline
/// editor when it has a scene open. What they edit is plain JSON of the cue or the exit, changed through the
/// owner's `edit` so undo and checks stay in its hands. Logic is in comm/hivesight_story_edit.dart.
library;

import 'package:flutter/material.dart';

import '../../comm/hivesight_story.dart';
import '../../comm/hivesight_story_edit.dart';
import '../theme.dart';
import 'timeline_util.dart' show parseClock;

/// The icon a kind of story cue has.
IconData storyCueIcon(String? type) => switch (type) {
  'marker' => Icons.flag_outlined,
  'set_var' => Icons.data_object,
  'jump' => Icons.subdirectory_arrow_right,
  'choice' => Icons.call_split,
  _ => Icons.help_outline,
};

/// The colour of a kind of action's arrow on the map and chips elsewhere.
Color actionColor(String kind) => switch (kind) {
  'goto' => const Color(0xFF7FB2FF),
  'gosub' => const Color(0xFFC49BFF),
  'loop' => Kc.warn,
  'end' => Kc.green,
  'return' => const Color(0xFF6FE0D0),
  'continue' => Kc.green,
  _ => Kc.muted,
};

/// A text field that keeps its own cursor: it takes a new [value] from outside only when it isn't being typed in.
class StoryField extends StatefulWidget {
  final String label;
  final String value;
  final void Function(String) onChanged;
  final String? error;
  final String? hint;
  final String? helper;
  final bool dense;
  final int maxLines;
  final Widget? suffix;
  const StoryField({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.error,
    this.hint,
    this.helper,
    this.dense = true,
    this.maxLines = 1,
    this.suffix,
  });

  @override
  State<StoryField> createState() => _StoryFieldState();
}

class _StoryFieldState extends State<StoryField> {
  late final _c = TextEditingController(text: widget.value);
  final _focus = FocusNode();

  @override
  void didUpdateWidget(StoryField old) {
    super.didUpdateWidget(old);
    if (widget.value != _c.text && !_focus.hasFocus) _c.text = widget.value;
  }

  @override
  void dispose() {
    _c.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
    controller: _c,
    focusNode: _focus,
    maxLines: widget.maxLines,
    onChanged: widget.onChanged,
    decoration: InputDecoration(
      labelText: widget.label,
      isDense: widget.dense,
      hintText: widget.hint,
      helperText: widget.helper,
      helperMaxLines: 3,
      errorText: widget.error,
      errorMaxLines: 3,
      suffixIcon: widget.suffix,
    ),
  );
}

String _num(num v) => v == v.roundToDouble() ? '${v.round()}' : '$v';

/// A time in seconds as a field: accepts "12", "12.5", "1:05".
class StoryTimeField extends StatelessWidget {
  final String label;
  final double value;
  final void Function(double) onChanged;
  const StoryTimeField({super.key, required this.label, required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) => StoryField(
    label: label,
    value: _num((value * 100).round() / 100),
    onChanged: (t) {
      final v = parseClock(t);
      if (v != null) onChanged(v);
    },
  );
}

/// A condition: a field that says at once what is wrong with it, warns about names nothing sets, and offers the names.
class ConditionField extends StatelessWidget {
  final StoryDraft draft;
  final String value;
  final void Function(String) onChanged;
  final String label;

  /// Shows the condition `true` as the word "Always" (and takes that word for it), for options that may be on offer
  /// whatever the facts.
  final bool always;
  const ConditionField({
    super.key,
    required this.draft,
    required this.value,
    required this.onChanged,
    this.label = 'When',
    this.always = false,
  });

  @override
  Widget build(BuildContext context) {
    final bad = value.trim().isEmpty ? 'Needs a condition, such as toy_count >= 1' : conditionError(value);
    final unknown = bad == null ? draft.unknownNames(value) : const <String>{};
    final shown = always && value.trim() == 'true' ? 'Always' : value;
    return StoryField(
      label: label,
      value: shown,
      error: bad,
      helper: unknown.isEmpty
          ? '${always ? 'Always, or ' : ''}and, or, not, ==, !=, <, >, <=, >=, contains'
          : 'Nothing sets ${unknown.join(', ')}',
      onChanged: (x) => onChanged(always && x.trim().toLowerCase() == 'always' ? 'true' : x),
      suffix: PopupMenuButton<String>(
        tooltip: 'Insert a name',
        icon: const Icon(Icons.add_circle_outline, size: 18),
        onSelected: (n) => onChanged(value.trim().isEmpty || value.trim() == 'true' ? n : '${value.trimRight()} $n'),
        itemBuilder: (_) => [
          for (final n in draft.conditionNames) PopupMenuItem(value: n, height: 32, child: Text(n)),
        ],
      ),
    );
  }
}

/// Where an action leads: its kind, the scene and place, a loop's count, an End's name, what comes after.
class ActionEditor extends StatelessWidget {
  final StoryDraft draft;

  /// The scene the action is in (a loop with no scene goes round to it).
  final String from;
  final ActionForm form;
  final VoidCallback onChanged;

  /// For what comes after (a loop's last time, a call's return): may be taken away.
  final VoidCallback? onClear;

  /// It is in a cue, not a scene's exit: a loop has to name the scene it goes round to.
  final bool inCue;
  const ActionEditor({
    super.key,
    required this.draft,
    required this.from,
    required this.form,
    required this.onChanged,
    this.onClear,
    this.inCue = false,
  });

  static const _kinds = {
    'goto': 'Go to a scene',
    'gosub': 'Call a scene, then come back',
    'loop': 'Go round again (loop)',
    'return': 'Return from a call',
    'end': 'The End',
    'continue': 'Keep playing this scene',
    'stop': 'Wait where it is',
  };

  void _kind(String k) {
    form.kind = k;
    if (k == 'loop' && inCue && form.scene == null) form.scene = from;
    if (ActionForm.takesScene(k) && k != 'loop' && form.scene == null) form.scene = draft.defaultTarget(from);
    if (k != 'loop' && k != 'gosub') form.then = null;
    if (k != 'loop') form.count = null;
    onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final takes = ActionForm.takesScene(form.kind);
    final target = form.scene ?? from;
    final markers = draft.scenes[target]?.markers ?? const <MapEntry<String, double>>[];
    final at = form.at;
    final atKey = at == null
        ? 'start'
        : at is num
        ? 'secs'
        : 'm:$at';
    final scenes = [...draft.scenes.keys, if (form.scene != null && !draft.scenes.containsKey(form.scene)) form.scene!];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _pad(
          DropdownButtonFormField<String>(
            key: ValueKey('kind-${form.kind}'),
            initialValue: form.kind,
            isDense: true,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'What happens', isDense: true),
            items: [
              // "keep playing" is for a choice or a jump itself: not for a scene's exit, nor what follows a loop or a call
              for (final e in _kinds.entries.where((e) => e.key != 'continue' || (inCue && onClear == null)))
                DropdownMenuItem(
                  value: e.key,
                  child: Row(
                    children: [
                      Icon(Icons.circle, size: 10, color: actionColor(e.key)),
                      const SizedBox(width: 8),
                      Expanded(child: Text(e.value, overflow: TextOverflow.ellipsis)),
                    ],
                  ),
                ),
              if (onClear != null) const DropdownMenuItem(value: 'none', child: Text('Nothing (wait)')),
            ],
            onChanged: (k) {
              if (k == 'none') {
                onClear?.call();
              } else if (k != null) {
                _kind(k);
              }
            },
          ),
        ),
        if (takes) ...[
          _pad(
            DropdownButtonFormField<String?>(
              key: ValueKey('scene-${form.scene}-${form.kind}'),
              initialValue: form.scene,
              isDense: true,
              isExpanded: true,
              decoration: InputDecoration(labelText: form.kind == 'loop' ? 'Go round to' : 'Scene', isDense: true),
              items: [
                if (form.kind == 'loop' && !inCue)
                  const DropdownMenuItem<String?>(value: null, child: Text('This scene')),
                for (final id in scenes)
                  DropdownMenuItem<String?>(
                    value: id,
                    child: Text(draft.scenes.containsKey(id) ? id : '$id (missing)', overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (v) {
                form.scene = v;
                // a place in the old scene means nothing in the new one
                if (form.at is String) form.at = null;
                onChanged();
              },
            ),
          ),
          _pad(
            DropdownButtonFormField<String>(
              key: ValueKey('at-$atKey-$target'),
              initialValue: atKey,
              isDense: true,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Starting at', isDense: true),
              items: [
                const DropdownMenuItem(value: 'start', child: Text('The start of the scene')),
                for (final m in markers)
                  DropdownMenuItem(value: 'm:${m.key}', child: Text('Marker ${m.key} (${_num(m.value)} s)')),
                if (at is String && !markers.any((m) => m.key == at))
                  DropdownMenuItem(value: 'm:$at', child: Text('Marker $at (missing)')),
                const DropdownMenuItem(value: 'secs', child: Text('A number of seconds in')),
              ],
              onChanged: (v) {
                if (v == 'start') {
                  form.at = null;
                } else if (v == 'secs') {
                  form.at = at is num ? at : 0.0;
                } else if (v != null) {
                  form.at = v.substring(2);
                }
                onChanged();
              },
            ),
          ),
          if (at is num)
            _pad(
              StoryTimeField(
                label: 'Seconds into the scene',
                value: at.toDouble(),
                onChanged: (v) {
                  form.at = v;
                  onChanged();
                },
              ),
            ),
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: form.cut,
            onChanged: (v) {
              form.cut = v ?? false;
              onChanged();
            },
            title: const Text('Cut'),
            subtitle: const Text(
              'Stop the sound and toys and set the scene up from its start. Otherwise they carry on.',
              style: TextStyle(fontSize: 11),
            ),
          ),
          _pad(
            DropdownButtonFormField<String>(
              key: ValueKey('arrive-${form.transition?.effect}'),
              initialValue: form.transition?.effect ?? 'scene',
              isDense: true,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'On arrival, the picture',
                helperText: 'How the target\'s first picture comes in. A video is got ready beforehand, so a cut shows no black.',
                helperMaxLines: 3,
                isDense: true,
              ),
              items: const [
                DropdownMenuItem(value: 'scene', child: Text('As the scene says')),
                DropdownMenuItem(value: 'cut', child: Text('Cut')),
                DropdownMenuItem(value: 'fade', child: Text('Fade through black')),
                DropdownMenuItem(value: 'dissolve', child: Text('Dissolve')),
              ],
              onChanged: (v) {
                final old = form.transition;
                final sound = old?.sound ?? 0, toys = old?.toys ?? 0;
                form.transition = v == null || (v == 'scene' && sound == 0 && toys == 0)
                    ? null
                    : StoryTransition(
                        v,
                        v == 'cut' || v == 'scene' ? 0 : (old?.s ?? 1).clamp(0.1, StoryTransition.maxSeconds).toDouble(),
                        sound: sound,
                        toys: toys,
                      );
                onChanged();
              },
            ),
          ),
          if (form.transition != null && form.transition!.effect != 'cut' && form.transition!.effect != 'scene')
            _pad(
              StoryField(
                label: 'Seconds the ${form.transition!.effect == 'fade' ? 'fade' : 'dissolve'} takes',
                value: _num(form.transition!.s),
                onChanged: (v) {
                  final n = double.tryParse(v.trim());
                  if (n != null && n >= 0 && n <= StoryTransition.maxSeconds) {
                    form.transition = StoryTransition(form.transition!.effect, n, sound: form.transition!.sound, toys: form.transition!.toys);
                    onChanged();
                  }
                },
              ),
            ),
          for (final (label, help, toys) in const [
            ('Seconds the sound takes to change over', 'The music crosses over to the arriving scene\'s (or, on a cut, the old sound fades out). 0: the scene\'s own cues say.', false),
            ('Seconds the toys take to change over', 'The toys glide from what they were doing to what the arriving scene says (or, on a cut, down to nothing). 0: at once.', true),
          ])
            _pad(
              StoryField(
                label: label,
                helper: help,
                value: _num(toys ? form.transition?.toys ?? 0 : form.transition?.sound ?? 0),
                onChanged: (v) {
                  final n = double.tryParse(v.trim());
                  if (n == null || n < 0 || n > StoryTransition.maxSeconds) return;
                  final old = form.transition ?? const StoryTransition('scene', 0);
                  final sound = toys ? old.sound : n, tys = toys ? n : old.toys;
                  form.transition = old.effect == 'scene' && sound == 0 && tys == 0
                      ? null
                      : StoryTransition(old.effect, old.s, sound: sound, toys: tys);
                  onChanged();
                },
              ),
            ),
        ],
        if (form.kind == 'end')
          _pad(
            StoryField(
              label: 'Name of this End',
              value: form.name,
              hint: 'end',
              helper: 'A story can have several, told apart by name.',
              onChanged: (v) {
                form.name = v;
                onChanged();
              },
            ),
          ),
        if (form.kind == 'loop') ...[
          _pad(
            DropdownButtonFormField<bool>(
              key: ValueKey('forever-${form.count == null}'),
              initialValue: form.count == null,
              isDense: true,
              decoration: const InputDecoration(labelText: 'How many times', isDense: true),
              items: const [
                DropdownMenuItem(value: true, child: Text('For ever (the story never ends)')),
                DropdownMenuItem(value: false, child: Text('A number of times')),
              ],
              onChanged: (forever) {
                form.count = forever == true ? null : (form.count ?? 3);
                if (forever == true) form.then = null;
                onChanged();
              },
            ),
          ),
          if (form.count != null)
            _pad(
              StoryField(
                label: 'Times round (the scene plays this many times)',
                value: '${form.count}',
                onChanged: (v) {
                  final n = int.tryParse(v.trim());
                  if (n != null && n >= 1 && n < 10000) {
                    form.count = n;
                    onChanged();
                  }
                },
              ),
            ),
        ],
        if ((form.kind == 'loop' && form.count != null) || form.kind == 'gosub')
          _thenPart(
            form.kind == 'loop' ? 'After the last time' : 'When the call returns',
            form.kind == 'loop' ? 'Nothing: it waits' : 'Back to where it was called',
          ),
      ],
    );
  }

  Widget _thenPart(String title, String none) {
    final then = form.then;
    return Container(
      margin: const EdgeInsets.only(top: 8, left: 8),
      padding: const EdgeInsets.only(left: 10),
      decoration: const BoxDecoration(
        border: Border(left: BorderSide(color: Kc.line, width: 2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: const TextStyle(color: Kc.muted, fontSize: 12)),
          if (then == null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () {
                  form.then = ActionForm('goto', scene: draft.defaultTarget(from));
                  onChanged();
                },
                icon: const Icon(Icons.add, size: 16),
                label: Text('$none. Say what happens…'),
              ),
            )
          else
            ActionEditor(
              draft: draft,
              from: from,
              form: then,
              inCue: inCue,
              onChanged: onChanged,
              onClear: () {
                form.then = null;
                onChanged();
              },
            ),
        ],
      ),
    );
  }

  static Widget _pad(Widget w) => Padding(padding: const EdgeInsets.only(top: 8), child: w);
}

/// An action kept as JSON in a cue or a scene's exit, edited as a form.
class JsonActionEditor extends StatelessWidget {
  final StoryDraft draft;
  final String from;
  final Object? json;
  final void Function(Map<String, dynamic> action) onSet;
  const JsonActionEditor({super.key, required this.draft, required this.from, required this.json, required this.onSet});

  @override
  Widget build(BuildContext context) {
    final f = ActionForm.fromJson(json);
    if (f == null) {
      return Row(
        children: [
          const Expanded(child: Text("This can't be read.", style: TextStyle(color: Kc.softRed))),
          TextButton(onPressed: () => onSet({'do': 'stop'}), child: const Text('Reset it')),
        ],
      );
    }
    return ActionEditor(draft: draft, from: from, form: f, inCue: true, onChanged: () => onSet(f.build().toJson()));
  }
}

/// Edits one story cue (a map with `t` and `type`). [edit] runs a change as one step; [onTime] moves the cue.
class StoryCueEditor extends StatelessWidget {
  final StoryDraft draft;
  final String scene;
  final Map<String, dynamic> cue;
  final void Function(void Function()) edit;
  final void Function(double t) onTime;
  const StoryCueEditor({
    super.key,
    required this.draft,
    required this.scene,
    required this.cue,
    required this.edit,
    required this.onTime,
  });

  @override
  Widget build(BuildContext context) {
    final type = '${cue['type']}';
    final t = ((cue['t'] as num?) ?? 0).toDouble();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(storyCueIcon(type), size: 20, color: Kc.pink),
            const SizedBox(width: 8),
            Text(
              switch (type) {
                'marker' => 'Marker',
                'set_var' => 'Set a variable',
                'jump' => 'Jump',
                _ => 'Choice',
              },
              style: const TextStyle(fontSize: 16),
            ),
            const Spacer(),
            SizedBox(width: 110, child: StoryTimeField(label: 'At (s)', value: t, onChanged: onTime)),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          switch (type) {
            'marker' => 'A named place in this scene that other scenes can jump to. Nothing happens when it is reached.',
            'set_var' => 'Changes one of the story\'s variables when the scene gets here.',
            'jump' => 'When the scene gets here it leaves for somewhere else, whatever else it had left to do.',
            _ =>
              'When the scene gets here the first option whose condition holds is taken. The last one, '
                  'with no condition, is what happens when none holds (and what happens if nobody answers).',
          },
          style: const TextStyle(color: Kc.dim, fontSize: 12),
        ),
        const SizedBox(height: 8),
        switch (type) {
          'marker' => _marker(),
          'set_var' => _setVar(),
          'jump' => JsonActionEditor(
            draft: draft,
            from: scene,
            json: cue['do'],
            onSet: (a) => edit(() => cue['do'] = a),
          ),
          _ => _choice(),
        },
      ],
    );
  }

  Widget _marker() {
    final name = '${cue['name'] ?? ''}';
    final clash = draft.scenes[scene]?.markers.where((m) => m.key == name).length ?? 0;
    return StoryField(
      label: 'Name',
      value: name,
      error: name.trim().isEmpty
          ? 'A marker needs a name'
          : clash > 1
          ? 'Two markers are called "$name"'
          : null,
      onChanged: (v) => edit(() => cue['name'] = v.trim()),
    );
  }

  /// The fields of a variable being set: a `set_var` cue, or the `set` of a choice option ([c] defaults to the cue).
  Widget _setVar([Map? target]) {
    final c = target ?? cue;
    final name = '${c['name'] ?? ''}';
    final adds = c['add'] != null;
    final v = adds ? c['add'] : c['value'];
    final vars = draft.variables.toList()..sort();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        StoryField(
          label: 'Variable',
          value: name,
          error: name.isEmpty ? 'Needs a name' : varNameError(name),
          helper: 'Letters, digits and _. A new name makes a new variable.',
          onChanged: (x) => edit(() => c['name'] = x.trim()),
          suffix: vars.isEmpty
              ? null
              : PopupMenuButton<String>(
                  tooltip: 'Variables',
                  icon: const Icon(Icons.arrow_drop_down),
                  onSelected: (n) => edit(() => c['name'] = n),
                  itemBuilder: (_) => [for (final n in vars) PopupMenuItem(value: n, height: 32, child: Text(n))],
                ),
        ),
        const SizedBox(height: 8),
        SegmentedButton<bool>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: false, label: Text('Set to')),
            ButtonSegment(value: true, label: Text('Add')),
          ],
          selected: {adds},
          onSelectionChanged: (s) => edit(() {
            final cur = adds ? c['add'] : c['value'];
            c.remove('add');
            c.remove('value');
            if (s.first) {
              c['add'] = cur is num ? cur : 1;
            } else {
              c['value'] = cur ?? 0;
            }
          }),
        ),
        const SizedBox(height: 8),
        StoryField(
          label: adds ? 'Add (a number, negative takes away)' : 'Value',
          value: v is num ? _num(v) : '$v',
          helper: adds ? null : 'A number, true or false, or text.',
          onChanged: (x) => edit(() {
            final n = num.tryParse(x.trim());
            final key = adds ? 'add' : 'value';
            if (adds) {
              if (n != null) c[key] = n;
            } else {
              c[key] = n ?? (x.trim() == 'true' ? true : (x.trim() == 'false' ? false : x));
            }
          }),
        ),
      ],
    );
  }

  Widget _choice() {
    final options = [for (final o in (cue['options'] as List? ?? const [])) o as Map];
    final ask = cue['ask'] is Map ? cue['ask'] as Map : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _askSection(ask, options.length),
        for (var i = 0; i < options.length; i++)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            color: Kc.raised,
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text('Option ${i + 1}', style: const TextStyle(color: Kc.muted)),
                      const Spacer(),
                      IconButton(
                        tooltip: 'Earlier (options are tried in order)',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.arrow_upward, size: 18),
                        onPressed: i == 0
                            ? null
                            : () => edit(() {
                                final l = cue['options'] as List;
                                l.insert(i - 1, l.removeAt(i));
                              }),
                      ),
                      IconButton(
                        tooltip: 'Later',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.arrow_downward, size: 18),
                        onPressed: i == options.length - 1
                            ? null
                            : () => edit(() {
                                final l = cue['options'] as List;
                                l.insert(i + 1, l.removeAt(i));
                              }),
                      ),
                      IconButton(
                        tooltip: 'Remove this option',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.delete_outline, size: 18),
                        onPressed: () => edit(() => (cue['options'] as List).removeAt(i)),
                      ),
                    ],
                  ),
                  if (ask != null) _askOption(options[i]),
                  ConditionField(
                    draft: draft,
                    label: ask == null ? 'When' : 'Offered when',
                    always: ask != null,
                    value: '${options[i]['when'] ?? ''}',
                    onChanged: (x) => edit(() => options[i]['when'] = x),
                  ),
                  JsonActionEditor(
                    draft: draft,
                    from: scene,
                    json: options[i]['do'],
                    onSet: (a) => edit(() => options[i]['do'] = a),
                  ),
                  _optionSet(options[i]),
                ],
              ),
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: ask != null && options.length >= askMaxOptions
                ? null
                : () => edit(() {
                    (cue['options'] as List? ?? (cue['options'] = <Object?>[])).add({
                      'when': ask != null ? 'true' : (draft.vars.isEmpty ? 'toy_count >= 1' : '${draft.vars.keys.first} > 0'),
                      if (ask != null) 'label': 'Option ${options.length + 1}',
                      'do': {'do': 'goto', 'scene': draft.defaultTarget(scene)},
                    });
                  }),
            icon: const Icon(Icons.add, size: 16),
            label: const Text('Add an option'),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          margin: EdgeInsets.zero,
          color: Kc.raised,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: const BorderSide(color: Kc.green, width: 1),
          ),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  ask == null ? 'Otherwise (always needed)' : 'Otherwise (when nobody answers in time)',
                  style: const TextStyle(color: Kc.muted),
                ),
                JsonActionEditor(
                  draft: draft,
                  from: scene,
                  json: cue['default'],
                  onSet: (a) => edit(() => cue['default'] = a),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// What an option also does when it is taken: set a variable (the same fields as a Set a variable cue).
  Widget _optionSet(Map o) {
    final on = o['set'] is Map;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(child: Text('Also set a variable', style: TextStyle(color: Kc.muted))),
            Switch(
              value: on,
              onChanged: (v) => edit(() {
                if (v) {
                  final vars = draft.variables.toList()..sort();
                  o['set'] = <String, dynamic>{'name': vars.isEmpty ? '' : vars.first, 'value': 1};
                } else {
                  o.remove('set');
                }
              }),
            ),
          ],
        ),
        if (on) _setVar(o['set'] as Map),
      ],
    );
  }

  /// The switch that puts a choice to the viewer, and what that takes: how long the options stay up, how long a
  /// look takes to pick one, and how they are laid out.
  Widget _askSection(Map? ask, int optionCount) {
    final on = ask != null;
    final tooMany = on && optionCount > askMaxOptions;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      color: Kc.raised,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: on ? Kc.pink : Kc.line, width: 1),
      ),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Expanded(child: Text('Ask the viewer')),
                Switch(
                  value: on,
                  onChanged: (v) => edit(() {
                    if (v) {
                      cue['ask'] = <String, dynamic>{};
                      for (final o in (cue['options'] as List? ?? const [])) {
                        final m = o as Map;
                        if ('${m['when'] ?? ''}'.trim().isEmpty) m['when'] = 'true';
                        if (m['label'] == null && m['icon'] == null) m['label'] = 'Option';
                      }
                    } else {
                      cue.remove('ask');
                    }
                  }),
                ),
              ],
            ),
            Text(
              on
                  ? 'The options appear in front of the viewer, who looks at one (or presses a button) to pick it. The scene '
                        'keeps playing meanwhile. If nobody answers in time, the Otherwise below is taken. An option whose '
                        'condition is false is not shown.'
                  : 'Off: the first option whose condition holds is taken at once, with nobody asked.',
              style: const TextStyle(color: Kc.dim, fontSize: 12),
            ),
            if (on) ...[
              Row(
                children: [
                  const Expanded(child: Text('Show a question above the options')),
                  Switch(
                    value: ask.containsKey('question'),
                    onChanged: (v) => edit(() {
                      v ? ask['question'] = '' : ask.remove('question');
                    }),
                  ),
                ],
              ),
              if (ask.containsKey('question')) ...[
                StoryField(
                  label: 'Question',
                  value: '${ask['question']}',
                  maxLines: 3,
                  helper: 'Stays with the options. {{score}} shows a variable. Leave the switch off if someone in the picture asks.',
                  error: '${ask['question']}'.length > askMaxQuestion ? 'Up to $askMaxQuestion letters' : null,
                  onChanged: (x) => edit(() => ask['question'] = x),
                ),
              ],
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: StoryField(
                      label: 'Window (s)',
                      value: _num((ask['window'] as num?) ?? askWindowDefault),
                      helper: 'How long they have',
                      error: _askNumberError(ask['window'], 0, 600, exclusiveLow: true),
                      onChanged: (x) => edit(() {
                        final n = num.tryParse(x.trim());
                        if (n != null) ask['window'] = n;
                      }),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: StoryField(
                      label: 'Look for (s)',
                      value: _num((ask['dwell'] as num?) ?? askDwellDefault),
                      helper: 'To pick an option',
                      error: _askNumberError(ask['dwell'], 0.5, 10),
                      onChanged: (x) => edit(() {
                        final n = num.tryParse(x.trim());
                        if (n != null) ask['dwell'] = n;
                      }),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SegmentedButton<String>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: 'row', icon: Icon(Icons.view_column_outlined, size: 18), label: Text('Side by side')),
                  ButtonSegment(value: 'stack', icon: Icon(Icons.view_agenda_outlined, size: 18), label: Text('One above another')),
                  ButtonSegment(value: 'grid', icon: Icon(Icons.grid_view_outlined, size: 18), label: Text('Grid')),
                ],
                selected: {'${ask['layout'] ?? askLayouts.first}'},
                onSelectionChanged: (s) => edit(() {
                  if (s.first == askLayouts.first) {
                    ask.remove('layout');
                  } else {
                    ask['layout'] = s.first;
                  }
                }),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  for (final f in const [
                    ('pitch', 'Up (°)', 'Negative: lower', askGroupPitchMax),
                    ('yaw', 'Right (°)', 'Negative: left', askGroupYawMax),
                  ]) ...[
                    Expanded(
                      child: StoryField(
                        label: f.$2,
                        value: _num((ask[f.$1] as num?) ?? 0),
                        helper: f.$3,
                        error: _askNumberError(ask[f.$1], -f.$4, f.$4),
                        onChanged: (x) => edit(() {
                          final n = num.tryParse(x.trim());
                          if (n == null) return;
                          n == 0 ? ask.remove(f.$1) : ask[f.$1] = n;
                        }),
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: StoryField(
                      label: 'Size',
                      value: _num((ask['size'] as num?) ?? 1),
                      helper: 'Where they sit, and how big',
                      error: _askNumberError(ask['size'], askSizeMin, askSizeMax),
                      onChanged: (x) => edit(() {
                        final n = num.tryParse(x.trim());
                        if (n == null) return;
                        n == 1 ? ask.remove('size') : ask['size'] = n;
                      }),
                    ),
                  ),
                ],
              ),
              if (tooMany)
                const Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Text('At most $askMaxOptions options can be put to the viewer.', style: TextStyle(color: Kc.warn, fontSize: 12)),
                ),
            ],
          ],
        ),
      ),
    );
  }

  /// What the viewer sees for one option: its words and its little picture (either, or both).
  Widget _askOption(Map o) {
    final label = '${o['label'] ?? ''}';
    final icon = o['icon'] as String?;
    final bad = (label.trim().isEmpty && icon == null)
        ? 'Needs words or an icon'
        : label.length > askMaxLabel
        ? 'Up to $askMaxLabel letters'
        : null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: StoryField(label: 'Shown as', value: label, error: bad, onChanged: (x) => edit(() {
              if (x.trim().isEmpty) {
                o.remove('label');
              } else {
                o['label'] = x;
              }
            })),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 150,
            child: DropdownButtonFormField<String?>(
              initialValue: icon,
              isDense: true,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Icon', isDense: true),
              items: [
                const DropdownMenuItem<String?>(value: null, child: Text('None')),
                for (final n in storyIcons)
                  DropdownMenuItem<String?>(
                    value: n,
                    child: Row(children: [Icon(storyIconGlyph(n), size: 18), const SizedBox(width: 8), Text(n)]),
                  ),
              ],
              onChanged: (v) => edit(() {
                if (v == null) {
                  o.remove('icon');
                } else {
                  o['icon'] = v;
                }
              }),
            ),
          ),
        ],
      ),
    );
  }
}

/// What is wrong with an ask number ([v] in `low`..`high`), if anything.
String? _askNumberError(Object? v, num low, num high, {bool exclusiveLow = false}) {
  if (v == null) return null;
  if (v is! num || v > high || (exclusiveLow ? v <= low : v < low)) return 'Between $low and $high';
  return null;
}

/// A stand-in for each of the phone's built-in option icons, for the form (the headset draws its own shapes).
IconData storyIconGlyph(String name) => switch (name) {
  'yes' => Icons.check,
  'no' => Icons.close,
  'left' => Icons.arrow_back,
  'right' => Icons.arrow_forward,
  'up' => Icons.arrow_upward,
  'down' => Icons.arrow_downward,
  'door' => Icons.door_front_door_outlined,
  'heart' => Icons.favorite_border,
  'star' => Icons.star_border,
  'stop' => Icons.stop_circle_outlined,
  'play' => Icons.play_arrow,
  _ => Icons.help_outline,
};

/// A new story cue of [type] at [t] seconds, ready to be filled in. [scene] is the scene it's for.
Map<String, dynamic> newStoryCue(StoryDraft draft, String scene, String type, double t) {
  switch (type) {
    case 'marker':
      return StoryDraft.markerCue(t, draft.freeMarker(scene));
    case 'set_var':
      final vars = draft.variables.toList()..sort();
      return StoryDraft.setVarCue(t, vars.isEmpty ? 'score' : vars.first, add: 1);
    case 'jump':
      return StoryDraft.jumpCue(t, StoryAction('goto', scene: draft.defaultTarget(scene)));
    default:
      return StoryDraft.choiceCue(t, StoryAction('goto', scene: draft.defaultTarget(scene)));
  }
}
