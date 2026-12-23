import Foundation
#if canImport(ImageIO)
import CoreFoundation
#endif

/// The ImageIO property keys the core reads, as the plain strings ImageIO uses for them (a Mac test
/// checks each against its `kCGImageProperty…` constant), so the same code reads ImageIO's dictionary
/// on a Mac and `ImageMetadataReader`'s elsewhere.
enum ImageKey {
    static let pixelWidth = "PixelWidth", pixelHeight = "PixelHeight", orientation = "Orientation"
    static let exif = "{Exif}", tiff = "{TIFF}", gps = "{GPS}"
    static let make = "Make", model = "Model"
    static let dateTimeOriginal = "DateTimeOriginal", offsetTimeOriginal = "OffsetTimeOriginal", lensModel = "LensModel"
    static let gpsLatitude = "Latitude", gpsLatitudeRef = "LatitudeRef", gpsLongitude = "Longitude", gpsLongitudeRef = "LongitudeRef"
    static let gpsTimeStamp = "TimeStamp", gpsDateStamp = "DateStamp", gpsHPositioningError = "HPositioningError"

    /// Whether ImageIO handed a Boolean where a number was expected (CoreFoundation tells them apart;
    /// `ImageMetadataReader` never makes one).
    static func isBoolean(_ value: NSNumber) -> Bool {
        #if canImport(ImageIO)
        return CFGetTypeID(value) == CFBooleanGetTypeID()
        #else
        return false
        #endif
    }
}

/// The uniform type identifiers the core tells images apart by (the same strings as `UTType`'s).
enum ImageTypeID {
    static let jpeg = "public.jpeg", png = "public.png", heic = "public.heic", heif = "public.heif", tiff = "public.tiff"
}
