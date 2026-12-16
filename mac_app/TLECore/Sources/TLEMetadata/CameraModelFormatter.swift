import Foundation

enum CameraModelFormatter {
    static func format(make rawMake: String?, model rawModel: String?) -> String? {
        let make = rawMake?.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = rawModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanMake = (make?.isEmpty == false) ? make : nil
        let cleanModel = (model?.isEmpty == false) ? model : nil

        switch (cleanMake, cleanModel) {
        case let (mk?, mo?):
            if mo.lowercased().hasPrefix(mk.lowercased()) {
                return mo
            }
            return "\(mk) \(mo)"
        case let (nil, mo?):
            return mo
        case let (mk?, nil):
            return mk
        case (nil, nil):
            return nil
        }
    }
}
