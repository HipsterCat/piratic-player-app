//
//  ToastPresence.swift
//  PiraticUI
//
//  Whether one of the app's own confirmations (HUD, bookmark banner, status pill) is up,
//  so a system alert does not land on top of it: «Добавлено» was covered by the
//  notifications alert before anyone could read it (Sasha, 2026-12-25).
//

import Foundation

@MainActor
public final class ToastPresence {
  public static let shared = ToastPresence()

  /// One entry per host view: a newer toast in the same host replaces the older one.
  private var hosts: Set<UUID> = []
  private var waiters: [CheckedContinuation<Void, Never>] = []

  init() {}

  public func show(_ host: UUID) {
    hosts.insert(host)
  }

  public func hide(_ host: UUID) {
    guard hosts.remove(host) != nil, hosts.isEmpty else { return }
    let resumed = waiters
    waiters = []
    resumed.forEach { $0.resume() }
  }

  /// Returns once no toast is up. `settle` is not how long a toast is read: it lets one
  /// fired by the same press reach the screen, and one that just left finish its exit.
  public func waitUntilClear(settle: Duration = .milliseconds(400)) async {
    while true {
      try? await Task.sleep(for: settle)
      if hosts.isEmpty || Task.isCancelled { return }
      await withCheckedContinuation { waiters.append($0) }
    }
  }
}
