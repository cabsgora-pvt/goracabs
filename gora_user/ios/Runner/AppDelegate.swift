import Flutter
import UIKit
import GoogleMaps

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // The same Maps key as android/app/src/main/AndroidManifest.xml
    // (com.google.android.geo.API_KEY). Without it every map on iOS is blank.
    GMSServices.provideAPIKey("AIzaSyB9BtnPefOdUXXrKMWjqdaH3Iyy_yOckXQ")
    GeneratedPluginRegistrant.register(with: self)
    // This phone's id for the x-device-id header (lib/services/device_id.dart):
    // identifierForVendor, or "" when iOS has none yet.
    if let registrar = self.registrar(forPlugin: "GoraDeviceId") {
      let channel = FlutterMethodChannel(name: "gora/device", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { call, result in
        if call.method == "deviceId" {
          result(UIDevice.current.identifierForVendor?.uuidString ?? "")
        } else {
          result(FlutterMethodNotImplemented)
        }
      }
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}
