import Foundation

/// Turns a spoken phrase into a button press on the open bubble.
///
/// A mis-heard word must never approve something, so only the whole utterance counts:
/// "allow" or "deny" (and a few close variants). "please allow the build to run" is ordinary
/// text and goes to the text box instead.
public enum VoiceCommand {
    static let allow: Set<String> = ["allow", "allow it", "allow that", "approve", "approve it", "yes", "yes allow", "go ahead"]
    static let deny: Set<String> = ["deny", "deny it", "deny that", "don't allow", "do not allow", "reject", "no", "no deny"]

    /// The choice to press, or nil when the phrase isn't exactly a command or the bubble has no such button.
    /// `startedOn` is the bubble's token when you began talking and `current` is its token now. If the
    /// cat moved on to a different request while you spoke, nothing is pressed: you never saw that one.
    public static func match(_ transcript: String, in choices: [Speech.Choice],
                             startedOn: String?, current: String?) -> Speech.Choice? {
        guard startedOn != nil, startedOn == current else { return nil }
        let words = transcript.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .components(separatedBy: CharacterSet.letters.union(CharacterSet(charactersIn: "'")).inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let wanted: String
        if allow.contains(words) { wanted = "Allow" } else if deny.contains(words) { wanted = "Deny" } else { return nil }
        return choices.first { $0.label == wanted }
    }
}
