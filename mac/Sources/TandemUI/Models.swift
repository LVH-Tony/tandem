import Foundation

public struct PhoneStatus: Codable, Equatable, Sendable {
    public struct Device: Codable, Equatable, Sendable {
        public var name: String?
        public var model: String?
        public var android: String?
        public var maker: String?
    }

    public var battery: Int = -1
    public var charging: Bool = false
    public var signal: Int = -1
    public var network: String? = nil
    public var carrier: String? = nil
    public var wifi: Bool = false
    public var ringer: String? = nil
    public var dnd: Bool = false
    public var device: Device? = nil

    public init() {}
}

public struct NotifAction: Codable, Hashable, Sendable {
    public var id: String
    public var title: String?
    public var input: Bool
}

public struct PhoneNotification: Codable, Identifiable, Hashable, Sendable {
    public var key: String
    public var pkg: String
    public var app: String
    public var title: String
    public var text: String
    public var time: Int64
    public var actions: [NotifAction]?
    public var silent: Bool?
    public var call: Bool?

    public var id: String { key }
    public var date: Date { Date(timeIntervalSince1970: Double(time) / 1000) }
    public var replyAction: NotifAction? { actions?.first { $0.input } }
    public var plainActions: [NotifAction] { (actions ?? []).filter { !$0.input && !($0.title ?? "").isEmpty } }
}

public struct SmsThread: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var addresses: [String]
    public var snippet: String
    public var date: Int64
    public var unread: Bool
    public var hasMms: Bool?
    public var count: Int?

    public var when: Date { Date(timeIntervalSince1970: Double(date) / 1000) }
}

public struct MmsPart: Codable, Hashable, Sendable {
    public var id: String
    public var mime: String
    public var name: String?
    public var isImage: Bool { mime.hasPrefix("image/") }
}

public struct SmsMessage: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var kind: String
    public var address: String?
    public var body: String
    public var date: Int64
    public var box: Int
    public var read: Bool?
    public var parts: [MmsPart]?

    public var outgoing: Bool { box != 1 }
    public var failed: Bool { box == 5 }
    public var pending: Bool { box == 4 || box == 6 }
    public var when: Date { Date(timeIntervalSince1970: Double(date) / 1000) }
}

public struct ContactNumber: Codable, Hashable, Sendable {
    public var n: String
    public var label: String?
}

public struct Contact: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var numbers: [ContactNumber]
    public var photo: Bool?
}

public struct CallEntry: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var number: String?
    public var name: String?
    public var type: String
    public var date: Int64
    public var duration: Int64
    public var when: Date { Date(timeIntervalSince1970: Double(date) / 1000) }
}

public struct CallState: Equatable, Sendable {
    public var state: String       // ringing, offhook, idle
    public var number: String?
    public var name: String?
    public var incoming: Bool
    public var since: Date
}

public struct PhotoItem: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var kind: String
    public var name: String?
    public var date: Int64
    public var w: Int?
    public var h: Int?
    public var size: Int64?
    public var mime: String?
    public var duration: Int64?
    public var isVideo: Bool { kind == "video" }
    public var when: Date { Date(timeIntervalSince1970: Double(date) / 1000) }
}

public struct FsEntry: Codable, Identifiable, Hashable, Sendable {
    public var name: String
    public var dir: Bool
    public var size: Int64
    public var mtime: Int64
    public var id: String { name }
    public var modified: Date { Date(timeIntervalSince1970: Double(mtime) / 1000) }
}

struct ThreadsReply: Decodable { var threads: [SmsThread] }
struct MessagesReply: Decodable { var threadId: String; var messages: [SmsMessage] }
struct ContactsReply: Decodable { var contacts: [Contact] }
struct CallLogReply: Decodable { var calls: [CallEntry] }
struct PhotosReply: Decodable { var items: [PhotoItem]; var total: Int }
struct FsReply: Decodable { var path: String; var entries: [FsEntry] }
struct SmsNew: Decodable { var threadId: String; var message: SmsMessage }

public enum SmsMath {
    /// GSM-7 messages hold 160 chars (153 per part when split); anything else is UCS-2: 70 (67).
    public static func segments(_ text: String) -> Int {
        let gsm = CharacterSet(charactersIn: "@£$¥èéùìòÇ\nØø\rÅåΔ_ΦΓΛΩΠΨΣΘΞÆæßÉ !\"#¤%&'()*+,-./0123456789:;<=>?¡ABCDEFGHIJKLMNOPQRSTUVWXYZÄÖÑÜ§¿abcdefghijklmnopqrstuvwxyzäöñüà^{}\\[~]|€")
        let isGsm = text.unicodeScalars.allSatisfy { gsm.contains($0) }
        let n = isGsm ? text.count : text.utf16.count
        let single = isGsm ? 160 : 70, part = isGsm ? 153 : 67
        return n <= single ? 1 : Int((Double(n) / Double(part)).rounded(.up))
    }
    public static let maxSegments = 10
}

public enum Phone {
    /// Last 9 digits, for matching numbers across formats.
    public static func key(_ number: String?) -> String {
        String((number ?? "").filter(\.isNumber).suffix(9))
    }

    public static func pretty(_ number: String?) -> String {
        guard let n = number, !n.isEmpty else { return "Unknown" }
        return n
    }
}
