import Foundation

/// JSONSerialization bridges booleans and numbers to NSNumber. A cast to
/// Bool would also accept numeric 0 and 1. Compare the boxed Boolean type.
enum JSONNumber {
    static func read(_ value: Any?) -> NSNumber? {
        guard let number = value as? NSNumber,
              type(of: number) != type(of: NSNumber(value: true)) else { return nil }
        return number
    }
}
