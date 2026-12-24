import Foundation

/// The words AI Room puts on air, the topic and the chat panel, wrapped for the canvas the
/// scene was last built for.
@MainActor
final class OBSTextPanels {
    /// Every spoken line, host cut-in and audience comment of this show.
    private var chat: [String] = []
    /// Full-width cells per line.
    private var topicColumns = 26.0
    private var chatRows = OBSProtocol.chatRows(height: 1080, fontSize: 26)
    private var chatColumns = OBSProtocol.columns(wrapWidth: OBSProtocol.chatWrapWidth(width: 1920, height: 1080), fontSize: 26)

    var chatText: String { OBSProtocol.chat(chat, columns: chatColumns, maxLines: chatRows) }
    func topicText(_ topic: String) -> String { OBSProtocol.wrap(topic, columns: topicColumns) }

    func fitTopic(width: Double, height: Double) {
        topicColumns = OBSProtocol.columns(wrapWidth: width * OBSProtocol.stageFraction * 0.85, fontSize: (38 * height / 1080).rounded())
    }

    func fitChat(width: Double, height: Double, fontSize: Double) {
        chatColumns = OBSProtocol.columns(wrapWidth: OBSProtocol.chatWrapWidth(width: width, height: height), fontSize: fontSize)
        chatRows = OBSProtocol.chatRows(height: height, fontSize: fontSize)
    }

    func clearChat() { chat = [] }

    /// Returns false when the line has nothing to show.
    func addChat(_ who: String, _ text: String) -> Bool {
        let line = OBSProtocol.chatLine(speaker: who, line: text)
        guard !line.isEmpty else { return false }
        chat.append(line)
        chat = Array(chat.suffix(40))
        return true
    }
}
