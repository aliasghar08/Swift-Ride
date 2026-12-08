import CoreLocation
import Flutter
import GoogleMaps
import UIKit

/// Dedicated iOS Google Maps POI tap and logical-point viewport padding service.
final class IosMapPoiService {
  private let channel: FlutterMethodChannel

  init(channel: FlutterMethodChannel) {
    self.channel = channel
  }

  /// Emits `"onPoiTap"` with `placeId`, `name`, `latitude`, and `longitude` over the MethodChannel.
  func handlePoiTap(placeID: String, name: String, location: CLLocationCoordinate2D) {
    channel.invokeMethod("onPoiTap", arguments: [
      "placeId": placeID,
      "name": name,
      "latitude": location.latitude,
      "longitude": location.longitude
    ])
  }

  /// Applies `GMSMapView.padding` in logical points (`CGFloat`).
  func applyViewportPadding(
    mapView: GMSMapView,
    top: Double,
    left: Double,
    bottom: Double,
    right: Double
  ) {
    mapView.padding = UIEdgeInsets(
      top: CGFloat(max(0.0, top)),
      left: CGFloat(max(0.0, left)),
      bottom: CGFloat(max(0.0, bottom)),
      right: CGFloat(max(0.0, right))
    )
  }
}
