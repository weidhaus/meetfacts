import Foundation

/// Prompt construction and reply parsing, kept apart from any one engine so
/// both backends ask for the same thing and parse it the same way — and so
/// the parsing can be tested without a model.
enum SummaryPrompt {
    static func build(transcript: String, context: MeetingContext?) -> String {
        var header = ""
        if let context {
            if let title = context.title { header += "Meeting: \(title)\n" }
            if !context.attendees.isEmpty {
                // Giving the model real names lets it attribute actions to
                // people rather than to "them 2".
                header += "Participants: \(context.attendees.map(\.name).joined(separator: ", "))\n"
            }
            if !header.isEmpty { header += "\n" }
        }

        return """
            You are summarizing a meeting transcript. The transcript is labelled by
            speaker: "me" is the person recording, and other labels are the people
            they spoke with.

            \(header)Transcript:
            \"\"\"
            \(transcript)
            \"\"\"

            Reply with JSON only, in exactly this shape:
            {
              "overview": "two or three sentences on what the meeting was about and what came of it",
              "keyPoints": ["the points worth remembering"],
              "decisions": ["decisions actually made, not topics discussed"],
              "actionItems": [{"task": "what someone committed to do", "owner": "who, or null"}]
            }

            Rules:
            - Use only what the transcript says. Invent nothing.
            - A decision is something settled, not merely raised.
            - An action item is a commitment someone made, not a suggestion.
            - Attribute an owner only when the transcript makes it clear; otherwise null.
            - Any list may be empty. An empty list is a better answer than a guess.
            """
    }

    /// First pass for a transcript too long to summarize in one request.
    static func condense(chunk: String) -> String {
        """
        Condense this section of a meeting transcript into terse notes. Keep
        every decision, commitment, name and number. Drop small talk and
        repetition. Write notes, not prose, and invent nothing.

        \"\"\"
        \(chunk)
        \"\"\"
        """
    }

    /// Parse a model reply into a summary.
    ///
    /// Models wrap JSON in prose or code fences no matter how firmly they are
    /// asked not to, so the object is extracted rather than assumed.
    static func parse(_ reply: String) throws -> MeetingSummary {
        guard let data = jsonObject(in: reply) else {
            throw SummaryError.badResponse("no JSON object in the reply")
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SummaryError.badResponse("the JSON did not parse")
        }

        let overview = (object["overview"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let items = (object["actionItems"] as? [[String: Any]] ?? []).compactMap {
            item -> MeetingSummary.ActionItem? in
            guard let task = (item["task"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !task.isEmpty
            else { return nil }
            let owner = (item["owner"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return MeetingSummary.ActionItem(
                task: task, owner: (owner?.isEmpty ?? true) ? nil : owner)
        }

        var summary = MeetingSummary(overview: overview)
        summary.keyPoints = strings(object["keyPoints"])
        summary.decisions = strings(object["decisions"])
        summary.actionItems = items
        guard !summary.isEmpty else {
            throw SummaryError.badResponse("the reply contained no summary content")
        }
        return summary
    }

    private static func strings(_ value: Any?) -> [String] {
        (value as? [Any] ?? []).compactMap {
            ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
    }

    /// Extract the outermost JSON object, ignoring fences and commentary.
    static func jsonObject(in reply: String) -> Data? {
        guard let start = reply.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var index = start
        while index < reply.endIndex {
            let character = reply[index]
            if escaped {
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "\"" {
                inString.toggle()
            } else if !inString {
                if character == "{" { depth += 1 }
                if character == "}" {
                    depth -= 1
                    if depth == 0 {
                        return String(reply[start...index]).data(using: .utf8)
                    }
                }
            }
            index = reply.index(after: index)
        }
        return nil
    }
}
