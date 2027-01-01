import Foundation

enum DocumentError: LocalizedError, Sendable, Equatable {
    case unreadable
    case needsPassword
    case signed
    case copyProtected
    case legacyOffice

    var errorDescription: String? {
        switch self {
        case .unreadable:
            "The document could not be opened. It may be damaged."
        case .needsPassword:
            "Needs a password to open. Save a copy without the password first."
        case .signed:
            "Is digitally signed. Shrinking would break the signature."
        case .copyProtected:
            "Is copy protected (DRM), so its images can't be changed."
        case .legacyOffice:
            "Is an older Office file with a new name. Save it again from Office first."
        }
    }
}
