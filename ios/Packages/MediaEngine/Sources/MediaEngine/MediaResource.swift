import CryptoKit
import Foundation

/// Identifies immutable bytes within one server and library.
public struct MediaResource: Hashable, Sendable {
    public let serverID: String
    public let libraryID: String
    public let mediaID: String
    public let version: String
    public let size: Int64
    public let durationMS: Int64
    public let name: String

    public init(
        serverID: String, libraryID: String, mediaID: String, version: String, size: Int64, durationMS: Int64,
        name: String
    ) {
        self.serverID = serverID
        self.libraryID = libraryID
        self.mediaID = mediaID
        self.version = version
        self.size = size
        self.durationMS = durationMS
        self.name = name
    }

    var diskKey: String {
        SHA256.hash(data: Data("\(serverID)|\(libraryID)|\(mediaID)|\(version)".utf8)).map {
            String(format: "%02x", $0)
        }.joined()
    }

    func request(_ endpoint: String, connection: ServerConnection) throws -> URLRequest {
        try connection.request(["media", mediaID, endpoint], query: ["version": version])
    }
}

/// The fallback is attempted once, only after the native engine fails.
public enum PlaybackRoute: Sendable {
    case native, mpv
    public static func select(name: String) -> Self {
        ["mp4", "mov", "m4v"].contains((name as NSString).pathExtension.lowercased()) ? .native : .mpv
    }
    public var fallback: Self? { self == .native ? .mpv : nil }
}
