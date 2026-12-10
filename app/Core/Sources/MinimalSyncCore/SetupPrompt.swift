/// The text the user hands to their agent. spec/setup-prompt.md is the source of truth;
/// a test checks `template` against it character for character.
public enum SetupPrompt {
    /// Where agents read the contract: the public spec repo. Raw file, so agents get
    /// plain Markdown, and relative links in it (schema.json, vectors/) resolve to raw files too.
    public static let contractURL = "https://raw.githubusercontent.com/lawrencebrown/minimal-sync-spec/main/spec/RECEIVER.md"

    public static let template = """
    I want to receive my Apple Health data from the Minimal Sync iPhone app.

    Please build and deploy a small HTTPS endpoint (a "receiver") that follows
    the Minimal Sync receiver contract:
    {{CONTRACT_URL}}
    Read the whole contract before you start. If you can't open links, ask me
    to paste it.

    Deploy it on the platform I already use for my projects. If you don't know
    which one that is, ask me. Store the data somewhere I can use it later, and
    tell me where.

    You won't get a secret from me: my phone gives the receiver its secret
    when I connect. Make a claim code as the contract says, and store it as a
    platform secret named MINIMAL_SYNC_CLAIM_CODE.

    I'll choose which data types to send on my phone after I connect, and I may
    turn on more later, so store every type in the contract.

    Before you hand it over, check the receiver against the contract's test
    vectors and tell me the result.

    When it's deployed, give me this link with the receiver's URL
    (percent-encoded) and the claim code filled in, as a link I can tap:
    minimalsync://connect?url=<receiver URL>&code=<claim code>
    If you can show images, put a QR code of the same link under it, with the
    line "On a computer? Scan this with your iPhone camera."

    When I open the link, my phone claims the receiver with the code, then
    checks it: first a ping with a wrong signature, which must be rejected, then
    a real ping whose challenge must be echoed back. Only then does it send my
    data.

    When I tell you I've connected, check the receiver and tell me how many
    samples it has stored for each type. Never show me the readings.
    """

    /// Fills in the template. The prompt is the same for every user.
    public static func render(contractURL: String) -> String {
        template.replacingOccurrences(of: "{{CONTRACT_URL}}", with: contractURL)
    }

    /// The prompt for reading on a phone. The template is wrapped for a text file; here the breaks inside a
    /// paragraph become spaces. Lines that stand alone (the contract URL, the link) stay whole.
    public static func reflowed(_ prompt: String) -> String {
        let standalone = ["https://", "http://", "minimalsync://"]
        return prompt.components(separatedBy: "\n\n").map { paragraph in
            var lines: [String] = []
            var joining = false
            for line in paragraph.components(separatedBy: "\n") {
                if standalone.contains(where: line.hasPrefix) {
                    lines.append(line)
                    joining = false
                } else if joining {
                    lines[lines.count - 1] += " " + line
                } else {
                    lines.append(line)
                    joining = true
                }
            }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}
