import Flutter
import GoogleSignIn
import UIKit

/// Native iOS Google Sign-In bridge replacing the `google_sign_in` Flutter plugin.
final class IosAuthService {

    static let channelName = "com.dartnexuslab.swiftride/auth"
    private static let iosClientID =
        "113634488038-s869tr34nd75rv4j18s6fv514bk94khd.apps.googleusercontent.com"

    private weak var rootViewController: UIViewController?

    init(rootViewController: UIViewController?) {
        self.rootViewController = rootViewController
    }

    func attachChannel(binaryMessenger: FlutterBinaryMessenger) {
        let channel = FlutterMethodChannel(name: IosAuthService.channelName, binaryMessenger: binaryMessenger)
        channel.setMethodCallHandler { [weak self] (call: FlutterMethodCall, result: @escaping FlutterResult) in
            switch call.method {
            case "signInWithGoogle":
                self?.handleSignInWithGoogle(result: result)
            case "signOutGoogle":
                GIDSignIn.sharedInstance.signOut()
                result(true)
            default:
                result(FlutterMethodNotImplemented)
            }
        }
    }

    private func handleSignInWithGoogle(result: @escaping FlutterResult) {
        guard let presenter = topViewController() else {
            result(FlutterError(code: "NO_VIEW_CONTROLLER", message: "No active view controller.", details: nil))
            return
        }

        GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: IosAuthService.iosClientID)

        DispatchQueue.main.async {
            GIDSignIn.sharedInstance.signIn(
                withPresenting: presenter,
                hint: nil,
                additionalScopes: ["https://www.googleapis.com/auth/user.phonenumbers.read"]
            ) { signInResult, error in
                if let nsError = error as NSError? {
                    if nsError.code == GIDSignInError.canceled.rawValue {
                        result(FlutterError(code: "SIGN_IN_CANCELLED", message: "Google Sign-In cancelled.", details: nil))
                    } else {
                        result(FlutterError(code: "SIGN_IN_FAILED", message: nsError.localizedDescription, details: nil))
                    }
                    return
                }

                guard let user = signInResult?.user,
                      let idToken = user.idToken?.tokenString else {
                    result(FlutterError(code: "MISSING_TOKEN", message: "Google Sign-In did not return an ID token.", details: nil))
                    return
                }

                result([
                    "idToken": idToken,
                    "accessToken": user.accessToken.tokenString,
                    "email": user.profile?.email ?? "",
                    "displayName": user.profile?.name ?? "",
                    "photoUrl": user.profile?.imageURL(withDimension: 256)?.absoluteString ?? "",
                ])
            }
        }
    }

    private func topViewController() -> UIViewController? {
        var current = rootViewController
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap { $0.windows }
                .first(where: { $0.isKeyWindow })?.rootViewController
        while let presented = current?.presentedViewController {
            current = presented
        }
        return current
    }
}
