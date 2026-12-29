import SwiftUI

struct Ridges: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            for i in 0...60 {
                let t = Double(i) / 60
                var path = Path()
                for j in 0...180 {
                    let x = Double(j) / 180.0
                    let wave = 0.23 * sin(10*x - t*2.5) + 0.13 * cos(17*x + t*2) + 0.04 * sin(27*x - 3*t)
                    let y = 0.40 + 0.63*t + wave - 0.11*x
                    let pt = CGPoint(x: x*w, y: y*h)
                    if j == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                }
                let colors: [Color] = [.clear, .clear, .ember.opacity(0.22), .ember.opacity(0.85 - 0.45*t), .orange.opacity(0.8)]
                ctx.stroke(path, with: .linearGradient(Gradient(colors: colors), startPoint: .zero, endPoint: CGPoint(x: w, y: 0)), lineWidth: 0.85)
            }
        }.accessibilityHidden(true)
    }
}

struct LibraryView: View {
    @EnvironmentObject var d: Workspace
    @State private var mac: MacCapacity?
    private var suggestions: [ModelOption] {
        guard let mac else { return [] }
        return Array(d.discovery.ranked(mac: mac, models: d.models).filter { !$0.installed }.prefix(3))
    }
    var body: some View {
        PageBody {
            ZStack(alignment: .leading) {
                LinearGradient(colors: [Color(red:0.10,green:0.11,blue:0.13), Color(red:0.21,green:0.18,blue:0.16)], startPoint: .leading,endPoint:.trailing)
                Ridges()
                VStack(alignment: .leading, spacing: 12) {
                    Text(d.sharing.active ? "SHARING ON YOUR NETWORK" : d.online ? "MODEL RUNNING" : d.model == nil ? "GET STARTED" : "SELECTED MODEL")
                        .tracking(1.6).font(.system(size: 10, weight: .bold)).foregroundStyle(Color.ember)
                    Text(d.model?.title ?? "Your first local model")
                        .font(.system(size: 30, weight:.semibold, design:.rounded)).lineLimit(1).minimumScaleFactor(0.7)
                    if let m = d.model {
                        Text("\(m.publisher)   /   \(m.precision)   /   \(m.size) weights").foregroundStyle(.white.opacity(0.72))
                        HStack(spacing: 12) {
                            Button { d.page = .chat } label: { Label("Open Chat", systemImage: "bubble.left.fill") }
                                .buttonStyle(.borderedProminent).tint(Color.brass)
                            if d.online {
                                Button("Open Server") { d.page = .server }.buttonStyle(.bordered)
                                Button(d.job == .cluster ? "Stop Cluster" : "Stop Server") { d.stop() }.buttonStyle(.bordered).disabled(d.chatBusy)
                            } else if d.serverHint != nil {
                                Text("Chat only · Choose a text model to share.").font(.callout)
                            } else {
                                Button("Start Server") { d.start(); d.page = .server }.buttonStyle(.bordered).disabled(!d.canServe)
                            }
                        }.controlSize(.large).padding(.top, 5)
                    } else {
                        Text("Download a model or open an MLX folder.").foregroundStyle(.white.opacity(0.75))
                        Button("Add Model…") { d.adding = true }.buttonStyle(.borderedProminent).controlSize(.large).disabled(!d.idle)
                    }
                }.foregroundStyle(.white).padding(26).environment(\.colorScheme, .dark)
            }.frame(height: 197).clipShape(.rect(cornerRadius: 18))
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("On this Mac").font(.title3.bold())
                    Text(String(d.models.count)).foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        d.updatesOpen = true
                    } label: {
                        Label(d.discovery.available.isEmpty ? "Updates" : "Updates (\(d.discovery.available.count))", systemImage: "arrow.down.circle")
                    }
                    Button { d.reload() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.plain).help("Refresh library").disabled(!d.idle)
                    Button("Add Model…") { d.adding = true }.disabled(!d.idle)
                }
                if d.models.isEmpty {
                    Text("Your downloaded and imported models will appear here.").foregroundStyle(.secondary)
                } else {
                    Panel {
                        ForEach(d.models) { model in
                            if model.id != d.models.first?.id { Divider() }
                            HStack(spacing: 12) {
                                Image(systemName: "shippingbox.fill").font(.title2).foregroundStyle(Color.brass)
                                    .frame(width:40,height:40).background(Color.brass.opacity(0.10), in:.rect(cornerRadius:10))
                                VStack(alignment:.leading, spacing: 4) {
                                    Text(model.title).font(.headline).lineLimit(1)
                                    Text("\(model.precision)  ·  \(model.size)").font(.caption).foregroundStyle(.secondary)
                                    Text(model.inputs.sound ? "Documents, images, video frames and audio" :
                                         model.inputs.vision ? "Documents, images and video frames" : "Documents and code")
                                        .font(.caption).foregroundStyle(.secondary)
                                    if let ok = d.chatChecks[model.id] {
                                        Label(ok ? "Chat test passed on this Mac" : "Chat test failed on this Mac",
                                              systemImage: ok ? "checkmark.circle" : "exclamationmark.triangle")
                                            .font(.caption).foregroundStyle(ok ? Color.green : Color.red)
                                    }
                                }
                                Spacer()
                                if let mac {
                                    FitBadge(fit: ModelFit(model.manifest, mac: mac, local: true))
                                }
                                if d.selected == model.id {
                                    Label("Selected", systemImage:"checkmark.circle.fill").foregroundStyle(Color.brass).font(.callout)
                                } else {
                                    Button("Select") { d.selected = model.id }.disabled(!d.idle)
                                }
                                Menu {
                                    if let mac {
                                        let fit = ModelFit(model.manifest, mac: mac, local: true)
                                        Button("Test on This Mac") { d.checkChat(model) }
                                            .disabled(!d.idle || fit.needsSetup || fit.blocked || fit.grade == .large)
                                    }
                                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.url]) }
                                    Button("Fine-Tune…") { d.selected = model.id; d.page = .train }.disabled(!d.idle)
                                } label: { Image(systemName:"ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize().help("Model actions")
                            }
                        }
                    }
                }
            }
            TrainedModels()
            VStack(alignment:.leading, spacing: 12) {
                HStack {
                    Text(suggestions.isEmpty ? "Model catalog" : "Recommended for this Mac").font(.title3.bold())
                    Spacer()
                    if d.discovery.refreshInProgress { ProgressView().controlSize(.small) }
                    Button("Browse All \(d.discovery.all.count)") { d.suggestedRepo = "*"; d.adding = true }.disabled(!d.idle)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                    ForEach(suggestions) { option in
                        let m = option.manifest
                        Panel {
                            HStack {
                                Image(systemName: m.icon).foregroundStyle(Color.brass)
                                Text(m.title).font(.headline).lineLimit(1)
                            }
                            Text(d.discovery.sourceLabel(m).map { "\($0) · \(m.inputs)" } ?? m.purpose)
                                .font(.callout).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
                            FitBadge(fit: option.fit)
                            HStack {
                                Text(ModelCatalog.size(m.download)).font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Button("Review…") { d.suggestedRepo = m.repo; d.adding = true }
                                    .disabled(!d.idle).accessibilityLabel("Review \(m.title)")
                            }
                        }
                    }
                }
                Text("Fit estimates cover single-Mac chat. Review memory, storage and model support before downloading.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { mac = MacCapacity.read(d) }
        .onChange(of: d.job) { _, job in if job == nil { mac = MacCapacity.read(d) } }
        .onChange(of: d.adding) { _, adding in if !adding { mac = MacCapacity.read(d) } }
    }
}
