/// The system's Open dialog on Windows, run in a PowerShell of its own. The file_selector plugin's dialog
/// (IFileOpenDialog in the app's own process) freezes this app's window for good on Windows 11 and never
/// shows; this one is a separate process, so the app stays alive whatever the dialog does, and the
/// dialog is the same system one.
library;

import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart'
    show XFile, XTypeGroup, getDirectoryPath, getSaveLocation, openFile, openFiles;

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
if ($env:DL_FOLDER -eq '1') {
  # The system's Open dialog set to take a folder: pick it and press Open with the typed name left as it is
  $d = New-Object System.Windows.Forms.OpenFileDialog
  $d.ValidateNames = $false
  $d.CheckFileExists = $false
  $d.CheckPathExists = $true
  $d.FileName = 'Select this folder'
  $d.Title = $env:DL_NAME
  if ($env:DL_DIR) { $d.InitialDirectory = $env:DL_DIR }
  if ($d.ShowDialog($owner) -eq 'OK') { Split-Path -Parent $d.FileName }
  $owner.Close()
  exit
}
if ($env:DL_SAVE -eq '1') {
  $d = New-Object System.Windows.Forms.SaveFileDialog
  $d.FileName = $env:DL_NAME
  $d.OverwritePrompt = $true
} else {
  $d = New-Object System.Windows.Forms.OpenFileDialog
  $d.Multiselect = ($env:DL_MULTI -eq '1')
}
$d.Filter = $env:DL_FILTER
if ($env:DL_DIR) { $d.InitialDirectory = $env:DL_DIR }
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
Future<List<String>> windowsPickFiles({required bool multiple, List<XTypeGroup> groups = const []}) =>
    _run(groups: groups, multiple: multiple);

/// Where the user wants to save [suggestedName], or null if cancelled.
Future<String?> windowsSaveFile({required String suggestedName, List<XTypeGroup> groups = const [], String? directory}) async {
  final r = await _run(groups: groups, multiple: false, save: true, name: suggestedName, directory: directory);
  return r.isEmpty ? null : r.first;
}

/// The files picked, or none if cancelled; the plugin's dialog elsewhere.
Future<List<String>> openFilesSafe({List<XTypeGroup> groups = const []}) async {
  if (!Platform.isWindows) return [for (final f in await openFiles(acceptedTypeGroups: groups)) f.path];
  return windowsPickFiles(multiple: true, groups: groups);
}

/// A folder picked, or null if cancelled; the plugin's dialog elsewhere.
Future<String?> directoryPathSafe({String? confirmButtonText}) async {
  if (!Platform.isWindows) return getDirectoryPath(confirmButtonText: confirmButtonText);
  final r = await _run(groups: const [], multiple: false, folder: true, name: confirmButtonText ?? 'Choose a folder');
  return r.isEmpty ? null : r.first;
}

/// The one file to open, as an [XFile], or null if cancelled; the plugin's dialog elsewhere. For small files
/// (it is read whole).
Future<XFile?> openFileSafe({List<XTypeGroup> groups = const []}) async {
  if (!Platform.isWindows) return openFile(acceptedTypeGroups: groups);
  final r = await windowsPickFiles(multiple: false, groups: groups);
  return r.isEmpty ? null : XFile(r.first);
}

/// The path to save to, or null if cancelled; the plugin's dialog elsewhere.
Future<String?> saveLocationSafe({
  required String suggestedName,
  List<XTypeGroup> groups = const [],
  String? directory,
  String? confirmButtonText,
}) async {
  if (Platform.isWindows) return windowsSaveFile(suggestedName: suggestedName, groups: groups, directory: directory);
  final w = await getSaveLocation(
    suggestedName: suggestedName,
    acceptedTypeGroups: groups,
    initialDirectory: directory,
    confirmButtonText: confirmButtonText,
  );
  return w?.path;
}

Future<List<String>> _run({
  required List<XTypeGroup> groups,
  required bool multiple,
  bool save = false,
  bool folder = false,
  String name = '',
  String? directory,
}) async {
  final encoded = base64.encode(utf16le(_script));
  final r = await Process.run(
    'powershell.exe',
    ['-STA', '-NoProfile', '-NonInteractive', '-EncodedCommand', encoded],
    environment: {
      'DL_FILTER': _filter(groups),
      'DL_MULTI': multiple ? '1' : '0',
      'DL_SAVE': save ? '1' : '0',
      'DL_FOLDER': folder ? '1' : '0',
      'DL_NAME': name,
      'DL_DIR': directory ?? '',
    },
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
