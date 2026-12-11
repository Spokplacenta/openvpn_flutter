import 'package:flutter_test/flutter_test.dart';
import 'package:openvpn_flutter/src/vpn_watchdog.dart';

void main() {
  group('vpnWatchdogShouldCut', () {
    const staleAfterMs = 35000;
    const startupGraceMs = 60000;
    const armedAtMs = 1000000;

    bool shouldCut(int nowMs, int? lastHeartbeatMs) => vpnWatchdogShouldCut(
          nowMs: nowMs,
          armedAtMs: armedAtMs,
          lastHeartbeatMs: lastHeartbeatMs,
          staleAfterMs: staleAfterMs,
          startupGraceMs: startupGraceMs,
        );

    test('never cuts during the startup grace, even without heartbeat', () {
      expect(shouldCut(armedAtMs, null), isFalse);
      expect(shouldCut(armedAtMs + startupGraceMs - 1, null), isFalse);
    });

    test('cuts after the grace when no heartbeat was ever received', () {
      expect(shouldCut(armedAtMs + startupGraceMs, null), isTrue);
    });

    test('the first heartbeat ends the grace: silence then cuts', () {
      const firstBeat = armedAtMs + 5000;
      expect(shouldCut(firstBeat + staleAfterMs, firstBeat), isFalse);
      expect(shouldCut(firstBeat + staleAfterMs + 1, firstBeat), isTrue);
      // Bien avant la fin de la marge de 60 s.
      expect(
          firstBeat + staleAfterMs + 1 - armedAtMs, lessThan(startupGraceMs));
    });

    test('a heartbeat written at arming time counts', () {
      expect(shouldCut(armedAtMs + staleAfterMs + 1, armedAtMs), isTrue);
    });

    test('a heartbeat older than arming (previous session) is ignored', () {
      const leftover = armedAtMs - 1000;
      expect(shouldCut(armedAtMs + startupGraceMs - 1, leftover), isFalse);
      expect(shouldCut(armedAtMs + startupGraceMs, leftover), isTrue);
    });

    test('app killed 8 s after start: cut within staleAfter + one check', () {
      const checkIntervalMs = 15000;
      const killAt = armedAtMs + 8000;
      const lastBeat = killAt;
      var tick = armedAtMs + checkIntervalMs;
      while (!shouldCut(tick, lastBeat)) {
        tick += checkIntervalMs;
      }
      expect(tick - killAt, lessThanOrEqualTo(staleAfterMs + checkIntervalMs));
      expect(tick - killAt, lessThan(startupGraceMs - 8000));
    });

    test('keeps the tunnel while the heartbeat is fresh', () {
      const now = armedAtMs + 120000;
      expect(shouldCut(now, now - 10000), isFalse);
      expect(shouldCut(now, now - staleAfterMs), isFalse);
    });

    test('cuts when the heartbeat is stale', () {
      const now = armedAtMs + 120000;
      expect(shouldCut(now, now - staleAfterMs - 1), isTrue);
    });

    test('a heartbeat in the future (clock change) is not stale', () {
      const now = armedAtMs + 120000;
      expect(shouldCut(now, now + 5000), isFalse);
    });
  });

  group('VpnWatchdogConfig', () {
    test('defaults check at most every 30 s and tolerate missed beats', () {
      const config = VpnWatchdogConfig();
      expect(
          config.checkInterval, lessThanOrEqualTo(const Duration(seconds: 30)));
      expect(config.staleAfter, greaterThan(config.heartbeatInterval * 3));
      expect(config.validate, returnsNormally);
      expect(config.toArguments(), {
        'checkIntervalMs': 15000,
        'staleAfterMs': 35000,
        'startupGraceMs': 60000,
      });
    });

    test('rejects a stale threshold too close to the heartbeat period', () {
      const config = VpnWatchdogConfig(
        heartbeatInterval: Duration(seconds: 20),
        staleAfter: Duration(seconds: 30),
      );
      expect(config.validate, throwsArgumentError);
    });

    test('rejects non-positive periods', () {
      const config = VpnWatchdogConfig(checkInterval: Duration.zero);
      expect(config.validate, throwsArgumentError);
    });
  });
}
