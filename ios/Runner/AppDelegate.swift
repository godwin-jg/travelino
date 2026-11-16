import Flutter
import UIKit
import GoogleMaps
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // flutter_local_notifications receives taps (onDidReceiveNotificationResponse,
    // getNotificationAppLaunchDetails) and foreground presentation only through
    // FlutterAppDelegate's UNUserNotificationCenterDelegate forwarding. It must
    // be set before launch finishes, or a tap that cold-starts the app is lost.
    UNUserNotificationCenter.current().delegate = self as UNUserNotificationCenterDelegate

    // Comes from ios/Flutter/Secrets.xcconfig via Info.plist. Empty when that
    // file is missing; maps then render blank instead of using a bad key.
    if let apiKey = Bundle.main.object(forInfoDictionaryKey: "GOOGLE_MAPS_API_KEY") as? String,
       !apiKey.isEmpty, !apiKey.hasPrefix("$(") {
      GMSServices.provideAPIKey(apiKey)
    } else {
      NSLog("GOOGLE_MAPS_API_KEY missing: create ios/Flutter/Secrets.xcconfig")
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
  }
}
