import CoreLocation
import Foundation

// HealthKit locations are WGS-84. Mainland Chinese map tiles use GCJ-02, so
// convert only the coordinates passed to MapKit and keep all stored data raw.
func mapDisplayCoordinate(_ coordinate: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
    guard !isOutsideChina(coordinate) else { return coordinate }
    let (latitude, longitude) = wgs84ToGCJ02(latitude: coordinate.latitude, longitude: coordinate.longitude)
    return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
}

func mapDisplayCoordinates(_ coordinates: [CLLocationCoordinate2D]) -> [CLLocationCoordinate2D] {
    coordinates.map(mapDisplayCoordinate)
}

private func isOutsideChina(_ coordinate: CLLocationCoordinate2D) -> Bool {
    coordinate.longitude < 72.004 || coordinate.longitude > 137.8347
        || coordinate.latitude < 0.8293 || coordinate.latitude > 55.8271
}

private func wgs84ToGCJ02(latitude: Double, longitude: Double) -> (Double, Double) {
    let earthRadius = 6378245.0
    let eccentricity = 0.00669342162296594323
    let deltaLatitude = transformLatitude(longitude - 105.0, latitude - 35.0)
    let deltaLongitude = transformLongitude(longitude - 105.0, latitude - 35.0)
    let radLatitude = latitude / 180.0 * Double.pi
    let magic = max(1 - eccentricity * sin(radLatitude) * sin(radLatitude), 0.000001)
    let sqrtMagic = sqrt(magic)
    let adjustedLatitude = latitude + (deltaLatitude * 180.0) / ((earthRadius * (1 - eccentricity)) / (magic * sqrtMagic) * Double.pi)
    let adjustedLongitude = longitude + (deltaLongitude * 180.0) / (earthRadius / sqrtMagic * cos(radLatitude) * Double.pi)
    return (adjustedLatitude, adjustedLongitude)
}

private func transformLatitude(_ x: Double, _ y: Double) -> Double {
    var result = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(abs(x))
    result += (20.0 * sin(6.0 * x * Double.pi) + 20.0 * sin(2.0 * x * Double.pi)) * 2.0 / 3.0
    result += (20.0 * sin(y * Double.pi) + 40.0 * sin(y / 3.0 * Double.pi)) * 2.0 / 3.0
    result += (160.0 * sin(y / 12.0 * Double.pi) + 320.0 * sin(y * Double.pi / 30.0)) * 2.0 / 3.0
    return result
}
private func transformLongitude(_ x: Double, _ y: Double) -> Double {
    var result = 300.0 + x + 2.0 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(abs(x))
    result += (20.0 * sin(6.0 * x * Double.pi) + 20.0 * sin(2.0 * x * Double.pi)) * 2.0 / 3.0
    result += (20.0 * sin(x * Double.pi) + 40.0 * sin(x / 3.0 * Double.pi)) * 2.0 / 3.0
    result += (150.0 * sin(x / 12.0 * Double.pi) + 300.0 * sin(x / 30.0 * Double.pi)) * 2.0 / 3.0
    return result
}
