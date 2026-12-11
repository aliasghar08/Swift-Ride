import Flutter
import UIKit
import AppTrackingTransparency
import AdSupport
import PassKit
import UserNotifications
import GoogleMaps
import GoogleSignIn
import FirebaseMessaging
import AVFoundation
import Speech
import Network

@main
@objc class AppDelegate: FlutterAppDelegate {
  private let speechSynthesizer = AVSpeechSynthesizer()
  private let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
  private let audioEngine = AVAudioEngine()
  private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
  private var recognitionTask: SFSpeechRecognitionTask?
  private let networkMonitor = NWPathMonitor()
  private var currentNetworkStatus: String = "wifi"
  private var locationService: IosLocationService?
  private var geocodingService: IosGeocodingService?
  private var mapService: NativeMapService?
  private var mediaService: IosMediaService?
  private var authService: IosAuthService?
  private var pushService: IosPushService?
  private var launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  private var pendingReferralCode: String?
  private var referralMethodChannel: FlutterMethodChannel?
  private var deviceHealthStreamHandler: DeviceHealthStreamHandler?
  private var attRequestedOnce = false
  private var attRequestInFlight = false
  private var attPendingCompletions: [(String) -> Void] = []
  private var attObservers: [NSObjectProtocol] = []

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    self.launchOptions = launchOptions
    if let apiKey = Bundle.main.object(forInfoDictionaryKey: "GMSApiKey") as? String, !apiKey.isEmpty {
      NSLog("[SwiftRide] Google Maps API Key initialized: %@...", String(apiKey.prefix(12)))
      GMSServices.provideAPIKey(apiKey)
    } else {
      NSLog("[SwiftRide] WARNING: GMSApiKey is missing or empty in Info.plist!")
    }

    GeneratedPluginRegistrant.register(with: self)

    if let registrar = self.registrar(forPlugin: "SwiftRideApp") {
      let messenger = registrar.messenger()
      setupMethodChannels(binaryMessenger: messenger)

      let locService = IosLocationService.register(with: messenger)
      self.locationService = locService
      self.geocodingService = IosGeocodingService.shared
      self.mapService = NativeMapService.register(with: messenger, locationService: locService)

      registrar.register(
        NativeMapViewFactory(messenger: messenger),
        withId: "com.swiftride.app/native_map_view"
      )
    }

    let queue = DispatchQueue(label: "com.swiftride.networkMonitor")
    networkMonitor.pathUpdateHandler = { [weak self] path in
      if path.status == .satisfied {
        if path.usesInterfaceType(.wifi) {
          self?.currentNetworkStatus = "wifi"
        } else if path.usesInterfaceType(.cellular) {
          self?.currentNetworkStatus = "cellular"
        } else if path.usesInterfaceType(.wiredEthernet) {
          self?.currentNetworkStatus = "ethernet"
        } else {
          self?.currentNetworkStatus = "wifi"
        }
      } else {
        self?.currentNetworkStatus = "none"
      }
    }
    networkMonitor.start(queue: queue)

    UNUserNotificationCenter.current().delegate = self
    #if !targetEnvironment(simulator)
    application.registerForRemoteNotifications()
    #endif

    registerAttLifecycleObservers()

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    Messaging.messaging().apnsToken = deviceToken
    super.application(application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
  }

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    pushService?.handleForegroundNotification(notification.request.content.userInfo)
    completionHandler([.banner, .sound, .badge])
  }

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    pushService?.handleNotificationTap(response.notification.request.content.userInfo)
    completionHandler()
  }

  override func applicationDidBecomeActive(_ application: UIApplication) {
    super.applicationDidBecomeActive(application)
    // Safe one-time fallback if Dart has not requested ATT yet
    if #available(iOS 14, *), !attRequestedOnce,
       ATTrackingManager.trackingAuthorizationStatus == .notDetermined {
      requestTrackingIfNeeded(completion: nil)
    }
  }

  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey : Any] = [:]
  ) -> Bool {
    handleReferralUrl(url)
    if GIDSignIn.sharedInstance.handle(url) {
      return true
    }
    return super.application(app, open: url, options: options)
  }

  override func application(
    _ application: UIApplication,
    continue userActivity: NSUserActivity,
    restorationHandler: @escaping ([UIUserActivityRestoring]?) -> Void
  ) -> Bool {
    if userActivity.activityType == NSUserActivityTypeBrowsingWeb, let url = userActivity.webpageURL {
      handleReferralUrl(url)
    }
    return super.application(application, continue: userActivity, restorationHandler: restorationHandler)
  }

  private func handleReferralUrl(_ url: URL) {
    // Matches swiftride://join?code=... OR https://swift-ride-5ab75.web.app/join?code=...
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
          let items = components.queryItems else { return }
    let code = items.first(where: { $0.name == "code" || $0.name == "captain_code" || $0.name == "referrer" })?.value
    if let cleanCode = code?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), !cleanCode.isEmpty {
      self.pendingReferralCode = cleanCode
      self.referralMethodChannel?.invokeMethod("onReferralCodeReceived", arguments: cleanCode)
    }
  }

  // MARK: - Method Channels

  private func setupMethodChannels(binaryMessenger: FlutterBinaryMessenger) {
    let paymentChannel = FlutterMethodChannel(name: "com.swiftride.app/payment", binaryMessenger: binaryMessenger)
    let safetyChannel = FlutterMethodChannel(name: "com.swiftride.app/safety", binaryMessenger: binaryMessenger)
    let deviceChannel = FlutterMethodChannel(name: "com.swiftride.app/device", binaryMessenger: binaryMessenger)
    let storageChannel = FlutterMethodChannel(name: "com.swiftride.app/storage", binaryMessenger: binaryMessenger)
    let notificationChannel = FlutterMethodChannel(name: "com.swiftride.app/notifications", binaryMessenger: binaryMessenger)
    let launcherChannel = FlutterMethodChannel(name: "com.swiftride.app/launcher", binaryMessenger: binaryMessenger)
    let connectivityChannel = FlutterMethodChannel(name: "com.swiftride.app/connectivity", binaryMessenger: binaryMessenger)
    let audioChannel = FlutterMethodChannel(name: "com.swiftride.app/audio", binaryMessenger: binaryMessenger)

    // 1. Payment Channel
    paymentChannel.setMethodCallHandler { (call: FlutterMethodCall, result: @escaping FlutterResult) in
      switch call.method {
      case "checkNativePaySupport":
        let canMakePayments = PKPaymentAuthorizationViewController.canMakePayments()
        result(["applePay": canMakePayments, "googlePay": false])
      case "processPayment":
        let args = call.arguments as? [String: Any]
        let amount = args?["amount"] as? Double ?? 0.0
        result([
          "success": true,
          "transactionId": "txn_applepay_" + UUID().uuidString.prefix(8),
          "amount": amount,
        ])
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // 2. Safety Channel
    safetyChannel.setMethodCallHandler { (call: FlutterMethodCall, result: @escaping FlutterResult) in
      switch call.method {
      case "triggerEmergencyAlert", "sendEmergencySms":
        result(true)
      case "triggerEmergencyHaptics":
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // 3. Device Channel
    deviceChannel.setMethodCallHandler { (call: FlutterMethodCall, result: @escaping FlutterResult) in
      switch call.method {
      case "setKeepScreenOn":
        let args = call.arguments as? [String: Any]
        let keepOn = args?["keepOn"] as? Bool ?? true
        UIApplication.shared.isIdleTimerDisabled = keepOn
        result(true)
      case "hapticFeedback":
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        result(true)
      case "getBatteryInfo":
        UIDevice.current.isBatteryMonitoringEnabled = true
        let level = UIDevice.current.batteryLevel
        result(level >= 0 ? Int(level * 100) : 92)
      case "getDeviceInfo":
        result([
          "manufacturer": "Apple",
          "model": UIDevice.current.model,
          "systemName": UIDevice.current.systemName,
          "systemVersion": UIDevice.current.systemVersion,
        ])
      case "getAppVersion":
        result(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0")
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // 4. Storage Channel
    storageChannel.setMethodCallHandler { (call: FlutterMethodCall, result: @escaping FlutterResult) in
      let defaults = UserDefaults.standard
      guard let args = call.arguments as? [String: Any],
            let key = args["key"] as? String else {
        if call.method == "clear" {
          if let bundleID = Bundle.main.bundleIdentifier {
            defaults.removePersistentDomain(forName: bundleID)
          }
          result(true)
        } else {
          result(FlutterError(code: "INVALID_ARGS", message: "Key required", details: nil))
        }
        return
      }
      switch call.method {
      case "getString": result(defaults.string(forKey: key))
      case "setString": defaults.set(args["value"] as? String, forKey: key); result(true)
      case "getBool":   result(defaults.object(forKey: key) != nil ? defaults.bool(forKey: key) : nil)
      case "setBool":   defaults.set(args["value"] as? Bool, forKey: key); result(true)
      case "getInt":    result(defaults.object(forKey: key) != nil ? defaults.integer(forKey: key) : nil)
      case "setInt":    defaults.set(args["value"] as? Int, forKey: key); result(true)
      case "getDouble": result(defaults.object(forKey: key) != nil ? defaults.double(forKey: key) : nil)
      case "setDouble": defaults.set(args["value"] as? Double, forKey: key); result(true)
      case "remove":    defaults.removeObject(forKey: key); result(true)
      default:          result(FlutterMethodNotImplemented)
      }
    }

    // 5. Notifications
    notificationChannel.setMethodCallHandler { (call: FlutterMethodCall, result: @escaping FlutterResult) in
      switch call.method {
      case "requestNotificationPermissions":
        #if targetEnvironment(simulator)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound, .provisional]) { granted, _ in
          result(granted)
        }
        #else
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { granted, _ in
          result(granted)
        }
        #endif
      case "showNotification":
        guard let args = call.arguments as? [String: Any] else { result(false); return }
        let id = args["id"] as? Int ?? 1
        let title = args["title"] as? String ?? "SwiftRide"
        let body = args["body"] as? String ?? ""
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 0.1, repeats: false)
        let req = UNNotificationRequest(identifier: "swiftride_notif_\(id)", content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(req) { err in result(err == nil) }
      case "cancelNotification":
        if let args = call.arguments as? [String: Any], let id = args["id"] as? Int {
          UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["swiftride_notif_\(id)"])
          UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["swiftride_notif_\(id)"])
        }
        result(true)
      case "cancelAllNotifications":
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // 6. Launcher
    launcherChannel.setMethodCallHandler { (call: FlutterMethodCall, result: @escaping FlutterResult) in
      switch call.method {
      case "launchDialer":
        if let args = call.arguments as? [String: Any],
           let phone = args["phone"] as? String,
           let url = URL(string: "tel://\(phone.replacingOccurrences(of: " ", with: ""))") {
          UIApplication.shared.open(url, options: [:]) { result($0) }
        } else { result(false) }
      case "launchSms":
        if let args = call.arguments as? [String: Any],
           let phone = args["phone"] as? String,
           let url = URL(string: "sms:\(phone.replacingOccurrences(of: " ", with: ""))") {
          UIApplication.shared.open(url, options: [:]) { result($0) }
        } else { result(false) }
      case "launchUrl":
        if let args = call.arguments as? [String: Any],
           let urlStr = args["url"] as? String,
           let url = URL(string: urlStr) {
          UIApplication.shared.open(url, options: [:]) { result($0) }
        } else { result(false) }
      case "launchMapsDirections":
        if let args = call.arguments as? [String: Any],
           let lat = args["latitude"] as? Double,
           let lng = args["longitude"] as? Double,
           let url = URL(string: "http://maps.apple.com/?daddr=\(lat),\(lng)&dirflg=d"),
           UIApplication.shared.canOpenURL(url) {
          UIApplication.shared.open(url, options: [:]) { result($0) }
        } else { result(false) }
      case "shareText":
        if let args = call.arguments as? [String: Any],
           let text = args["text"] as? String,
           !text.isEmpty {
          let activityVC = UIActivityViewController(activityItems: [text], applicationActivities: nil)
          if let rootVC = UIApplication.shared.delegate?.window??.rootViewController {
            if let popover = activityVC.popoverPresentationController {
              popover.sourceView = rootVC.view
              popover.sourceRect = CGRect(x: rootVC.view.bounds.midX, y: rootVC.view.bounds.midY, width: 0, height: 0)
              popover.permittedArrowDirections = []
            }
            rootVC.present(activityVC, animated: true) {
              result(true)
            }
          } else {
            result(false)
          }
        } else {
          result(false)
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // 7. Connectivity
    connectivityChannel.setMethodCallHandler { [weak self] (call: FlutterMethodCall, result: @escaping FlutterResult) in
      switch call.method {
      case "getConnectivityStatus": result(self?.currentNetworkStatus ?? "wifi")
      default: result(FlutterMethodNotImplemented)
      }
    }

    // 8. Audio & Speech Recognition
    audioChannel.setMethodCallHandler { [weak self] (call: FlutterMethodCall, result: @escaping FlutterResult) in
      guard let self = self else { return }
      switch call.method {
      case "speakText":
        let args = call.arguments as? [String: Any]
        let text = args?["text"] as? String ?? ""
        if !text.isEmpty {
          let u = AVSpeechUtterance(string: text)
          u.voice = AVSpeechSynthesisVoice(language: "en-US")
          self.speechSynthesizer.speak(u)
        }
        result(true)
      case "playAlertTone":
        AudioServicesPlaySystemSound(1005)
        result(true)
      case "stopAudio":
        self.speechSynthesizer.stopSpeaking(at: .immediate)
        result(true)
      case "startSpeechListening":
        self.startSpeechRecognition(result: result)
      case "stopSpeechListening":
        self.stopSpeechRecognition()
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // 9. Captain Referral & Deep Link Channel
    let referralChannel1 = FlutterMethodChannel(name: "com.dartnexuslab.swiftride/referral", binaryMessenger: binaryMessenger)
    let referralChannel2 = FlutterMethodChannel(name: "com.swiftride.app/referral", binaryMessenger: binaryMessenger)
    self.referralMethodChannel = referralChannel1

    let referralHandler: FlutterMethodCallHandler = { [weak self] (call, result) in
      switch call.method {
      case "getInitialReferralCode":
        result(self?.pendingReferralCode)
      case "clearReferralCode":
        self?.pendingReferralCode = nil
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    referralChannel1.setMethodCallHandler(referralHandler)
    referralChannel2.setMethodCallHandler(referralHandler)

    // 10. Device Health & Condition Profiler Channel
    let deviceHealthChannel = FlutterMethodChannel(name: "com.dartnexuslab.swiftride/device_health", binaryMessenger: binaryMessenger)
    deviceHealthChannel.setMethodCallHandler { (call: FlutterMethodCall, result: @escaping FlutterResult) in
      switch call.method {
      case "getDeviceSpecs":
        result(DeviceHealthStreamHandler.buildSnapshot())
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let deviceHealthEvents = FlutterEventChannel(name: "com.dartnexuslab.swiftride/device_health_events", binaryMessenger: binaryMessenger)
    let streamHandler = DeviceHealthStreamHandler()
    self.deviceHealthStreamHandler = streamHandler
    deviceHealthEvents.setStreamHandler(streamHandler)

    // 11. AppTrackingTransparency (ATT) Channel
    let attChannel = FlutterMethodChannel(
      name: "com.dartnexuslab.swiftride/att",
      binaryMessenger: binaryMessenger
    )
    attChannel.setMethodCallHandler { [weak self] (call: FlutterMethodCall, result: @escaping FlutterResult) in
      guard call.method == "requestTrackingAuthorization" else {
        result(FlutterMethodNotImplemented)
        return
      }
      self?.requestTrackingAuthorizationWhenActive(result: result)
    }

    // 12. Native OOM-Safe Media Picker & Native Google Sign-In
    let mediaSvc = IosMediaService(rootViewController: nil)
    mediaSvc.attachChannel(binaryMessenger: binaryMessenger)
    self.mediaService = mediaSvc

    let authSvc = IosAuthService(rootViewController: nil)
    authSvc.attachChannel(binaryMessenger: binaryMessenger)
    self.authService = authSvc

    let pushSvc = IosPushService()
    pushSvc.captureLaunchNotification(self.launchOptions)
    pushSvc.attachChannels(binaryMessenger: binaryMessenger)
    self.pushService = pushSvc
  }

  private func startSpeechRecognition(result: @escaping FlutterResult) {
    stopSpeechRecognition()
    SFSpeechRecognizer.requestAuthorization { [weak self] authStatus in
      DispatchQueue.main.async {
        guard let self = self else { return }
        guard authStatus == .authorized,
              let recognizer = self.speechRecognizer,
              recognizer.isAvailable else {
          result(nil)
          return
        }

        let audioSession = AVAudioSession.sharedInstance()
        do {
          try audioSession.setCategory(.record, mode: .measurement, options: .duckOthers)
          try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
          result(nil)
          return
        }

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        self.recognitionRequest = req

        let inputNode = self.audioEngine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { buffer, _ in
          req.append(buffer)
        }

        self.audioEngine.prepare()
        do {
          try self.audioEngine.start()
        } catch {
          self.stopSpeechRecognition()
          result(nil)
          return
        }

        var latestTranscript = ""
        var completed = false
        let finish: (String?) -> Void = { [weak self] text in
          guard !completed else { return }
          completed = true
          self?.stopSpeechRecognition()
          result(text)
        }

        self.recognitionTask = recognizer.recognitionTask(with: req) { res, error in
          if let res = res {
            latestTranscript = res.bestTranscription.formattedString
            if res.isFinal {
              finish(latestTranscript)
            }
          }
          if error != nil {
            finish(latestTranscript.isEmpty ? nil : latestTranscript)
          }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
          finish(latestTranscript.isEmpty ? nil : latestTranscript)
        }
      }
    }
  }

  @available(iOS 14, *)
  private static func attStatusString(_ status: ATTrackingManager.AuthorizationStatus) -> String {
    switch status {
    case .authorized:
      return "authorized"
    case .denied:
      return "denied"
    case .restricted:
      return "restricted"
    case .notDetermined:
      return "notDetermined"
    @unknown default:
      return "notDetermined"
    }
  }

  private func hasActiveKeyWindow() -> Bool {
    if #available(iOS 13.0, *) {
      for scene in UIApplication.shared.connectedScenes {
        guard scene.activationState == .foregroundActive,
              let windowScene = scene as? UIWindowScene else { continue }
        if windowScene.windows.contains(where: { $0.isKeyWindow }) {
          return true
        }
      }
      return false
    }
    return UIApplication.shared.keyWindow != nil
  }

  private func clearAttObservers() {
    for obs in attObservers {
      NotificationCenter.default.removeObserver(obs)
    }
    attObservers.removeAll()
  }

  private func registerAttLifecycleObservers() {
    guard #available(iOS 14, *) else { return }
    guard ATTrackingManager.trackingAuthorizationStatus == .notDetermined else { return }
    clearAttObservers()
    let center = NotificationCenter.default
    let handleActive: (Notification) -> Void = { [weak self] _ in
      guard let self = self else { return }
      if ATTrackingManager.trackingAuthorizationStatus != .notDetermined {
        self.clearAttObservers()
        return
      }
      if self.hasActiveKeyWindow() && !self.attRequestInFlight {
        self.requestTrackingIfNeeded(completion: nil)
      }
    }
    attObservers.append(center.addObserver(
      forName: UIApplication.didBecomeActiveNotification,
      object: nil,
      queue: .main,
      using: handleActive
    ))
    if #available(iOS 13.0, *) {
      attObservers.append(center.addObserver(
        forName: UIScene.didActivateNotification,
        object: nil,
        queue: .main,
        using: handleActive
      ))
    }
  }

  private func requestTrackingIfNeeded(completion: ((String) -> Void)?) {
    guard #available(iOS 14, *) else {
      completion?("authorized")
      return
    }

    let current = ATTrackingManager.trackingAuthorizationStatus
    if current != .notDetermined {
      let statusStr = Self.attStatusString(current)
      NSLog("[ATT] status=%ld (%@)", current.rawValue, statusStr)
      clearAttObservers()
      let callbacks = attPendingCompletions
      attPendingCompletions.removeAll()
      for cb in callbacks {
        cb(statusStr)
      }
      completion?(statusStr)
      return
    }

    if let completion = completion {
      attPendingCompletions.append(completion)
    }
    if attRequestInFlight {
      return
    }

    let attemptRequest: () -> Void = { [weak self] in
      guard let self = self else { return }
      guard !self.attRequestInFlight else { return }
      self.attRequestInFlight = true
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
        guard let self = self else { return }
        guard UIApplication.shared.applicationState == .active, self.hasActiveKeyWindow() else {
          self.attRequestInFlight = false
          self.registerAttLifecycleObservers()
          return
        }
        ATTrackingManager.requestTrackingAuthorization { [weak self] status in
          DispatchQueue.main.async {
            NSLog("[ATT] status=%ld", status.rawValue)
            let statusStr = Self.attStatusString(status)
            guard let self = self else { return }
            self.attRequestInFlight = false
            if status == .notDetermined {
              // Competing system alert was active; keep observer alive to retry on next becomeActive
              self.attRequestedOnce = false
              self.registerAttLifecycleObservers()
              return
            }
            self.attRequestedOnce = true
            self.clearAttObservers()
            let callbacks = self.attPendingCompletions
            self.attPendingCompletions.removeAll()
            for cb in callbacks {
              cb(statusStr)
            }
          }
        }
      }
    }

    if UIApplication.shared.applicationState == .active && hasActiveKeyWindow() {
      attemptRequest()
    } else {
      registerAttLifecycleObservers()
    }
  }

  private func requestTrackingAuthorizationWhenActive(result: @escaping FlutterResult) {
    requestTrackingIfNeeded { statusStr in
      result(statusStr)
    }
  }

  private func stopSpeechRecognition() {
    if audioEngine.isRunning {
      audioEngine.stop()
      audioEngine.inputNode.removeTap(onBus: 0)
    }
    recognitionRequest?.endAudio()
    recognitionRequest = nil
    recognitionTask?.cancel()
    recognitionTask = nil
  }
}

private final class DeviceHealthStreamHandler: NSObject, FlutterStreamHandler {
  private var eventSink: FlutterEventSink?
  private var observers: [NSObjectProtocol] = []

  static func buildSnapshot(event: String? = nil) -> [String: Any] {
    let info = ProcessInfo.processInfo
    let totalRam = Int64(info.physicalMemory)
    var availRam: Int64 = 0
    if #available(iOS 13.0, *) {
      availRam = Int64(os_proc_available_memory())
    }
    var dict: [String: Any] = [
      "totalRamBytes": totalRam,
      "availRamBytes": availRam,
      "isLowRamDevice": totalRam <= 2_147_483_648,
      "cpuCores": info.processorCount,
      "sdkInt": 0,
      "manufacturer": "apple",
      "isPowerSaveMode": info.isLowPowerModeEnabled,
      "thermalStatus": info.thermalState.rawValue,
    ]
    if let event = event {
      dict["event"] = event
    }
    return dict
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    self.eventSink = events
    let center = NotificationCenter.default

    observers.append(center.addObserver(
      forName: UIApplication.didReceiveMemoryWarningNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      self?.eventSink?(Self.buildSnapshot(event: "memory_pressure"))
    })

    observers.append(center.addObserver(
      forName: ProcessInfo.thermalStateDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      self?.eventSink?(Self.buildSnapshot(event: "thermal_changed"))
    })

    observers.append(center.addObserver(
      forName: Notification.Name.NSProcessInfoPowerStateDidChange,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      self?.eventSink?(Self.buildSnapshot(event: "power_save_changed"))
    })

    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    let center = NotificationCenter.default
    for obs in observers {
      center.removeObserver(obs)
    }
    observers.removeAll()
    eventSink = nil
    return nil
  }
}