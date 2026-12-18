import CoreLocation
import Flutter
import UIKit
import GoogleMaps

class NativeMapViewFactory: NSObject, FlutterPlatformViewFactory {
  private var messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    return NativeMapView(
      frame: frame,
      viewIdentifier: viewId,
      arguments: args,
      messenger: messenger
    )
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    return FlutterStandardMessageCodec.sharedInstance()
  }
}

class NativeMapView: NSObject, FlutterPlatformView, GMSMapViewDelegate {
  private var mapView: GMSMapView
  private var channel: FlutterMethodChannel
  private var poiService: IosMapPoiService
  private var markers = [String: GMSMarker]()
  private var markerHues = [String: Double]()
  private var polylines = [String: GMSPolyline]()

  private var initialLat: Double = 31.2785
  private var initialLng: Double = 72.3317

  init(
    frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?,
    messenger: FlutterBinaryMessenger
  ) {
    let params = args as? [String: Any]
    initialLat = (params?["initialLat"] as? NSNumber)?.doubleValue ?? 31.2785
    initialLng = (params?["initialLng"] as? NSNumber)?.doubleValue ?? 72.3317
    let initialZoom = Float((params?["initialZoom"] as? NSNumber)?.doubleValue ?? 15.0)

    let camera = GMSCameraPosition.camera(
      withLatitude: initialLat,
      longitude: initialLng,
      zoom: initialZoom
    )

    mapView = GMSMapView.map(withFrame: frame, camera: camera)
    channel = FlutterMethodChannel(
      name: "com.swiftride.app/native_map_view_\(viewId)",
      binaryMessenger: messenger
    )
    poiService = IosMapPoiService(channel: channel)

    super.init()

    mapView.delegate = self
    let enable3dBuildings = params?["enable3dBuildings"] as? Bool ?? true
    let isSurvivalTier = params?["isSurvivalTier"] as? Bool ?? false
    mapView.isBuildingsEnabled = enable3dBuildings
    mapView.isIndoorEnabled = enable3dBuildings
    mapView.isMyLocationEnabled = false
    mapView.settings.myLocationButton = false
    mapView.settings.compassButton = false
    if isSurvivalTier {
      mapView.settings.tiltGestures = false
      mapView.settings.rotateGestures = false
    }
    let showTraffic = params?["showTraffic"] as? Bool ?? true
    mapView.isTrafficEnabled = showTraffic

    if let styleJson = params?["mapStyle"] as? String, !styleJson.isEmpty {
      do {
        mapView.mapStyle = try GMSMapStyle(jsonString: styleJson)
      } catch {
        NSLog("[NativeMapView] Map style parsing error: %@", error.localizedDescription)
      }
    }

    channel.setMethodCallHandler { [weak self] (call: FlutterMethodCall, result: @escaping FlutterResult) in
      self?.handleMethodCall(call, result: result)
    }

    DispatchQueue.main.async { [weak self] in
      self?.channel.invokeMethod("onMapReady", arguments: nil)
    }
  }

  func view() -> UIView {
    return mapView
  }

  // MARK: - GMSMapViewDelegate

  func mapView(_ mapView: GMSMapView, didTapAt coordinate: CLLocationCoordinate2D) {
    channel.invokeMethod("onMapTap", arguments: [
      "latitude": coordinate.latitude,
      "longitude": coordinate.longitude
    ])
  }

  func mapView(
    _ mapView: GMSMapView,
    didTapPOIWithPlaceID placeID: String,
    name: String,
    location: CLLocationCoordinate2D
  ) {
    poiService.handlePoiTap(placeID: placeID, name: name, location: location)
  }

  func mapView(_ mapView: GMSMapView, idleAt position: GMSCameraPosition) {
    channel.invokeMethod("onCameraIdle", arguments: [
      "latitude": position.target.latitude,
      "longitude": position.target.longitude,
      "zoom": position.zoom,
      "bearing": position.bearing,
      "tilt": position.viewingAngle
    ])
  }

  func mapView(_ mapView: GMSMapView, willMove gesture: Bool) {
    channel.invokeMethod("onCameraMoveStarted", arguments: [
      "isGesture": gesture
    ])
  }

  func mapView(_ mapView: GMSMapView, didChange position: GMSCameraPosition) {
    channel.invokeMethod("onCameraMove", arguments: [
      "latitude": position.target.latitude,
      "longitude": position.target.longitude,
      "zoom": position.zoom,
      "bearing": position.bearing,
      "tilt": position.viewingAngle
    ])
  }

  // MARK: - Method Handling

  private func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "animateCamera":
      guard let args = call.arguments as? [String: Any] else {
        result(false)
        return
      }
      let lat = (args["latitude"] as? NSNumber)?.doubleValue ?? initialLat
      let lng = (args["longitude"] as? NSNumber)?.doubleValue ?? initialLng
      let target = CLLocationCoordinate2D(latitude: lat, longitude: lng)

      let paddingTop = (args["paddingTop"] as? NSNumber)?.doubleValue
      let paddingBottom = (args["paddingBottom"] as? NSNumber)?.doubleValue
      if paddingTop != nil || paddingBottom != nil {
        mapView.padding = UIEdgeInsets(
          top: CGFloat(max(0.0, paddingTop ?? Double(mapView.padding.top))),
          left: 0,
          bottom: CGFloat(max(0.0, paddingBottom ?? Double(mapView.padding.bottom))),
          right: 0
        )
      }

      let currentZoom = mapView.camera.zoom
      let zoom = Float((args["zoom"] as? NSNumber)?.doubleValue ?? Double(currentZoom))
      let bearing = (args["bearing"] as? NSNumber)?.doubleValue ?? Double(mapView.camera.bearing)
      let tilt = (args["tilt"] as? NSNumber)?.doubleValue ?? Double(mapView.camera.viewingAngle)

      let newCamera = GMSCameraPosition.camera(
        withTarget: target,
        zoom: zoom,
        bearing: CLLocationDirection(bearing),
        viewingAngle: tilt
      )
      mapView.animate(to: newCamera)
      result(true)

    case "setPadding":
      let args = call.arguments as? [String: Any]
      let top = (args?["top"] as? NSNumber)?.doubleValue ?? 0.0
      let bottom = (args?["bottom"] as? NSNumber)?.doubleValue ?? 0.0
      mapView.padding = UIEdgeInsets(
        top: CGFloat(max(0.0, top)),
        left: 0,
        bottom: CGFloat(max(0.0, bottom)),
        right: 0
      )
      result(true)

    case "setMapConfig":
      let args = call.arguments as? [String: Any]
      if let buildings = args?["buildingsEnabled"] as? Bool {
        mapView.isBuildingsEnabled = buildings
      }
      if let indoor = args?["indoorEnabled"] as? Bool {
        mapView.isIndoorEnabled = indoor
      }
      if let tiltGestures = args?["tiltGesturesEnabled"] as? Bool {
        mapView.settings.tiltGestures = tiltGestures
      }
      if let rotateGestures = args?["rotateGesturesEnabled"] as? Bool {
        mapView.settings.rotateGestures = rotateGestures
      }
      result(true)

    case "setMarkers":
      guard let args = call.arguments as? [String: Any],
            let list = args["markers"] as? [[String: Any]] else {
        result(false)
        return
      }

      var incomingIds = Set<String>()

      for item in list {
        guard let id = item["id"] as? String,
              let lat = (item["latitude"] as? NSNumber)?.doubleValue,
              let lng = (item["longitude"] as? NSNumber)?.doubleValue else {
          continue
        }

        incomingIds.insert(id)
        let targetCoord = CLLocationCoordinate2D(latitude: lat, longitude: lng)
        let rotation = (item["rotation"] as? NSNumber)?.doubleValue ?? 0.0
        let title = item["title"] as? String
        let hue = (item["hue"] as? NSNumber)?.doubleValue ?? 0.0
        let zIndex = (item["zIndex"] as? NSNumber)?.int32Value ?? 0

        if id == "user_location" || id == "driver_self" || id == "location_puck" {
          mapView.isMyLocationEnabled = false
        }

        if let existing = markers[id] {
          // Smooth 250ms glide for moving vehicle markers (< 150m), instant otherwise
          let isVehicleMarker = id == "driver_self" || id.hasPrefix("driver_") || id == "location_puck" || id == "user_location"
          let dist = CLLocation(latitude: existing.position.latitude, longitude: existing.position.longitude)
            .distance(from: CLLocation(latitude: targetCoord.latitude, longitude: targetCoord.longitude))
          CATransaction.begin()
          if isVehicleMarker && dist >= 1.0 && dist < 150.0 {
            CATransaction.setAnimationDuration(0.25)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .linear))
          } else {
            CATransaction.setDisableActions(true)
          }
          if existing.position.latitude != targetCoord.latitude || existing.position.longitude != targetCoord.longitude {
            existing.position = targetCoord
          }
          if existing.rotation != rotation {
            existing.rotation = rotation
          }
          if existing.title != title {
            existing.title = title
          }
          if existing.zIndex != zIndex {
            existing.zIndex = zIndex
          }
          if let prevHue = markerHues[id], prevHue != hue {
            existing.icon = GMSMarker.markerImage(with: UIColor(hue: CGFloat(hue / 360.0), saturation: 1.0, brightness: 1.0, alpha: 1.0))
            markerHues[id] = hue
          }
          CATransaction.commit()
        } else {
          let marker = GMSMarker(position: targetCoord)
          marker.title = title
          marker.groundAnchor = CGPoint(x: 0.5, y: 0.5)
          marker.rotation = rotation
          marker.zIndex = zIndex
          marker.icon = GMSMarker.markerImage(with: UIColor(hue: CGFloat(hue / 360.0), saturation: 1.0, brightness: 1.0, alpha: 1.0))
          marker.map = mapView
          markers[id] = marker
          markerHues[id] = hue
        }
      }

      // Remove stale markers not in the new list
      let staleIds = markers.keys.filter { !incomingIds.contains($0) }
      for staleId in staleIds {
        markers[staleId]?.map = nil
        markers.removeValue(forKey: staleId)
        markerHues.removeValue(forKey: staleId)
      }

      result(true)

    case "clearMarkers":
      for (_, m) in markers { m.map = nil }
      markers.removeAll()
      markerHues.removeAll()
      result(true)

    case "setPolylines":
      guard let args = call.arguments as? [String: Any],
            let list = args["polylines"] as? [[String: Any]] else {
        result(false)
        return
      }

      for (_, p) in polylines { p.map = nil }
      polylines.removeAll()

      for item in list {
        guard let id = item["id"] as? String,
              let rawPoints = item["points"] as? [[String: Any]] else {
          continue
        }

        let path = GMSMutablePath()
        for pt in rawPoints {
          if let lat = (pt["latitude"] as? NSNumber)?.doubleValue,
             let lng = (pt["longitude"] as? NSNumber)?.doubleValue {
            path.add(CLLocationCoordinate2D(latitude: lat, longitude: lng))
          }
        }

        let polyline = GMSPolyline(path: path)
        let colorInt = (item["color"] as? NSNumber)?.int64Value ?? 0xFF0000FF
        let a = CGFloat((colorInt >> 24) & 0xFF) / 255.0
        let r = CGFloat((colorInt >> 16) & 0xFF) / 255.0
        let g = CGFloat((colorInt >> 8) & 0xFF) / 255.0
        let b = CGFloat(colorInt & 0xFF) / 255.0
        polyline.strokeColor = UIColor(red: r, green: g, blue: b, alpha: a > 0 ? a : 1.0)
        polyline.strokeWidth = CGFloat((item["width"] as? NSNumber)?.doubleValue ?? 5.0)
        polyline.geodesic = true
        polyline.map = mapView
        polylines[id] = polyline
      }
      result(true)

    case "setMyLocationEnabled":
      let enabled = (call.arguments as? [String: Any])?["enabled"] as? Bool ?? false
      mapView.isMyLocationEnabled = enabled
      result(true)

    case "setTrafficEnabled":
      let enabled = (call.arguments as? [String: Any])?["enabled"] as? Bool ?? false
      mapView.isTrafficEnabled = enabled
      result(true)

    case "setBuildingsEnabled":
      let enabled = (call.arguments as? [String: Any])?["enabled"] as? Bool ?? true
      mapView.isBuildingsEnabled = enabled
      mapView.isIndoorEnabled = enabled
      result(true)

    case "setPadding":
      let args = call.arguments as? [String: Any]
      let top = (args?["top"] as? NSNumber)?.doubleValue ?? 0.0
      let left = (args?["left"] as? NSNumber)?.doubleValue ?? 0.0
      let bottom = (args?["bottom"] as? NSNumber)?.doubleValue ?? 0.0
      let right = (args?["right"] as? NSNumber)?.doubleValue ?? 0.0
      poiService.applyViewportPadding(
        mapView: mapView,
        top: top,
        left: left,
        bottom: bottom,
        right: right
      )
      result(true)

    case "setMapStyle":
      if let styleStr = (call.arguments as? [String: Any])?["style"] as? String {
        do {
          mapView.mapStyle = try GMSMapStyle(jsonString: styleStr)
          result(true)
        } catch {
          result(FlutterError(code: "STYLE_ERROR", message: error.localizedDescription, details: nil))
        }
      } else {
        result(false)
      }

    case "onPause":
      result(true)

    case "onResume":
      result(true)

    case "onLowMemory":
      result(true)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  deinit {
    channel.setMethodCallHandler(nil)
    for (_, m) in markers { m.map = nil }
    markers.removeAll()
    markerHues.removeAll()
    for (_, p) in polylines { p.map = nil }
    polylines.removeAll()
  }
}
