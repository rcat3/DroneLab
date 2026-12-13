/// Whether to send the password when logging in to a Mumble server.
///
/// A name registered on the server with a certificate has no password, and the server checks a password it is
/// given before the certificate: so a password left in the settings keeps a registered user out ("Wrong
/// certificate or password for existing user"). The app can't know before logging in whether a name is
/// registered, so it sends the password, and if that is turned away as a wrong user password while we have an
/// identity certificate, tries once more without it. If that gets in, it stays without the password for that
/// server and name. Plain Dart, so it can be tested on a computer.
library;

class PasswordPlan {
  /// Mumble.proto's Reject types.
  static const wrongUserPassword = 3, wrongServerPassword = 4;

  final Set<String> _without;

  /// Called when what's remembered changes, with it, to be kept.
  final void Function(Set<String> without)? onChanged;

  PasswordPlan([Iterable<String> without = const [], this.onChanged]) : _without = {...without};

  /// The key for a server and the name used there.
  static String keyOf(String host, int port, String username) => '$host:$port:$username';

  /// Whether to send the password to [key].
  bool sends(String key) => !_without.contains(key);

  /// A login to [key] was turned away with [rejectType] ([sentPassword]: it had the password; [hasPassword]: there is
  /// one in the settings; [hasIdentity]: we present a certificate). Returns whether to try again at once, without
  /// the password.
  bool rejected(String key, int? rejectType,
      {required bool sentPassword, required bool hasPassword, required bool hasIdentity}) {
    if (rejectType == wrongUserPassword && sentPassword && hasPassword && hasIdentity) {
      _without.add(key);
      onChanged?.call({..._without});
      return true;
    }
    // Without it and still no, or the server wants one: back to sending it
    if (rejectType == wrongUserPassword || rejectType == wrongServerPassword) {
      if (_without.remove(key)) onChanged?.call({..._without});
    }
    return false;
  }
}
