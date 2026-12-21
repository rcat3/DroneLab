/// A camera's own controls on Windows (brightness, exposure, focus...): the DirectShow interfaces the driver
/// offers, IAMVideoProcAmp and IAMCameraControl, as the Guide's camera settings sheet shows them (the Linux
/// sender's `--camera-controls` is V4L2).  Nothing here is in the picture's path: the controls are the camera's
/// own, so they work while ffmpeg has the camera open.
///
/// Dart has no COM here, so a PowerShell compiles a small C# helper once and then answers lines on its stdin
/// (`list<TAB>device`, `set<TAB>device<TAB>id<TAB>value`) with one line of JSON each.  It is started when the sheet
/// first asks and let go after a minute of silence.
///
/// Ids: 0-9 are the camera's picture controls (IAMVideoProcAmp property numbers), 100+n its optical ones
/// (IAMCameraControl property n), and 200+id is that control's "auto" switch.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// What the helper is told, run by `powershell -File`.
const cameraControlsScript = r'''
$ErrorActionPreference = 'Stop'
Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Text;

[ComImport, Guid("29840822-5B84-11D0-BD3B-00A0C911CE86"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface ICreateDevEnum { [PreserveSig] int CreateClassEnumerator(ref Guid cat, out IEnumMoniker e, int flags); }

[ComImport, Guid("55272A00-42CB-11CE-8135-00AA004BB851"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IPropertyBag { [PreserveSig] int Read([MarshalAs(UnmanagedType.LPWStr)] string name, out object v, IntPtr log); }

[ComImport, Guid("C6E13360-30AC-11D0-A18C-00A0C9118956"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAMVideoProcAmp {
  [PreserveSig] int GetRange(int p, out int min, out int max, out int step, out int def, out int caps);
  [PreserveSig] int Set(int p, int v, int flags);
  [PreserveSig] int Get(int p, out int v, out int flags);
}

[ComImport, Guid("C6E13370-30AC-11D0-A18C-00A0C9118956"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAMCameraControl {
  [PreserveSig] int GetRange(int p, out int min, out int max, out int step, out int def, out int caps);
  [PreserveSig] int Set(int p, int v, int flags);
  [PreserveSig] int Get(int p, out int v, out int flags);
}

public static class Cam {
  static readonly Guid VideoInput = new Guid("860BB310-5D01-11D0-BD3B-00A0C911CE86");
  static readonly string[] ProcNames = { "Brightness", "Contrast", "Hue", "Saturation", "Sharpness", "Gamma", "", "White balance", "Backlight compensation", "Gain" };
  static readonly int[] ProcOrder = { 0, 1, 3, 4, 2, 5, 7, 8, 9 };
  static readonly string[] OptNames = { "Pan", "Tilt", "Roll", "Zoom", "Exposure", "Iris", "Focus" };
  static readonly int[] OptOrder = { 4, 6, 3, 0, 1, 5 };

  static void Free(object o) { if (o != null && Marshal.IsComObject(o)) Marshal.FinalReleaseComObject(o); }

  // The camera's filter. The caller frees it (Free) as soon as it is done: a filter left to the garbage collector keeps
  // the driver's changes from taking effect until it is collected, and keeps the camera from being opened again.
  static object Open(string device) {
    object devObj = Activator.CreateInstance(Type.GetTypeFromCLSID(new Guid("62BE5D10-60EB-11D0-BD3B-00A0C911CE86")));
    ICreateDevEnum dev = (ICreateDevEnum)devObj;
    Guid cat = VideoInput; IEnumMoniker en = null; object found = null;
    try {
      if (dev.CreateClassEnumerator(ref cat, out en, 0) != 0 || en == null) return null;
      IMoniker[] m = new IMoniker[1];
      while (found == null && en.Next(1, m, IntPtr.Zero) == 0) {
        object bagObj = null;
        try {
          Guid bagId = typeof(IPropertyBag).GUID;
          m[0].BindToStorage(null, null, ref bagId, out bagObj);
          object name; ((IPropertyBag)bagObj).Read("FriendlyName", out name, IntPtr.Zero);
          if ((string)name == device) { Guid f = new Guid("56A86895-0AD4-11CE-B03A-0020AF0BA770"); m[0].BindToObject(null, null, ref f, out found); }
        } finally { Free(bagObj); Free(m[0]); m[0] = null; }
      }
    } finally { Free(en); Free(devObj); }
    return found;
  }

  static void Item(StringBuilder sb, int id, string name, string type, int min, int max, int step, int def, int val, bool inactive) {
    if (sb.Length > 1) sb.Append(',');
    sb.Append("{\"id\":" + id + ",\"name\":\"" + name + "\",\"type\":\"" + type + "\",\"min\":" + min + ",\"max\":" + max + ",\"step\":" + step +
      ",\"default\":" + def + ",\"value\":" + val + ",\"inactive\":" + (inactive ? "true" : "false") + "}");
  }

  delegate int Range(int p, out int min, out int max, out int step, out int def, out int caps);
  delegate int Getter(int p, out int v, out int flags);

  static void Add(StringBuilder sb, int baseId, int[] order, string[] names, Range range, Getter get) {
    foreach (int p in order) {
      int min, max, step, def, caps, v, flags;
      if (range(p, out min, out max, out step, out def, out caps) != 0) continue;
      if (get(p, out v, out flags) != 0) { v = def; flags = 2; }
      bool auto = (caps & 1) != 0;
      Item(sb, baseId + p, names[p], "int", min, max, Math.Max(step, 1), def, v, auto && flags == 1);
      if (auto) Item(sb, 200 + baseId + p, names[p] + " (auto)", "bool", 0, 1, 1, 1, flags == 1 ? 1 : 0, false);
    }
  }

  public static string List(string device) {
    object f = Open(device);
    if (f == null) return "null";
    try { return ListOf(f); } finally { Free(f); }
  }

  static string ListOf(object f) {
    StringBuilder sb = new StringBuilder("[");
    IAMVideoProcAmp pa = f as IAMVideoProcAmp; IAMCameraControl cc = f as IAMCameraControl;
    if (pa != null) Add(sb, 0, ProcOrder, ProcNames, pa.GetRange, pa.Get);
    if (cc != null) Add(sb, 100, OptOrder, OptNames, cc.GetRange, cc.Get);
    return sb.Append(']').ToString();
  }

  public static string Set(string device, int id, int value) {
    object f = Open(device);
    if (f == null) return "null";
    try { return SetOn(f, id, value); } finally { Free(f); }
  }

  static string SetOn(object f, int id, int value) {
    bool autoSwitch = id >= 200;
    int real = autoSwitch ? id - 200 : id;
    bool opt = real >= 100;
    int p = opt ? real - 100 : real;
    int cur, flags, r;
    Getter get; Func<int, int, int, int> set;
    if (opt) { IAMCameraControl c = (IAMCameraControl)f; get = c.Get; set = c.Set; } else { IAMVideoProcAmp c = (IAMVideoProcAmp)f; get = c.Get; set = c.Set; }
    if (get(p, out cur, out flags) != 0) { cur = 0; }
    // A value for a control that is in auto does nothing (it would switch auto off): the auto switch is its own control
    if (!autoSwitch && flags == 1) return ListOf(f);
    r = autoSwitch ? set(p, cur, value != 0 ? 1 : 2) : set(p, value, 2);
    if (r != 0) return "null";
    return ListOf(f);
  }

  // Every control back to the camera's default: the manual values first (those in auto are left), then the auto switches
  public static string Reset(string device) {
    object f = Open(device);
    if (f == null) return "null";
    try { return ResetOn(f); } finally { Free(f); }
  }

  static string ResetOn(object f) {
    IAMVideoProcAmp pa = f as IAMVideoProcAmp; IAMCameraControl cc = f as IAMCameraControl;
    for (int pass = 0; pass < 2; pass++) {
      if (pa != null) ResetAll(pa.GetRange, pa.Get, pa.Set, ProcOrder, pass);
      if (cc != null) ResetAll(cc.GetRange, cc.Get, cc.Set, OptOrder, pass);
    }
    return ListOf(f);
  }

  static void ResetAll(Range range, Getter get, Func<int, int, int, int> set, int[] order, int pass) {
    foreach (int p in order) {
      int min, max, step, def, caps, v, flags;
      if (range(p, out min, out max, out step, out def, out caps) != 0) continue;
      if (get(p, out v, out flags) != 0) continue;
      bool auto = (caps & 1) != 0;
      if (pass == 0 && !(auto && flags == 1)) set(p, def, 2);
      if (pass == 1 && auto) set(p, def, 1);
    }
  }
}
"@
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
while (($line = [Console]::In.ReadLine()) -ne $null) {
  $a = $line.Split("`t")
  try {
    if ($a[0] -eq 'list') { [Console]::Out.WriteLine([Cam]::List($a[1])) }
    elseif ($a[0] -eq 'set') { [Console]::Out.WriteLine([Cam]::Set($a[1], [int]$a[2], [int]$a[3])) }
    elseif ($a[0] -eq 'reset') { [Console]::Out.WriteLine([Cam]::Reset($a[1])) }
    else { [Console]::Out.WriteLine('null') }
  } catch { [Console]::Error.WriteLine($_.ToString()); [Console]::Out.WriteLine('null') }
  [Console]::Out.Flush()
}
''';

/// The camera controls of one DirectShow camera, as the Guide sheet reads and sets them; one helper process serves
/// every call, one at a time.
class DirectShowControls {
  DirectShowControls({this.log});

  final void Function(String)? log;
  Process? _p;
  Stream<String>? _lines;
  StreamIterator<String>? _it;
  Timer? _idle;
  Future<void> _queue = Future.value();

  /// The helper didn't start or answer in time.
  static const _wait = Duration(seconds: 25);

  Future<List<Map<String, dynamic>>?> list(String device) => _ask('list\t$device');

  /// Sets control [id] to [value] and gives all the controls as they are afterwards.
  Future<List<Map<String, dynamic>>?> set(String device, int id, int value) => _ask('set\t$device\t$id\t$value', key: 'set $device $id');

  /// Every control to the camera's default (auto where it has one), and all of them as they are afterwards.
  Future<List<Map<String, dynamic>>?> reset(String device) => _ask('reset\t$device');

  final Map<String, Completer<List<Map<String, dynamic>>?>> _waiting = {};

  /// [key] names what a request sets: one still waiting its turn when a newer one for the same key comes is dropped
  /// (a slider moving sends many values; only the last matters), and answers null.
  Future<List<Map<String, dynamic>>?> _ask(String line, {String? key}) {
    final done = Completer<List<Map<String, dynamic>>?>();
    var latest = line;
    if (key != null) {
      final old = _waiting[key];
      if (old != null && !old.isCompleted) {
        _latest[key] = line;
        old.complete(null);
      }
      _latest[key] = line;
      _waiting[key] = done;
    }
    _queue = _queue.then((_) async {
      if (key != null) {
        if (!identical(_waiting[key], done)) return; // a newer one took its place
        latest = _latest[key] ?? line;
        _waiting.remove(key);
      }
      final t = Stopwatch()..start();
      try {
        final r = await _one(latest);
        log?.call('camera controls: ${latest.split('\t').first} ${t.elapsedMilliseconds} ms, ${r == null ? 'no answer' : '${r.length} controls'}');
        done.complete(r);
      } catch (e) {
        log?.call('camera controls: ${latest.split('\t').first} failed after ${t.elapsedMilliseconds} ms: $e');
        _kill();
        done.complete(null);
      }
    });
    return done.future;
  }

  final Map<String, String> _latest = {};

  Future<List<Map<String, dynamic>>?> _one(String line) async {
    _idle?.cancel();
    final p = _p ?? await _start();
    p.stdin.writeln(line);
    await p.stdin.flush();
    if (!await _it!.moveNext().timeout(_wait)) return null;
    _idle = Timer(const Duration(seconds: 60), _kill);
    final text = _it!.current.trim();
    if (text == 'null' || text.isEmpty) return null;
    return [for (final c in jsonDecode(text) as List) Map<String, dynamic>.from(c as Map)];
  }

  Future<Process> _start() async {
    final file = File('${Directory.systemTemp.path}${Platform.pathSeparator}dronelab-camera-controls.ps1');
    await file.writeAsString(cameraControlsScript);
    final p = await Process.start('powershell', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', file.path]);
    p.stderr.drain<void>();
    _lines = p.stdout.transform(utf8.decoder).transform(const LineSplitter());
    _it = StreamIterator(_lines!);
    _p = p;
    return p;
  }

  void _kill() {
    _idle?.cancel();
    _p?.kill();
    _p = null;
    _it = null;
  }
}
