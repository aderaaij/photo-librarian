import Foundation

/// How Lightroom's plug-in stands with this app: what Settings and `photolib lightroom` say
/// after an install, which Lightroom itself says nothing about.
///
/// Lightroom reads plug-ins only when it starts, and lists one it finds in its plug-in folder
/// switched off until it's enabled once in File › Plug-in Manager (seen in 16.1). So "installed"
/// is three steps from "asking", and each has to be said.
public enum LightroomConnection: String, Codable, Sendable, Hashable, CaseIterable {
    /// No plug-in where Lightroom loads plug-ins from.
    case notInstalled
    /// Installed, and Lightroom isn't open.
    case lightroomClosed
    /// Lightroom has been open since before this copy was installed, or is asking with an
    /// earlier copy: it has to be quit and opened again.
    case needsRestart
    /// Lightroom, or this app, has only just started: its plug-in may be about to ask.
    case waiting
    /// Lightroom was started after the install and its plug-in isn't asking: it's switched
    /// off there, or Lightroom's window hasn't been in front yet.
    case notAsking
    /// The copy that's installed is asking.
    case connected

    /// What's known when the question's asked.
    public struct Facts: Sendable, Hashable {
        public var installed: Bool
        /// Which install the copy in place is (`LightroomPlugIn.stamp(of:)`); nil for one from
        /// before installs were stamped.
        public var stamp: String?
        public var lightroomRunning: Bool
        public var lightroomLaunchedAt: Date?
        /// Since when this app could have been asked.
        public var listeningSince: Date
        /// When the plug-in last asked or reported, and the install it said it was.
        public var lastHeard: Date?
        public var heardWith: String?

        public init(
            installed: Bool, stamp: String?, lightroomRunning: Bool, lightroomLaunchedAt: Date?,
            listeningSince: Date, lastHeard: Date?, heardWith: String?
        ) {
            self.installed = installed
            self.stamp = stamp
            self.lightroomRunning = lightroomRunning
            self.lightroomLaunchedAt = lightroomLaunchedAt
            self.listeningSince = listeningSince
            self.lastHeard = lastHeard
            self.heardWith = heardWith
        }
    }

    /// The plug-in asks every ten seconds, and during a long round of adding reports every ten
    /// files, a little over a second each: heard from within this long, it's asking.
    public static let heardWithin: TimeInterval = 45
    /// How long a plug-in is given to ask after Lightroom, or this app, has started.
    public static let grace: TimeInterval = 25

    public static func state(_ facts: Facts, now: Date = .now) -> LightroomConnection {
        guard facts.installed else { return .notInstalled }
        if let heard = facts.lastHeard, now.timeIntervalSince(heard) < heardWithin {
            // Asking. With the copy that's installed? One from before stamps says nothing.
            if let stamp = facts.stamp, facts.heardWith != stamp { return .needsRestart }
            return .connected
        }
        guard facts.lightroomRunning else { return .lightroomClosed }
        let installedAt = facts.stamp.flatMap(LightroomPlugIn.date(ofStamp:))
        if let installedAt, let launched = facts.lightroomLaunchedAt, launched < installedAt { return .needsRestart }
        let since = max(facts.listeningSince, facts.lightroomLaunchedAt ?? .distantPast)
        if now.timeIntervalSince(since) < grace { return .waiting }
        return .notAsking
    }

    /// Whether there's something for the user to do in Lightroom.
    public var needsAction: Bool {
        self == .needsRestart || self == .notAsking
    }

    /// How it stands, in a sentence or two; nil when there's no plug-in to speak of.
    ///
    /// `hasAsked`: whether Lightroom's plug-in has ever asked this app, so whether it has been
    /// switched on there. That a plug-in has run in a Lightroom doesn't say so: a copy found in
    /// Lightroom's plug-in folder was listed switched off in a Lightroom that had run another
    /// copy the same afternoon. `catalog`: the catalog it last asked for. `ownFolder`: the copy
    /// is in a folder it was given, which Lightroom has to be shown.
    public func note(hasAsked: Bool, catalog: String?, ownFolder: Bool = false) -> String? {
        let enable = "File › Plug-in Manager › Photo Librarian › Enable"
        if ownFolder, self == .lightroomClosed || self == .needsRestart || self == .notAsking {
            return "It's in a folder of its own, where Lightroom doesn't look: in Lightroom, choose File › Plug-in Manager › Add and pick that folder. It starts at once. If it was added before, quit Lightroom and open it again."
        }
        switch self {
        case .notInstalled:
            return nil
        case .lightroomClosed:
            return hasAsked
                ? "Lightroom isn't open. Its plug-in starts with it."
                : "Lightroom isn't open. It lists a new plug-in switched off: the first time it's open, choose \(enable)."
        case .needsRestart:
            return hasAsked
                ? "Quit Lightroom and open it again: it reads plug-ins only when it starts."
                : "Quit Lightroom and open it again: it reads plug-ins only when it starts. It lists a new one switched off, so then choose \(enable)."
        case .waiting:
            return "Waiting for Lightroom's plug-in to ask."
        case .notAsking:
            return hasAsked
                ? "Lightroom is open, but its plug-in isn't asking. It starts once Lightroom's window has been in front. If it stays this way, see that it's enabled: \(enable)."
                : "Lightroom lists a new plug-in switched off. In Lightroom, choose \(enable)."
        case .connected:
            let name = catalog.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } ?? ""
            return name.isEmpty ? "Connected: Lightroom's plug-in is asking." : "Connected: Lightroom's plug-in is asking, for \(name)."
        }
    }
}
