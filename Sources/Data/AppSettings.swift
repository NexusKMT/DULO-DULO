import Foundation

/// Static shard directory and the /detail/{id} reverse proxy, served by Caddy.
/// No application server sits behind this.
enum AppSettings {
    static let assetsBaseUrl = "http://192.168.2.3:8082"
}
