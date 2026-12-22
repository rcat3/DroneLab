/// The Windows Firewall rule that lets other computers and phones reach this app's listening ports (the Vessels'
/// 8443 and the Guide API's TLS port 8766). Windows asks once when a program first listens, but only an administrator
/// can answer it, and a network that gets reclassified (Public/Private) makes it ask again or block; one rule for the
/// program, on every profile, settles it. Adding it needs administrator rights, so it goes through a UAC prompt.
library;

import 'dart:convert';
import 'dart:io';

const firewallRuleName = 'DroneLab HiveSight';

/// Whether a rule named [firewallRuleName] allows this very program (a reinstall elsewhere needs a new one).
Future<bool> firewallRuleExists() async {
  if (!Platform.isWindows) return true;
  try {
    final r = await Process.run('netsh', ['advfirewall', 'firewall', 'show', 'rule', 'name=$firewallRuleName', 'verbose']);
    if (r.exitCode != 0) return false;
    final exe = Platform.resolvedExecutable.toLowerCase();
    return '${r.stdout}'.toLowerCase().contains(exe);
  } catch (_) {
    return false;
  }
}

/// The PowerShell that replaces the rule (kept apart so it can be checked).
String firewallScript(String exe) {
  final q = exe.replaceAll("'", "''");
  return "netsh advfirewall firewall delete rule name='$firewallRuleName' | Out-Null; "
      "netsh advfirewall firewall add rule name='$firewallRuleName' dir=in action=allow program='$q' enable=yes profile=any | Out-Null";
}

/// Asks Windows (UAC) to add the rule, and says whether it is there afterwards. False when it was refused.
Future<bool> allowThroughFirewall() async {
  if (!Platform.isWindows) return true;
  // The elevated PowerShell is given the commands themselves (encoded), not a file somebody could swap
  final units = firewallScript(Platform.resolvedExecutable).codeUnits;
  final bytes = <int>[for (final u in units) ...[u & 0xFF, u >> 8]];
  final enc = base64.encode(bytes);
  try {
    await Process.run('powershell', [
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-Command',
      "Start-Process powershell -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList '-NoProfile','-EncodedCommand','$enc'",
    ]);
  } catch (_) {
    return false;
  }
  return firewallRuleExists();
}
