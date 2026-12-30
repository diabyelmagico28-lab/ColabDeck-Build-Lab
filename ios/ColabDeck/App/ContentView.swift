import SwiftUI
import UIKit

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var session: SessionManager
    @AppStorage("deck.openPush") private var openPush = false
    @State private var selectedTab = 1
    @State private var more = false
    @State private var busy = false
    @State private var pendingTool: DeckShortcut?
    @State private var keyboardVisible = false

    var body: some View {
        ZStack(alignment: .top) {
            if session.isColabWebActive {
                ColabLauncherOverlay(
                    slots: session.launcherSlots,
                    activeSlotID: session.activeLauncherSlotID,
                    onSelectSlot: { id in
                        session.activeLauncherSlotID = id
                    },
                    onAddIsolatedSlot: {
                        session.openIsolatedLauncherSlot(backend: session.selectedBackend)
                    },
                    onCloseSlot: { id in
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                            session.closeLauncherSlot(id)
                        }
                    },
                    onSlotPairingDetected: { slot, url in
                        if slot.usesDefaultStore {
                            session.handleDeepLink(url)
                        } else {
                            session.handleNodePairingDeepLink(url, forNodeID: slot.targetNodeID, slotTitle: slot.title)
                        }
                    },
                    onMinimize: {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                            session.minimizeColabLauncher()
                        }
                    },
                    onCloseAll: {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                            session.closeColabWebTab()
                        }
                    }
                )
                .opacity(session.showColabOverlay ? 1.0 : 0.01)
                .allowsHitTesting(session.showColabOverlay)
                .accessibilityHidden(!session.showColabOverlay)
                .zIndex(session.showColabOverlay ? 20 : -1)
            }

            TabView(selection: $selectedTab) {
                ModelCatalogView()
                    .toolbar(.hidden, for: .tabBar)
                    .tabItem {
                        Label("النماذج", systemImage: "square.grid.2x2.fill")
                    }
                    .tag(0)

                ChatListView(selectedTab: $selectedTab, more: $more, pendingTool: $pendingTool, isBusy: $busy)
                    .tabItem {
                        Label("المحادثة", systemImage: "bubble.left.and.bubble.right.fill")
                    }
                    .tag(1)

                VideoStudioView()
                    .toolbar(.hidden, for: .tabBar)
                    .tabItem {
                        Label("الاستوديو", systemImage: "cube.transparent.fill")
                    }
                    .tag(2)

                AgentWorkspaceView()
                    .toolbar(.hidden, for: .tabBar)
                    .tabItem {
                        Label("الوكيل", systemImage: "sparkles.rectangle.stack.fill")
                    }
                    .tag(3)

                ConnectView()
                    .toolbar(.hidden, for: .tabBar)
                    .tabItem {
                        Label("الجلسة", systemImage: "bolt.horizontal.circle.fill")
                    }
                    .tag(4)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if selectedTab != 1 && !keyboardVisible {
                    DeckDock(tab: selectedTab, more: $more, busy: busy) { showMore in
                        more = showMore
                        selectedTab = 1
                    } open: { tool in
                        if let tab = tool.destination {
                            selectedTab = tab
                        } else {
                            more = false
                            pendingTool = tool
                            selectedTab = 1
                        }
                    }
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: keyboardVisible)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                keyboardVisible = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardVisible = false
            }
            .tint(Color(red: 0.05, green: 0.52, blue: 0.45))
            .background(Color(.systemBackground))
            .zIndex(1)

            if let banner = session.statusBanner {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.cyan)
                    Text(banner)
                        .font(.footnote.weight(.medium))
                        .lineLimit(2)
                    Spacer()
                    Button {
                        session.statusBanner = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption)
                    }
                    .accessibilityLabel("إغلاق التنبيه")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal)
                .padding(.top, 8)
                .shadow(radius: 6)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(30)
                .task(id: session.statusBanner) {
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    guard !Task.isCancelled else { return }
                    if session.statusBanner == banner {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { session.statusBanner = nil }
                    }
                }
            }
        }
        .onChange(of: openPush, initial: true) { _, open in
            if open { selectedTab = 3; openPush = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: .deckPushChanged)) { _ in
            Task { await session.syncPush() }
        }
        .onChange(of: session.clusterChatRequest) { _, request in
            if request != nil { selectedTab = 1 }
        }
        .onChange(of: session.connectionState) { _, newState in
            if newState.isConnected && selectedTab == 4 {
                selectedTab = session.installedLLMModels.isEmpty ? 0 : 1
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active { session.flushKeychain() }
            if newPhase == .active {
                Task { await session.handleAppBecameActive() }
            }
        }
    }
}
