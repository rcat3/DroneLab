/// The system's Open dialog on Windows, run in a PowerShell of its own. The file_selector plugin's dialog
/// (IFileOpenDialog in the app's own process) freezes this app's window for good on Windows 11 and never
/// shows; this one is a separate process, so the app stays alive whatever the dialog does, and the
/// dialog is the same system one.
library;

import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart' show XTypeGroup;

const _script = r'''
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
Add-Type -AssemblyName System.Windows.Forms
$owner = New-Object System.Windows.Forms.Form
$owner.TopMost = $true
$owner.ShowInTaskbar = $false
$owner.StartPosition = 'CenterScreen'
$owner.Size = New-Object System.Drawing.Size(1, 1)
$owner.Opacity = 0
$owner.Show()
$d = New-Object System.Windows.Forms.OpenFileDialog
$d.Filter = $env:DL_FILTER
$d.Multiselect = ($env:DL_MULTI -eq '1')
if ($d.ShowDialog($owner) -eq 'OK') { $d.FileNames | ForEach-Object { $_ } }
$owner.Close()
''';

/// The Windows file-dialog filter for [groups]: each group's extensions (a group without any is "All files").
String _filter(List<XTypeGroup> groups) {
  final parts = <String>[];
  for (final g in groups) {
    final exts = {...?g.extensions}.map((e) => '*.${e.replaceFirst('.', '')}').toList();
    if (exts.isEmpty) continue;
    parts.add('${(g.label ?? 'Files').replaceAll('|', '/')} (${exts.join(', ')})|${exts.join(';')}');
  }
  parts.add('All files (*.*)|*.*');
  return parts.join('|');
}

/// The files picked, or none if the dialog is cancelled. Throws a [FileSystemException] if PowerShell can't run it.
Future<List<String>> windowsPickFiles({required bool multiple, List<XTypeGroup> groups = const []}) async {
  final encoded = base64.encode(utf16le(_script));
  final r = await Process.run(
    'powershell.exe',
    ['-STA', '-NoProfile', '-NonInteractive', '-EncodedCommand', encoded],
    environment: {'DL_FILTER': _filter(groups), 'DL_MULTI': multiple ? '1' : '0'},
    stdoutEncoding: utf8,
  );
  if (r.exitCode != 0) {
    throw FileSystemException('The file dialog failed: ${'${r.stderr}'.trim()}');
  }
  return [
    for (final l in const LineSplitter().convert('${r.stdout}'))
      if (l.trim().isNotEmpty) l.trim(),
  ];
}

/// UTF-16LE bytes of [s], as PowerShell's -EncodedCommand wants.
List<int> utf16le(String s) => [
  for (final u in s.codeUnits) ...[u & 0xff, u >> 8],
];
