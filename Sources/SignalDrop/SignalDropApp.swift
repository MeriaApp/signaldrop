import AppKit
import UserNotifications

final class SignalDropApp: NSObject, NSApplicationDelegate {
    private let wifiMonitor = WiFiMonitor()
    private let networkMonitor = NetworkMonitor()
    private let notificationService = NotificationService()
    private let reviewPrompt = ReviewPromptService()
    private let eventLog = EventLog()
    private let menuBar = MenuBarController()
    private let locationManager = LocationManager()
    private let onboarding = OnboardingController()
    private let notificationSettings = NotificationSettings()
    private lazy var settingsController = SettingsController(settings: notificationSettings)
    private lazy var networkInsights = NetworkInsightsController(
        eventLog: eventLog,
        notificationSettings: notificationSettings,
        getCurrentState: { [unowned self] in self.wifiMonitor.currentState() }
    )
    private lazy var connectionQuality = ConnectionQuality(
        eventLog: eventLog,
        notificationSettings: notificationSettings
    )
    private lazy var ispReport = ISPReport(eventLog: eventLog, connectionQuality: connectionQuality)
    private lazy var ispReceipt = ISPReceipt(eventLog: eventLog, connectionQuality: connectionQuality)

    /// Disconnect notification deferral. When a disconnect fires, we
    /// schedule the notification for `minDisconnectDurationSeconds` later.
    /// If the user reconnects before the timer fires, we cancel — the
    /// drop was a phantom and the user doesn't need to be told. Keyed by
    /// `WiFiEvent.isWired` so WiFi and Ethernet drops are judged separately.
    private var pendingDisconnectTimers: [Bool: Timer] = [:]

    #if !APPSTORE
    private let webhookService = WebhookService()
    private let updater = UpdaterService()
    #endif

    private var refreshTimer: Timer?

    #if !APPSTORE
    private var deadNetworkTimer: Timer?
    private var deadNetworkSSID: String?
    private let deadNetworkTimeout: TimeInterval = 15
    #endif

    // Recent-event window used by disconnect-cause classifier
    private var lastSignalDegradedAt: Date?
    private var lastInternetLostAt: Date?
    private var ethernetLostAt: Date?
    /// Set when a "down" alert was actually shown, so the matching "back"
    /// alert (with the downtime) is shown too even if the user never opted
    /// into every reconnect. If we told you it broke, we tell you it's fixed.
    /// Keyed by `WiFiEvent.isWired`.
    private var disconnectAlertShown: [Bool: Bool] = [:]
    private var internetLostAlertShown = false
    private let causeWindow: TimeInterval = 60

    // Throttling: prevent notification spam during WiFi flapping. The
    // disconnect + connect cases are deliberately absent — phantom-drop
    // deferral already handles their spam case, and a leftover 5s throttle
    // here would silence the legitimate second drop in back-to-back modem
    // resets (the exact pattern the user needs to know about). Signal
    // degraded + internet status retain a longer throttle because RSSI +
    // path-monitor flapping is still common.
    private var lastNotificationTime: [WiFiEventType: Date] = [:]
    private let throttleIntervals: [WiFiEventType: TimeInterval] = [
        .signalDegraded: 30,
        .signalRecovered: 30,
        .internetLost: 10,
        .internetRestored: 10,
        .ssidChanged: 5,
        .powerOn: 5,
        .powerOff: 5,
    ]

    // MARK: - App Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        registerDefaults()

        // Location Services (required for SSID on macOS 14+).
        // The onboarding window does the first-launch prompt; this callback
        // refreshes the menu when the user grants or revokes permission
        // later via System Settings.
        locationManager.onAuthorizationChanged = { [weak self] authorized in
            guard let self else { return }
            self.menuBar.updateLocationAuthorized(authorized)
            let state = self.wifiMonitor.currentState()
            self.menuBar.updateWiFiState(state)
        }

        // First launch: show the SwiftUI onboarding window and let it
        // sequence the location → notifications prompts. On returning
        // launches we skip the window and silently re-read the status.
        let isFirstLaunch = !UserDefaults.standard.bool(forKey: "hasLaunchedBefore")
        if isFirstLaunch {
            UserDefaults.standard.set(true, forKey: "hasLaunchedBefore")
            onboarding.onComplete = { [weak self] in
                self?.refreshNotificationsAuthorization()
            }
            onboarding.show()
        } else {
            // Returning user — no prompts; if location was previously
            // denied, the menu will show "Disconnected" until they fix it.
            locationManager.requestAuthorization()
        }

        // Menu bar
        menuBar.setup()
        menuBar.onExportLog = { [weak self] in self?.exportLog() }
        menuBar.onCopyReceipt = { [weak self] in self?.copyReceiptToClipboard() }
        menuBar.onQuit = { NSApp.terminate(nil) }
        menuBar.onShowAbout = { [weak self] in self?.showAbout() }
        menuBar.onOpenLocationSettings = {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
                NSWorkspace.shared.open(url)
            }
        }
        menuBar.onOpenNotificationSettings = {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.notifications") {
                NSWorkspace.shared.open(url)
            }
        }
        menuBar.onShowNetworkInsights = { [weak self] in self?.networkInsights.show() }
        menuBar.onShowSettings = { [weak self] in self?.settingsController.show() }
        // Notification permission can change in System Settings at any time,
        // so re-read it whenever the menu opens rather than trusting launch state.
        menuBar.onMenuWillOpen = { [weak self] in self?.refreshNotificationsAuthorization() }

        // Settings → "Send test notification" button. Fires through the
        // same NotificationService used by real disconnects so any
        // sound / quiet-hours / per-event-toggle changes the user made
        // are honored in the preview.
        settingsController.onTestNotification = { [weak self] in
            self?.sendTestNotification()
        }

        #if !APPSTORE
        menuBar.onOpenHooksFolder = { [weak self] in self?.openHooksFolder() }
        menuBar.onDisconnect = { [weak self] in self?.disconnectFromDeadNetwork() }
        menuBar.onCheckForUpdates = { [weak self] in self?.updater.checkForUpdates(nil) }
        #else
        menuBar.onOpenWiFiSettings = { self.openWiFiSettings() }
        #endif

        // WiFi monitor
        wifiMonitor.onEvent = { [weak self] event in self?.handleEvent(event) }
        wifiMonitor.onStateChanged = { [weak self] state in
            self?.menuBar.updateWiFiState(state)
        }

        // Network monitor
        networkMonitor.onInternetStatusChanged = { [weak self] change in
            guard let self else { return }
            self.menuBar.updateInternetStatus(reachable: change.reachable)
            // An Ethernet outage is reported once, through onWiredChange.
            guard !change.overEthernet else { return }

            if !change.reachable {
                let wifiState = self.wifiMonitor.currentState()
                let currentSSID = wifiState.ssid

                #if !APPSTORE
                self.deadNetworkSSID = currentSSID
                self.startDeadNetworkTimer()
                #endif

                // With WiFi up and a working route, an internet that stops
                // answering points past the local network, to the ISP. Without
                // a route the problem is local, so the ISP isn't blamed.
                let cause = change.hasRoute ? NetworkMonitor.ispOutageCause : NetworkMonitor.noAccessCause
                let details: String? = wifiState.isConnected ? cause : nil

                self.lastInternetLostAt = change.since
                let event = WiFiEvent(type: .internetLost, ssid: currentSSID, details: details, timestamp: change.since)
                self.handleEvent(event)
            } else {
                #if !APPSTORE
                self.cancelDeadNetworkTimer()
                #endif

                let details = self.lastInternetLostAt.map {
                    WiFiMonitor.formatOfflineDuration(Date().timeIntervalSince($0))
                }
                // An outage that's over can't be what caused a later drop.
                self.lastInternetLostAt = nil
                let event = WiFiEvent(
                    type: .internetRestored,
                    ssid: self.wifiMonitor.currentState().ssid,
                    details: details
                )
                self.handleEvent(event)
            }
        }
        networkMonitor.onActiveInterfaceChanged = { [weak self] label in
            self?.menuBar.updateActiveNonWifiInterface(label)
        }
        networkMonitor.onWiredChange = { [weak self] change in
            self?.handleWiredChange(change)
        }

        // Pause monitoring while the Mac sleeps and restart it on a full wake.
        // CWWiFiClient delegates can go silent across sleep and stay silent
        // forever otherwise. didWake is not posted for background DarkWakes.
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(systemWillSleep(_:)),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(systemDidWake(_:)),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )

        // Start
        wifiMonitor.start()
        networkMonitor.start()

        // Initial state
        menuBar.updateInternetStatus(reachable: networkMonitor.isInternetReachable)
        menuBar.updateActiveNonWifiInterface(networkMonitor.activeNonWifiLabel)
        menuBar.updateLocationAuthorized(locationManager.isAuthorized)
        refreshNotificationsAuthorization()
        refreshUI()

        // Periodic refresh (30s for stats, events, and connection quality)
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.refreshUI()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        wifiMonitor.stop()
        networkMonitor.stop()
        refreshTimer?.invalidate()
    }

    @objc private func systemWillSleep(_ notification: Notification) {
        wifiMonitor.pauseForSleep()
        networkMonitor.systemWillSleep()
        // Offline time that spans sleep can't be measured, so an outage still
        // open ends here in the record and closes on wake without a duration.
        ethernetLostAt = nil
        lastInternetLostAt = nil
        for isWired in Array(pendingDisconnectTimers.keys) {
            cancelPendingDisconnect(isWired: isWired)
        }
        eventLog.log(WiFiEvent(type: .sleep))
        eventLog.flush()
    }

    @objc private func systemDidWake(_ notification: Notification) {
        wifiMonitor.restartMonitoring()
        networkMonitor.systemDidWake()
    }

    // MARK: - Event Handling

    /// Ethernet outages are logged as a disconnect/connect pair on the
    /// "Ethernet" network, so they flow through the same alerts, phantom-drop
    /// hold, History, grade and receipt as WiFi drops.
    private func handleWiredChange(_ change: NetworkMonitor.WiredChange) {
        switch change {
        case .lost(let cause):
            ethernetLostAt = Date()
            handleEvent(WiFiEvent(
                type: .disconnected,
                ssid: WiFiEvent.wiredNetworkName,
                bssid: WiFiEvent.wiredMarker,
                details: cause
            ))
        case .restored:
            let details = ethernetLostAt.map {
                WiFiMonitor.formatOfflineDuration(Date().timeIntervalSince($0))
            }
            ethernetLostAt = nil
            handleEvent(WiFiEvent(
                type: .connected,
                ssid: WiFiEvent.wiredNetworkName,
                bssid: WiFiEvent.wiredMarker,
                details: details
            ))
        }
    }

    private func handleEvent(_ event: WiFiEvent) {
        // Track signal-degraded timing for the disconnect-cause classifier.
        if event.type == .signalDegraded {
            lastSignalDegradedAt = Date()
        }

        // Classify a fresh WiFi disconnect by looking at the last 60s of events.
        // Ethernet outages arrive with their cause already known.
        let enriched: WiFiEvent
        if event.type == .disconnected, !event.isWired {
            enriched = classifyDisconnect(event)
        } else {
            enriched = event
        }

        eventLog.log(enriched)

        #if !APPSTORE
        webhookService.fire(event: event)
        #endif

        // Phantom-drop suppression: if a disconnect arrives, hold the
        // notification for `minDisconnectDurationSeconds`. If a reconnect
        // arrives within that window, cancel both — the drop was too brief
        // to matter to the user.
        if event.type == .disconnected {
            scheduleDeferredDisconnectNotification(enriched)
            refreshUI()
            return
        }
        if event.type == .connected, pendingDisconnectTimers[event.isWired] != nil {
            cancelPendingDisconnect(isWired: event.isWired)
            // Skip the reconnect notification too — pairing a phantom drop
            // with a "back online" toast is the worst of both worlds.
            refreshUI()
            return
        }

        sendNotification(for: enriched)

        // A reconnect carrying downtime details means a *real* drop was just
        // caught, reported, and recovered — the single highest-satisfaction
        // moment to ask for an App Store rating. The service self-throttles.
        if enriched.type == .connected, enriched.details != nil {
            reviewPrompt.recordCaughtDropAndMaybeAsk()
        }

        refreshUI()
    }

    /// Schedule the disconnect notification for `minDisconnectDurationSeconds`
    /// from now. If a reconnect arrives first, the timer is cancelled.
    private func scheduleDeferredDisconnectNotification(_ event: WiFiEvent) {
        cancelPendingDisconnect(isWired: event.isWired)

        let threshold = notificationSettings.minDisconnectDurationSeconds
        if threshold <= 0 {
            // User wants every drop notified — fire immediately.
            sendNotification(for: event)
            return
        }

        pendingDisconnectTimers[event.isWired] = Timer.scheduledTimer(withTimeInterval: threshold, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.pendingDisconnectTimers[event.isWired] = nil
            self.sendNotification(for: event)
        }
    }

    private func cancelPendingDisconnect(isWired: Bool) {
        pendingDisconnectTimers.removeValue(forKey: isWired)?.invalidate()
    }

    /// Apply per-event-type settings + throttle, then emit the macOS notification.
    private func sendNotification(for event: WiFiEvent) {
        // Quiet Hours suppresses every category uniformly. A 3am modem-reset
        // disconnect is exactly the thing a user enabling quiet hours wants
        // silenced; the History tab + ISP receipt still capture it.
        // Losing the internet because WiFi itself dropped is already covered by
        // the (flicker-suppressed) disconnect alert; only alert on internet loss
        // while WiFi stays connected. The event is still logged either way.
        if event.type == .internetLost, event.details == nil { return }

        let closesShownOutage: Bool
        switch event.type {
        case .connected:
            closesShownOutage = disconnectAlertShown[event.isWired] ?? false
            disconnectAlertShown[event.isWired] = false
        case .internetRestored:
            closesShownOutage = internetLostAlertShown
            internetLostAlertShown = false
        default:
            closesShownOutage = false
        }
        let userWantsAlert = closesShownOutage
            ? !notificationSettings.isInQuietHours()
            : notificationSettings.shouldNotify(for: event.type)
        guard userWantsAlert else { return }
        guard shouldNotify(for: event.type) else { return }
        lastNotificationTime[event.type] = Date()
        if event.type == .disconnected { disconnectAlertShown[event.isWired] = true }
        if event.type == .internetLost { internetLostAlertShown = true }

        let soundEnabled = notificationSettings.soundEnabled

        switch event.type {
        case .disconnected where event.isWired:
            notificationService.send(
                title: "Ethernet Offline",
                body: event.details == NetworkMonitor.ispOutageCause
                    ? "Ethernet is connected, but the internet isn\u{2019}t responding"
                    : "The Ethernet connection was lost",
                sound: soundEnabled
            )

        case .connected where event.isWired:
            notificationService.send(
                title: "Ethernet Back Online",
                body: event.details.map { "Back online \u{2014} \($0)" } ?? "Back online",
                sound: soundEnabled
            )

        case .disconnected:
            notificationService.send(
                title: "WiFi Disconnected",
                body: event.ssid.map { "Lost connection to \($0)" } ?? "WiFi connection lost",
                sound: soundEnabled
            )

        case .connected:
            let body: String
            if let details = event.details {
                body = "Back on \(event.ssid ?? "WiFi") — \(details)"
            } else {
                body = "Connected to \(event.ssid ?? "WiFi")"
            }
            notificationService.send(title: "WiFi Connected", body: body, sound: soundEnabled)

        case .ssidChanged:
            let body: String
            if let details = event.details {
                body = "Now on \(event.ssid ?? "Unknown") (\(details))"
            } else {
                body = "Switched to \(event.ssid ?? "Unknown")"
            }
            notificationService.send(title: "Network Changed", body: body, sound: soundEnabled)

        case .signalDegraded:
            notificationService.send(
                title: "WiFi Signal Weak",
                body: "Signal at \(event.rssi ?? 0) dBm — connection may drop",
                sound: soundEnabled
            )

        case .signalRecovered:
            notificationService.send(
                title: "WiFi Signal Recovered",
                body: "Signal improved to \(event.rssi ?? 0) dBm",
                sound: false
            )

        case .internetLost:
            notificationService.send(
                title: "Internet Unreachable",
                body: "Connected to \(event.ssid ?? "WiFi"), but the internet isn\u{2019}t responding",
                sound: soundEnabled
            )

        case .internetRestored:
            notificationService.send(
                title: "Internet Restored",
                body: event.details.map { "Back online \u{2014} \($0)" } ?? "Back online",
                sound: false
            )

        case .powerOff:
            notificationService.send(
                title: "WiFi Turned Off",
                body: "WiFi radio has been disabled",
                sound: soundEnabled
            )

        case .powerOn:
            notificationService.send(
                title: "WiFi Turned On",
                body: "WiFi radio enabled — searching for networks",
                sound: false
            )

        case .sleep:
            break
        }
    }

    /// Tag a disconnect with a likely-cause label based on the last 60s of events.
    private func classifyDisconnect(_ event: WiFiEvent) -> WiFiEvent {
        let now = Date()
        let cause: String?
        if let t = lastInternetLostAt, now.timeIntervalSince(t) < causeWindow {
            cause = "Internet went out first"
        } else if let t = lastSignalDegradedAt, now.timeIntervalSince(t) < causeWindow {
            cause = "Weak signal preceded drop"
        } else {
            cause = "Sudden disconnect"
        }
        return WiFiEvent(
            type: event.type,
            ssid: event.ssid,
            bssid: event.bssid,
            rssi: event.rssi,
            transmitRate: event.transmitRate,
            details: cause,
            id: event.id,
            timestamp: event.timestamp
        )
    }

    private func shouldNotify(for type: WiFiEventType) -> Bool {
        guard let lastTime = lastNotificationTime[type],
              let interval = throttleIntervals[type] else {
            return true
        }
        return Date().timeIntervalSince(lastTime) >= interval
    }

    // MARK: - Dead Network (Direct distribution only)

    #if !APPSTORE
    private func startDeadNetworkTimer() {
        cancelDeadNetworkTimer()
        let autoDisconnect = UserDefaults.standard.bool(forKey: "autoDisconnectDeadNetworks")
        guard autoDisconnect else { return }

        deadNetworkTimer = Timer.scheduledTimer(withTimeInterval: deadNetworkTimeout, repeats: false) { [weak self] _ in
            self?.handleDeadNetwork()
        }
    }

    private func cancelDeadNetworkTimer() {
        deadNetworkTimer?.invalidate()
        deadNetworkTimer = nil
        deadNetworkSSID = nil
    }

    private func handleDeadNetwork() {
        let state = wifiMonitor.currentState()
        guard state.isConnected, !networkMonitor.isInternetReachable else { return }

        let ssid = state.ssid ?? "current network"
        wifiMonitor.cycleConnection()

        notificationService.send(
            title: "Dead Network — Switching",
            body: "\(ssid) has no internet. Disconnected to find a better network.",
            sound: UserDefaults.standard.bool(forKey: "soundEnabled"),
            critical: false
        )
        deadNetworkSSID = nil
    }

    private func disconnectFromDeadNetwork() {
        let state = wifiMonitor.currentState()
        let ssid = state.ssid ?? "current network"
        wifiMonitor.disconnectFromCurrentNetwork()

        notificationService.send(
            title: "Disconnected",
            body: "Left \(ssid) — macOS will join the next available network.",
            sound: false
        )
    }

    private func openHooksFolder() {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first!
        let hooksDir = appSupport.appendingPathComponent("SignalDrop/hooks")
        NSWorkspace.shared.open(hooksDir)
    }
    #endif

    // MARK: - WiFi Settings (App Store builds — can't auto-disconnect, open settings instead)

    private func openWiFiSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.network?Wi-Fi") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - UI Refresh

    private func refreshUI() {
        // Self-heal: re-read CoreWLAN every tick so the status header can't
        // sit stale if delegate events go silent (e.g. across sleep/wake).
        menuBar.updateWiFiState(wifiMonitor.currentState())
        refreshNotificationsAuthorization()

        let events = eventLog.recentEvents(limit: 8)
        menuBar.updateRecentEvents(events)

        let stats = eventLog.todayStats()
        menuBar.updateStats(disconnects: stats.disconnects, downtime: stats.totalDowntime)

        // Connection quality grade
        let report = connectionQuality.currentReport()
        menuBar.updateConnectionQuality(report)

        // Network reliability for known networks
        let networks = eventLog.knownNetworks()
        var reliability: [(ssid: String, uptime: Double, disconnects: Int)] = []
        for ssid in networks.prefix(5) {
            let stats = connectionQuality.networkReliability(ssid: ssid)
            reliability.append((ssid: ssid, uptime: stats.uptime, disconnects: stats.disconnects))
        }
        menuBar.updateNetworkReliability(reliability)
    }

    // MARK: - Export

    private func exportLog() {
        let csv = eventLog.exportCSV()
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.commaSeparatedText]
        savePanel.nameFieldStringValue = "signaldrop-log.csv"
        savePanel.canCreateDirectories = true

        savePanel.begin { response in
            guard response == .OK, let url = savePanel.url else { return }
            try? csv.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// Copy a short paste-friendly reliability summary to the clipboard so users
    /// can drop it into ISP support chats with concrete data.
    private func copyReceiptToClipboard() {
        let text = ispReceipt.generate()
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)

        notificationService.send(
            title: "Receipt copied",
            body: "Paste it into your ISP support chat for concrete reliability data.",
            sound: false
        )
    }

    // MARK: - Test notification (§2.10)

    /// Sends a sample disconnect notification on demand. Title + body
    /// mirror the real disconnect copy so the preview is accurate; the
    /// only addition is the "(test)" suffix so the user can tell this
    /// one apart from a real event.
    private func sendTestNotification() {
        notificationService.send(
            title: "WiFi Disconnected (test)",
            body: "Test notification — real disconnects will look like this.",
            sound: notificationSettings.soundEnabled,
            critical: true
        )
    }

    // MARK: - About

    private func showAbout() {
        let info = Bundle.main.infoDictionary
        let marketing = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"

        let alert = NSAlert()
        alert.messageText = "SignalDrop"
        alert.informativeText = """
            Version \(marketing) (\(build))

            Event-driven WiFi disconnect notifier for macOS.
            Uses CoreWLAN — the OS pushes events the instant something \
            changes, so SignalDrop adds minimal overhead.

            \u{00A9} 2026 Jesse Meria
            """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")

        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
        NSApp.setActivationPolicy(.accessory)
    }

    // MARK: - Onboarding (user-triggered)

    private func showOnboardingAgain() {
        onboarding.onComplete = { [weak self] in
            guard let self else { return }
            self.menuBar.updateLocationAuthorized(self.locationManager.isAuthorized)
            self.refreshNotificationsAuthorization()
        }
        onboarding.show()
    }

    /// Asks UNUserNotificationCenter for current authorization and propagates
    /// the result to the menu and the sender without prompting the user.
    private func refreshNotificationsAuthorization() {
        notificationService.refreshAuthorizationStatus()
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let authorized = settings.authorizationStatus == .authorized
                || settings.authorizationStatus == .provisional
            DispatchQueue.main.async {
                self?.menuBar.updateNotificationsAuthorized(authorized)
            }
        }
    }

    // MARK: - Defaults

    private func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            "soundEnabled": true,
            "signalWarningsEnabled": true,
            "autoDisconnectDeadNetworks": true,
        ])
    }
}
