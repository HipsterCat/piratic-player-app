//
//  ChoiceAlert.swift
//  PiraticUI
//

import SwiftUI
#if os(macOS)
import AppKit
#endif

/// One button of a `choiceAlert`.
public struct ChoiceAlertAction {
  let title: String
  let role: ButtonRole?
  let perform: @MainActor () -> Void

  public init(_ title: String, role: ButtonRole? = nil, perform: @escaping @MainActor () -> Void = {}) {
    self.title = title
    self.role = role
    self.perform = perform
  }
}

/// The address field of a `choiceAlert`.
public struct ChoiceAlertURLField {
  let prompt: String
  let text: Binding<String>

  public init(prompt: String, text: Binding<String>) {
    self.prompt = prompt
    self.text = text
  }
}

public enum ChoiceAlertStyle {
  case alert
  case confirmationDialog
}

public extension View {
  /// The system alert or confirmation dialog, for a question that may have more than three
  /// buttons. SwiftUI's own on the Mac shows three and drops the rest, Cancel among them
  /// («Only the first three actions will be shown», Sasha, 2026-12-25), so there it is the
  /// AppKit alert, which has room for all. The first action is the default one.
  func choiceAlert<Value>(
    _ title: String,
    style: ChoiceAlertStyle = .alert,
    isPresented: Binding<Bool>,
    presenting data: Value?,
    urlField: ChoiceAlertURLField? = nil,
    actions: @escaping @MainActor (Value) -> [ChoiceAlertAction],
    message: @escaping @MainActor (Value) -> String? = { _ in nil }
  ) -> some View {
    modifier(ChoiceAlertModifier(title: title, style: style, isPresented: isPresented, data: data,
                                 urlField: urlField, actions: actions, message: message))
  }
}

private struct ChoiceAlertModifier<Value>: ViewModifier {
  let title: String
  let style: ChoiceAlertStyle
  @Binding var isPresented: Bool
  let data: Value?
  let urlField: ChoiceAlertURLField?
  let actions: @MainActor (Value) -> [ChoiceAlertAction]
  let message: @MainActor (Value) -> String?

  func body(content: Content) -> some View {
#if os(macOS)
    content.background {
      ChoiceAlertAnchor(isPresented: isPresented && data != nil,
                        alert: {
                          data.map {
                            ChoiceAlertContent(title: title, message: message($0), urlField: urlField,
                                               actions: actions($0))
                          }
                        },
                        dismiss: { isPresented = false })
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
#else
    switch style {
    case .alert:
      content.alert(title, isPresented: $isPresented, presenting: data) { data in
        field
        buttons(data)
      } message: { data in
        messageText(data)
      }
    case .confirmationDialog:
      content.confirmationDialog(title, isPresented: $isPresented, titleVisibility: .visible,
                                 presenting: data) { data in
        buttons(data)
      } message: { data in
        messageText(data)
      }
    }
#endif
  }

#if !os(macOS)
  @ViewBuilder private var field: some View {
    if let urlField {
      TextField(urlField.prompt, text: urlField.text)
#if os(iOS) || os(visionOS)
        .keyboardType(.URL)
        .textInputAutocapitalization(.never)
#endif
        .autocorrectionDisabled()
    }
  }

  private func buttons(_ data: Value) -> some View {
    let actions = actions(data)
    return ForEach(actions.indices, id: \.self) { index in
      Button(actions[index].title, role: actions[index].role, action: actions[index].perform)
    }
  }

  @ViewBuilder private func messageText(_ data: Value) -> some View {
    if let message = message(data) { Text(verbatim: message) }
  }
#endif
}

#if os(macOS)
private struct ChoiceAlertContent {
  let title: String
  let message: String?
  let urlField: ChoiceAlertURLField?
  let actions: [ChoiceAlertAction]
}

/// Adapter — SwiftUI's `alert` and `confirmationDialog` stop at three buttons on macOS 27.
/// Finds the window the alert belongs to and runs `NSAlert` as its sheet.
/// Expires when SwiftUI shows every action.
private struct ChoiceAlertAnchor: NSViewRepresentable {
  let isPresented: Bool
  let alert: @MainActor () -> ChoiceAlertContent?
  let dismiss: @MainActor () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> AnchorView {
    let view = AnchorView()
    view.onWindow = { [weak coordinator = context.coordinator] in coordinator?.sync() }
    context.coordinator.view = view
    return view
  }

  func updateNSView(_ view: AnchorView, context: Context) {
    context.coordinator.parent = self
    context.coordinator.sync()
  }

  static func dismantleNSView(_ view: AnchorView, coordinator: Coordinator) {
    coordinator.view = nil
    coordinator.stopWaiting()
    coordinator.close()
  }

  final class AnchorView: NSView {
    var onWindow: (() -> Void)?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window != nil { onWindow?() }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  @MainActor
  final class Coordinator {
    var parent: ChoiceAlertAnchor
    weak var view: AnchorView?
    private var shown: NSAlert?
    private var isScheduled = false
    private var sheetEnd: (any NSObjectProtocol)?

    init(_ parent: ChoiceAlertAnchor) { self.parent = parent }

    func sync() {
      if !parent.isPresented {
        stopWaiting()
        close()
      } else if shown == nil, !isScheduled {
        // Out of the view update: a sheet runs the window's layout.
        isScheduled = true
        Task { @MainActor in
          self.isScheduled = false
          self.present()
        }
      }
    }

    /// Taken down by its owner: no button was pressed, and the owner knows.
    func close() {
      guard let alert = shown else { return }
      shown = nil
      alert.window.sheetParent?.endSheet(alert.window, returnCode: .abort)
    }

    /// AppKit queues a second sheet, and it would still come up after its owner took it down.
    /// Asks again once the first one is gone.
    private func waitForSheet(of window: NSWindow) {
      guard sheetEnd == nil else { return }
      sheetEnd = NotificationCenter.default.addObserver(forName: NSWindow.didEndSheetNotification,
                                                        object: window, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.stopWaiting()
          self?.sync()
        }
      }
    }

    func stopWaiting() {
      if let sheetEnd { NotificationCenter.default.removeObserver(sheetEnd) }
      sheetEnd = nil
    }

    private func present() {
      guard parent.isPresented, shown == nil, let window = view?.window, let content = parent.alert() else { return }
      guard window.attachedSheet == nil else { return waitForSheet(of: window) }
      let alert = NSAlert()
      alert.messageText = content.title
      alert.informativeText = content.message ?? ""
      for (index, action) in content.actions.enumerated() {
        let button = alert.addButton(withTitle: action.title)
        button.hasDestructiveAction = action.role == .destructive
        if action.role == .cancel {
          button.keyEquivalent = "\u{1b}"
        } else {
          button.keyEquivalent = index == 0 ? "\r" : ""
        }
      }
      var field: NSTextField?
      if let urlField = content.urlField {
        let made = NSTextField(string: urlField.text.wrappedValue)
        made.placeholderString = urlField.prompt
        made.frame = NSRect(x: 0, y: 0, width: 260, height: made.intrinsicContentSize.height)
        alert.accessoryView = made
        alert.window.initialFirstResponder = made
        field = made
      }
      shown = alert
      alert.beginSheetModal(for: window) { [weak self] response in
        guard let self, self.shown === alert else { return }
        self.shown = nil
        if let field { content.urlField?.text.wrappedValue = field.stringValue }
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        if content.actions.indices.contains(index) { content.actions[index].perform() }
        self.parent.dismiss()
      }
    }
  }
}
#endif
