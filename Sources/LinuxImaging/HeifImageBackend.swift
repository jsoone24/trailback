#if os(Linux)
import CHeif
import Foundation
import JourneyCore

/// Decodes HEIC/HEIF pixels with the system libheif (Linux), for the photos iPhones take.
///
/// The image comes back as stored, like ImageIO's on the Mac: the picture's crop (`clap`) is applied, but
/// not its rotation or mirroring (`irot`/`imir`), because the core turns the image by its EXIF orientation
/// afterwards.
public struct HeifImageBackend: ImageDecodingBackend {
    public init() {}

    public func canDecode(typeIdentifier: String) -> Bool {
        typeIdentifier == "public.heic" || typeIdentifier == "public.heif"
    }

    public func decode(_ bytes: Data, typeIdentifier: String, maxPixelSize: Int?) -> RasterImage? {
        var missingReference = false
        if let image = Self.decodeOnce(bytes, missingReference: &missingReference) { return image }
        // A depth map or alpha plane that points at an item no longer in the file: read the photo
        // without its auxiliary images, as ImageIO does.
        guard missingReference, let mended = HeifReferences.droppingAuxiliaryLinks(bytes) else { return nil }
        return Self.decodeOnce(mended, missingReference: &missingReference)
    }

    private static func decodeOnce(_ bytes: Data, missingReference: inout Bool) -> RasterImage? {
        guard let context = heif_context_alloc() else { return nil }
        defer { heif_context_free(context) }
        var missing = false
        defer { missingReference = missing }
        return bytes.withUnsafeBytes { buffer -> RasterImage? in
            guard let base = buffer.baseAddress else { return nil }
            let read = heif_context_read_from_memory_without_copy(context, base, buffer.count, nil)
            guard read.code == heif_error_Ok else {
                missing = read.code == heif_error_Invalid_input && read.subcode == heif_suberror_Nonexisting_item_referenced
                return nil
            }
            var handle: OpaquePointer?
            guard heif_context_get_primary_image_handle(context, &handle).code == heif_error_Ok, let handle else { return nil }
            defer { heif_image_handle_release(handle) }
            guard let options = heif_decoding_options_alloc() else { return nil }
            defer { heif_decoding_options_free(options) }
            options.pointee.ignore_transformations = 1
            var image: OpaquePointer?
            guard heif_decode_image(handle, &image, heif_colorspace_RGB, heif_chroma_interleaved_RGBA, options).code == heif_error_Ok,
                  let image else { return nil }
            defer { heif_image_release(image) }

            // The coded planes can run past the picture (coding blocks, grid tiles): the picture is the
            // 'ispe' size, less any crop that comes before a rotation or mirror.
            let planeWidth = Int(heif_image_get_width(image, heif_channel_interleaved))
            let planeHeight = Int(heif_image_get_height(image, heif_channel_interleaved))
            let ispeWidth = Int(heif_image_handle_get_ispe_width(handle)), ispeHeight = Int(heif_image_handle_get_ispe_height(handle))
            var crop = (left: 0, top: 0, right: 0, bottom: 0)
            let item = heif_image_handle_get_item_id(handle)
            let count = Int(heif_item_get_transformation_properties(context, item, nil, 0))
            if count > 0 {
                var properties = [heif_property_id](repeating: 0, count: count)
                _ = heif_item_get_transformation_properties(context, item, &properties, Int32(count))
                for property in properties {
                    guard heif_item_get_property_type(context, item, property) == heif_item_property_type_transform_crop else { break }
                    var left: Int32 = 0, top: Int32 = 0, right: Int32 = 0, bottom: Int32 = 0
                    heif_item_get_property_transform_crop_borders(context, item, property, Int32(ispeWidth), Int32(ispeHeight), &left, &top, &right, &bottom)
                    crop = (Int(left), Int(top), Int(right), Int(bottom))
                    break
                }
            }
            let width = min(planeWidth, ispeWidth) - crop.left - crop.right
            let height = min(planeHeight, ispeHeight) - crop.top - crop.bottom
            var stride: Int32 = 0
            guard width > 0, height > 0, crop.left >= 0, crop.top >= 0,
                  let plane = heif_image_get_plane_readonly(image, heif_channel_interleaved, &stride) else { return nil }
            let rowBytes = width * 4
            var rgba = [UInt8](repeating: 0, count: rowBytes * height)
            rgba.withUnsafeMutableBytes { out in
                for row in 0..<height {
                    memcpy(out.baseAddress! + row * rowBytes, plane + (row + crop.top) * Int(stride) + crop.left * 4, rowBytes)
                }
            }
            return RasterImage(width: width, height: height, rgba: rgba)
        }
    }
}
#endif
