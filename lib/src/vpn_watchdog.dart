/// Chien de garde du tunnel (Android, iOS) : coupe le VPN quand l'application
/// meurt sans prévenir (crash, tuée depuis le sélecteur d'apps).
///
/// L'application émet un signal de vie toutes les [heartbeatInterval] tant que
/// le chien de garde est actif ; le côté VPN vérifie toutes les
/// [checkInterval] et coupe le tunnel si le dernier signal date de plus de
/// [staleAfter]. Tant qu'aucun signal n'a été reçu depuis l'armement, la
/// coupure attend [startupGrace] ; dès le premier signal, la règle normale
/// s'applique.
class VpnWatchdogConfig {
  /// Période d'émission du signal de vie par l'application.
  static const Duration defaultHeartbeatInterval = Duration(seconds: 10);

  /// Période de vérification côté VPN (≤ 30 s demandé).
  static const Duration defaultCheckInterval = Duration(seconds: 15);

  /// Âge au-delà duquel le signal est périmé (> 3 signaux manqués).
  static const Duration defaultStaleAfter = Duration(seconds: 35);

  /// Marge après l'armement tant qu'aucun signal n'a été reçu (app qui n'a
  /// pas encore armé le chien de garde). Couvre l'établissement du tunnel :
  /// LavControl abandonne une connexion au bout de 45 s.
  static const Duration defaultStartupGrace = Duration(seconds: 60);

  final Duration heartbeatInterval;
  final Duration checkInterval;
  final Duration staleAfter;
  final Duration startupGrace;

  const VpnWatchdogConfig({
    this.heartbeatInterval = defaultHeartbeatInterval,
    this.checkInterval = defaultCheckInterval,
    this.staleAfter = defaultStaleAfter,
    this.startupGrace = defaultStartupGrace,
  });

  /// Vérifie la cohérence : le signal doit être nettement plus fréquent que le
  /// seuil de péremption, sinon le tunnel serait coupé alors que l'app vit.
  void validate() {
    if (heartbeatInterval <= Duration.zero ||
        checkInterval <= Duration.zero ||
        startupGrace < Duration.zero) {
      throw ArgumentError('Watchdog durations must be positive');
    }
    if (staleAfter < heartbeatInterval * 2) {
      throw ArgumentError(
          'staleAfter must be at least twice heartbeatInterval');
    }
  }

  Map<String, int> toArguments() => {
        "checkIntervalMs": checkInterval.inMilliseconds,
        "staleAfterMs": staleAfter.inMilliseconds,
        "startupGraceMs": startupGrace.inMilliseconds,
      };
}

/// Règle de péremption, identique côté natif (Android `VpnWatchdog.shouldCut`,
/// iOS `PacketTunnelProvider.watchdogShouldCut`) : instants en millisecondes.
///
/// Un signal antérieur à l'armement (reste d'une session précédente) ne compte
/// pas : sans signal depuis l'armement, coupure après [startupGraceMs] ; sinon,
/// coupure dès que le dernier signal a plus de [staleAfterMs].
bool vpnWatchdogShouldCut({
  required int nowMs,
  required int armedAtMs,
  required int? lastHeartbeatMs,
  required int staleAfterMs,
  required int startupGraceMs,
}) {
  if (lastHeartbeatMs == null || lastHeartbeatMs < armedAtMs) {
    return nowMs - armedAtMs >= startupGraceMs;
  }
  return nowMs - lastHeartbeatMs > staleAfterMs;
}
