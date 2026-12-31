import SwiftUI

enum GuideTopic: String, CaseIterable, Identifiable {
    case start = "Getting started", history = "Chats & projects", files = "Files & model support"
    case knowledge = "Knowledge", tools = "Tools & API access"
    case privacy = "Privacy & storage", serve = "Server & sharing", tune = "Training", cluster = "Cluster", keys = "Keyboard shortcuts"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .start: "sparkles"
        case .history: "folder"
        case .files: "paperclip"
        case .knowledge: "books.vertical"
        case .tools: "wrench.and.screwdriver"
        case .privacy: "lock"
        case .serve: "network"
        case .tune: "chart.xyaxis.line"
        case .cluster: "point.3.connected.trianglepath.dotted"
        case .keys: "command"
        }
    }
    var notes: [(String, String)] {
        switch self {
        case .start: [
            ("Where do I start?", "Use Chat to ask questions. Use Cluster to run one large model on several Macs. Use Server to let other apps use your model. You can chat while the server runs."),
            ("Set up MLX", "Open Models and choose Set Up. The first installation downloads Python and MLX. Choose Add Model to browse by task. Start with Qwen3 4B for writing, a Coder model for code, SmolVLM for photos or Gemma 4 E2B for audio."),
            ("Choose a model that fits", "Select Fits this Mac to see models within the estimated chat budget. Check memory, download size, the engine and license. A tight fit may require shorter chats. Long conversations, attachments and training can need more memory. Open How fit is estimated for details."),
            ("Discover new models", "Add Model opens recommendations for this Mac. New & Trending shows public MLX Community releases. In Explore All, type to filter locally or press Return to search public MLX repositories on Hugging Face. Use Repository for a full model ID or URL."),
            ("Manage updates", "In Models, choose Updates. The catalog checks public metadata daily while the app is active. Disable daily checks here or refresh on demand. Under Models, Check Models sends the public IDs of downloaded models to Hugging Face. You review each update before any weights change. Previous weights stay in a hidden backup folder."),
            ("Check a downloaded model", "Stop the active server. In Models, choose Test on This Mac from the model’s menu. This runs a short private text prompt without adding a conversation. Media models first need Set Up Media in Chat. Test results last until you refresh the library or quit."),
            ("Bring your own", "Add Model also checks a public Hugging Face model ID or URL, or a local MLX folder. Previewing a repository reads public metadata. Download uses the revision you reviewed. Local folders stay in place."),
            ("Start a conversation", "Select a model and choose Open Chat. Type a question and press Command-Return. Text chat starts a private server on this Mac. Media chat uses a separate local process."),
            ("Chat space", "Click Context below your message to see how much the model can read. The amount depends on the model and this Mac. Your messages, files and tools share that space. Lower the reply limit to leave more room for them."),
            ("If a reply repeats", "Chat stops loops. If a long answer comes back again, Chat may try once more. Click Show first reply to see both. Chat won’t run tools again. If you’re still stuck, choose New Chat with This Question. Check your draft before you send it."),
            ("If an add-on gets stuck", "When an add-on fails its check, stop the server when it’s safe. Choose Use Original Model and check your draft."),
            ("Read a reply", "Use the source icon to view Markdown, the copy icon for the original reply, or Copy code for a sample. Increase the reply limit if an answer stops early."),
            ("Switch models", "In Chat, pick another model to keep talking. If the picker is locked, stop the server first when it’s safe. Earlier replies keep their model names. A new model starts without an add-on and must support the media in this chat.")
        ]
        case .history: [
            ("Save a PDF", "Open the chat and press Shift-Command-E, or choose Export Chat as PDF in its History menu. The PDF includes all messages, earlier reply attempts, tool names and file names. Attached files stay separate. Check the PDF before sharing it."),
            ("Find past chats", "Open Chat and show History. Search chat titles or model names. Choose a conversation to resume it. If the original model is busy or missing, you can still read the transcript."),
            ("Organize a project", "Use the folder button to create a project. Choose a project and click New Chat, or use a chat’s menu to move it. Projects organize conversations. They never share prompts, documents or memory between chats."),
            ("Rename and delete", "Open a chat’s menu or secondary-click its row. Deleting a chat removes its saved inputs and replies. Removing a project keeps its chats in All Chats.")
        ]
        case .files: [
            ("Check a reply", "Ask “Are you sure?” to check the same question against the file, or name the field you want to check. When there are several IDs, read the labels before you use one. A dated file may not tell you what’s true today."),
            ("Attach before sending", "Choose the paperclip or drop local files into Chat. Review the chips and type your request. Click the × to remove a file before sending. Attach up to six files per message."),
            ("Documents and code", "Any chat model can read text from PDFs, DOCX, RTF, code, Markdown, CSV and JSON. Click Context in Chat to see how much text you can add. Images, video or audio can reduce that amount."),
            ("Images and video", "Choose a supported vision model such as SmolVLM with its processor and vision weights. A video contributes four evenly spaced still frames without sound. Use up to eight images or frames per conversation. Images are resized to at most 1,024 pixels on the long edge."),
            ("Sound", "Choose a full Gemma 4 model with an audio encoder, such as E2B. Attach one clip up to 30 seconds per conversation. Audio is converted to mono at 16 kHz. A text-only conversion of the same model can’t listen."),
            ("Read a PDF", "Attach the PDF. Before sending, choose View or Check Text. Compare the two sides and fix names, dates and numbers on the right. Check each marked page. Only this copy changes. For an older chat, start a new chat and attach the original again."),
            ("Ask about a file", "Chat reads a short file in full. For long files, it looks for parts that may answer your question. Click See text sent to the model to check those parts. Click View source to read the whole file. Check numbers and labels against the original. Turn off Use files from this chat to change topics."),
            ("When an option is unavailable", "Stop the text server, select the original model and choose Set Up Media if prompted. Media needs a supported model configuration, matching weights and a processor. If you use a cluster or an add-on, you can attach documents only. Use files up to 32 MB each or videos up to 300 MB.")
        ]
        case .knowledge: [
            ("Save a set of files", "Open Knowledge. Set up search once. Name your collection and choose Create. Add Files lets you check the text before you save. Search works on this Mac and works best in English."),
            ("Ask a question", "Use Search to see matching text. In Chat, choose a collection above the message box. Open Sources for this answer to read the passages and check the page numbers. The model can still make mistakes."),
            ("Use a project", "Pick a project in Knowledge. Its chats will use this collection by default. Choose Off in Chat to ask without it. Attachments use their own search. Leave tools off for collection questions."),
            ("Teach a model", "Go to Training, then Add info. Choose From Knowledge to copy a file. Check the examples before training. You can search for facts without training a model."),
            ("Control access", "New collections are private. In API Access, choose which collections a key can read. This includes files you add later. In a cluster, the other Macs process the selected text."),
            ("Remove a file", "Use Remove beside a file or the collection menu to delete a collection. Saved chat passages, training copies and original files stay where they are.")
        ]
        case .tools: [
            ("Connect a server", "Set up MLX, then open Tools → MCP Servers. Select Firecrawl, Treg or Custom MCP. Use a public HTTPS endpoint or localhost. Enter the bearer token without the Bearer prefix. This build has no browser sign-in. Use a separate limited provider account for shared tools."),
            ("Local processes", "Choose a trusted installed executable by its full path. Enter arguments as a JSON array of strings and optional environment variables as a JSON object of strings. Keep secrets out of arguments. Discovery and calls run with your Mac account’s access."),
            ("Discover and approve", "Choose Discover Tools and review the descriptions and input schemas. Select All and Clear All change this server’s selection. When searching, Select Matches and Clear Matches affect only the results. Save & Enable applies your choices. API users still need separate grants. Treg’s call tool can expose many underlying actions."),
            ("Manage a connection", "Connect a service shows which services are connected or disabled. Choose Manage to review an existing connection. Restart a running server to load new connections. Changing a connection clears user permissions for it."),
            ("Use in Chat", "Choose the wrench beside the message field and turn on connections for one reply. Each connection offers only the tools you approved in MCP Servers. Review each proposed call and allow it once or decline. Up to three calls can run per reply. For models without tool support, use Run Tool in MCP Servers and attach the result."),
            ("See tool activity", "Chat shows the tool name, status and elapsed time above the reply. No tools used means the model answered without calling a selected connection. Direct local date and time questions use your Mac clock automatically and stay on this Mac."),
            ("Give a client access", "Open API Access and create a user. Copy its key once. All active user keys can use the loaded model. Each tool you grant also allows direct calls and automatic model requests without approval prompts. You can disable, replace or delete a key. Revoking access blocks new calls, including the next call in a running reply."),
            ("External actions", "A tool can share chat or file contents, change an account or incur fees. Review arguments and treat results as untrusted. Stopping a reply can’t undo work already sent. Cluster peers process the conversation and tool results. Only the coordinator contacts MCP servers.")
        ]
        case .privacy: [
            ("On this Mac", "Chat saves conversations after each response in the Chats folder in Application Support. The local database contains prompts, replies, extracted documents, resized images, sampled frames and converted sound. It has no separate encryption password. Backups of this Mac may include it."),
            ("What leaves your Mac", "Setup, model downloads and catalog checks use the internet. Daily checks fetch public listings without your model list. Search Hub sends your search terms. Ordinary local chat runs offline. MCP discovery contacts the chosen service. Tool calls send their arguments and can incur charges. Distributed chat shares prompt and tool result tokens with selected peers."),
            ("Other clients", "The local API returns original text. MLX Pro does not save API-only conversations to Chat history. The app’s file picker and rich formatting are private to Chat.")
        ]
        case .serve: [
            ("Start here", "Open Server. Pick a text model and click Start Server. If you already started a text chat or a cluster, the server is ready. It takes one request at a time."),
            ("On this Mac", "Give each app a key in API Access. Copy the Local URL and model ID from Server. Enter them and the key in the other app. Keep your owner key private."),
            ("On another device", "Join the same trusted network. Choose Add Network User or open API Access and turn on Allow network access for a user. Copy new keys right away. Give each user only their own key."),
            ("Start sharing", "Pick the network in Server. Choose Start Sharing and check the list of users. Save the certificate. It helps other devices check that they have reached your Mac."),
            ("Connect an app", "Send the public certificate, Network URL and model ID to the user. Send the key in private. Their app must let them choose the certificate for this server. Keep certificate checks on."),
            ("End access", "Choose Stop Sharing to keep using Chat here. You can also turn off a key in API Access. Turning off the last network key stops sharing. Each time you start the server, sharing is off."),
            ("If a device can’t connect", "Check the network address and key. Use the latest certificate. Both devices need the same private network. Guest Wi-Fi may block this. Check Local Network under Privacy & Security and the firewall on the Mac."),
            ("Tools in the API", "GET /v1/tools lists the tools for this key. POST /v1/tools/call takes a tool ID and arguments. Add mlx_tools with a list of IDs to a chat request to let the model run tools.")
        ]
        case .tune: [
            ("What can training do?", "Use examples to teach a style or a way to answer. The model can still make mistakes. For a number or name, choose Find in Files and check the page. To see a short training run first, choose Use Sample."),
            ("Add your info", "Open Training and choose New Set to give your work a name. Paste notes or add a readable PDF, Word, RTF or text file. Remove secrets. Only use information you have permission to use."),
            ("Make drafts", "Use the text model running on this Mac or start one here. Choose Make Drafts. The model writes a question. The answer comes from the text you added. Use Draft options to pick a topic. Drafts stay on this Mac and never call tools."),
            ("Scanned PDFs", "In Add info, choose View or Check Text. Check each marked page and fix the words before making examples. This Mac reads scans locally. On macOS 26 or later, it can also find tables. Check each row against the PDF."),
            ("Remove a file", "Choose Remove File in Add info, Review or Train. Check the count before you delete its drafts and approved examples. This keeps your original document, past exports and saved add-ons. If you already trained a model, train again without the file."),
            ("Start with a chat", "Below a reply, click Use as Training Example. Check the question and answer. Add any missing context. Earlier messages and files stay in Chat. You can also write an example from scratch in Training."),
            ("Check each answer", "In Review, use Read the source. Check what the question asks. Edit the answer so it is clear and correct. Only approved examples go into training or an export. Choose Undo Approval to leave one out."),
            ("Save a question for a check", "Choose Test Only for a new question with a clear answer. The model won’t train on it. The app uses it to pick the best step. Save a different question to ask in Try it."),
            ("Train", "Stop the server when it is safe to do so. Other people may be using it. Pick the model you want to teach. Each run starts with the original model and saves a separate add-on. Start with a short run. Stop a run at any time to keep your examples."),
            ("Try it", "Ask a new question and click Compare Answers. Read both replies. Try a question on a different topic too. If an answer keeps repeating, check for broken text or long codes in Review. If you like the trained version, choose Try in Chat. To switch back, stop the server and choose Original model in the Add-on menu in Chat."),
            ("Delete a trained model", "In Models, find Trained models. Choose Delete next to the run you want to remove. Check its name, then choose Move to Trash. If the server is using it, stop the server when it’s safe. You keep the original model, other runs, and examples. You can still read old chats."),
            ("Save and share", "Examples and source excerpts stay on this Mac. Raw notes and file choices clear when you quit. Export Approved makes a new folder with the approved pairs. Deleting a set leaves your exports and trained versions in place. A model may repeat details it learned. Check it before sharing."),
            ("Bring a dataset", "Choose Folder uses all examples in train.jsonl. You can also provide valid.jsonl to check the results. Keep each question and answer short. The model has room for up to 512 tokens per example, including formatting.")
        ]
        case .cluster: [
            ("Before you start", "Use trusted Macs with Thunderbolt 5. Open Cluster and follow the setup guide on each Mac. Download the same version of the model in MLX Pro on each one. Each Mac needs room for the whole file on disk."),
            ("Two Macs", "On the first Mac, pick the network address the other Mac can reach. Pick the port for your cable. Enter the other Mac’s SSH login and cable port. If you need help, open How to set up each Mac."),
            ("More Macs", "Choose Use a file. Save the template and fill in each Mac’s login, address and ports. Put this Mac first. Import the file and check the names."),
            ("Start your cluster", "Pick a model. Choose Start Cluster. All the Macs can read your messages and tool results. Open Chat to ask a question or Server to share the model. This feature still needs testing on separate Macs.")
        ]
        case .keys: [
            ("Chat", "⌘N    New chat\n⇧⌘N    New project\n⇧⌘A    Attach files\n⌘Return    Send\nEscape    Stop generating"),
            ("Workspace", "⌘1–5    Models, Chat, Training, Server, Cluster\n⌘6    MCP Servers\n⌘7    API Access\n⌘8    Knowledge\n⌘O    Add model\n⌘.    Stop current task\n⌘?    Open this guide")
        ]
        }
    }

    @MainActor static func about() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.paragraphSpacing = 4
        let credits = NSMutableAttributedString(
            string: "Carolina SI/AI\na DBA of M.R. Dula Enterprise, LLC",
            attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor,
                         .paragraphStyle: paragraph]
        )
        credits.addAttribute(.font, value: NSFont.systemFont(ofSize: 14, weight: .semibold),
                             range: (credits.string as NSString).range(of: "Carolina SI/AI"))
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "MLX Pro", .applicationIcon: NSImage.mlxProMark, .credits: credits
        ])
    }
}

struct HelpCommands: Commands {
    @ObservedObject var desk: Workspace
    @Environment(\.openWindow) private var openWindow

    func show(_ topic: GuideTopic) {
        desk.helpTopic = topic
        openWindow(id: "guide")
    }
    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("MLX Pro Help") { show(.start) }.keyboardShortcut("/", modifiers: [.command, .shift])
            Divider()
            Button("Chats & Projects") { show(.history) }
            Button("Connect Macs in a Cluster") { show(.cluster) }
            Button("Server & Network Sharing") { show(.serve) }
            Button("Teach a Model") { show(.tune) }
            Button("Files & Model Support") { show(.files) }
            Button("Search with Knowledge") { show(.knowledge) }
            Button("Tools & API Access") { show(.tools) }
            Button("Privacy & Storage") { show(.privacy) }
            Button("Keyboard Shortcuts") { show(.keys) }
            Divider()
            Button("About MLX Pro") { GuideTopic.about() }
        }
    }
}

struct HelpGuide: View {
    @EnvironmentObject private var desk: Workspace
    @State private var query = ""
    var topics: [GuideTopic] {
        GuideTopic.allCases.filter { topic in
            query.isEmpty || topic.rawValue.localizedCaseInsensitiveContains(query)
                || topic.notes.contains { ($0.0 + " " + $0.1).localizedCaseInsensitiveContains(query) }
        }
    }
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading) {
                TextField("Search help", text: $query).textFieldStyle(.roundedBorder).padding([.top, .horizontal], 12)
                List(topics, selection: $desk.helpTopic) { topic in
                    Label(topic.rawValue, systemImage: topic.symbol).tag(topic)
                }.listStyle(.sidebar)
            }.frame(width: 212)
            Divider()
            if topics.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                let topic = topics.contains(desk.helpTopic) ? desk.helpTopic : topics[0]
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Label(topic.rawValue, systemImage: topic.symbol).font(.title.bold())
                        ForEach(topic.notes, id: \.0) { heading, detail in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(heading).font(.headline)
                                Text(detail).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        if topic == .privacy {
                            Button("Show Data Folder in Finder") { NSWorkspace.shared.open(Workspace.root) }
                        }
                    }.padding(28).frame(maxWidth: .infinity, alignment: .leading)
                }.id(topic)
            }
        }.tint(.brass).frame(minWidth: 680, minHeight: 430)
        .onChange(of: desk.helpTopic) { _, new in if !topics.contains(new) { query = "" } }
    }
}
