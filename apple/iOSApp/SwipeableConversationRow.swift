import SwiftUI
import UIKit

/// Bidirectional custom swipe-action container for conversation rows inside `ScrollView`.
/// - Swipe right (leading): Pin / Unpin (supports both tap-to-confirm and full-swipe auto-trigger).
/// - Swipe left (trailing): Branch / Archive / Delete action tray.
struct SwipeableConversationRow<Content: View>: View {
    let rowId: String
    @Binding var openRowId: String?
    let isPinned: Bool
    let rowBackground: Color
    let cornerRadius: CGFloat
    let onTap: () -> Void
    let onTogglePin: () -> Void
    let onBranch: () -> Void
    let onArchive: () -> Void
    let onDelete: () -> Void
    @ViewBuilder let content: () -> Content

    private enum DragAxis: Equatable {
        case undecided
        case horizontal
        case vertical
    }

    private struct SwipeDragState: Equatable {
        var delta: CGFloat = 0
        var axis: DragAxis = .undecided
        var isActive = false
    }

    @State private var settledOffset: CGFloat = 0
    @GestureState private var dragState = SwipeDragState()
    @State private var fullSwipeHapticArmed = false

    private let leadingWidth: CGFloat = 76
    private let fullSwipeThreshold: CGFloat = 132
    private let trailingButtonWidth: CGFloat = 64
    private var trailingWidth: CGFloat { trailingButtonWidth * 3 }

    private var currentOffset: CGFloat {
        let raw = settledOffset + dragState.delta
        if raw > 0 {
            let maxPull = fullSwipeThreshold + 28
            if raw <= maxPull { return raw }
            return maxPull + (raw - maxPull) * 0.2
        } else if raw < 0 {
            if raw >= -trailingWidth { return raw }
            let excess = -raw - trailingWidth
            return -trailingWidth - excess * 0.22
        }
        return 0
    }

    var body: some View {
        ZStack {
            // Leading (swipe right): Pin / Unpin
            if currentOffset > 0.5 {
                HStack(spacing: 0) {
                    Button {
                        closeRow()
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onTogglePin()
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: isPinned ? "pin.slash.fill" : "pin.fill")
                                .font(.system(size: 16, weight: .semibold))
                            Text(isPinned ? "取消置顶" : "置顶")
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.white)
                        .frame(width: max(leadingWidth, currentOffset))
                        .frame(maxHeight: .infinity)
                        .background(isPinned ? Color(.systemGray) : Color.indigo)
                    }
                    .buttonStyle(.plain)

                    Spacer(minLength: 0)
                }
            }

            // Trailing (swipe left): Branch / Archive / Delete
            if currentOffset < -0.5 {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)

                    HStack(spacing: 0) {
                        swipeActionButton(
                            title: "分支",
                            systemImage: "arrow.triangle.branch",
                            color: .indigo
                        ) {
                            closeRow()
                            onBranch()
                        }

                        swipeActionButton(
                            title: "归档",
                            systemImage: "archivebox.fill",
                            color: .orange
                        ) {
                            closeRow()
                            onArchive()
                        }

                        swipeActionButton(
                            title: "删除",
                            systemImage: "trash.fill",
                            color: .red
                        ) {
                            closeRow()
                            onDelete()
                        }
                    }
                    .frame(width: max(trailingWidth, -currentOffset))
                    .frame(maxHeight: .infinity)
                }
            }

            // Foreground row content
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(rowBackground)
                .contentShape(Rectangle())
                .offset(x: currentOffset)
                .onTapGesture {
                    if openRowId != nil {
                        closeAllRows()
                    } else {
                        onTap()
                    }
                }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .simultaneousGesture(swipeGesture)
        .onChange(of: dragState.axis) { _, axis in
            if axis == .horizontal, openRowId != nil, openRowId != rowId {
                openRowId = nil
            }
        }
        .onChange(of: currentOffset >= fullSwipeThreshold) { _, armed in
            guard dragState.axis == .horizontal else { return }
            if armed != fullSwipeHapticArmed {
                fullSwipeHapticArmed = armed
                if armed {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                }
            }
        }
        .onChange(of: dragState.isActive) { _, active in
            if !active {
                fullSwipeHapticArmed = false
            }
        }
        .onChange(of: openRowId) { _, newValue in
            if newValue != rowId && settledOffset != 0 {
                withAnimation(.snappy(duration: 0.24)) {
                    settledOffset = 0
                }
            }
        }
        .accessibilityAction(named: isPinned ? "取消置顶" : "置顶会话") { onTogglePin() }
        .accessibilityAction(named: "新开分支") { onBranch() }
        .accessibilityAction(named: "归档会话") { onArchive() }
        .accessibilityAction(named: "删除会话") { onDelete() }
    }

    private func swipeActionButton(
        title: String,
        systemImage: String,
        color: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 15, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(color)
        }
        .buttonStyle(.plain)
    }

    private var swipeGesture: some Gesture {
        DragGesture(minimumDistance: 14, coordinateSpace: .local)
            .updating($dragState) { value, state, _ in
                state.isActive = true
                let dx = value.translation.width
                let dy = value.translation.height

                if state.axis == .undecided {
                    if abs(dx) > abs(dy) * 1.35 {
                        state.axis = .horizontal
                    } else if abs(dy) > 10 {
                        state.axis = .vertical
                        return
                    } else {
                        return
                    }
                }

                guard state.axis == .horizontal else { return }
                state.delta = dx
            }
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                guard abs(dx) > abs(dy) * 1.15 else { return }

                let finalRaw = settledOffset + dx
                let predicted = settledOffset + value.predictedEndTranslation.width

                // Full right-swipe triggers pin/unpin immediately
                if finalRaw >= fullSwipeThreshold {
                    withAnimation(.snappy(duration: 0.24)) {
                        settledOffset = 0
                        openRowId = nil
                    }
                    onTogglePin()
                    return
                }

                // Snap leading open (right swipe)
                if finalRaw > leadingWidth * 0.45 || (settledOffset == 0 && predicted > leadingWidth * 0.75 && finalRaw > 20) {
                    withAnimation(.snappy(duration: 0.24)) {
                        settledOffset = leadingWidth
                        openRowId = rowId
                    }
                    return
                }

                // Snap trailing open (left swipe)
                if finalRaw < -trailingButtonWidth * 0.85 || (settledOffset == 0 && predicted < -trailingWidth * 0.55 && finalRaw < -24) {
                    withAnimation(.snappy(duration: 0.24)) {
                        settledOffset = -trailingWidth
                        openRowId = rowId
                    }
                    return
                }

                // Otherwise snap closed
                withAnimation(.snappy(duration: 0.24)) {
                    settledOffset = 0
                    if openRowId == rowId {
                        openRowId = nil
                    }
                }
            }
    }

    private func closeRow() {
        withAnimation(.snappy(duration: 0.22)) {
            settledOffset = 0
            if openRowId == rowId {
                openRowId = nil
            }
        }
    }

    private func closeAllRows() {
        withAnimation(.snappy(duration: 0.22)) {
            settledOffset = 0
            openRowId = nil
        }
    }
}
