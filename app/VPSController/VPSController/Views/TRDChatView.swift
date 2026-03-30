import SwiftUI
import PhotosUI

struct TRDChatView: View {
    @State var vm: TRDChatViewModel
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            stateBar
            messageList
            Divider()
            photoPreviewBar
            inputBar
        }
        .navigationTitle("Create TRD")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if !vm.trdContent.isEmpty {
                    Button("Preview") { vm.showPreview = true }
                        .fontWeight(.semibold)
                }
            }
        }
        .sheet(isPresented: $vm.showPreview) {
            TRDPreviewView(vm: vm)
        }
        .onChange(of: vm.selectedPhotos) {
            Task { await vm.processSelectedPhotos() }
        }
        .onDisappear { vm.saveSession() }
    }

    // MARK: - State Bar

    private var stateBar: some View {
        Group {
            switch vm.state {
            case .uploading(let count):
                statusRow(
                    icon: nil, showProgress: true,
                    text: "Uploading \(count) photo(s)...",
                    color: .blue
                )
            case .generating:
                statusRow(
                    icon: nil, showProgress: true,
                    text: "Claude is thinking...",
                    color: .purple
                )
            case .creatingTasks:
                EmptyView()
            case .saving:
                statusRow(
                    icon: nil, showProgress: true,
                    text: "Saving TRD...",
                    color: .green
                )
            case .done(let path):
                statusRow(
                    icon: "checkmark.circle.fill", showProgress: false,
                    text: "Saved: \(path)",
                    color: .green
                )
            case .error(let msg):
                statusRow(
                    icon: "xmark.circle.fill", showProgress: false,
                    text: msg,
                    color: .red
                )
            case .idle, .previewReady:
                EmptyView()
            }
        }
    }

    private func statusRow(icon: String?, showProgress: Bool, text: String, color: Color) -> some View {
        HStack(spacing: 6) {
            if showProgress {
                ProgressView().scaleEffect(0.7)
            }
            if let icon {
                Image(systemName: icon).foregroundStyle(color)
            }
            Text(text)
                .font(.caption)
                .lineLimit(2)
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(color.opacity(0.1))
    }

    // MARK: - Message List

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(vm.messages) { msg in
                        MessageBubble(message: msg)
                            .id(msg.id)
                    }
                }
                .padding()
            }
            .onChange(of: vm.messages.count) {
                if let last = vm.messages.last {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
    }

    // MARK: - Photo Preview Bar

    @ViewBuilder
    private var photoPreviewBar: some View {
        if !vm.pendingImages.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(vm.pendingImages) { img in
                        ZStack(alignment: .topTrailing) {
                            Image(uiImage: img.image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 60, height: 60)
                                .clipShape(RoundedRectangle(cornerRadius: 8))

                            if img.isUploading {
                                ProgressView()
                                    .scaleEffect(0.5)
                                    .frame(width: 60, height: 60)
                                    .background(.black.opacity(0.4))
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            }

                            Button {
                                vm.pendingImages.removeAll { $0.id == img.id }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.white, .red)
                            }
                            .offset(x: 4, y: -4)
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
            }
            Divider()
        }
    }

    // MARK: - Input Bar

    private var inputBar: some View {
        HStack(spacing: 8) {
            PhotosPicker(
                selection: $vm.selectedPhotos,
                maxSelectionCount: 5,
                matching: .images
            ) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.title3)
                    .foregroundStyle(.blue)
            }

            TextField("Message...", text: $vm.currentInput, axis: .vertical)
                .lineLimit(1...5)
                .textFieldStyle(.plain)
                .focused($inputFocused)
                .onSubmit { Task { await vm.send() } }

            Button {
                Task { await vm.send() }
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title2)
                    .foregroundStyle(canSend ? .blue : .gray)
            }
            .disabled(!canSend)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var canSend: Bool {
        let hasText = !vm.currentInput.trimmingCharacters(in: .whitespaces).isEmpty
        let hasPhotos = !vm.pendingImages.isEmpty
        let notBusy = vm.state == .idle || vm.state == .previewReady
        return (hasText || hasPhotos) && notBusy
    }
}

// MARK: - Message Bubble

struct MessageBubble: View {
    let message: TRDMessage

    var body: some View {
        HStack {
            if message.role == .user { Spacer(minLength: 60) }

            VStack(alignment: .leading, spacing: 6) {
                if !message.images.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(message.images) { img in
                                Image(uiImage: img.image)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 120, height: 90)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                }

                if !message.content.isEmpty {
                    Text(message.content)
                        .font(.system(
                            .body,
                            design: message.role == .assistant ? .monospaced : .default
                        ))
                        .textSelection(.enabled)
                }
            }
            .padding(10)
            .background(bubbleColor)
            .clipShape(RoundedRectangle(cornerRadius: 12))

            if message.role != .user { Spacer(minLength: 60) }
        }
    }

    private var bubbleColor: Color {
        switch message.role {
        case .user: .blue.opacity(0.15)
        case .assistant: Color(.systemGray6)
        case .system: .green.opacity(0.1)
        }
    }
}
