import FirebaseMessaging
import Flutter
import UIKit
import UserNotifications

/// Native iOS push notification bridge replacing the `firebase_messaging` Flutter plugin.
final class IosPushService: NSObject, MessagingDelegate, FlutterStreamHandler {

    static let methodChannelName = "com.dartnexuslab.swiftride/push"
    static let eventChannelName = "com.dartnexuslab.swiftride/push_events"

    private var eventSink: FlutterEventSink?
    private var pendingInitialNotification: [String: Any]?

    func attachChannels(binaryMessenger: FlutterBinaryMessenger) {
        Messaging.messaging().delegate = self

        let methodChannel = FlutterMethodChannel(
            name: IosPushService.methodChannelName,
            binaryMessenger: binaryMessenger
        )
        methodChannel.setMethodCallHandler { [weak self] (call: FlutterMethodCall, result: @escaping FlutterResult) in
            self?.handleMethodCall(call, result: result)
        }

        let eventChannel = FlutterEventChannel(
            name: IosPushService.eventChannelName,
            binaryMessenger: binaryMessenger
        )
        eventChannel.setStreamHandler(self)
    }

    func captureLaunchNotification(_ launchOptions: [UIApplication.LaunchOptionsKey: Any]?) {
        guard let remoteNotif = launchOptions?[.remoteNotification] as? [AnyHashable: Any] else {
            return
        }
        pendingInitialNotification = buildPayload(event: "opened", userInfo: remoteNotif)
    }

    func handleForegroundNotification(_ userInfo: [AnyHashable: Any]) {
        emitEvent(buildPayload(event: "foreground", userInfo: userInfo))
    }

    func handleNotificationTap(_ userInfo: [AnyHashable: Any]) {
        let payload = buildPayload(event: "opened", userInfo: userInfo)
        if eventSink == nil {
            pendingInitialNotification = payload
        } else {
            emitEvent(payload)
        }
    }

    private func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "hasPermission":
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                let granted = settings.authorizationStatus == .authorized ||
                    settings.authorizationStatus == .provisional
                DispatchQueue.main.async { result(granted) }
            }
        case "requestPermission":
            UNUserNotificationCenter.current().requestAuthorization(
                options: [.alert, .badge, .sound]
            ) { granted, _ in
                DispatchQueue.main.async {
                    if granted {
                        #if !targetEnvironment(simulator)
                        UIApplication.shared.registerForRemoteNotifications()
                        #endif
                    }
                    result(granted)
                }
            }
        case "getToken":
            Messaging.messaging().token { token, _ in
                DispatchQueue.main.async { result(token) }
            }
        case "deleteToken":
            Messaging.messaging().deleteToken { error in
                DispatchQueue.main.async { result(error == nil) }
            }
        case "getInitialNotification":
            let initial = pendingInitialNotification
            pendingInitialNotification = nil
            result(initial)
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    // MARK: - MessagingDelegate

    func messaging(_ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?) {
        guard let token = fcmToken, !token.isEmpty else { return }
        emitEvent([
            "event": "token_refresh",
            "token": token,
        ])
    }

    // MARK: - FlutterStreamHandler

    func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        self.eventSink = events
        return nil
    }

    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        self.eventSink = nil
        return nil
    }

    // MARK: - Helpers

    private func emitEvent(_ payload: [String: Any]) {
        DispatchQueue.main.async { [weak self] in
            self?.eventSink?(payload)
        }
    }

    private func buildPayload(event: String, userInfo: [AnyHashable: Any]) -> [String: Any] {
        var title = ""
        var body = ""
        if let aps = userInfo["aps"] as? [String: Any] {
            if let alert = aps["alert"] as? [String: Any] {
                title = alert["title"] as? String ?? ""
                body = alert["body"] as? String ?? ""
            } else if let alertStr = aps["alert"] as? String {
                body = alertStr
            }
        }

        var data: [String: Any] = [:]
        for (k, v) in userInfo {
            let keyStr = String(describing: k)
            if keyStr == "aps" || keyStr == "gcm.message_id" || keyStr == "google.c.a.e" {
                continue
            }
            data[keyStr] = v
        }

        return [
            "event": event,
            "messageId": userInfo["gcm.message_id"] as? String ?? "",
            "title": title,
            "body": body,
            "data": data,
        ]
    }
}
