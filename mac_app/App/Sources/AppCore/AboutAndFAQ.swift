// About (who built the app) and the privacy & safety FAQ. Shown from the map's info button,
// the app menu and Settings → About. The FAQ is built into the app so it works offline.

import AppKit
import SwiftUI

public enum Credits {
    public static let author = "Sujay Alaspure"
    public static let instagramHandle = "@heysujayy"
    public static let instagram = URL(string: "https://www.instagram.com/heysujayy/")!
    public static let copyright = "© 2026 Sujay Alaspure"
    public static let buyMeACoffee = URL(string: "https://buymeacoffee.com/sujayalaspure")!

    /// QR code for `buyMeACoffee` (bundled image).
    public static var buyMeACoffeeQR: NSImage? {
        Bundle.module.url(forResource: "BuyMeACoffeeQR", withExtension: "png").flatMap(NSImage.init(contentsOf:))
    }

    /// UPI payment QR code (bundled image, light on dark).
    public static var upiQR: NSImage? {
        Bundle.module.url(forResource: "upiQR", withExtension: "PNG").flatMap(NSImage.init(contentsOf:))
    }

    public static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }
}

// MARK: - About

public struct AboutView: View {
    /// Called by "Privacy & Safety FAQ"; the host decides how to show it.
    let onShowFAQ: () -> Void
    /// Set when shown in a sheet (adds a Done button).
    let onDone: (() -> Void)?
    @State private var showsUPI = false

    public init(onShowFAQ: @escaping () -> Void, onDone: (() -> Void)? = nil) {
        self.onShowFAQ = onShowFAQ; self.onDone = onDone
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 72, height: 72)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("Postcard").font(.title.weight(.semibold))
                        Text("Version \(Credits.version)").font(.callout).foregroundStyle(.secondary)
                    }
                    Text("Your year of travel on a map, from your own photos and videos.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 28)
            .padding(.top, 20)

            Form {
                Section {
                    LabeledContent("Built by \(Credits.author)") {
                        Link("\(Credits.instagramHandle) on Instagram", destination: Credits.instagram)
                    }
                    LabeledContent {
                        Button("Read FAQ", action: onShowFAQ)
                    } label: {
                        Text("Privacy & Safety")
                        Text("Your photos and videos stay on this Mac.")
                    }
                }
                Section {
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Enjoying the app?").font(.headline)
                            Text(showsUPI ? "Scan the code with any UPI app." : "Scan the code with your phone, or open the page here.")
                                .font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 8) {
                                Link(destination: Credits.buyMeACoffee) {
                                    // Own fill: a prominent button turns grey in inactive windows, hiding the black text.
                                    Label("Buy me a coffee", systemImage: "cup.and.saucer.fill")
                                        .foregroundStyle(.black)
                                        .padding(.horizontal, 12).padding(.vertical, 5)
                                        .background(Color(red: 1, green: 0.87, blue: 0), in: RoundedRectangle(cornerRadius: 6))
                                }
                                Button { showsUPI.toggle() } label: {
                                    UPIMark()
                                        .frame(width: 12, height: 16)
                                        .padding(.horizontal, 9).padding(.vertical, 5)
                                        .background(.white, in: RoundedRectangle(cornerRadius: 6))
                                        .overlay { if showsUPI { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 2) } }
                                        .contentShape(Rectangle())
                                }
                                .help(showsUPI ? "Show the Buy me a coffee code" : "Pay with UPI")
                                .accessibilityLabel("UPI code")
                                .accessibilityAddTraits(showsUPI ? .isSelected : [])
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 6)
                        }
                        Spacer(minLength: 0)
                        if showsUPI, let qr = Credits.upiQR {
                            Image(nsImage: qr)
                                .resizable().interpolation(.high)
                                .scaledToFill()     // crops the image's empty sides
                                .frame(width: 112, height: 112)
                                .clipped()
                                // Dark on light, which every scanner reads; the rotation puts the logo's hues back.
                                .colorInvert().hueRotation(.degrees(180))
                                .padding(6)
                                .background(.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .accessibilityLabel("QR code for paying with UPI")
                        } else if let qr = Credits.buyMeACoffeeQR {
                            Image(nsImage: qr)
                                .resizable().interpolation(.high)
                                .frame(width: 112, height: 112)
                                .padding(6)
                                .background(.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .accessibilityLabel("QR code for the Buy me a coffee page")
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)

            Text(Credits.copyright).font(.caption).foregroundStyle(.secondary)
            if let onDone {
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, 20)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 20)
    }
}

/// The UPI logo's two arrowheads.
private struct UPIMark: View {
    var body: some View {
        ZStack {
            Arrow(shift: 0.3).fill(Color(red: 0.05, green: 0.53, blue: 0.25))
            Arrow(shift: 0).fill(Color(red: 0.93, green: 0.46, blue: 0.13))
        }
    }

    private struct Arrow: Shape {
        let shift: CGFloat
        func path(in r: CGRect) -> Path {
            let w = r.width * 0.7, x = r.minX + r.width * shift
            return Path { p in
                p.move(to: CGPoint(x: x + w * 0.5, y: r.minY))
                p.addLine(to: CGPoint(x: x + w, y: r.midY))
                p.addLine(to: CGPoint(x: x, y: r.maxY))
                p.closeSubpath()
            }
        }
    }
}

// MARK: - FAQ

public struct FAQView: View {
    let onDone: () -> Void
    @State private var expanded: Set<String> = [FAQ.items[0].question]

    public init(onDone: @escaping () -> Void) { self.onDone = onDone }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Privacy & Safety FAQ", systemImage: "lock.shield").font(.headline)
                Spacer()
                Button(expanded.count == FAQ.items.count ? "Collapse All" : "Expand All") {
                    expanded = expanded.count == FAQ.items.count ? [] : Set(FAQ.items.map(\.question))
                }
                .buttonStyle(.link)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(FAQ.sections, id: \.self) { section in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(section.uppercased())
                                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            ForEach(FAQ.items.filter { $0.section == section }) { item in
                                DisclosureGroup(isExpanded: binding(item.question)) {
                                    Text(item.answer)
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.top, 4).padding(.bottom, 6)
                                } label: {
                                    Text(item.question).font(.body.weight(.medium))
                                        .contentShape(Rectangle())
                                        .onTapGesture { toggle(item.question) }
                                }
                                Divider()
                            }
                        }
                    }
                    Text("Questions or feedback? Message \(Credits.author) on Instagram (\(Credits.instagramHandle)). Like the app? You can buy me a coffee from the About screen.")
                        .font(.caption).foregroundStyle(.tertiary)
                }
                .padding(20)
            }
            Divider()
            HStack {
                Link("Instagram \(Credits.instagramHandle)", destination: Credits.instagram).font(.callout)
                Spacer()
                Button("Done", action: onDone).keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
        }
        .frame(width: 620, height: 640)
    }

    private func binding(_ q: String) -> Binding<Bool> {
        Binding(get: { expanded.contains(q) }, set: { if $0 { expanded.insert(q) } else { expanded.remove(q) } })
    }

    private func toggle(_ q: String) {
        if expanded.contains(q) { expanded.remove(q) } else { expanded.insert(q) }
    }
}

struct FAQItem: Identifiable {
    var id: String { question }
    let section: String
    let question: String
    let answer: String
}

enum FAQ {
    static let sections = ["Privacy", "Internet & offline", "Search inside photos", "AI agents", "Your files & data", "Safety"]

    static let items: [FAQItem] = [
        // Privacy
        FAQItem(section: "Privacy", question: "Are my photos or videos uploaded anywhere?",
                answer: "No. The app reads your photos and videos where they are, on your Mac or your drives, and never uploads them. There is no server, no cloud sync and no account. Everything the app learns (locations, dates, places, search index) is stored in a database on this Mac."),
        FAQItem(section: "Privacy", question: "Does the app collect analytics, track me or show ads?",
                answer: "No. There is no analytics, no tracking, no crash reporting to the developer and no ads. The app never sends anything to the developer."),
        FAQItem(section: "Privacy", question: "Do I need to sign in or create an account?",
                answer: "No. There is no sign-in of any kind."),
        FAQItem(section: "Privacy", question: "Where is my data stored?",
                answer: "Your library (folders, places, dates, coordinates, notes, trip names and the search index) is in ~/Library/Application Support/Postcard/library.sqlite. Thumbnails and the compiled search model are in ~/Library/Caches/Postcard. Nothing is stored anywhere else."),
        FAQItem(section: "Privacy", question: "Is my location history sensitive? How is it protected?",
                answer: "Yes: the library shows where you were and when. It stays on your Mac and is protected by your macOS user account (and by FileVault, if it's on). It isn't encrypted separately, so anyone who can log in to your Mac account could open it. Be careful when sharing an exported library file or a recap poster, since they contain places and dates."),
        FAQItem(section: "Privacy", question: "Does the app recognise faces?",
                answer: "Only yours, and only if you ask. In Settings → You you can tag your own face and find photos of yourself. To do that, the app compares the faces in your photos with the ones you tagged, on this Mac, and stores a list of numbers for each face in the library database. It never names or groups anyone else. An AI agent you connect can read that database. Without the face model, search can only tell that a person is in a frame, not who it is."),

        // Internet & offline
        FAQItem(section: "Internet & offline", question: "Does the app work fully offline?",
                answer: "Almost everything works offline: scanning folders, reading GPS and dates, places, trips, the gallery, video playback, the year recap poster, search inside photos and videos, and indexing. Only the map background and looking up new place names need the internet."),
        FAQItem(section: "Internet & offline", question: "Why does it use the internet at all?",
                answer: "Four things. The first three go through Apple:\n• Map tiles. The map is Apple Maps (MapKit), which downloads map images for the area you're looking at.\n• Place names. To show \"Hampi\" instead of coordinates, the app asks Apple's geocoder for the name of each place. You can turn this off in Settings → Places → Look up place names.\n• Dictation on older macOS. On macOS 14–15 the note dictation (mic button) can use Apple's speech servers. On macOS 26 and later it runs on this Mac after a one-time model download.\n• AI models. The story, speech and face models are downloaded once from Hugging Face. Only the model files are fetched; nothing about you or your photos is sent.\nThe app itself never contacts any other server."),
        FAQItem(section: "Internet & offline", question: "What exactly is sent when place names are looked up?",
                answer: "Only one coordinate per place (the centre of a cluster of photos), sent to Apple's geocoding service, which replies with a name. No photos, file names, dates or other details are sent. Each place is looked up once and the name is saved, so it's not repeated. Turn \"Look up place names\" off to send nothing; you can still name places yourself."),
        FAQItem(section: "Internet & offline", question: "What does Apple see when the map loads?",
                answer: "Like any app using Apple Maps, Apple's servers receive requests for the map areas being shown. Apple's Maps privacy policy applies; Apple says map requests are not linked to your Apple Account. The app doesn't send your photos' locations to draw markers or routes; those are drawn locally on top of the map."),
        FAQItem(section: "Internet & offline", question: "What happens if I'm offline?",
                answer: "Places, trips, the gallery and search keep working. The map may show blank areas where tiles aren't cached, and new places stay unnamed until you're online again (or you name them yourself)."),

        // Search inside photos
        FAQItem(section: "Search inside photos", question: "How does \"search inside photos and videos\" work? Is it uploaded to an AI service?",
                answer: "No upload. It uses Apple's MobileCLIP model and the Vision framework, both running on this Mac's Neural Engine. Each photo and some video frames are turned into a list of numbers (an embedding) describing what's in them, and your search text is turned into the same kind of numbers locally. Matching happens on your Mac."),
        FAQItem(section: "Search inside photos", question: "What is stored by the search index?",
                answer: "For each photo and sampled video frame: its embedding (512 numbers), scene labels like \"beach\" or \"road\", how many people are visible, and the time in the video. No copies of your photos or video frames are kept. Small thumbnails for results are cached in ~/Library/Caches."),
        FAQItem(section: "Search inside photos", question: "Can I turn it off or delete the index?",
                answer: "Yes. Settings → Search → \"Search inside photos and videos\" turns off indexing and search. The index rows stay in the library database until the media is removed; deleting the library (see below) removes them too."),
        FAQItem(section: "Search inside photos", question: "Is the search model downloaded from the internet?",
                answer: "No. The model files ship inside the app (Contents/Resources/Models). The first time, macOS compiles them for your Mac, which takes a few seconds and needs no internet."),

        // AI agents
        FAQItem(section: "AI agents", question: "What are \"AI agents\" in Settings? Do they send my data?",
                answer: "Nothing happens unless you set it up. The app includes a small tool (tle mcp) that lets an AI app you choose, such as Claude Desktop or Claude Code, ask questions about your library. If you connect one, the agent can read places, dates, file paths and search results, and whatever it reads becomes part of your conversation with that AI service, so that service's privacy policy applies. It can't read the photos themselves."),
        FAQItem(section: "AI agents", question: "Can an AI agent change my library or files?",
                answer: "It can never change your photo or video files. The only change an agent can make is renaming places, and only if you start it with --allow-writes and turn on \"Allow agents to rename places\" in Settings → AI Agents. Both are off by default."),

        // Your files & data
        FAQItem(section: "Your files & data", question: "Does the app modify, move or delete my photos?",
                answer: "Never. It only reads files. It doesn't write metadata back, rename, move or delete anything. Removing a folder from the library only removes it from the app; your files stay untouched."),
        FAQItem(section: "Your files & data", question: "Why does the app ask for access to folders and drives?",
                answer: "macOS requires permission for an app to read folders you choose, especially on external drives. The app remembers that permission so it can rescan later. It only reads the folders you added."),
        FAQItem(section: "Your files & data", question: "Why does it ask for the microphone?",
                answer: "Only for dictating notes with the mic button. The microphone is used only while you dictate, and audio isn't saved."),
        FAQItem(section: "Your files & data", question: "How do I delete all my data?",
                answer: "Quit the app, then delete the folder ~/Library/Application Support/Postcard and ~/Library/Caches/Postcard. That removes the library, search index, notes and thumbnails. Your photos and videos are not affected."),
        FAQItem(section: "Your files & data", question: "What's in an exported library file?",
                answer: "File paths, dates, coordinates, place names, notes and trip names (not the photos). Treat it as private: anyone with the file can see where and when you travelled."),
        FAQItem(section: "Your files & data", question: "What happens when a drive is unplugged?",
                answer: "Its places stay on the map and the folder shows as offline. Photos from that drive can't be opened until it's connected again. Search indexing for that drive continues automatically when you plug it back in."),

        // Safety
        FAQItem(section: "Safety", question: "Is the app safe to install?",
                answer: "It's built and code-signed by the developer, and it runs with macOS's normal protections. It doesn't install background services, browser extensions or login items. If macOS warns the first time you open it, right-click the app and choose Open."),
        FAQItem(section: "Safety", question: "Does it run anything in the background when closed?",
                answer: "No. Scanning and search indexing only run while the app is open, and stop when you quit. Indexing can be paused at any time from the toolbar."),
        FAQItem(section: "Safety", question: "Does it use a lot of battery or disk space?",
                answer: "Indexing a large library uses CPU and the Neural Engine for a while, then only new files are processed. The library and search index usually take tens of megabytes; thumbnails are a cache that macOS can clear."),
    ]
}
