import Foundation
import os

public enum AGLogger {
    private static let subsystem = "com.mindgrind.agiphonecamera"

    public static let camera = Logger(subsystem: subsystem, category: "Camera")
    public static let capture = Logger(subsystem: subsystem, category: "Capture")
    public static let processing = Logger(subsystem: subsystem, category: "Processing")
    public static let metal = Logger(subsystem: subsystem, category: "Metal")
    public static let vision = Logger(subsystem: subsystem, category: "Vision")
    public static let hdr = Logger(subsystem: subsystem, category: "HDR")
    public static let raw = Logger(subsystem: subsystem, category: "RAW")
    public static let video = Logger(subsystem: subsystem, category: "Video")
    public static let library = Logger(subsystem: subsystem, category: "Library")
    public static let lut = Logger(subsystem: subsystem, category: "LUT")
    public static let studio = Logger(subsystem: subsystem, category: "Studio")
}
