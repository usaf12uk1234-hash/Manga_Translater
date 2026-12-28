//
//  BlockedAddressList.swift
//  MangaTranslater
//
//  추가(2026-12): 직접 막을 광고 주소를 넣고 지우는 화면.
//

import SwiftUI

struct BlockedAddressList: View {

    let adBlocker: AdBlocker
    let blocksAds: Bool
    /// 열어 둔 페이지가 있어 광고를 고를 수 있는지.
    let canPick: Bool
    /// 화면을 닫고 광고를 누르기 시작할 때.
    let onPick: () -> Void
    /// 목록이 바뀐 채로 화면을 닫을 때.
    let onChanged: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var isInvalid = false
    @State private var original: [String]?
    @State private var wantsPick = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        wantsPick = true
                        dismiss()
                    } label: {
                        Label(L("web.pick.start"), systemImage: "hand.tap")
                    }
                    .disabled(!blocksAds || !canPick)
                }
                Section {
                    HStack {
                        TextField(L("web.blockList.placeholder"), text: $input)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .onSubmit(add)
                        Button(L("web.blockList.add"), action: add)
                            .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if isInvalid {
                        Text(L("web.blockList.invalid")).font(.caption).foregroundStyle(.red)
                    }
                } footer: {
                    Text(blocksAds ? L("web.blockList.footer") : L("web.blockList.off"))
                }
                Section {
                    ForEach(adBlocker.customAddresses, id: \.self) { address in
                        if let hidden = AdBlockRules.hidden(address) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(hidden.host)
                                Text(L("web.pick.entry")).font(.caption).foregroundStyle(.secondary)
                                // 같은 사이트에서 여러 개를 지웠을 때 구별하기 위한 것.
                                Text(hidden.selector)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        } else {
                            Text(address).textSelection(.enabled)
                        }
                    }
                    .onDelete { offsets in
                        let removed = offsets.map { adBlocker.customAddresses[$0] }
                        Task { for address in removed { await adBlocker.unblock(address) } }
                    }
                }
            }
            .navigationTitle(L("web.blockList"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.ok")) { dismiss() }
                }
            }
        }
        .onAppear { if original == nil { original = adBlocker.customAddresses } }
        .onDisappear {
            let before = original
            if wantsPick { onPick() }
            Task {
                await adBlocker.waitForEdits()
                if let before, before != adBlocker.customAddresses { onChanged() }
            }
        }
    }

    private func add() {
        let text = input
        Task {
            let added = await adBlocker.block(text)
            isInvalid = !added
            // 기다리는 사이 새로 적기 시작한 글은 지우지 않는다.
            if added, input == text { input = "" }
        }
    }
}
