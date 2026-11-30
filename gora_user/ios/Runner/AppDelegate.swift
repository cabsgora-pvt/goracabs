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
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}
