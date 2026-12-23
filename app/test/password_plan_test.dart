import 'package:flutter_test/flutter_test.dart';

import 'package:dronelab/comm/password_plan.dart';

void main() {
  const key = 'host:64738:RubberCat';

  test('the password is sent to begin with', () {
    expect(PasswordPlan().sends(key), true);
  });

  test('a wrong user password with a certificate and a password to drop: try again without, and remember', () {
    Set<String>? kept;
    final p = PasswordPlan(const [], (s) => kept = s);
    expect(p.rejected(key, PasswordPlan.wrongUserPassword, sentPassword: true, hasPassword: true, hasIdentity: true), true);
    expect(p.sends(key), false);
    expect(kept, {key});
    expect(p.sends('host:64738:Other'), true);
  });

  test('no retry without a certificate, or with no password in the settings', () {
    final p = PasswordPlan();
    expect(p.rejected(key, PasswordPlan.wrongUserPassword, sentPassword: true, hasPassword: true, hasIdentity: false), false);
    expect(p.rejected(key, PasswordPlan.wrongUserPassword, sentPassword: true, hasPassword: false, hasIdentity: true), false);
    expect(p.sends(key), true);
  });

  test('turned away without it too: it is sent again next time, and no retry', () {
    final p = PasswordPlan([key]);
    expect(p.sends(key), false);
    expect(p.rejected(key, PasswordPlan.wrongUserPassword, sentPassword: false, hasPassword: true, hasIdentity: true), false);
    expect(p.sends(key), true);
  });

  test('a server that wants a password gets it again', () {
    final p = PasswordPlan([key]);
    expect(p.rejected(key, PasswordPlan.wrongServerPassword, sentPassword: false, hasPassword: true, hasIdentity: true), false);
    expect(p.sends(key), true);
  });

  test('other rejections change nothing', () {
    final p = PasswordPlan([key]);
    expect(p.rejected(key, 2, sentPassword: false, hasPassword: true, hasIdentity: true), false);
    expect(p.sends(key), false);
  });
}
