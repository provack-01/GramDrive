import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/ui/auth/sign_in_flow.dart';

void main() {
  test('Telegram errors become sentences a person can act on', () {
    expect(friendlyAuthError('PHONE_NUMBER_INVALID'), contains('does not look right'));
    expect(friendlyAuthError('PHONE_CODE_INVALID'), contains('not right'));
    expect(friendlyAuthError('PHONE_CODE_EXPIRED'), contains('expired'));
    expect(friendlyAuthError('PASSWORD_HASH_INVALID'), contains('password'));
    expect(friendlyAuthError('Too Many Requests: retry after 38', waitSeconds: 38),
        contains('38 seconds'));
    expect(friendlyAuthError('Network connection lost'), contains('internet'));
    // Anything else is shown as it came.
    expect(friendlyAuthError('Something odd'), 'Something odd');
  });
}
