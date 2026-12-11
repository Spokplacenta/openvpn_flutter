//
//  PacketTunnelProvider.swift
//  VPNExtension
//
//  Created by Mochamad Nizwar Syafuan on 31/12/21.
//

import NetworkExtension
import OpenVPNAdapter
import os.log

extension NEPacketTunnelFlow: OpenVPNAdapterPacketFlow {}

class PacketTunnelProvider: NEPacketTunnelProvider {
    
    lazy var vpnAdapter: OpenVPNAdapter = {
        let adapter = OpenVPNAdapter()
        adapter.delegate = self
        return adapter
    }()
    
    let vpnReachability = OpenVPNReachability()
    var providerManager: NETunnelProviderManager!
    
    var startHandler: ((Error?) -> Void)?
    var stopHandler: (() -> Void)?
    var groupIdentifier: String?
    
    static var connectionIndex = 0;
    static var timeOutEnabled = true;

    // Chien de garde : coupe le tunnel quand l'app meurt sans prévenir (crash, tuée
    // depuis le sélecteur d'apps). Le plugin openvpn_flutter (OpenVPN.startWatchdog)
    // écrit ces clés dans l'UserDefaults de l'App Group : signal de vie toutes les 10 s.
    // Valeurs par défaut identiques à VpnWatchdogConfig côté Dart.
    static let watchdogEnabledKey = "watchdog_enabled"
    static let watchdogHeartbeatKey = "watchdog_heartbeat_ms"
    static let watchdogCheckIntervalKey = "watchdog_check_interval_ms"
    static let watchdogStaleAfterKey = "watchdog_stale_after_ms"
    static let watchdogStartupGraceKey = "watchdog_startup_grace_ms"
    static let watchdogDefaultCheckIntervalMs = 15_000
    static let watchdogDefaultStaleAfterMs = 35_000
    static let watchdogDefaultStartupGraceMs = 60_000

    private var watchdogTimer: DispatchSourceTimer?
    private var watchdogArmedAtMs: Int64 = 0
    
    func loadProviderManager(completion:@escaping (_ error : Error?) -> Void)  {
        NETunnelProviderManager.loadAllFromPreferences { (managers, error)  in
            if error == nil {
                self.providerManager = managers?.first ?? NETunnelProviderManager()
                completion(nil)
            } else {
                completion(error)
            }
        }
    }
    
    override func startTunnel(options: [String : NSObject]?, completionHandler: @escaping (Error?) -> Void) { 
        guard
            let protocolConfiguration = protocolConfiguration as? NETunnelProviderProtocol,
            let providerConfiguration = protocolConfiguration.providerConfiguration
        else {
            fatalError()
        }
        guard let ovpnFileContent: Data = providerConfiguration["config"] as? Data else {
            fatalError()
        }
        
        guard let groupIdentifier: Data = providerConfiguration["groupIdentifier"] as? Data else{
            fatalError()
        }
        self.groupIdentifier = String(decoding: groupIdentifier, as: UTF8.self)
                    
        let configuration = OpenVPNConfiguration()
        configuration.fileContent = ovpnFileContent
        configuration.tunPersist = false
        
        // Apply OpenVPN configuration.
        let properties: OpenVPNConfigurationEvaluation
        do {
            properties = try vpnAdapter.apply(configuration: configuration)
        } catch {
            completionHandler(error)
            return
        }
        
        if !properties.autologin {
            guard let username = options?["username"] as? String, let password = options?["password"] as? String else {
                fatalError()
            }
            let credentials = OpenVPNCredentials()
            credentials.username = username
            credentials.password = password
            do {
                try vpnAdapter.provide(credentials: credentials)
            } catch {
                completionHandler(error)
                return
            }
        }
        
        vpnReachability.startTracking { [weak self] status in
            guard status == .reachableViaWiFi else { return }
            self?.vpnAdapter.reconnect(afterTimeInterval: 5)
        }
        startHandler = completionHandler
        startWatchdog()
        vpnAdapter.connect(using: packetFlow)
    }

    /// Règle identique au Dart (vpnWatchdogShouldCut) : instants en millisecondes.
    /// Un signal antérieur au démarrage du tunnel (reste d'une session précédente) ne
    /// compte pas : sans signal depuis le démarrage, coupure après la marge ; dès le
    /// premier signal, coupure quand il a plus de staleAfterMs.
    static func watchdogShouldCut(nowMs: Int64, armedAtMs: Int64, lastHeartbeatMs: Int64?,
                                  staleAfterMs: Int64, startupGraceMs: Int64) -> Bool {
        guard let lastHeartbeatMs = lastHeartbeatMs, lastHeartbeatMs >= armedAtMs else {
            return nowMs - armedAtMs >= startupGraceMs
        }
        return nowMs - lastHeartbeatMs > staleAfterMs
    }

    private static func nowMs() -> Int64 {
        return Int64(Date().timeIntervalSince1970 * 1000)
    }

    private func watchdogSetting(_ defaults: UserDefaults?, _ key: String, _ fallback: Int) -> Int {
        let value = defaults?.integer(forKey: key) ?? 0
        return value > 0 ? value : fallback
    }

    private func startWatchdog() {
        stopWatchdog()
        let intervalMs = watchdogSetting(UserDefaults(suiteName: groupIdentifier),
                                         PacketTunnelProvider.watchdogCheckIntervalKey,
                                         PacketTunnelProvider.watchdogDefaultCheckIntervalMs)
        watchdogArmedAtMs = PacketTunnelProvider.nowMs()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + .milliseconds(intervalMs),
                       repeating: .milliseconds(intervalMs), leeway: .seconds(1))
        timer.setEventHandler { [weak self] in self?.checkWatchdog() }
        timer.resume()
        watchdogTimer = timer
    }

    private func stopWatchdog() {
        watchdogTimer?.cancel()
        watchdogTimer = nil
    }

    private func checkWatchdog() {
        let defaults = UserDefaults(suiteName: groupIdentifier)
        guard defaults?.bool(forKey: PacketTunnelProvider.watchdogEnabledKey) == true else { return }
        let lastHeartbeatMs = (defaults?.object(forKey: PacketTunnelProvider.watchdogHeartbeatKey) as? NSNumber)?.int64Value
        let staleAfterMs = watchdogSetting(defaults, PacketTunnelProvider.watchdogStaleAfterKey,
                                           PacketTunnelProvider.watchdogDefaultStaleAfterMs)
        let startupGraceMs = watchdogSetting(defaults, PacketTunnelProvider.watchdogStartupGraceKey,
                                             PacketTunnelProvider.watchdogDefaultStartupGraceMs)
        guard PacketTunnelProvider.watchdogShouldCut(nowMs: PacketTunnelProvider.nowMs(),
                                                     armedAtMs: watchdogArmedAtMs,
                                                     lastHeartbeatMs: lastHeartbeatMs,
                                                     staleAfterMs: Int64(staleAfterMs),
                                                     startupGraceMs: Int64(startupGraceMs)) else { return }
        os_log("Watchdog: no heartbeat from app, stopping tunnel", type: .error)
        // Le minuteur est arrêté par stopTunnel, appelé en retour par le système.
        cancelTunnelWithError(nil)
    }
    
    @objc func stopVPN() {
        loadProviderManager { (err :Error?) in
            if err == nil {
                self.providerManager.connection.stopVPNTunnel();
            }
        }
    }
    
    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        stopHandler = completionHandler
        stopWatchdog()
        if vpnReachability.isTracking {
            vpnReachability.stopTracking()
        }
        vpnAdapter.disconnect()
    }
    
    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)? = nil) {
        if String(data: messageData, encoding: .utf8) == "OPENVPN_STATS" {            
            var toSave = ""
            let formatter = DateFormatter();
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss";            
            toSave += UserDefaults.init(suiteName: groupIdentifier)?.string(forKey: "connected_on") ?? ""
            toSave+="_"
            toSave += String(vpnAdapter.interfaceStatistics.packetsIn)
            toSave+="_"
            toSave += String(vpnAdapter.interfaceStatistics.packetsOut)
            toSave+="_"
            toSave += String(vpnAdapter.interfaceStatistics.bytesIn)
            toSave+="_"
            toSave += String(vpnAdapter.interfaceStatistics.bytesOut)
            UserDefaults.init(suiteName: groupIdentifier)?.setValue(toSave, forKey: "connectionUpdate")
        }
    }
}

extension PacketTunnelProvider: OpenVPNAdapterDelegate {
    func openVPNAdapter(_ openVPNAdapter: OpenVPNAdapter, configureTunnelWithNetworkSettings networkSettings: NEPacketTunnelNetworkSettings?, completionHandler: @escaping (Error?) -> Void) {
        networkSettings?.dnsSettings?.matchDomains = [""]
        setTunnelNetworkSettings(networkSettings, completionHandler: completionHandler)
    }
     
    
    func _updateEvent(_ event: OpenVPNAdapterEvent, openVPNAdapter: OpenVPNAdapter) {
        var toSave = ""
        let formatter = DateFormatter();
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss";
        switch event {
        case .connected:
            toSave = "CONNECTED"
            UserDefaults.init(suiteName: groupIdentifier)?.setValue(formatter.string(from: Date.now), forKey: "connected_on")
            break
        case .disconnected:
            toSave = "DISCONNECTED"
            break
        case .connecting:
            toSave = "CONNECTING"
            break
        case .reconnecting:
            toSave = "RECONNECTING"
            break
        case .info:
            toSave = "CONNECTED"
            break
        default:
            UserDefaults.init(suiteName: groupIdentifier)?.removeObject(forKey: "connected_on")
            toSave = "INVALID"
        }
        UserDefaults.init(suiteName: groupIdentifier)?.setValue(toSave, forKey: "vpnStage")
    }
    
    func openVPNAdapter(_ openVPNAdapter: OpenVPNAdapter, handleEvent event: OpenVPNAdapterEvent, message: String?) {
        PacketTunnelProvider.timeOutEnabled = true;
        _updateEvent(event, openVPNAdapter: openVPNAdapter)
        switch event {
        case .connected:
            PacketTunnelProvider.timeOutEnabled = false;
            if reasserting {
                reasserting = false
            }
            guard let startHandler = startHandler else { return }
            startHandler(nil)
            self.startHandler = nil
            break
        case .disconnected:
            PacketTunnelProvider.timeOutEnabled = false;
            guard let stopHandler = stopHandler else { return }
            if vpnReachability.isTracking {
                vpnReachability.stopTracking()
            }
            stopHandler()
            self.stopHandler = nil
            break
        case .reconnecting:
            reasserting = true
            break
        default:
            break
        }
    }
    
    func openVPNAdapter(_ openVPNAdapter: OpenVPNAdapter, handleError error: Error) {
        guard let fatal = (error as NSError).userInfo[OpenVPNAdapterErrorFatalKey] as? Bool, fatal == true else {
            return
        }
        if vpnReachability.isTracking {
            vpnReachability.stopTracking()
        }
        if let startHandler = startHandler {
            startHandler(error)
            self.startHandler = nil
        } else {
            cancelTunnelWithError(error)
        }
    }
    
    func openVPNAdapter(_ openVPNAdapter: OpenVPNAdapter, handleLogMessage logMessage: String) {
    }
}
