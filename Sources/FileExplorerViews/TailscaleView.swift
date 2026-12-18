import AppKit
import FileExplorerCore
import FileExplorerDesign
import SwiftUI

struct TailscaleView: View {
    @Bindable var store: ExplorerStore
    let onFocusCanvas: () -> Void
    @Environment(\.fluentTheme) private var theme
    @State private var hovered: String?

    private var browser: TailscaleBrowser { store.tailscale }

    var body: some View {
        let peers = store.visiblePeers
        GeometryReader { bounds in
            let wide = bounds.size.width >= 650
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        header
                        if let message = browser.message {
                            status(message)
                        } else if peers.isEmpty {
                            status("No machines match your search.")
                        } else {
                            HStack(spacing: 16) {
                                Text("Machine").frame(maxWidth: .infinity, alignment: .leading)
                                if wide {
                                    Text("Operating system").frame(width: 114, alignment: .leading)
                                    Text("Tailscale IP").frame(width: 145, alignment: .leading)
                                }
                                Text("Status").frame(width: 84, alignment: .leading)
                                if wide { Color.clear.frame(width: 110, height: 1) }
                            }
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(theme.palette.textSecondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            Divider()
                            ForEach(peers) { peer in
                                row(peer, wide: wide).id(peer.id)
                                Divider().padding(.leading, 12)
                            }
                            Text("Remote files connects to the Explorer helper over SSH. Browse shares opens SMB file shares.")
                                .font(.system(size: 12))
                                .foregroundStyle(theme.palette.textSecondary)
                                .padding(.vertical, 16)
                                .padding(.horizontal, 12)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .onChange(of: store.selectedPeer?.id, initial: true) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
        }
        .foregroundStyle(theme.palette.textPrimary)
        .background(theme.palette.contentCanvas)
        .sheet(item: $store.remotePeer) { peer in
            RemoteFilesSheet(peer: peer, browser: browser)
        }
        .task { await browser.monitor() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "network")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(theme.palette.accentBlue)
            VStack(alignment: .leading, spacing: 3) {
                Text("Tailscale")
                    .font(.system(size: 17, weight: .semibold))
                if browser.isConnected {
                    Text("\(browser.peers.filter(\.online).count) of \(browser.peers.count) online")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.palette.textSecondary)
                }
            }
            if browser.isLoading { ProgressView().controlSize(.small) }
            Spacer()
            if store.connectingPeerID != nil {
                ProgressView().controlSize(.small)
                Text("Connecting…").font(.system(size: 12))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 18)
    }

    private func status(_ message: String) -> some View {
        Text(message)
            .font(.system(size: 13))
            .foregroundStyle(theme.palette.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
    }

    private func row(_ peer: TailscalePeer, wide: Bool) -> some View {
        let selected = peer.id == store.selectedPeerID
        let canBrowse = peer.smbURL != nil && store.connectingPeerID == nil
        return HStack(spacing: 16) {
            HStack(spacing: 16) {
                HStack(spacing: 10) {
                    FluentIconView(kind: .thisPC, size: 30)
                        .opacity(peer.online ? 1 : 0.6)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(peer.name).font(.system(size: 13, weight: .medium))
                        if !wide {
                            Text("\(peer.os) · \(peer.ip)")
                                .foregroundStyle(theme.palette.textSecondary)
                                .font(.system(size: 11))
                        } else if let name = peer.dnsName {
                            Text(name).foregroundStyle(theme.palette.textSecondary).font(.system(size: 11))
                        }
                    }
                    .lineLimit(1)
                    .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if wide {
                    Text(peer.os).lineLimit(1).frame(width: 114, alignment: .leading)
                    Text(peer.ip).monospacedDigit().lineLimit(1).truncationMode(.middle)
                        .frame(width: 145, alignment: .leading)
                }
                HStack(spacing: 6) {
                    Circle().fill(peer.online ? Color.green : Color.secondary).frame(width: 7, height: 7)
                    Text(peer.online ? "Online" : "Offline")
                }
                .frame(width: 84, alignment: .leading)
            }
            .frame(height: 56)
            .contentShape(Rectangle())
            .onTapGesture {
                onFocusCanvas()
                store.selectedPeerID = peer.id
                if store.settings.singleClickToOpen && canBrowse { store.browseShares(of: peer) }
            }
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                if !store.settings.singleClickToOpen && canBrowse { store.browseShares(of: peer) }
            })
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
            .accessibilityAction { if canBrowse { store.browseShares(of: peer) } }

            if wide {
                Button("Browse shares…") {
                    store.selectedPeerID = peer.id
                    store.browseShares(of: peer)
                }
                .controlSize(.small)
                .disabled(!canBrowse)
                .frame(width: 110)
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: theme.cornerRadiusMedium)
                .fill(selected ? theme.palette.selectionFill : hovered == peer.id ? theme.palette.hoverFill : .clear)
        )
        .onHover { hovered = $0 ? peer.id : nil }
        .contextMenu {
            Button("Remote files…") { store.browseFiles(of: peer) }
                .disabled(!store.canBrowseFiles(of: peer))
            Button("Browse shares…") { store.browseShares(of: peer) }.disabled(!canBrowse)
            Divider()
            ForEach(peer.addresses, id: \.self) { address in
                Button("Copy \(address)") { copy(address) }
            }
            if let name = peer.dnsName {
                Button("Copy DNS name") { copy(name) }
            }
        }
    }

    private func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    static func handleKeyPress(_ press: KeyPress, store: ExplorerStore) -> KeyPress.Result {
        let peers = store.visiblePeers
        switch press.key {
        case .delete:
            store.goUp()
        case .escape:
            store.selectedPeerID = nil
        case .return:
            guard let peer = store.selectedPeer, peer.smbURL != nil else { return .ignored }
            store.browseShares(of: peer)
        case .upArrow, .downArrow:
            if press.modifiers.contains(.command) && press.key == .upArrow {
                store.goUp()
                return .handled
            }
            guard !peers.isEmpty else { return .ignored }
            let delta = press.key == .upArrow ? -1 : 1
            let current = peers.firstIndex { $0.id == store.selectedPeerID } ?? (delta > 0 ? -1 : peers.count)
            store.selectedPeerID = peers[min(peers.count - 1, max(0, current + delta))].id
        default:
            return .ignored
        }
        return .handled
    }
}
