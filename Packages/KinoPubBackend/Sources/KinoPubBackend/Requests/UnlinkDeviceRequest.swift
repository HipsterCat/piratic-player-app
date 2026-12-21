//
//  UnlinkDeviceRequest.swift
//
//  POST /v1/device/unlink — drops *this* device from the account so a sign-out or
//  account switch does not leave a dead slot (kino.pub allows five).
//
//  `accessToken` is sent as the Authorization header because sign-out clears the
//  Keychain before the request returns. Offline, the caller must still finish
//  local sign-out: this endpoint is best-effort.
//

import Foundation

public struct UnlinkDeviceRequest: Endpoint {

  public var accessToken: String?

  public init(accessToken: String? = nil) {
    self.accessToken = accessToken
  }

  public var path: String { "/v1/device/unlink" }
  public var method: String { "POST" }
  public var parameters: [String: Any]? { nil }
  public var headers: [String: String]? {
    accessToken.map { ["Authorization": "Bearer \($0)"] }
  }
  public var forceSendAsGetParams: Bool { true }
  public var isRepeatable: Bool { false }
}