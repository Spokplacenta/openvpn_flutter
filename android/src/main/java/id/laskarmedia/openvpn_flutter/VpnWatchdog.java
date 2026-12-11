package id.laskarmedia.openvpn_flutter;

import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.util.Log;

/**
 * Chien de garde du tunnel : coupe le VPN quand l'application meurt sans prévenir.
 *
 * OpenVPNService (ics-openvpn) n'a pas d'android:process : il tourne dans le processus
 * de l'application et, en service de premier plan, survit à la fermeture de l'app depuis
 * le sélecteur d'apps. Ce qui meurt alors, c'est le moteur Flutter (le Dart). Le signal de
 * vie est donc émis par le Dart et vérifié ici, en mémoire, dans le même processus que le
 * service : pas de stockage partagé ni d'IPC. Si le processus entier meurt (crash natif),
 * OpenVPNService et le binaire openvpn (même groupe de processus) meurent avec lui.
 *
 * Règle identique au Dart (vpn_watchdog.dart, vpnWatchdogShouldCut). L'armement vient de l'app
 * vivante et compte comme premier signal : la marge de démarrage ne joue donc pas ici.
 */
final class VpnWatchdog {
    private static final String TAG = "OpenVPNWatchdog";

    interface StopAction {
        void stop();
    }

    private final Handler handler = new Handler(Looper.getMainLooper());
    private final StopAction stopAction;
    private final Runnable check = this::check;

    private boolean armed;
    private long armedAtMs;
    private long lastHeartbeatMs;
    private long checkIntervalMs;
    private long staleAfterMs;
    private long startupGraceMs;

    VpnWatchdog(StopAction stopAction) {
        this.stopAction = stopAction;
    }

    static boolean shouldCut(long nowMs, long armedAtMs, Long lastHeartbeatMs,
                             long staleAfterMs, long startupGraceMs) {
        if (lastHeartbeatMs == null || lastHeartbeatMs < armedAtMs) {
            return nowMs - armedAtMs >= startupGraceMs;
        }
        return nowMs - lastHeartbeatMs > staleAfterMs;
    }

    void start(long checkIntervalMs, long staleAfterMs, long startupGraceMs) {
        handler.removeCallbacks(check);
        this.checkIntervalMs = checkIntervalMs;
        this.staleAfterMs = staleAfterMs;
        this.startupGraceMs = startupGraceMs;
        armedAtMs = SystemClock.elapsedRealtime();
        lastHeartbeatMs = armedAtMs;
        armed = true;
        handler.postDelayed(check, checkIntervalMs);
    }

    void heartbeat() {
        lastHeartbeatMs = SystemClock.elapsedRealtime();
    }

    void stop() {
        armed = false;
        handler.removeCallbacks(check);
    }

    private void check() {
        if (!armed) return;
        long now = SystemClock.elapsedRealtime();
        if (shouldCut(now, armedAtMs, lastHeartbeatMs, staleAfterMs, startupGraceMs)) {
            Log.w(TAG, "No heartbeat from app for " + (now - lastHeartbeatMs) / 1000
                    + " s, stopping VPN");
            stop();
            stopAction.stop();
            return;
        }
        handler.postDelayed(check, checkIntervalMs);
    }
}
