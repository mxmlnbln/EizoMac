import Foundation

/// Fallback for Macs without a light sensor: estimates daylight from the sun's elevation.
enum SunSchedule {
    /// Solar elevation in degrees for a given date and location (NOAA approximation, ±0.5°).
    static func elevation(date: Date = Date(), latitude: Double, longitude: Double) -> Double {
        let rad = Double.pi / 180
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let dayOfYear = Double(cal.ordinality(of: .day, in: .year, for: date) ?? 1)
        let c = cal.dateComponents([.hour, .minute, .second], from: date)
        let hours = Double(c.hour ?? 0) + Double(c.minute ?? 0) / 60 + Double(c.second ?? 0) / 3600

        let gamma = 2 * Double.pi / 365 * (dayOfYear - 1 + (hours - 12) / 24)
        let eqTime = 229.18 * (0.000075 + 0.001868 * cos(gamma) - 0.032077 * sin(gamma)
                               - 0.014615 * cos(2 * gamma) - 0.040849 * sin(2 * gamma))
        let decl = 0.006918 - 0.399912 * cos(gamma) + 0.070257 * sin(gamma) - 0.006758 * cos(2 * gamma)
                 + 0.000907 * sin(2 * gamma) - 0.002697 * cos(3 * gamma) + 0.00148 * sin(3 * gamma)
        let trueSolarMinutes = hours * 60 + eqTime + 4 * longitude
        let hourAngle = (trueSolarMinutes / 4 - 180) * rad
        let lat = latitude * rad
        let cosZenith = sin(lat) * sin(decl) + cos(lat) * cos(decl) * cos(hourAngle)
        return 90 - acos(max(-1, min(1, cosZenith))) / rad
    }

    /// 0 (night) … 1 (bright day), smooth between civil twilight (-6°) and 30° elevation.
    static func daylightFactor(latitude: Double, longitude: Double, date: Date = Date()) -> Double {
        let e = elevation(date: date, latitude: latitude, longitude: longitude)
        let t = max(0, min(1, (e + 6) / 36))
        return t * t * (3 - 2 * t)
    }
}
