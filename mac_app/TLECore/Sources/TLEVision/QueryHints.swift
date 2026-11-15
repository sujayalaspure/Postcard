// Cheap hints read from the query text before it is embedded.
//
// CLIP scores for "person standing on a road" barely separate frames with people from empty
// roads, but Vision's people detector does. So a query that is about a person only searches
// frames where someone was detected.

import Foundation

public enum QueryHints {
    static let personWords: Set<String> = [
        "me", "myself", "i", "person", "people", "man", "men", "woman", "women", "boy", "girl", "guy",
        "someone", "somebody", "friend", "friends", "kid", "kids", "child", "children", "he", "she",
        "they", "us", "we", "selfie", "portrait", "standing", "sitting", "walking", "posing", "rider",
    ]

    /// True when the query talks about a person ("video of me standing on road", "kids on a beach").
    public static func mentionsPerson(_ query: String) -> Bool {
        query.lowercased()
            .split { !$0.isLetter }
            .contains { personWords.contains(String($0)) }
    }
}
