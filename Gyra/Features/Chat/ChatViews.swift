import SwiftUI

// MARK: - Liste des discussions (Club › Discussions)

struct DiscussionsSection: View {
    @Environment(AppState.self) private var app
    @State private var newChannel = false
    @State private var newDM = false

    var body: some View {
        let chat = app.chat
        VStack(spacing: 14) {
            if !app.account.isSignedIn {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        IconTile(icon: "bubble.left.and.bubble.right.fill", tone: .violet)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L("chat.needT")).font(.headline)
                            Text(L("chat.needB")).font(.subheadline).foregroundStyle(Theme.fg2)
                        }
                    }
                    NavigationLink { AccountView() } label: { Label(L("acc.loginShort"), systemImage: "person.crop.circle.badge.plus") }
                        .buttonStyle(.gyraPrimary)
                }
                .padding(16).pane()
            } else {
                HStack(spacing: 10) {
                    Button { newDM = true } label: { Label(L("chat.newDM"), systemImage: "square.and.pencil") }
                        .buttonStyle(.gyraSecondary)
                    Button { newChannel = true } label: { Label(L("chat.newChannel"), systemImage: "number") }
                        .buttonStyle(.gyraSecondary)
                }

                if !chat.directs.isEmpty {
                    SectionHeader(title: L("chat.directs"))
                    VStack(spacing: 0) {
                        ForEach(chat.directs) { c in
                            NavigationLink { ConversationView(channelID: c.id, title: c.name) } label: { ChannelRow(channel: c) }
                                .buttonStyle(.plain)
                            if c.id != chat.directs.last?.id { Divider().overlay(Theme.line) }
                        }
                    }
                    .pane()
                }

                SectionHeader(title: L("chat.channels"))
                VStack(spacing: 0) {
                    ForEach(chat.publicChannels) { c in
                        NavigationLink { ConversationView(channelID: c.id, title: c.name) } label: { ChannelRow(channel: c) }
                            .buttonStyle(.plain)
                            .contextMenu {
                                if chat.admin || c.createdBy == app.account.user?.id {
                                    Button(L("chat.deleteChannel"), role: .destructive) { Task { _ = await chat.deleteChannel(c) } }
                                }
                            }
                        if c.id != chat.publicChannels.last?.id { Divider().overlay(Theme.line) }
                    }
                }
                .pane()
            }
        }
        .task {
            while !Task.isCancelled {
                await app.chat.loadChannels()
                try? await Task.sleep(for: .seconds(10))
            }
        }
        .sheet(isPresented: $newChannel) { NewChannelSheet().presentationDetents([.medium]) }
        .sheet(isPresented: $newDM) { NavigationStack { MemberPicker() } }
    }
}

private struct ChannelRow: View {
    let channel: ChatService.Channel
    var body: some View {
        HStack(spacing: 12) {
            if channel.isDM, let peer = channel.peerID {
                Avatar(name: channel.name, color: AvatarColors.at(TrackingHub.color(peer)), size: 40, userID: peer, avatarVer: channel.peerAvatarVer ?? 0)
            } else {
                IconTile(icon: "number", tone: .violet)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(channel.name).font(.subheadline.weight(.semibold))
                Group {
                    if let body = channel.lastBody, !body.isEmpty {
                        Text(channel.isDM ? body : "\(channel.lastAuthor ?? ""): \(body)")
                    } else {
                        Text(channel.topic?.isEmpty == false ? channel.topic! : L("chat.empty"))
                    }
                }
                .font(.caption).foregroundStyle(Theme.fg2).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                if let t = channel.lastMsg, t > 0 { Text(shortTime(Date(timeIntervalSince1970: t))).font(.caption2).foregroundStyle(Theme.fg3) }
                if let u = channel.unread, u > 0 {
                    Text("\(u)").font(.caption2.bold()).foregroundStyle(.white).padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Theme.red, in: Capsule())
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}

func shortTime(_ d: Date) -> String {
    Calendar.current.isDateInToday(d) ? clockString(d) : dateString(d, "d MMM")
}

// MARK: - Conversation

struct ConversationView: View {
    @Environment(AppState.self) private var app
    let channelID: String
    let title: String
    @State private var messages: [ChatService.Message] = []
    @State private var text = ""
    @State private var info: ChatService.Page.Info?
    @State private var admin = false
    @State private var sending = false
    @State private var error: String?
    @State private var canLoadMore = true
    @FocusState private var focused: Bool

    private var myID: String? { app.account.user?.id }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 8) {
                    if canLoadMore, messages.count >= 50 {
                        Button(L("chat.older")) { Task { await loadOlder() } }.font(.caption.bold()).padding(.vertical, 6)
                    }
                    if messages.isEmpty {
                        Text(info?.topic?.isEmpty == false ? info!.topic! : L("chat.first")).font(.subheadline).foregroundStyle(Theme.fg2)
                            .multilineTextAlignment(.center).padding(30)
                    }
                    ForEach(Array(messages.enumerated()), id: \.element.id) { i, m in
                        let prev = i > 0 ? messages[i - 1] : nil
                        let grouped = prev?.userID == m.userID && m.created - (prev?.created ?? 0) < 300
                        Bubble(message: m, mine: m.userID == myID, showName: !grouped && info?.kind != "dm")
                            .id(m.id)
                            .contextMenu {
                                Button { UIPasteboard.general.string = m.body } label: { Label(L("as.copy"), systemImage: "doc.on.doc") }
                                if m.userID == myID || admin {
                                    Button(role: .destructive) {
                                        Task { if await app.chat.delete(m) { messages.removeAll { $0.id == m.id } } }
                                    } label: { Label(L("chat.delete"), systemImage: "trash") }
                                }
                            }
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: messages.last?.id) { _, id in
                if let id { withAnimation(.snappy) { proxy.scrollTo(id, anchor: .bottom) } }
            }
        }
        .safeAreaInset(edge: .bottom) { composer }
        .background(Theme.ink.ignoresSafeArea())
        .navigationTitle(info?.name ?? title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task {
            await loadFirst()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                await loadNew()
            }
        }
    }

    private var composer: some View {
        VStack(spacing: 6) {
            if let error { Text(error).font(.caption).foregroundStyle(Theme.warn) }
            HStack(alignment: .bottom, spacing: 10) {
                TextField(L("chat.placeholder"), text: $text, axis: .vertical)
                    .lineLimit(1...5).focused($focused)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Theme.pane2, in: RoundedRectangle(cornerRadius: 20))
                Button { Task { await send() } } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 34)).foregroundStyle(Theme.violet)
                }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sending)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }

    private func loadFirst() async {
        guard let p = await app.chat.messages(channelID) else { return }
        info = p.channel; admin = p.admin
        messages = p.messages
        canLoadMore = p.messages.count >= 50
        await markRead()
    }

    private func loadNew() async {
        guard let p = await app.chat.messages(info?.id ?? channelID, after: messages.last?.id ?? 0) else { return }
        let fresh = p.messages.filter { m in !messages.contains { $0.id == m.id } }
        if !fresh.isEmpty { messages += fresh; await markRead() }
    }

    private func loadOlder() async {
        guard let first = messages.first?.id, let p = await app.chat.messages(info?.id ?? channelID, before: first) else { return }
        messages = p.messages + messages
        canLoadMore = p.messages.count >= 50
    }

    private func markRead() async {
        if let last = messages.last?.id { await app.chat.markRead(info?.id ?? channelID, last: last) }
    }

    private func send() async {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        sending = true
        defer { sending = false }
        switch await app.chat.send(body, to: info?.id ?? channelID) {
        case .success(let m):
            text = ""; error = nil
            if !messages.contains(where: { $0.id == m.id }) { messages.append(m) }
        case .failure(let e):
            error = e.message
        }
    }
}

private struct Bubble: View {
    let message: ChatService.Message
    let mine: Bool
    let showName: Bool

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if mine { Spacer(minLength: 50) } else {
                Avatar(name: message.name, color: AvatarColors.at(TrackingHub.color(message.userID)), size: 28,
                       userID: message.userID, avatarVer: message.avatarVer)
                    .opacity(showName ? 1 : 0)
            }
            VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
                if showName, !mine { Text(message.name).font(.caption.bold()).foregroundStyle(AvatarColors.at(TrackingHub.color(message.userID))) }
                Text(message.body)
                    .font(.body)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(mine ? Theme.violet.opacity(0.85) : Theme.pane2, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .foregroundStyle(mine ? .white : Theme.fg)
                Text(clockString(message.date)).font(.caption2).foregroundStyle(Theme.fg3)
            }
            if !mine { Spacer(minLength: 50) }
        }
    }
}

// MARK: - Nouveau message privé

struct MemberPicker: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var members: [ChatService.Member] = []
    @State private var query = ""

    var body: some View {
        let list = query.isEmpty ? members : members.filter {
            $0.display.localizedCaseInsensitiveContains(query) || $0.username.localizedCaseInsensitiveContains(query)
        }
        List(list) { m in
            NavigationLink {
                ConversationView(channelID: "dm:\(m.id)", title: m.display)
            } label: {
                HStack(spacing: 12) {
                    Avatar(name: m.display, color: AvatarColors.at(TrackingHub.color(m.id)), size: 36, userID: m.id, avatarVer: m.avatarVer)
                    VStack(alignment: .leading) {
                        Text(m.display).font(.subheadline.weight(.semibold))
                        Text("@\(m.username)").font(.caption).foregroundStyle(Theme.fg2)
                    }
                }
            }
        }
        .searchable(text: $query, prompt: L("chat.search"))
        .navigationTitle(L("chat.newDM"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("close")) { dismiss() } } }
        .task { members = await app.chat.members() }
    }
}

// MARK: - Nouveau salon

struct NewChannelSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var topic = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("chat.newChannel")).font(.title3.bold())
            TextField(L("chat.chName"), text: $name)
                .padding(.horizontal, 14).frame(height: 46).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
            TextField(L("chat.chTopic"), text: $topic)
                .padding(.horizontal, 14).frame(height: 46).background(Theme.pane2, in: RoundedRectangle(cornerRadius: 14))
            if let error { Text(error).font(.caption).foregroundStyle(Theme.warn) }
            Button(L("chat.create")) {
                Task {
                    switch await app.chat.createChannel(name: name.trimmingCharacters(in: .whitespaces), topic: topic) {
                    case .success: dismiss()
                    case .failure(let e): error = e.message
                    }
                }
            }
            .buttonStyle(.gyraPrimary)
            .disabled(name.trimmingCharacters(in: .whitespaces).count < 2)
            Text(L("chat.rules")).font(.caption).foregroundStyle(Theme.fg3)
            Spacer()
        }
        .padding(20)
    }
}
