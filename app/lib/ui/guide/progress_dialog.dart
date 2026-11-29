/// A box that says what's being done while a long job runs, and goes when it's over.
library;

import 'package:flutter/material.dart';

import '../theme.dart';

/// Runs [job] with a box titled [title] over the page; [job] calls the function it's given to say what
/// it's doing and how far along (0 to 1, or null when it can't say). Returns what [job] returns; the box
/// closes whether it finishes or fails. With [onCancel] the box has a Cancel button that calls it (the job
/// is to stop and throw).
Future<T> runWithProgress<T>(
  BuildContext context,
  String title,
  Future<T> Function(void Function(String text, double? fraction) report) job, {
  VoidCallback? onCancel,
}) async {
  final state = ValueNotifier<({String text, double? fraction})>((
    text: '',
    fraction: null,
  ));
  final nav = Navigator.of(context, rootNavigator: true);
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    useRootNavigator: true,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 360,
          child: ValueListenableBuilder(
            valueListenable: state,
            builder: (_, s, _) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LinearProgressIndicator(value: s.fraction),
                const SizedBox(height: 8),
                Text(s.text, style: const TextStyle(color: Kc.muted)),
              ],
            ),
          ),
        ),
        actions: [
          if (onCancel != null)
            TextButton(onPressed: onCancel, child: const Text('Cancel')),
        ],
      ),
    ),
  );
  try {
    return await job(
      (text, fraction) => state.value = (text: text, fraction: fraction),
    );
  } finally {
    nav.pop();
  }
}
