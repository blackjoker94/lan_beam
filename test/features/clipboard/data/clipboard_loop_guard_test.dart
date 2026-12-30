import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/features/clipboard/data/datasource/clipboard_loop_guard.dart';

void main() {
  late DateTime currentTime;
  late ClipboardLoopGuard guard;

  setUp(() {
    currentTime = DateTime(2026, 12, 29, 12, 0, 0);
    guard = ClipboardLoopGuard(
      suppressionWindow: const Duration(seconds: 15),
      now: () => currentTime,
    );
  });

  test('computes deterministic lowercase 64-char SHA-256 digest', () {
    final hash = ClipboardLoopGuard.computeSha256('hello');
    expect(
      hash,
      equals(
        '2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824',
      ),
    );
  });

  test('suppresses echo immediately after receiving remote clipboard text', () {
    final hash = ClipboardLoopGuard.computeSha256('from-pc');
    guard.recordRemoteReceived(hash);

    expect(guard.shouldSuppressAutoSync(hash), isTrue);
  });

  test('suppresses duplicate send after outbound push', () {
    final hash = ClipboardLoopGuard.computeSha256('from-phone');
    guard.recordOutboundSent(hash);

    expect(guard.shouldSuppressAutoSync(hash), isTrue);
  });

  test('allows distinct newly copied text through immediately', () {
    guard.recordRemoteReceived(ClipboardLoopGuard.computeSha256('old'));
    final nextHash = ClipboardLoopGuard.computeSha256('new-user-copy');

    expect(guard.shouldSuppressAutoSync(nextHash), isFalse);
  });

  test('expires old remote hash after suppressionWindow when local clipboard changed', () {
    final oldHash = ClipboardLoopGuard.computeSha256('first');
    final otherHash = ClipboardLoopGuard.computeSha256('second');

    guard.recordRemoteReceived(oldHash);
    guard.markLocalObserved(otherHash);
    expect(guard.shouldSuppressAutoSync(oldHash), isTrue);

    currentTime = currentTime.add(const Duration(seconds: 16));
    expect(guard.shouldSuppressAutoSync(oldHash), isFalse);
  });
}
